import AppKit
import Darwin
import Foundation

struct RawProcessTelemetrySample: Equatable, Sendable {
    let pid: pid_t
    let parentPID: pid_t
    let uid: uid_t
    let processName: String
    let bundleID: String?
    let cpuNanoseconds: UInt64
    let memoryBytes: UInt64
    let isZombie: Bool
    let startTvSec: Int64

    init(
        pid: pid_t, parentPID: pid_t, uid: uid_t, processName: String, bundleID: String?,
        cpuNanoseconds: UInt64, memoryBytes: UInt64, isZombie: Bool, startTvSec: Int64 = 0
    ) {
        self.pid = pid; self.parentPID = parentPID; self.uid = uid
        self.processName = processName; self.bundleID = bundleID
        self.cpuNanoseconds = cpuNanoseconds; self.memoryBytes = memoryBytes
        self.isZombie = isZombie; self.startTvSec = startTvSec
    }
}

enum ProcessTerminationError: Error, Equatable, Sendable {
    case protectedProcess, foreignUserProcess, noTargetProcesses
    case signalFailed(errno: Int32)
}

protocol ProcessTerminating: Sendable {
    func ownerUID(for pid: pid_t) -> uid_t?
    func terminateRunningApp(pid: pid_t, force: Bool) -> Bool
    func sendSignal(_ signal: Int32, to pid: pid_t) -> Int32
}

struct LiveProcessTerminator: ProcessTerminating {
    func ownerUID(for pid: pid_t) -> uid_t? {
        var bsd = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
        return withUnsafeMutablePointer(to: &bsd) { proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, expected) } == expected ? bsd.pbi_uid : nil
    }

    func terminateRunningApp(pid: pid_t, force: Bool) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return force ? app.forceTerminate() : app.terminate()
    }

    func sendSignal(_ signal: Int32, to pid: pid_t) -> Int32 {
        Darwin.kill(pid, signal) == 0 ? 0 : errno
    }
}

final class AggregatedProcessSampler {
    typealias IdentityResolver = @Sendable (pid_t, String?) -> AudioProcessApplicationIdentity

    private struct ProcessInstanceKey: Hashable {
        let pid: pid_t
        let startTvSec: Int64
    }

    static let cpuHysteresisThresholdPercent: Double = 1.5
    static let memoryHysteresisThresholdBytes: UInt64 = 32 * 1024 * 1024
    private static let protectedBundleIDs: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.windowserver", "com.apple.loginwindow", "com.apple.systemuiserver"
    ]
    private static let machTimebaseScale: (numer: Double, denom: Double) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (Double(max(info.numer, 1)), Double(max(info.denom, 1)))
    }()

    private let identityResolver: IdentityResolver
    private let terminator: any ProcessTerminating
    private let currentUIDProvider: @Sendable () -> uid_t
    private let selfPIDProvider: @Sendable () -> pid_t

    private var previousCPUByInstance: [ProcessInstanceKey: UInt64] = [:]
    private var identityCache: [ProcessInstanceKey: AudioProcessApplicationIdentity] = [:]
    private var previousSampleUptime: TimeInterval?
    private var previousOrderByMode: [ProcessSortMode: [String]] = [:]

    init(
        identityResolver: @escaping IdentityResolver = { pid, bundleID in
            AudioProcessApplicationResolver().resolve(processID: pid, audioBundleID: bundleID)
        },
        terminator: any ProcessTerminating = LiveProcessTerminator(),
        currentUIDProvider: @escaping @Sendable () -> uid_t = { getuid() },
        selfPIDProvider: @escaping @Sendable () -> pid_t = { getpid() }
    ) {
        self.identityResolver = identityResolver
        self.terminator = terminator
        self.currentUIDProvider = currentUIDProvider
        self.selfPIDProvider = selfPIDProvider
    }

    func sample(
        sortMode: ProcessSortMode,
        limit: Int = 25,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> ProcessListSnapshot {
        let rawSamples = Self.readUserProcesses(targetUID: currentUIDProvider())
        let elapsed = previousSampleUptime.map { max(uptime - $0, 0.05) }
        let logicalCores = max(ProcessInfo.processInfo.activeProcessorCount, 1)

        var prevCPUByPID: [pid_t: UInt64] = [:]
        prevCPUByPID.reserveCapacity(rawSamples.count)
        var nextCPU: [ProcessInstanceKey: UInt64] = [:]
        nextCPU.reserveCapacity(rawSamples.count)
        var liveKeys = Set<ProcessInstanceKey>(minimumCapacity: rawSamples.count)

        for raw in rawSamples {
            let key = ProcessInstanceKey(pid: raw.pid, startTvSec: raw.startTvSec)
            liveKeys.insert(key)
            nextCPU[key] = raw.cpuNanoseconds
            if let prevNs = previousCPUByInstance[key] {
                prevCPUByPID[raw.pid] = prevNs
            }
        }
        identityCache = identityCache.filter { liveKeys.contains($0.key) }

        let aggregated = Self.aggregateProcesses(
            rawSamples,
            previousCPUNanosecondsByPID: prevCPUByPID,
            elapsedSeconds: elapsed,
            logicalCoreCount: logicalCores,
            resolveIdentity: { raw in
                let key = ProcessInstanceKey(pid: raw.pid, startTvSec: raw.startTvSec)
                if let cached = identityCache[key] { return cached }
                var resolved = identityResolver(raw.pid, raw.bundleID)
                if resolved.displayName.hasPrefix("PID "), !raw.processName.isEmpty {
                    resolved = AudioProcessApplicationIdentity(bundleID: resolved.bundleID, displayName: raw.processName)
                }
                if resolved.bundleID != nil {
                    identityCache[key] = resolved
                }
                return resolved
            }
        )

        previousCPUByInstance = nextCPU
        previousSampleUptime = uptime

        let stabilized = Self.stabilizeRanking(aggregated, previousOrder: previousOrderByMode[sortMode] ?? [], sortMode: sortMode)
        previousOrderByMode[sortMode] = stabilized.map(\.id)
        let limited = limit > 0 ? Array(stabilized.prefix(limit)) : stabilized

        return ProcessListSnapshot(apps: limited, zombieCount: rawSamples.count(where: \.isZombie), totalProcessCount: rawSamples.count)
    }

    func quit(app: AggregatedAppUsage, force: Bool = false) -> Result<Int, ProcessTerminationError> {
        Self.executeTermination(app: app, force: force, currentUID: currentUIDProvider(), selfPID: selfPIDProvider(), terminator: terminator)
    }

    static func executeTermination(
        app: AggregatedAppUsage, force: Bool, currentUID: uid_t, selfPID: pid_t, terminator: any ProcessTerminating
    ) -> Result<Int, ProcessTerminationError> {
        if let bundleID = app.bundleID?.lowercased(), protectedBundleIDs.contains(bundleID) { return .failure(.protectedProcess) }
        let uniquePIDs = Array(Set(app.pids)).sorted()
        guard !uniquePIDs.isEmpty else { return .failure(.noTargetProcesses) }

        var terminated = 0
        var lastError: ProcessTerminationError?
        for pid in uniquePIDs {
            guard pid > 1, pid != selfPID else { lastError = .protectedProcess; continue }
            guard terminator.ownerUID(for: pid) == currentUID else { lastError = .foreignUserProcess; continue }
            if terminator.terminateRunningApp(pid: pid, force: force) { terminated += 1; continue }
            let err = terminator.sendSignal(force ? SIGKILL : SIGTERM, to: pid)
            if err == 0 { terminated += 1 } else { lastError = .signalFailed(errno: err) }
        }
        return terminated > 0 ? .success(terminated) : .failure(lastError ?? .noTargetProcesses)
    }

    static func aggregateProcesses(
        _ samples: [RawProcessTelemetrySample],
        previousCPUNanosecondsByPID: [pid_t: UInt64],
        elapsedSeconds: TimeInterval?,
        logicalCoreCount: Int,
        resolveIdentity: (RawProcessTelemetrySample) -> AudioProcessApplicationIdentity
    ) -> [AggregatedAppUsage] {
        struct Bucket {
            let id: String
            let bundleID: String?
            var displayName: String
            var cpuPercent: Double
            var memoryBytes: UInt64
            var pids: [pid_t]
            var processCount: Int
            var isZombieHost: Bool
        }

        let cores = max(logicalCoreCount, 1)
        var buckets: [String: Bucket] = [:]
        for sample in samples {
            let identity = resolveIdentity(sample)
            let trimmed = identity.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = trimmed.isEmpty ? sample.processName : trimmed
            let key = identity.bundleID.flatMap { $0.isEmpty ? nil : "bundle:\($0)" }
                ?? (resolvedName.isEmpty ? "pid:\(sample.pid)" : "name:\(resolvedName.lowercased())")

            let cpu = wholeMachineCPUPercent(
                previousNanoseconds: previousCPUNanosecondsByPID[sample.pid],
                currentNanoseconds: sample.cpuNanoseconds,
                elapsedSeconds: elapsedSeconds,
                logicalCoreCount: cores
            )

            if var existing = buckets[key] {
                if existing.displayName.hasPrefix("PID "), !resolvedName.hasPrefix("PID ") { existing.displayName = resolvedName }
                existing.cpuPercent = min(max(existing.cpuPercent + cpu, 0), 100)
                existing.memoryBytes &+= sample.memoryBytes
                existing.pids.append(sample.pid)
                existing.processCount += 1
                existing.isZombieHost = existing.isZombieHost || sample.isZombie
                buckets[key] = existing
            } else {
                buckets[key] = Bucket(
                    id: key, bundleID: identity.bundleID,
                    displayName: resolvedName.isEmpty ? "PID \(sample.pid)" : resolvedName,
                    cpuPercent: cpu, memoryBytes: sample.memoryBytes,
                    pids: [sample.pid], processCount: 1, isZombieHost: sample.isZombie
                )
            }
        }

        return buckets.values.map {
            AggregatedAppUsage(
                id: $0.id, bundleID: $0.bundleID, displayName: $0.displayName,
                cpuPercent: $0.cpuPercent, memoryBytes: $0.memoryBytes, pids: $0.pids.sorted(),
                processCount: $0.processCount, isZombieHost: $0.isZombieHost
            )
        }
    }

    static func wholeMachineCPUPercent(
        previousNanoseconds: UInt64?, currentNanoseconds: UInt64, elapsedSeconds: TimeInterval?, logicalCoreCount: Int
    ) -> Double {
        guard let prev = previousNanoseconds, let elapsedSeconds, elapsedSeconds > 0, currentNanoseconds >= prev else { return 0 }
        let capacityNs = elapsedSeconds * 1_000_000_000.0 * Double(max(logicalCoreCount, 1))
        return capacityNs > 0 ? min(max(Double(currentNanoseconds - prev) / capacityNs * 100.0, 0), 100) : 0
    }

    static func stabilizeRanking(
        _ candidates: [AggregatedAppUsage],
        previousOrder: [String],
        sortMode: ProcessSortMode,
        cpuThresholdPercent: Double = cpuHysteresisThresholdPercent,
        memoryThresholdBytes: UInt64 = memoryHysteresisThresholdBytes
    ) -> [AggregatedAppUsage] {
        let canonical = candidates.sorted { compareCanonical($0, $1, sortMode: sortMode) }
        guard !previousOrder.isEmpty, canonical.count > 1 else { return canonical }

        let rankByID = Dictionary(previousOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered = candidates.filter { rankByID[$0.id] != nil }.sorted { (rankByID[$0.id] ?? .max) < (rankByID[$1.id] ?? .max) }

        for newcomer in canonical where rankByID[newcomer.id] == nil {
            if let idx = ordered.firstIndex(where: { compareCanonical(newcomer, $0, sortMode: sortMode) }) {
                ordered.insert(newcomer, at: idx)
            } else {
                ordered.append(newcomer)
            }
        }

        for i in ordered.indices {
            var bestIdx = i
            for j in (i + 1)..<ordered.count where compareCanonical(ordered[j], ordered[bestIdx], sortMode: sortMode) {
                bestIdx = j
            }
            guard bestIdx != i else { continue }
            let challenger = ordered[bestIdx], incumbent = ordered[i]
            let exceeds: Bool = switch sortMode {
            case .cpu: (challenger.cpuPercent - incumbent.cpuPercent) > cpuThresholdPercent
            case .memory: challenger.memoryBytes > incumbent.memoryBytes && (challenger.memoryBytes - incumbent.memoryBytes) > memoryThresholdBytes
            }
            if exceeds {
                ordered.remove(at: bestIdx)
                ordered.insert(challenger, at: i)
            }
        }
        return ordered
    }

    private static func compareCanonical(_ lhs: AggregatedAppUsage, _ rhs: AggregatedAppUsage, sortMode: ProcessSortMode) -> Bool {
        let primaryDiff: ComparisonResult = switch sortMode {
        case .cpu: lhs.cpuPercent == rhs.cpuPercent ? .orderedSame : (lhs.cpuPercent > rhs.cpuPercent ? .orderedAscending : .orderedDescending)
        case .memory: lhs.memoryBytes == rhs.memoryBytes ? .orderedSame : (lhs.memoryBytes > rhs.memoryBytes ? .orderedAscending : .orderedDescending)
        }
        if primaryDiff != .orderedSame { return primaryDiff == .orderedAscending }
        let secondaryDiff: ComparisonResult = switch sortMode {
        case .cpu: lhs.memoryBytes == rhs.memoryBytes ? .orderedSame : (lhs.memoryBytes > rhs.memoryBytes ? .orderedAscending : .orderedDescending)
        case .memory: lhs.cpuPercent == rhs.cpuPercent ? .orderedSame : (lhs.cpuPercent > rhs.cpuPercent ? .orderedAscending : .orderedDescending)
        }
        if secondaryDiff != .orderedSame { return secondaryDiff == .orderedAscending }
        let nameCmp = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
        return nameCmp != .orderedSame ? nameCmp == .orderedAscending : lhs.id < rhs.id
    }

    private static func readUserProcesses(targetUID: uid_t) -> [RawProcessTelemetrySample] {
        let initialBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard initialBytes > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: Int(initialBytes) / MemoryLayout<pid_t>.stride + 64)
        let actualBytes = pids.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0.baseAddress, Int32($0.count)) }
        guard actualBytes > 0 else { return [] }
        let count = min(Int(actualBytes) / MemoryLayout<pid_t>.stride, pids.count)

        let expectedBSD = Int32(MemoryLayout<proc_bsdinfo>.size)
        var samples: [RawProcessTelemetrySample] = []
        samples.reserveCapacity(count)

        for idx in 0..<count {
            let pid = pids[idx]
            guard pid > 0 else { continue }

            var bsd = proc_bsdinfo()
            guard withUnsafeMutablePointer(to: &bsd, { proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, expectedBSD) }) == expectedBSD,
                  bsd.pbi_uid == targetUID else { continue }

            let isZombie = UInt32(bsd.pbi_status) == UInt32(SZOMB)
            let name = withUnsafeBytes(of: bsd.pbi_name) { buf -> String in
                let d = String(decoding: buf.prefix { $0 != 0 }, as: UTF8.self)
                return d.isEmpty ? withUnsafeBytes(of: bsd.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } : d
            }

            var rusage = rusage_info_v4()
            let gotRusage = !isZombie && withUnsafeMutablePointer(to: &rusage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            } == 0

            let cpuTicks = gotRusage ? (rusage.ri_user_time &+ rusage.ri_system_time) : 0
            let memBytes = gotRusage ? (rusage.ri_phys_footprint > 0 ? rusage.ri_phys_footprint : rusage.ri_resident_size) : 0
            let scaled = machTimebaseScale.denom > 0 ? (Double(cpuTicks) * machTimebaseScale.numer / machTimebaseScale.denom).rounded() : 0
            let cpuNs = (scaled.isFinite && scaled > 0) ? UInt64(min(scaled, Double(Int64.max))) : 0

            samples.append(RawProcessTelemetrySample(
                pid: pid, parentPID: pid_t(bsd.pbi_ppid), uid: bsd.pbi_uid, processName: name,
                bundleID: nil, cpuNanoseconds: cpuNs, memoryBytes: memBytes,
                isZombie: isZombie, startTvSec: Int64(bsd.pbi_start_tvsec)
            ))
        }
        return samples
    }
}
