import Foundation

enum CPUCoreCluster: String, Codable, Equatable, Hashable, Sendable {
    case performance, efficiency, unknown
}

struct CPUCoreUsage: Identifiable, Equatable, Hashable, Sendable {
    let id: Int
    let cluster: CPUCoreCluster
    let usagePercent: Double
}

struct CPUClusterSnapshot: Equatable, Sendable {
    let totalPercent, userPercent, systemPercent, idlePercent: Double
    let performanceCores: [Double]
    let efficiencyCores: [Double]
    let perCoreUsages: [CPUCoreUsage]

    var performanceAveragePercent: Double? {
        performanceCores.isEmpty ? nil : performanceCores.reduce(0, +) / Double(performanceCores.count)
    }

    var efficiencyAveragePercent: Double? {
        efficiencyCores.isEmpty ? nil : efficiencyCores.reduce(0, +) / Double(efficiencyCores.count)
    }

    static let empty = CPUClusterSnapshot(
        totalPercent: 0, userPercent: 0, systemPercent: 0, idlePercent: 100,
        performanceCores: [], efficiencyCores: [], perCoreUsages: []
    )
}

enum MemoryPressureLevel: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case normal, warning, critical

    var localizedTitle: String {
        switch self {
        case .normal: "正常"
        case .warning: "偏高"
        case .critical: "紧张"
        }
    }
}

struct MemorySnapshot: Equatable, Sendable {
    let usedBytes, totalBytes, activeBytes, inactiveBytes, wiredBytes, compressedBytes, freeBytes, swapUsedBytes, swapTotalBytes: UInt64
    let pressure: MemoryPressureLevel

    private func clampedFraction(_ numer: UInt64) -> Double {
        totalBytes > 0 ? min(max(Double(numer) / Double(totalBytes), 0), 1) : 0
    }

    var usedFraction: Double { clampedFraction(usedBytes) }
    var remainingBytes: UInt64 { totalBytes > usedBytes ? (totalBytes - usedBytes) : freeBytes }
    var remainingFraction: Double { clampedFraction(remainingBytes) }
    var wiredFraction: Double { clampedFraction(wiredBytes) }
    var compressedFraction: Double { clampedFraction(compressedBytes) }
    var activeFraction: Double {
        let appActive = usedBytes > (wiredBytes + compressedBytes) ? usedBytes - wiredBytes - compressedBytes : activeBytes
        return clampedFraction(appActive)
    }

    static let empty = MemorySnapshot(
        usedBytes: 0, totalBytes: 0, activeBytes: 0, inactiveBytes: 0, wiredBytes: 0,
        compressedBytes: 0, freeBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pressure: .normal
    )
}

struct NetworkSnapshot: Equatable, Sendable {
    let downloadBytesPerSec, uploadBytesPerSec: Double
    let todayDownloadBytes, todayUploadBytes: UInt64
    let activeInterfaceName: String?
    let isTunnelDeduplicated: Bool

    static let empty = NetworkSnapshot(
        downloadBytesPerSec: 0, uploadBytesPerSec: 0, todayDownloadBytes: 0,
        todayUploadBytes: 0, activeInterfaceName: nil, isTunnelDeduplicated: false
    )
}

enum PowerFlowMode: String, Equatable, Sendable {
    case charging, adapterOnly, adapterPlusBattery, batteryOnly, desktop
}

struct PowerSnapshot: Equatable, Sendable {
    let systemWatts, averageWatts: Double?
    let recentWattsHistory: [Double]
    let batteryPercent: Int?
    let isCharging, isPluggedIn: Bool
    let cycleCount, healthPercent: Int?
    let batteryInstalled: Bool
    let systemPowerInWatts, systemLoadWatts, batteryPowerWatts, batteryVoltageVolts, batteryAmps, batteryTemperatureCelsius: Double?
    let designCapacityMAh, fullChargeCapacityMAh, nominalChargeCapacityMAh, remainingCapacityMAh, designCycleCount: Int?
    let batteryCondition, batterySerial: String?
    let timeToFullMinutes, timeToEmptyMinutes: Int?
    let isLowPowerMode: Bool
    let adapterRatedWatts: Int?
    let adapterVoltageVolts, adapterCurrentAmps, adapterInputWatts: Double?

    init(
        systemWatts: Double?, averageWatts: Double?, recentWattsHistory: [Double],
        batteryPercent: Int?, isCharging: Bool, isPluggedIn: Bool, cycleCount: Int?, healthPercent: Int?,
        batteryInstalled: Bool? = nil, systemPowerInWatts: Double? = nil, systemLoadWatts: Double? = nil,
        batteryPowerWatts: Double? = nil, batteryVoltageVolts: Double? = nil, batteryAmps: Double? = nil,
        batteryTemperatureCelsius: Double? = nil, designCapacityMAh: Int? = nil, fullChargeCapacityMAh: Int? = nil,
        nominalChargeCapacityMAh: Int? = nil, remainingCapacityMAh: Int? = nil, designCycleCount: Int? = nil,
        batteryCondition: String? = nil, batterySerial: String? = nil, timeToFullMinutes: Int? = nil,
        timeToEmptyMinutes: Int? = nil, isLowPowerMode: Bool = false, adapterRatedWatts: Int? = nil,
        adapterVoltageVolts: Double? = nil, adapterCurrentAmps: Double? = nil, adapterInputWatts: Double? = nil
    ) {
        self.systemWatts = systemWatts
        self.averageWatts = averageWatts
        self.recentWattsHistory = recentWattsHistory
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
        self.batteryInstalled = batteryInstalled ?? (batteryPercent != nil || cycleCount != nil || isCharging || designCapacityMAh != nil)
        self.systemPowerInWatts = systemPowerInWatts
        self.systemLoadWatts = systemLoadWatts
        self.batteryPowerWatts = batteryPowerWatts
        self.batteryVoltageVolts = batteryVoltageVolts
        self.batteryAmps = batteryAmps
        self.batteryTemperatureCelsius = batteryTemperatureCelsius
        self.designCapacityMAh = designCapacityMAh
        self.fullChargeCapacityMAh = fullChargeCapacityMAh
        self.nominalChargeCapacityMAh = nominalChargeCapacityMAh
        self.remainingCapacityMAh = remainingCapacityMAh
        self.designCycleCount = designCycleCount
        self.batteryCondition = batteryCondition
        self.batterySerial = batterySerial
        self.timeToFullMinutes = timeToFullMinutes
        self.timeToEmptyMinutes = timeToEmptyMinutes
        self.isLowPowerMode = isLowPowerMode
        self.adapterRatedWatts = adapterRatedWatts
        self.adapterVoltageVolts = adapterVoltageVolts
        self.adapterCurrentAmps = adapterCurrentAmps
        self.adapterInputWatts = adapterInputWatts
    }

    var flowMode: PowerFlowMode {
        guard batteryInstalled else { return .desktop }
        guard isPluggedIn else { return .batteryOnly }
        if isCharging || (batteryPowerWatts ?? 0) > 0.25 { return .charging }
        if (batteryAmps ?? 0) < -0.05 || (batteryPowerWatts ?? 0) < -0.25 { return .adapterPlusBattery }
        return .adapterOnly
    }

    var maxCapacityPercent: Int? {
        if let full = fullChargeCapacityMAh, let design = designCapacityMAh, design > 0 {
            return Int((Double(full) / Double(design) * 100.0).rounded())
        }
        return healthPercent
    }

    var nominalCapacityPercent: Int? {
        guard let nominal = nominalChargeCapacityMAh, let design = designCapacityMAh, design > 0 else { return batteryPercent }
        return Int((Double(nominal) / Double(design) * 100.0).rounded())
    }

    var sankeySplitFractions: (primary: Double, secondary: Double) {
        switch flowMode {
        case .charging:
            let bw = max(0, batteryPowerWatts ?? 0), lw = max(0, systemLoadWatts ?? systemWatts ?? 0), t = bw + lw
            guard t > 0.05 else { return (0.5, 0.5) }
            let p = min(0.82, max(0.18, bw / t)); return (p, 1.0 - p)
        case .adapterPlusBattery:
            let aw = max(0, adapterInputWatts ?? systemPowerInWatts ?? Double(adapterRatedWatts ?? 0)), dw = abs(batteryPowerWatts ?? 0), t = aw + dw
            guard t > 0.05 else { return (0.65, 0.35) }
            let p = min(0.82, max(0.18, aw / t)); return (p, 1.0 - p)
        case .adapterOnly, .desktop: return (0.0, 1.0)
        case .batteryOnly: return (1.0, 0.0)
        }
    }

    func withBatteryTemperature(_ celsius: Double?) -> PowerSnapshot {
        PowerSnapshot(
            systemWatts: systemWatts, averageWatts: averageWatts, recentWattsHistory: recentWattsHistory,
            batteryPercent: batteryPercent, isCharging: isCharging, isPluggedIn: isPluggedIn,
            cycleCount: cycleCount, healthPercent: healthPercent, batteryInstalled: batteryInstalled,
            systemPowerInWatts: systemPowerInWatts, systemLoadWatts: systemLoadWatts,
            batteryPowerWatts: batteryPowerWatts, batteryVoltageVolts: batteryVoltageVolts,
            batteryAmps: batteryAmps, batteryTemperatureCelsius: batteryTemperatureCelsius ?? celsius,
            designCapacityMAh: designCapacityMAh, fullChargeCapacityMAh: fullChargeCapacityMAh,
            nominalChargeCapacityMAh: nominalChargeCapacityMAh, remainingCapacityMAh: remainingCapacityMAh,
            designCycleCount: designCycleCount, batteryCondition: batteryCondition, batterySerial: batterySerial,
            timeToFullMinutes: timeToFullMinutes, timeToEmptyMinutes: timeToEmptyMinutes,
            isLowPowerMode: isLowPowerMode, adapterRatedWatts: adapterRatedWatts,
            adapterVoltageVolts: adapterVoltageVolts, adapterCurrentAmps: adapterCurrentAmps,
            adapterInputWatts: adapterInputWatts
        )
    }

    static let empty = PowerSnapshot(
        systemWatts: nil, averageWatts: nil, recentWattsHistory: [], batteryPercent: nil,
        isCharging: false, isPluggedIn: false, cycleCount: nil, healthPercent: nil, batteryInstalled: false
    )
}

struct PeripheralBatterySnapshot: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Equatable, Hashable, Sendable {
        case airPods, headphones, mouse, trackpad, keyboard, gamepad, accessory

        var symbolName: String {
            switch self {
            case .airPods: "airpodspro"
            case .headphones: "headphones"
            case .mouse: "computermouse"
            case .trackpad: "rectangle.and.hand.point.up.left"
            case .keyboard: "keyboard"
            case .gamepad: "gamecontroller"
            case .accessory: "battery.100"
            }
        }
    }

    struct SubLevels: Equatable, Hashable, Sendable { let leftPercent, rightPercent, casePercent: Int? }

    let id, name: String
    let kind: Kind
    let percent: Int
    let subLevels: SubLevels?
}

struct AggregatedAppUsage: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let bundleID: String?
    let displayName: String
    let cpuPercent: Double
    let memoryBytes: UInt64
    let pids: [pid_t]
    let processCount: Int
    let isZombieHost: Bool

    var iconChannelSnapshot: AppChannelSnapshot {
        AppChannelSnapshot(id: id, bundleID: bundleID, displayName: displayName, processObjectIDs: [], processIDs: Set(pids), isRunningOutput: false)
    }
}

struct ThermalSnapshot: Equatable, Sendable {
    let socCelsius, gpuUsagePercent, batteryCelsius: Double?

    init(socCelsius: Double?, gpuUsagePercent: Double?, batteryCelsius: Double? = nil) {
        self.socCelsius = socCelsius
        self.gpuUsagePercent = gpuUsagePercent
        self.batteryCelsius = batteryCelsius
    }

    static let unavailable = ThermalSnapshot(socCelsius: nil, gpuUsagePercent: nil, batteryCelsius: nil)
}

struct ProcessListSnapshot: Equatable, Sendable {
    let apps: [AggregatedAppUsage]
    let zombieCount, totalProcessCount: Int
    static let empty = ProcessListSnapshot(apps: [], zombieCount: 0, totalProcessCount: 0)
}

struct SystemMonitorSnapshot: Equatable, Sendable {
    let timestamp: Date
    let cpu: CPUClusterSnapshot
    let memory: MemorySnapshot
    let network: NetworkSnapshot
    let power: PowerSnapshot
    let peripherals: [PeripheralBatterySnapshot]
    let processes: ProcessListSnapshot
    let thermal: ThermalSnapshot

    static let empty = SystemMonitorSnapshot(
        timestamp: .distantPast, cpu: .empty, memory: .empty, network: .empty,
        power: .empty, peripherals: [], processes: .empty, thermal: .unavailable
    )
}

enum ProcessSortMode: String, CaseIterable, Identifiable, Sendable {
    case cpu, memory
    var id: String { rawValue }
    var title: String { self == .cpu ? "CPU" : "内存" }
}

enum SystemCompactMetricMode: String, CaseIterable, Identifiable, Sendable {
    case memoryRemaining, cpuPercent, networkSpeed, powerWatts
    var id: String { rawValue }
    var title: String {
        switch self {
        case .memoryRemaining: "内存剩余"
        case .cpuPercent: "CPU %"
        case .networkSpeed: "实时网速"
        case .powerWatts: "系统功耗"
        }
    }
}

enum SystemCompactMemoryChartStyle: String, CaseIterable, Identifiable, Sendable {
    case pie, cylinder
    var id: String { rawValue }
    var title: String { self == .pie ? "饼图" : "圆柱图" }
}

enum SystemTelemetryFormatter {
    private static let posix = Locale(identifier: "en_US_POSIX")

    static func percent(_ value: Double?, decimals: Int = 0) -> String {
        guard let value, value.isFinite else { return "--" }
        let clamped = min(max(value, 0), 100)
        return decimals <= 0 ? "\(Int(clamped.rounded()))%" : String(format: "%.\(decimals)f%%", clamped)
    }

    static func watts(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "--" }
        return String(format: value >= 100 ? "%.0f W" : "%.1f W", value)
    }

    static func celsius(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 1 else { return "--" }
        return String(format: "%.0f°C", value)
    }

    static func celsiusPrecise(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 1 else { return "--" }
        return String(format: "%.1f°C", value)
    }

    static func wattsPrecise(_ value: Double?, decimals: Int = 2) -> String {
        guard let value, value.isFinite else { return "--" }
        let formatted = String(format: "%.\(decimals)f W", abs(value))
        return value < -0.005 ? "-\(formatted)" : formatted
    }

    static func volts(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 0 else { return "--" }
        return String(format: "%.2f V", value)
    }

    static func amps(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.2f A", abs(value))
    }

    static func capacityMAh(_ value: Int?) -> String {
        guard let value, value > 0 else { return "--" }
        return "\(value) mAh"
    }

    static func durationMinutes(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0, minutes < 65535 else { return "--" }
        let h = minutes / 60, m = minutes % 60
        return h > 0 ? "\(h) h \(m) m" : "\(m) m"
    }

    static func memoryBytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 10 { return String(format: "%.1f GB", gb) }
        if gb >= 1 { return String(format: "%.2f GB", gb) }
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 1 { return String(format: "%.0f MB", mb) }
        return String(format: "%.0f KB", max(Double(bytes) / 1_024.0, 0))
    }

    static func compactMemoryBytes(_ bytes: UInt64, totalBytes: UInt64) -> String {
        guard totalBytes > 0 else { return "--" }
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 100 { return String(format: "%.0fG", locale: posix, gb) }
        if gb >= 1 { return String(format: "%.1fG", locale: posix, gb) }
        return String(format: "%.0fM", locale: posix, max(Double(bytes) / 1_048_576.0, 0))
    }

    static func transferBytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 1 { return String(format: "%.2f GB", gb) }
        let mb = Double(bytes) / 1_000_000.0
        if mb >= 1 { return String(format: "%.1f MB", mb) }
        return String(format: "%.0f KB", max(Double(bytes) / 1_000.0, 0))
    }

    static func rate(_ bytesPerSec: Double, compact: Bool = false) -> String {
        let safe = bytesPerSec.isFinite ? max(bytesPerSec, 0) : 0
        if safe >= 1_000_000_000 { return String(format: compact ? "%.1fG" : "%.2f GB/s", safe / 1_000_000_000) }
        if safe >= 1_000_000 { return String(format: compact ? "%.1fM" : "%.1f MB/s", safe / 1_000_000) }
        if safe >= 1_000 { return String(format: compact ? "%.0fK" : "%.0f KB/s", safe / 1_000) }
        return String(format: compact ? "%.0fB" : "%.0f B/s", safe)
    }
}
