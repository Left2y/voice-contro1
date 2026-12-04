import Foundation

enum MixerVisualRefreshSuspension: Hashable, Sendable {
    case surfaceTransition
    case nativeControlTracking
    case nativeMenuTracking
}

@MainActor
final class MixerVisualRefreshCoordinator {
    static let frameInterval: TimeInterval = 1.0 / 30.0
    static let meterPollInterval: TimeInterval = 1.0 / 30.0
    static let timerRunLoopMode: RunLoop.Mode = .default

    private final class WeakBox<Value: AnyObject> {
        weak var value: Value?
        init(_ value: Value) { self.value = value }
    }

    private weak var mixer: AppModel?
    private var monitors: [ObjectIdentifier: WeakBox<ChannelLevelMonitor>] = [:]
    private var compactMonitors: [ObjectIdentifier: WeakBox<AudioLevelMonitor>] = [:]
    private var suspensionCounts: [MixerVisualRefreshSuspension: Int] = [:]
    private var timer: Timer?
    private var activeTimerInterval: TimeInterval = 0
    private var lastTickUptime: TimeInterval?
    private var lastMeterPollUptime: TimeInterval = 0
    private var lastCompactMeterPollUptime: TimeInterval = 0

    private(set) var deliveredFrameCount: UInt64 = 0
    private(set) var completedMeterBatchCount: UInt64 = 0
    private(set) var completedCompactMeterCount: UInt64 = 0
    var onSuspensionChanged: (@MainActor (Bool) -> Void)?

    init(mixer: AppModel) { self.mixer = mixer }

    var activeMonitorCount: Int { liveMonitors().count }
    var activeCompactMonitorCount: Int { liveCompactMonitors().count }
    var isTimerRunning: Bool { timer?.isValid == true }
    var isSuspended: Bool { suspensionCounts.values.contains(where: { $0 > 0 }) }

    func suspensionCount(for reason: MixerVisualRefreshSuspension) -> Int {
        suspensionCounts[reason] ?? 0
    }

    func attach(_ monitor: ChannelLevelMonitor) {
        let id = ObjectIdentifier(monitor)
        guard monitors[id]?.value !== monitor else { return }
        monitors[id] = WeakBox(monitor)
        let now = ProcessInfo.processInfo.systemUptime
        if lastTickUptime == nil { lastTickUptime = now }
        if lastMeterPollUptime == 0 { lastMeterPollUptime = now - Self.meterPollInterval }
        updateTimer()
        if !isSuspended { tick(at: now) }
    }

    func detach(_ monitor: ChannelLevelMonitor) {
        monitors.removeValue(forKey: ObjectIdentifier(monitor))
        finishDetach()
    }

    func attach(_ monitor: AudioLevelMonitor) {
        let id = ObjectIdentifier(monitor)
        guard compactMonitors[id]?.value !== monitor else { return }
        compactMonitors[id] = WeakBox(monitor)
        monitor.setRefreshPaused(isSuspended)
        let now = ProcessInfo.processInfo.systemUptime
        if lastTickUptime == nil { lastTickUptime = now }
        if lastCompactMeterPollUptime == 0 { lastCompactMeterPollUptime = now - AudioLevelMonitor.sampleInterval }
        updateTimer()
        if !isSuspended { tick(at: now) }
    }

    func detach(_ monitor: AudioLevelMonitor) {
        compactMonitors.removeValue(forKey: ObjectIdentifier(monitor))
        monitor.setRefreshPaused(true)
        finishDetach()
    }

    func suspend(_ reason: MixerVisualRefreshSuspension) {
        let wasSuspended = isSuspended
        suspensionCounts[reason, default: 0] += 1
        liveCompactMonitors().forEach { $0.setRefreshPaused(true) }
        stopTimer()
        if !wasSuspended { onSuspensionChanged?(true) }
    }

    func resume(_ reason: MixerVisualRefreshSuspension) {
        guard let count = suspensionCounts[reason], count > 0 else { return }
        if count == 1 { suspensionCounts.removeValue(forKey: reason) } else { suspensionCounts[reason] = count - 1 }
        guard !isSuspended else { return }
        lastTickUptime = ProcessInfo.processInfo.systemUptime
        liveCompactMonitors().forEach { $0.setRefreshPaused(false) }
        updateTimer()
        onSuspensionChanged?(false)
    }

    func tick(at uptime: TimeInterval) {
        guard !isSuspended else { return }
        let live = liveMonitors()
        let compact = liveCompactMonitors()
        guard !live.isEmpty || !compact.isEmpty else {
            updateTimer()
            return
        }

        let elapsed = min(max(uptime - (lastTickUptime ?? uptime), 0), 0.1)
        lastTickUptime = uptime
        deliveredFrameCount &+= 1

        if !live.isEmpty {
            for monitor in live { monitor.advanceScroll(elapsed: elapsed) }
            if uptime - lastMeterPollUptime >= Self.meterPollInterval {
                lastMeterPollUptime = uptime
                sampleMeters(for: live, at: uptime)
            }
        }

        if !compact.isEmpty, uptime - lastCompactMeterPollUptime >= AudioLevelMonitor.sampleInterval {
            lastCompactMeterPollUptime = uptime
            sampleCompactMeter(for: compact)
        }
    }

    private func finishDetach() {
        pruneIfNeeded()
        if monitors.isEmpty && compactMonitors.isEmpty {
            stopTimer()
            lastTickUptime = nil
            lastMeterPollUptime = 0
            lastCompactMeterPollUptime = 0
        } else {
            updateTimer()
        }
    }

    private func sampleMeters(for live: [ChannelLevelMonitor], at sampleTime: TimeInterval) {
        guard let mixer else { return }
        let channelIDs = Set(live.map(\.channelID))
        guard !channelIDs.isEmpty else { return }
        let signpost = MixerPerformanceTrace.beginVisualMeterBatch(kind: "routes", channelCount: channelIDs.count)
        let snapshots = mixer.metricsSnapshotsSynchronously(forChannelIDs: channelIDs)
        completedMeterBatchCount &+= 1
        for monitor in live {
            if let snapshot = snapshots[monitor.channelID] {
                monitor.ingest(snapshot, at: sampleTime)
            }
        }
        MixerPerformanceTrace.endVisualMeterBatch(signpost, completed: true)
    }

    private func sampleCompactMeter(for compact: [AudioLevelMonitor]) {
        guard let mixer else { return }
        let signpost = MixerPerformanceTrace.beginVisualMeterBatch(kind: "compact", channelCount: 1)
        let peak = mixer.combinedOutputLevelSynchronously()
        completedCompactMeterCount &+= 1
        for monitor in compact { monitor.ingest(peak: peak) }
        MixerPerformanceTrace.endVisualMeterBatch(signpost, completed: true)
    }

    func injectPreviewMeters(
        _ snapshots: [String: AudioChannelMetricsSnapshot],
        compactPeak: Float,
        at sampleTime: TimeInterval
    ) {
        for monitor in liveMonitors() {
            if let snapshot = snapshots[monitor.channelID] {
                monitor.ingest(snapshot, at: sampleTime)
            }
        }
        for monitor in liveCompactMonitors() {
            monitor.ingest(peak: compactPeak)
        }
    }

    private func updateTimer() {
        pruneIfNeeded()
        guard !(monitors.isEmpty && compactMonitors.isEmpty), !isSuspended else {
            stopTimer()
            return
        }
        let desiredInterval = monitors.isEmpty ? AudioLevelMonitor.sampleInterval : Self.frameInterval
        if timer?.isValid == true && abs(activeTimerInterval - desiredInterval) < 0.0001 { return }

        timer?.invalidate()
        activeTimerInterval = desiredInterval
        let timer = Timer(timeInterval: desiredInterval, repeats: true) { [weak self] t in
            guard self != nil else { t.invalidate(); return }
            MainActor.assumeIsolated { self?.tick(at: ProcessInfo.processInfo.systemUptime) }
        }
        timer.tolerance = min(desiredInterval * 0.1, 0.004)
        RunLoop.main.add(timer, forMode: Self.timerRunLoopMode)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        activeTimerInterval = 0
    }

    private func liveMonitors() -> [ChannelLevelMonitor] {
        var result: [ChannelLevelMonitor] = []
        result.reserveCapacity(monitors.count)
        var stale: [ObjectIdentifier] = []
        for (id, box) in monitors {
            if let value = box.value { result.append(value) } else { stale.append(id) }
        }
        for id in stale { monitors.removeValue(forKey: id) }
        return result
    }

    private func liveCompactMonitors() -> [AudioLevelMonitor] {
        var result: [AudioLevelMonitor] = []
        result.reserveCapacity(compactMonitors.count)
        var stale: [ObjectIdentifier] = []
        for (id, box) in compactMonitors {
            if let value = box.value { result.append(value) } else { stale.append(id) }
        }
        for id in stale { compactMonitors.removeValue(forKey: id) }
        return result
    }

    private func pruneIfNeeded() {
        monitors = monitors.filter { $0.value.value != nil }
        compactMonitors = compactMonitors.filter { $0.value.value != nil }
    }
}
