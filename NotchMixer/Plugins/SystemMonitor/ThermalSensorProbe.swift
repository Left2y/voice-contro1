import Darwin
import Foundation
import IOKit

struct ThermalCircuitBreaker: Equatable, Sendable {
    let failureThreshold: Int
    let cooldownInterval: TimeInterval
    private(set) var consecutiveFailures = 0
    private(set) var openedAtUptime: TimeInterval?

    init(failureThreshold: Int = 3, cooldownInterval: TimeInterval = 60) {
        self.failureThreshold = max(failureThreshold, 1)
        self.cooldownInterval = max(cooldownInterval, 1)
    }

    var isOpen: Bool { openedAtUptime != nil }

    mutating func shouldAttempt(at uptime: TimeInterval) -> Bool {
        guard let openedAtUptime else { return true }
        guard (uptime - openedAtUptime) >= cooldownInterval else { return false }
        self.openedAtUptime = nil
        consecutiveFailures = 0
        return true
    }

    mutating func recordSuccess() {
        consecutiveFailures = 0
        openedAtUptime = nil
    }

    mutating func recordFailure(at uptime: TimeInterval) {
        consecutiveFailures += 1
        if consecutiveFailures >= failureThreshold { openedAtUptime = uptime }
    }
}

protocol ThermalHardwareProbing: Sendable {
    func readRawGPUUsagePercent() -> Double?
    func readRawSoCCelsius() -> Double?
    func readRawBatteryCelsius() -> Double?
    func readRawThermalCelsius() -> (soc: Double?, battery: Double?)
}

extension ThermalHardwareProbing {
    func readRawBatteryCelsius() -> Double? { nil }
    func readRawThermalCelsius() -> (soc: Double?, battery: Double?) { (readRawSoCCelsius(), readRawBatteryCelsius()) }
}

struct LiveThermalHardwareProbe: ThermalHardwareProbing {
    func readRawGPUUsagePercent() -> Double? {
        var maxUtil: Double?
        for dict in MachIOKit.matchingProperties(for: "IOAccelerator") {
            guard let perf = dict["PerformanceStatistics"] as? [String: Any] else { continue }
            let raw = (perf["Device Utilization %"] as? NSNumber)?.doubleValue
                ?? (perf["GPU Activity(%)"] as? NSNumber)?.doubleValue
                ?? (perf["Renderer Utilization %"] as? NSNumber)?.doubleValue
            if let raw, raw.isFinite, raw >= 0 {
                let clamped = min(max(raw, 0), 100)
                maxUtil = max(maxUtil ?? clamped, clamped)
            }
        }
        return maxUtil
    }

    func readRawSoCCelsius() -> Double? {
        DynamicIOHIDTemperatureReader.readTemperatures().soc ?? readIOHWSensorTemperatureCelsius()
    }

    func readRawBatteryCelsius() -> Double? {
        DynamicIOHIDTemperatureReader.readTemperatures().battery
    }

    func readRawThermalCelsius() -> (soc: Double?, battery: Double?) {
        let hid = DynamicIOHIDTemperatureReader.readTemperatures()
        return (hid.soc ?? readIOHWSensorTemperatureCelsius(), hid.battery)
    }

    private func readIOHWSensorTemperatureCelsius() -> Double? {
        let readings = MachIOKit.matchingProperties(for: "IOHWSensor").compactMap { dict -> Double? in
            guard (dict["type"] as? String)?.lowercased() == "temperature",
                  let rawValue = (dict["current-value"] as? NSNumber)?.int64Value else { return nil }
            let celsius = Double(rawValue) / 65_536.0
            return ThermalSensorProbe.isValidCelsiusReading(celsius) ? celsius : nil
        }
        return readings.max()
    }
}

private enum DynamicIOHIDTemperatureReader {
    typealias ClientCreateFn = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Void
    typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
    typealias ServiceCopyPropertyFn = @convention(c) (UnsafeMutableRawPointer, CFString) -> UnsafeMutableRawPointer?
    typealias ServiceCopyEventFn = @convention(c) (UnsafeMutableRawPointer, Int32, UnsafeMutableRawPointer?, UInt32) -> UnsafeMutableRawPointer?
    typealias EventGetFloatFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Double

    private struct Symbols: Sendable {
        let createClient: ClientCreateFn
        let setMatching: SetMatchingFn
        let copyServices: CopyServicesFn
        let copyProperty: ServiceCopyPropertyFn
        let copyEvent: ServiceCopyEventFn
        let getFloat: EventGetFloatFn
    }

    private static let clientLock = NSLock()
    nonisolated(unsafe) private static var cachedClient: UnsafeMutableRawPointer?

    private static let symbols: Symbols? = {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let c = dlsym(h, "IOHIDEventSystemClientCreate"),
              let m = dlsym(h, "IOHIDEventSystemClientSetMatching"),
              let s = dlsym(h, "IOHIDEventSystemClientCopyServices"),
              let p = dlsym(h, "IOHIDServiceClientCopyProperty"),
              let e = dlsym(h, "IOHIDServiceClientCopyEvent"),
              let f = dlsym(h, "IOHIDEventGetFloatValue") else { return nil }
        return Symbols(
            createClient: unsafeBitCast(c, to: ClientCreateFn.self),
            setMatching: unsafeBitCast(m, to: SetMatchingFn.self),
            copyServices: unsafeBitCast(s, to: CopyServicesFn.self),
            copyProperty: unsafeBitCast(p, to: ServiceCopyPropertyFn.self),
            copyEvent: unsafeBitCast(e, to: ServiceCopyEventFn.self),
            getFloat: unsafeBitCast(f, to: EventGetFloatFn.self)
        )
    }()

    static func readTemperatures() -> (soc: Double?, battery: Double?) {
        guard let symbols else { return (nil, nil) }
        clientLock.lock()
        defer { clientLock.unlock() }

        if cachedClient == nil, let created = symbols.createClient(kCFAllocatorDefault) {
            symbols.setMatching(created, ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5] as CFDictionary)
            cachedClient = created
        }
        guard let clientRaw = cachedClient,
              let servicesRaw = symbols.copyServices(clientRaw) else { return (nil, nil) }
        let services = Unmanaged<CFArray>.fromOpaque(servicesRaw).takeRetainedValue()

        let kEventTemp: Int32 = 15, kFieldTempLevel: Int32 = 15 << 16
        var socReadings: [Double] = [], batteryReadings: [Double] = [], fallbackReadings: [Double] = []

        for index in 0..<CFArrayGetCount(services) {
            guard let servicePtr = CFArrayGetValueAtIndex(services, index) else { continue }
            let service = UnsafeMutableRawPointer(mutating: servicePtr)

            let product: String = if let propRaw = symbols.copyProperty(service, "Product" as CFString) {
                (Unmanaged<AnyObject>.fromOpaque(propRaw).takeRetainedValue() as? String) ?? ""
            } else { "" }

            guard let eventRaw = symbols.copyEvent(service, kEventTemp, nil, 0) else { continue }
            let celsius: Double = {
                defer { Unmanaged<AnyObject>.fromOpaque(eventRaw).release() }
                return symbols.getFloat(eventRaw, kFieldTempLevel)
            }()
            guard ThermalSensorProbe.isValidCelsiusReading(celsius) else { continue }

            let lower = product.lowercased()
            if lower.contains("gas gauge battery") || lower.contains("battery") {
                batteryReadings.append(celsius)
            } else if lower.contains("pmu tdie") || lower.contains("soc") || lower.contains("mtr") || lower.contains("pacc") || lower.contains("eacc") {
                socReadings.append(celsius)
            } else {
                fallbackReadings.append(celsius)
            }
        }

        let chosenSoC = socReadings.isEmpty ? fallbackReadings : socReadings
        let socAvg = chosenSoC.isEmpty ? nil : chosenSoC.reduce(0, +) / Double(chosenSoC.count)
        let batAvg = batteryReadings.isEmpty ? nil : batteryReadings.reduce(0, +) / Double(batteryReadings.count)
        return (socAvg, batAvg)
    }
}

actor ThermalSensorProbe {
    private let hardware: any ThermalHardwareProbing
    private let timeoutInterval: TimeInterval
    private var circuitBreaker: ThermalCircuitBreaker

    init(
        hardware: any ThermalHardwareProbing = LiveThermalHardwareProbe(),
        timeoutInterval: TimeInterval = 0.5,
        circuitBreaker: ThermalCircuitBreaker = ThermalCircuitBreaker()
    ) {
        self.hardware = hardware
        self.timeoutInterval = max(timeoutInterval, 0.05)
        self.circuitBreaker = circuitBreaker
    }

    var isCircuitOpen: Bool { circuitBreaker.isOpen }

    func probe(enabled: Bool, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) async -> ThermalSnapshot {
        let gpuUsage = Self.sanitizedGPUUsage(hardware.readRawGPUUsagePercent())
        guard enabled, circuitBreaker.shouldAttempt(at: uptime) else {
            return ThermalSnapshot(socCelsius: nil, gpuUsagePercent: gpuUsage)
        }

        switch await readTemperatureWithTimeout() {
        case .values(let rawSoC, let rawBattery):
            let validBattery = Self.sanitizedCelsius(rawBattery)
            if let validSoC = Self.sanitizedCelsius(rawSoC) {
                circuitBreaker.recordSuccess()
                return ThermalSnapshot(socCelsius: validSoC, gpuUsagePercent: gpuUsage, batteryCelsius: validBattery)
            }
            circuitBreaker.recordFailure(at: uptime)
            return ThermalSnapshot(socCelsius: nil, gpuUsagePercent: gpuUsage, batteryCelsius: validBattery)
        case .timedOut, .unavailable:
            circuitBreaker.recordFailure(at: uptime)
            return ThermalSnapshot(socCelsius: nil, gpuUsagePercent: gpuUsage, batteryCelsius: nil)
        }
    }

    private enum ProbeResult: Sendable { case values(soc: Double?, battery: Double?), unavailable, timedOut }

    private func readTemperatureWithTimeout() async -> ProbeResult {
        let probe = hardware
        let timeoutNs = UInt64(timeoutInterval * 1_000_000_000)
        return await withTaskGroup(of: ProbeResult.self) { group in
            group.addTask {
                let r = probe.readRawThermalCelsius()
                return (r.soc != nil || r.battery != nil) ? .values(soc: r.soc, battery: r.battery) : .unavailable
            }
            group.addTask { try? await Task.sleep(nanoseconds: timeoutNs); return .timedOut }
            let first = await group.next() ?? .unavailable
            group.cancelAll()
            return first
        }
    }

    static func isValidCelsiusReading(_ value: Double) -> Bool { value.isFinite && value > 1.0 && value < 130.0 }
    static func sanitizedCelsius(_ value: Double?) -> Double? { value.flatMap { isValidCelsiusReading($0) ? $0 : nil } }
    static func sanitizedGPUUsage(_ value: Double?) -> Double? { value.flatMap { ($0.isFinite && $0 >= 0) ? min(max($0, 0), 100) : nil } }
}
