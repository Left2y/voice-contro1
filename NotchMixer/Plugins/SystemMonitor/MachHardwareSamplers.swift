import Darwin
import Foundation
import IOKit
import IOKit.ps
import SystemConfiguration

enum MachIOKit {
    static func matchingProperties(for serviceName: String) -> [[String: Any]] {
        guard let match = IOServiceMatching(serviceName) else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) == KERN_SUCCESS, iterator != 0 else { return [] }
        defer { IOObjectRelease(iterator) }
        var results: [[String: Any]] = [], entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer { IOObjectRelease(entry); entry = IOIteratorNext(iterator) }
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS, let d = props?.takeRetainedValue() as? [String: Any] { results.append(d) }
        }
        return results
    }

    static func powerSourceDescriptions() -> [[String: Any]] {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return [] }
        return list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
    }

    static func intValue(_ any: Any?) -> Int? { (any as? NSNumber)?.intValue }
    static func doubleValue(_ any: Any?) -> Double? { guard let d = (any as? NSNumber)?.doubleValue, d.isFinite else { return nil }; return d }
    static func signedDoubleValue(_ any: Any?) -> Double? {
        guard let n = any as? NSNumber else { return nil }
        let t = String(cString: n.objCType)
        if t == "d" || t == "f" { let d = n.doubleValue; return d.isFinite ? d : nil }
        return n.doubleValue < 0 ? n.doubleValue : Double(Int64(bitPattern: n.uint64Value))
    }
    static func boolValue(_ any: Any?) -> Bool? { guard let n = any as? NSNumber else { return any as? Bool }; return CFGetTypeID(n) == CFBooleanGetTypeID() ? n.boolValue : n.boolValue }
}

struct CPUCoreRawTicks: Equatable, Sendable { let user, system, idle, nice: UInt32 }

struct CPUClusterTopology: Equatable, Sendable {
    let performanceCoreCount, efficiencyCoreCount: Int

    func cluster(forCoreIndex index: Int, totalCores: Int) -> CPUCoreCluster {
        guard totalCores > 0 else { return .unknown }
        if efficiencyCoreCount > 0, performanceCoreCount > 0, efficiencyCoreCount + performanceCoreCount == totalCores {
            return index < efficiencyCoreCount ? .efficiency : .performance
        }
        return performanceCoreCount > 0 && efficiencyCoreCount == 0 ? .performance : (efficiencyCoreCount > 0 && performanceCoreCount == 0 ? .efficiency : .unknown)
    }

    static func current() -> CPUClusterTopology {
        func readInt32(_ name: String) -> Int { var v: Int32 = 0, s = MemoryLayout<Int32>.size; return sysctlbyname(name, &v, &s, nil, 0) == 0 ? max(Int(v), 0) : 0 }
        return CPUClusterTopology(performanceCoreCount: readInt32("hw.perflevel0.logicalcpu"), efficiencyCoreCount: readInt32("hw.perflevel1.logicalcpu"))
    }
}

final class MachCPUSampler {
    private var previousTicks: [CPUCoreRawTicks]?
    private let topology: CPUClusterTopology
    init(topology: CPUClusterTopology = .current()) { self.topology = topology }

    func sample() -> CPUClusterSnapshot {
        guard let cur = Self.readRawCoreTicks() else { return .empty }
        defer { previousTicks = cur }
        guard let prev = previousTicks, prev.count == cur.count else { return Self.emptySnapshot(forCoreCount: cur.count, topology: topology) }
        return Self.calculateDelta(previous: prev, current: cur, topology: topology)
    }

    static func emptySnapshot(forCoreCount count: Int, topology: CPUClusterTopology) -> CPUClusterSnapshot {
        var pCores: [Double] = [], eCores: [Double] = [], perCore: [CPUCoreUsage] = []; perCore.reserveCapacity(count)
        for i in 0..<count {
            let c = topology.cluster(forCoreIndex: i, totalCores: count)
            perCore.append(CPUCoreUsage(id: i, cluster: c, usagePercent: 0))
            if c == .efficiency { eCores.append(0) } else { pCores.append(0) }
        }
        return CPUClusterSnapshot(totalPercent: 0, userPercent: 0, systemPercent: 0, idlePercent: 100, performanceCores: pCores, efficiencyCores: eCores, perCoreUsages: perCore)
    }

    static func calculateDelta(previous: [CPUCoreRawTicks], current: [CPUCoreRawTicks], topology: CPUClusterTopology) -> CPUClusterSnapshot {
        let count = min(previous.count, current.count); guard count > 0 else { return .empty }
        var totU: UInt64 = 0, totS: UInt64 = 0, totI: UInt64 = 0, pCores: [Double] = [], eCores: [Double] = [], perCore: [CPUCoreUsage] = []
        perCore.reserveCapacity(count)
        for i in 0..<count {
            let p = previous[i], c = current[i]
            let u = UInt64(c.user &- p.user) + UInt64(c.nice &- p.nice), s = UInt64(c.system &- p.system), id = UInt64(c.idle &- p.idle), tot = u + s + id
            totU &+= u; totS &+= s; totI &+= id
            let pct = tot > 0 ? min(max(Double(u + s) / Double(tot) * 100.0, 0), 100) : 0, cl = topology.cluster(forCoreIndex: i, totalCores: count)
            perCore.append(CPUCoreUsage(id: i, cluster: cl, usagePercent: pct)); if cl == .efficiency { eCores.append(pct) } else { pCores.append(pct) }
        }
        let grand = totU + totS + totI; guard grand > 0 else { return emptySnapshot(forCoreCount: count, topology: topology) }
        let uPct = min(max(Double(totU) / Double(grand) * 100.0, 0), 100), sPct = min(max(Double(totS) / Double(grand) * 100.0, 0), 100), iPct = min(max(Double(totI) / Double(grand) * 100.0, 0), 100)
        return CPUClusterSnapshot(totalPercent: min(max(uPct + sPct, 0), 100), userPercent: uPct, systemPercent: sPct, idlePercent: iPct, performanceCores: pCores, efficiencyCores: eCores, perCoreUsages: perCore)
    }

    static func readRawCoreTicks() -> [CPUCoreRawTicks]? {
        var cpuCount: natural_t = 0, cpuInfo: processor_info_array_t?, cpuInfoCount: mach_msg_type_number_t = 0
        let host = mach_host_self(); defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &cpuInfoCount) == KERN_SUCCESS else { return nil }
        defer { if let info = cpuInfo, cpuInfoCount > 0 { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(cpuInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride)) } }
        let stride = Int(CPU_STATE_MAX); guard let cpuInfo, cpuCount > 0, Int(cpuInfoCount) >= Int(cpuCount) * stride else { return nil }
        return (0..<Int(cpuCount)).map { core in
            let o = core * stride
            return CPUCoreRawTicks(user: UInt32(bitPattern: cpuInfo[o + Int(CPU_STATE_USER)]), system: UInt32(bitPattern: cpuInfo[o + Int(CPU_STATE_SYSTEM)]), idle: UInt32(bitPattern: cpuInfo[o + Int(CPU_STATE_IDLE)]), nice: UInt32(bitPattern: cpuInfo[o + Int(CPU_STATE_NICE)]))
        }
    }
}

struct RawMemoryStatistics: Equatable, Sendable {
    let activePages, inactivePages, wirePages, freePages, compressorPages, internalPages, purgeablePages, pageSizeBytes, totalPhysicalBytes, swapUsedBytes, swapTotalBytes: UInt64
    let kernelPressureLevel: Int32?
}

enum MachMemorySampler {
    static func sample() -> MemorySnapshot {
        let host = mach_host_self(); defer { mach_port_deallocate(mach_task_self_, host) }
        var pageSize: vm_size_t = 0; guard host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 else { return .empty }
        var vm = vm_statistics64(), count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vm) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) } }
        guard kr == KERN_SUCCESS else { return .empty }
        var swap = xsw_usage(), sSz = MemoryLayout<xsw_usage>.size, press: Int32 = 0, pSz = MemoryLayout<Int32>.size
        let swapOK = sysctlbyname("vm.swapusage", &swap, &sSz, nil, 0) == 0, pressOK = sysctlbyname("kern.memorystatus_vm_pressure_level", &press, &pSz, nil, 0) == 0
        return calculateMemorySnapshot(RawMemoryStatistics(
            activePages: UInt64(vm.active_count), inactivePages: UInt64(vm.inactive_count), wirePages: UInt64(vm.wire_count), freePages: UInt64(vm.free_count),
            compressorPages: UInt64(vm.compressor_page_count), internalPages: UInt64(vm.internal_page_count), purgeablePages: UInt64(vm.purgeable_count),
            pageSizeBytes: UInt64(pageSize), totalPhysicalBytes: ProcessInfo.processInfo.physicalMemory,
            swapUsedBytes: swapOK ? swap.xsu_used : 0, swapTotalBytes: swapOK ? swap.xsu_total : 0, kernelPressureLevel: pressOK ? press : nil
        ))
    }

    static func calculateMemorySnapshot(_ raw: RawMemoryStatistics) -> MemorySnapshot {
        let p = raw.pageSizeBytes, tot = raw.totalPhysicalBytes
        let wired = raw.wirePages * p, comp = raw.compressorPages * p
        let rawUsed = (raw.internalPages > raw.purgeablePages ? raw.internalPages - raw.purgeablePages : 0) * p + wired + comp
        let used = tot > 0 ? min(rawUsed, tot) : rawUsed, free = tot > used ? (tot - used) : (raw.freePages * p)
        return MemorySnapshot(
            usedBytes: used, totalBytes: tot, activeBytes: raw.activePages * p, inactiveBytes: raw.inactivePages * p, wiredBytes: wired, compressedBytes: comp,
            freeBytes: free, swapUsedBytes: raw.swapUsedBytes, swapTotalBytes: raw.swapTotalBytes,
            pressure: mapPressureLevel(kernelLevel: raw.kernelPressureLevel, usedRatio: tot > 0 ? Double(used) / Double(tot) : 0, swapRatio: raw.swapTotalBytes > 0 ? Double(raw.swapUsedBytes) / Double(raw.swapTotalBytes) : 0)
        )
    }

    static func mapPressureLevel(kernelLevel: Int32?, usedRatio: Double, swapRatio: Double) -> MemoryPressureLevel {
        if let k = kernelLevel, k > 0 { return k == 1 ? .normal : (k == 2 ? .warning : .critical) }
        return (usedRatio >= 0.90 || swapRatio >= 0.75) ? .critical : ((usedRatio >= 0.78 || swapRatio >= 0.40) ? .warning : .normal)
    }
}

struct NetworkInterfaceCounter: Equatable, Sendable { let name: String; let isUp, isLoopback, isPointToPoint, hasRoutableIP: Bool; let rxBytes, txBytes: UInt64 }
struct NetworkDeduplicationResult: Equatable, Sendable { let downloadBytesDelta, uploadBytesDelta: UInt64; let activeInterfaceName: String?; let isTunnelDeduplicated: Bool }

final class MachNetworkSampler {
    private static let todayDownloadKey = "SystemMonitor.TodayNetworkDownloadBytes", todayUploadKey = "SystemMonitor.TodayNetworkUploadBytes", todayDayStampKey = "SystemMonitor.TodayNetworkDayStamp"
    private let defaults: UserDefaults
    private var previousCounters: [String: NetworkInterfaceCounter]?, previousTimestamp: TimeInterval?
    private var lastPersistedUptime: TimeInterval = -.infinity, cachedDefaultRoute: (uptime: TimeInterval, name: String?) = (-.infinity, nil)
    private var todayDayStamp: String, todayDownloadBytes: UInt64, todayUploadBytes: UInt64

    init(defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults; let stamp = Self.dayStamp(for: now); self.todayDayStamp = stamp
        if defaults.string(forKey: Self.todayDayStampKey) == stamp {
            self.todayDownloadBytes = UInt64(max(defaults.double(forKey: Self.todayDownloadKey), 0))
            self.todayUploadBytes = UInt64(max(defaults.double(forKey: Self.todayUploadKey), 0))
        } else { self.todayDownloadBytes = 0; self.todayUploadBytes = 0; persistToday() }
    }

    func sample(now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> NetworkSnapshot {
        let stamp = Self.dayStamp(for: now)
        if stamp != todayDayStamp { todayDayStamp = stamp; todayDownloadBytes = 0; todayUploadBytes = 0; persistToday(); lastPersistedUptime = uptime }
        let counters = Self.readInterfaceCounters()
        if (uptime - cachedDefaultRoute.uptime) >= 5 { cachedDefaultRoute = (uptime, Self.defaultRouteInterfaceName()) }
        let defRoute = cachedDefaultRoute.name, byName = Dictionary(counters.map { ($0.name, $0) }, uniquingKeysWith: { _, latest in latest })
        defer { previousCounters = byName; previousTimestamp = uptime }

        guard let prev = previousCounters, let prevTs = previousTimestamp else {
            let p = Self.deduplicateDeltas(previous: byName, current: byName, defaultRouteInterface: defRoute)
            return NetworkSnapshot(downloadBytesPerSec: 0, uploadBytesPerSec: 0, todayDownloadBytes: todayDownloadBytes, todayUploadBytes: todayUploadBytes, activeInterfaceName: p.activeInterfaceName ?? defRoute, isTunnelDeduplicated: p.isTunnelDeduplicated)
        }
        let elapsed = max(uptime - prevTs, 0.05), deduped = Self.deduplicateDeltas(previous: prev, current: byName, defaultRouteInterface: defRoute)
        todayDownloadBytes &+= deduped.downloadBytesDelta; todayUploadBytes &+= deduped.uploadBytesDelta
        if (uptime - lastPersistedUptime) >= 30 { persistToday(); lastPersistedUptime = uptime }
        return NetworkSnapshot(downloadBytesPerSec: Double(deduped.downloadBytesDelta) / elapsed, uploadBytesPerSec: Double(deduped.uploadBytesDelta) / elapsed, todayDownloadBytes: todayDownloadBytes, todayUploadBytes: todayUploadBytes, activeInterfaceName: deduped.activeInterfaceName ?? defRoute, isTunnelDeduplicated: deduped.isTunnelDeduplicated)
    }

    private func persistToday() {
        defaults.set(todayDayStamp, forKey: Self.todayDayStampKey)
        defaults.set(Double(todayDownloadBytes), forKey: Self.todayDownloadKey)
        defaults.set(Double(todayUploadBytes), forKey: Self.todayUploadKey)
    }
    private static func dayStamp(for date: Date) -> String { let c = Calendar.autoupdatingCurrent.dateComponents([.year, .month, .day], from: date); return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)" }
    static func isTunnelInterfaceName(_ n: String) -> Bool { let l = n.lowercased(); return ["utun", "ipsec", "ppp", "tun", "tap", "wg"].contains { l.hasPrefix($0) } }
    static func isIgnoredSystemInterface(_ n: String) -> Bool { let l = n.lowercased(); return ["lo", "awdl", "llw", "ap", "bridge", "gif", "stf", "anpi", "vmenet"].contains { l.hasPrefix($0) } }

    static func deduplicateDeltas(previous: [String: NetworkInterfaceCounter], current: [String: NetworkInterfaceCounter], defaultRouteInterface: String?) -> NetworkDeduplicationResult {
        var physRx: UInt64 = 0, physTx: UInt64 = 0, activePhys: [(name: String, traffic: UInt64)] = [], tunnels: [(name: String, rx: UInt64, tx: UInt64)] = []
        for (name, cur) in current where cur.isUp && !cur.isLoopback && !isIgnoredSystemInterface(name) {
            let p = previous[name]
            let rxD = p.map { wrappingCounterDelta(previous: $0.rxBytes, current: cur.rxBytes) } ?? 0
            let txD = p.map { wrappingCounterDelta(previous: $0.txBytes, current: cur.txBytes) } ?? 0
            guard cur.hasRoutableIP || rxD > 0 || txD > 0 else { continue }
            if isTunnelInterfaceName(name) || cur.isPointToPoint { tunnels.append((name, rxD, txD)) }
            else { physRx &+= rxD; physTx &+= txD; activePhys.append((name, rxD &+ txD)) }
        }
        if let def = defaultRouteInterface, let dt = tunnels.first(where: { $0.name == def }), (dt.rx &+ dt.tx) > 0 || activePhys.isEmpty {
            return NetworkDeduplicationResult(downloadBytesDelta: dt.rx, uploadBytesDelta: dt.tx, activeInterfaceName: dt.name, isTunnelDeduplicated: !activePhys.isEmpty)
        }
        if !activePhys.isEmpty {
            let active = (defaultRouteInterface.flatMap { current[$0]?.isUp == true ? $0 : nil }) ?? activePhys.max(by: { $0.traffic < $1.traffic })?.name
            return NetworkDeduplicationResult(downloadBytesDelta: physRx, uploadBytesDelta: physTx, activeInterfaceName: active, isTunnelDeduplicated: !tunnels.isEmpty)
        }
        if let best = tunnels.max(by: { ($0.rx &+ $0.tx) < ($1.rx &+ $1.tx) }) {
            return NetworkDeduplicationResult(downloadBytesDelta: best.rx, uploadBytesDelta: best.tx, activeInterfaceName: best.name, isTunnelDeduplicated: tunnels.count > 1)
        }
        return NetworkDeduplicationResult(downloadBytesDelta: 0, uploadBytesDelta: 0, activeInterfaceName: defaultRouteInterface, isTunnelDeduplicated: false)
    }

    static func wrappingCounterDelta(previous: UInt64, current: UInt64) -> UInt64 {
        if current >= previous { return current - previous }
        return (previous <= UInt64(UInt32.max) && current <= UInt64(UInt32.max)) ? UInt64(UInt32(truncatingIfNeeded: current) &- UInt32(truncatingIfNeeded: previous)) : 0
    }

    static func defaultRouteInterfaceName() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "com.cyleft.NotchMixer.NetworkSampler" as CFString, nil, nil) else { return nil }
        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
            if let dict = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any], let p = dict["PrimaryInterface"] as? String, !p.isEmpty { return p }
        }
        return nil
    }

    private static func read64BitByteCountersByName() -> [String: (rx: UInt64, tx: UInt64)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return [:] }
        var buf = [UInt8](repeating: 0, count: len + 512), actualLen = buf.count
        guard sysctl(&mib, 6, &buf, &actualLen, nil, 0) == 0 else { return [:] }
        var result: [String: (rx: UInt64, tx: UInt64)] = [:], nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        buf.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.stride <= actualLen {
                let hdr = UnsafeRawPointer(base + offset).loadUnaligned(as: if_msghdr.self), msgLen = Int(hdr.ifm_msglen)
                guard msgLen > 0, offset + msgLen <= actualLen else { break }; defer { offset += msgLen }
                guard Int32(hdr.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.stride <= actualLen else { continue }
                let hdr2 = UnsafeRawPointer(base + offset).loadUnaligned(as: if_msghdr2.self)
                if if_indextoname(UInt32(hdr2.ifm_index), &nameBuf) != nil {
                    let name = String(decoding: nameBuf.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                    let prev = result[name] ?? (0, 0)
                    result[name] = (max(prev.rx, UInt64(hdr2.ifm_data.ifi_ibytes)), max(prev.tx, UInt64(hdr2.ifm_data.ifi_obytes)))
                }
            }
        }
        return result
    }

    static func readInterfaceCounters() -> [NetworkInterfaceCounter] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return [] }
        defer { freeifaddrs(firstAddr) }
        let bytes64 = read64BitByteCountersByName()
        struct Builder { var isUp = false, isLoopback = false, isP2P = false, hasIP = false; var rx: UInt64 = 0, tx: UInt64 = 0 }
        var map: [String: Builder] = [:], cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let cur = cursor {
            defer { cursor = cur.pointee.ifa_next }
            guard let rawName = cur.pointee.ifa_name else { continue }
            let name = String(cString: rawName); var e = map[name] ?? Builder()
            let flags = Int32(cur.pointee.ifa_flags)
            e.isUp = e.isUp || ((flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0)
            e.isLoopback = e.isLoopback || ((flags & IFF_LOOPBACK) != 0)
            e.isP2P = e.isP2P || ((flags & IFF_POINTOPOINT) != 0)
            if let addr = cur.pointee.ifa_addr {
                let family = Int32(addr.pointee.sa_family)
                if family == AF_LINK, let d = cur.pointee.ifa_data {
                    let ifData = UnsafeRawPointer(d).loadUnaligned(as: if_data.self)
                    e.rx = max(e.rx, UInt64(ifData.ifi_ibytes)); e.tx = max(e.tx, UInt64(ifData.ifi_obytes))
                } else if family == AF_INET {
                    let ip = UInt32(bigEndian: UnsafeRawPointer(addr).loadUnaligned(as: sockaddr_in.self).sin_addr.s_addr)
                    if ip != 0, (ip & 0xFF00_0000) != 0x7F00_0000, (ip & 0xFFFF_0000) != 0xA9FE_0000 { e.hasIP = true }
                } else if family == AF_INET6 {
                    var sin6 = UnsafeRawPointer(addr).loadUnaligned(as: sockaddr_in6.self)
                    withUnsafeBytes(of: &sin6.sin6_addr) { b in
                        if !(b[0] == 0xFE && (b[1] & 0xC0) == 0x80), !b.allSatisfy({ $0 == 0 }), !(b.prefix(15).allSatisfy({ $0 == 0 }) && b[15] == 1) { e.hasIP = true }
                    }
                }
            }
            map[name] = e
        }
        return map.map { k, e in let c64 = bytes64[k]; return NetworkInterfaceCounter(name: k, isUp: e.isUp, isLoopback: e.isLoopback, isPointToPoint: e.isP2P, hasRoutableIP: e.hasIP, rxBytes: c64?.rx ?? e.rx, txBytes: c64?.tx ?? e.tx) }
    }
}

final class MachPowerSampler {
    private static let maxHistorySamples = 30
    private var wattsHistory: [Double] = []

    func sample(isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) -> PowerSnapshot {
        let p = Self.parseBatteryProperties(readAppleSmartBatteryProperties(), powerSourcePercent: readInternalBatteryPercent(), isLowPowerMode: isLowPowerMode)
        if let w = p.systemWatts {
            wattsHistory.append(w); if wattsHistory.count > Self.maxHistorySamples { wattsHistory.removeFirst(wattsHistory.count - Self.maxHistorySamples) }
        }
        let avg = wattsHistory.isEmpty ? nil : wattsHistory.reduce(0, +) / Double(wattsHistory.count)
        return PowerSnapshot(
            systemWatts: p.systemWatts, averageWatts: avg, recentWattsHistory: wattsHistory, batteryPercent: p.batteryPercent, isCharging: p.isCharging, isPluggedIn: p.isPluggedIn,
            cycleCount: p.cycleCount, healthPercent: p.healthPercent, batteryInstalled: p.batteryInstalled, systemPowerInWatts: p.systemPowerInWatts, systemLoadWatts: p.systemLoadWatts,
            batteryPowerWatts: p.batteryPowerWatts, batteryVoltageVolts: p.batteryVoltageVolts, batteryAmps: p.batteryAmps, batteryTemperatureCelsius: p.batteryTemperatureCelsius,
            designCapacityMAh: p.designCapacityMAh, fullChargeCapacityMAh: p.fullChargeCapacityMAh, nominalChargeCapacityMAh: p.nominalChargeCapacityMAh, remainingCapacityMAh: p.remainingCapacityMAh,
            designCycleCount: p.designCycleCount, batteryCondition: p.batteryCondition, batterySerial: p.batterySerial, timeToFullMinutes: p.timeToFullMinutes,
            timeToEmptyMinutes: p.timeToEmptyMinutes, isLowPowerMode: p.isLowPowerMode, adapterRatedWatts: p.adapterRatedWatts, adapterVoltageVolts: p.adapterVoltageVolts,
            adapterCurrentAmps: p.adapterCurrentAmps, adapterInputWatts: p.adapterInputWatts
        )
    }

    struct ParsedPowerMetrics: Equatable, Sendable {
        let systemWatts: Double?; let batteryPercent: Int?; let isCharging, isPluggedIn: Bool
        let cycleCount, healthPercent: Int?; let batteryInstalled: Bool
        let systemPowerInWatts, systemLoadWatts, batteryPowerWatts, batteryVoltageVolts, batteryAmps, batteryTemperatureCelsius: Double?
        let designCapacityMAh, fullChargeCapacityMAh, nominalChargeCapacityMAh, remainingCapacityMAh, designCycleCount: Int?
        let batteryCondition, batterySerial: String?; let timeToFullMinutes, timeToEmptyMinutes: Int?
        let isLowPowerMode: Bool; let adapterRatedWatts: Int?; let adapterVoltageVolts, adapterCurrentAmps, adapterInputWatts: Double?
    }

    static func parseBatteryProperties(_ properties: [String: Any]?, powerSourcePercent: Int?, isLowPowerMode: Bool = false) -> ParsedPowerMetrics {
        guard let properties, !properties.isEmpty else {
            return ParsedPowerMetrics(systemWatts: nil, batteryPercent: powerSourcePercent, isCharging: false, isPluggedIn: false, cycleCount: nil, healthPercent: nil, batteryInstalled: powerSourcePercent != nil, systemPowerInWatts: nil, systemLoadWatts: nil, batteryPowerWatts: nil, batteryVoltageVolts: nil, batteryAmps: nil, batteryTemperatureCelsius: nil, designCapacityMAh: nil, fullChargeCapacityMAh: nil, nominalChargeCapacityMAh: nil, remainingCapacityMAh: nil, designCycleCount: nil, batteryCondition: nil, batterySerial: nil, timeToFullMinutes: nil, timeToEmptyMinutes: nil, isLowPowerMode: isLowPowerMode, adapterRatedWatts: nil, adapterVoltageVolts: nil, adapterCurrentAmps: nil, adapterInputWatts: nil)
        }
        let bd = properties["BatteryData"] as? [String: Any], tel = properties["PowerTelemetryData"] as? [String: Any], ad = properties["AdapterDetails"] as? [String: Any]
        let isCharging = MachIOKit.boolValue(properties["IsCharging"]) ?? false, isPluggedIn = MachIOKit.boolValue(properties["ExternalConnected"]) ?? false
        let cycleCount = MachIOKit.intValue(properties["CycleCount"]) ?? MachIOKit.intValue(bd?["CycleCount"])
        let batteryInstalled = MachIOKit.boolValue(properties["BatteryInstalled"]) ?? (cycleCount != nil || properties["CurrentCapacity"] != nil || properties["DesignCapacity"] != nil || bd != nil || powerSourcePercent != nil)

        let batteryPercent: Int? = if let powerSourcePercent { min(max(powerSourcePercent, 0), 100) }
            else if let cur = MachIOKit.intValue(properties["CurrentCapacity"]), let maxC = MachIOKit.intValue(properties["MaxCapacity"]), maxC > 0 { min(max(maxC == 100 ? cur : Int((Double(cur) / Double(maxC) * 100.0).rounded()), 0), 100) }
            else if let cur = MachIOKit.intValue(properties["CurrentCapacity"]), (0...100).contains(cur) { cur } else { nil }

        let designCap = MachIOKit.intValue(properties["DesignCapacity"]) ?? MachIOKit.intValue(bd?["DesignCapacity"])
        let nominalCap = MachIOKit.intValue(properties["NominalChargeCapacity"]) ?? MachIOKit.intValue(bd?["NominalChargeCapacity"]) ?? MachIOKit.intValue(properties["AppleRawMaxCapacity"])
        let fullCap = MachIOKit.intValue(bd?["FullChargeCapacity"]) ?? MachIOKit.intValue(properties["FullChargeCapacity"]) ?? nominalCap
        let remCap = MachIOKit.intValue(bd?["RemainingCapacity"]) ?? MachIOKit.intValue(properties["AppleRawCurrentCapacity"])
        let healthPercent: Int? = if let d = designCap, d > 0, let fc = nominalCap ?? fullCap ?? MachIOKit.intValue(properties["MaxCapacity"]).flatMap({ $0 > 100 ? $0 : nil }), fc > 0 { min(max(Int((Double(fc) / Double(d) * 100.0).rounded()), 1), 100) } else { nil }
        let designCycles = MachIOKit.intValue(properties["DesignCycleCount9C"]) ?? MachIOKit.intValue(properties["DesignCycleCount"])
        let permFail = (MachIOKit.intValue(properties["PermanentFailureStatus"]) ?? 0) != 0
        let explicitCond = (properties["BatteryCondition"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let condition: String? = !batteryInstalled ? nil : (explicitCond?.isEmpty == false ? explicitCond : ((permFail || (healthPercent ?? 100) < 80) ? "Service Recommended" : "Normal"))
        let serial = ((properties["Serial"] as? String) ?? (bd?["Serial"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

        let rawFull = MachIOKit.intValue(properties["AvgTimeToFull"]) ?? (isCharging ? MachIOKit.intValue(properties["TimeRemaining"]) : nil)
        let timeToFull = (isCharging && rawFull != nil && rawFull! > 0 && rawFull! < 65535) ? rawFull : nil
        let rawEmpty = MachIOKit.intValue(properties["AvgTimeToEmpty"]) ?? (!isPluggedIn ? MachIOKit.intValue(properties["TimeRemaining"]) : nil)
        let timeToEmpty = (!isPluggedIn && rawEmpty != nil && rawEmpty! > 0 && rawEmpty! < 65535) ? rawEmpty : nil

        let batV = MachIOKit.doubleValue(properties["Voltage"]).flatMap { let v = $0 / 1000; return (v.isFinite && v > 1 && v < 40) ? v : nil }
        let batA = (MachIOKit.signedDoubleValue(properties["InstantAmperage"]) ?? MachIOKit.signedDoubleValue(properties["Amperage"])).map { $0 / 1000 }
        let sysW = extractSystemWatts(from: properties, telemetry: tel, isPluggedIn: isPluggedIn)
        let sysLoadW = MachIOKit.doubleValue(tel?["SystemLoad"]).flatMap { $0 > 0 ? $0 / 1000 : nil } ?? sysW
        var batPW = (MachIOKit.signedDoubleValue(tel?["BatteryPower"]) ?? MachIOKit.signedDoubleValue(bd?["BatteryPower"])).map { $0 / 1000 } ?? (batV != nil && batA != nil ? batV! * batA! : nil)
        if let w = batPW { if !isPluggedIn || (batA ?? 0) < -0.02 { batPW = -abs(w) } else if isCharging || (batA ?? 0) > 0.02 { batPW = abs(w) } }

        let ratedW = isPluggedIn ? MachIOKit.intValue(ad?["Watts"]) : nil
        let adV: Double? = isPluggedIn ? (MachIOKit.doubleValue(tel?["SystemVoltageIn"]) ?? MachIOKit.doubleValue(ad?["AdapterVoltage"])).flatMap { let v = $0 / 1000; return (v.isFinite && v > 0) ? v : nil } : nil
        let adA: Double? = isPluggedIn ? (MachIOKit.doubleValue(tel?["SystemCurrentIn"]) ?? MachIOKit.doubleValue(ad?["Current"])).flatMap { let a = abs($0) / 1000; return (a.isFinite && a >= 0) ? a : nil } : nil
        let sysInW: Double? = isPluggedIn ? (MachIOKit.doubleValue(tel?["SystemPowerIn"]).flatMap { $0 > 0 ? $0 / 1000 : nil } ?? (adV != nil && adA != nil && adV! * adA! > 0 ? adV! * adA! : nil)) : nil
        let batTemp = MachIOKit.doubleValue(properties["Temperature"]).flatMap { r -> Double? in guard r > 2000, r < 4000 else { return nil }; let c = r / 10.0 - 273.15; return (ThermalSensorProbe.isValidCelsiusReading(c) && c < 90) ? c : nil }

        return ParsedPowerMetrics(systemWatts: sysW, batteryPercent: batteryPercent, isCharging: isCharging, isPluggedIn: isPluggedIn, cycleCount: cycleCount, healthPercent: healthPercent, batteryInstalled: batteryInstalled, systemPowerInWatts: sysInW, systemLoadWatts: sysLoadW, batteryPowerWatts: batPW, batteryVoltageVolts: batV, batteryAmps: batA, batteryTemperatureCelsius: batTemp, designCapacityMAh: designCap, fullChargeCapacityMAh: fullCap, nominalChargeCapacityMAh: nominalCap, remainingCapacityMAh: remCap, designCycleCount: designCycles, batteryCondition: condition, batterySerial: serial, timeToFullMinutes: timeToFull, timeToEmptyMinutes: timeToEmpty, isLowPowerMode: isLowPowerMode, adapterRatedWatts: ratedW, adapterVoltageVolts: adV, adapterCurrentAmps: adA, adapterInputWatts: sysInW)
    }

    private static func extractSystemWatts(from properties: [String: Any], telemetry: [String: Any]?, isPluggedIn: Bool) -> Double? {
        if let tel = telemetry {
            if let load = MachIOKit.doubleValue(tel["SystemLoad"]), load > 0 { return load / 1000.0 }
            if let inW = MachIOKit.doubleValue(tel["SystemPowerIn"]), inW > 0 { return inW / 1000.0 }
        }
        if let vMV = MachIOKit.doubleValue(properties["Voltage"]), vMV > 0, let aMA = MachIOKit.signedDoubleValue(properties["InstantAmperage"]) ?? MachIOKit.signedDoubleValue(properties["Amperage"]), !isPluggedIn || aMA < 0 {
            let w = abs(vMV * aMA) / 1_000_000.0; if w.isFinite, w >= 0.1 { return w }
        }
        return nil
    }

    private func readAppleSmartBatteryProperties() -> [String: Any]? {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery")); guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }; var props: Unmanaged<CFMutableDictionary>?
        return IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS ? (props?.takeRetainedValue() as? [String: Any]) : nil
    }

    private func readInternalBatteryPercent() -> Int? {
        for d in MachIOKit.powerSourceDescriptions() where (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType {
            if let c = d[kIOPSCurrentCapacityKey] as? Int, let m = d[kIOPSMaxCapacityKey] as? Int, m > 0 { return Int((Double(c) / Double(m) * 100.0).rounded()) }
        }
        return nil
    }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
