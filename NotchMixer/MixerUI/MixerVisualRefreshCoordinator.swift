import Foundation

/// Reasons that temporarily stop cosmetic meter publications.
///
/// Audio processing and gain changes never depend on this state. The
/// coordinator only pauses waveform history/scroll updates so AppKit can keep
/// ownership of a window transition, native Slider sequence, or NSMenu tracking
/// loop without SwiftUI rebuilding beneath it.
enum MixerVisualRefreshSuspension: Hashable, Sendable {
    case surfaceTransition
    case nativeControlTracking
    case nativeMenuTracking
    case systemSleep
}

/// One display clock and one batched meter read for every visible mixer row.
///
/// Previously every row installed its own 60 Hz Timer and launched its own
/// main-actor Task. With five visible applications that produced five clocks,
/// five independent polling paths, and up to 300 SwiftUI publications per
/// second. This coordinator follows TokenTracker's visibility-aware animation
/// policy: only visible rows register, all rows share a 30 Hz clock, and native
/// interaction or window motion pauses cosmetic work as a single unit.
@MainActor
final class MixerVisualRefreshCoordinator {
    static let frameInterval: TimeInterval = 1.0 / 30.0
    static let meterPollInterval: TimeInterval = 1.0 / 30.0
    static let timerRunLoopMode: RunLoop.Mode = .default

    private final class WeakMonitor {
        weak var value: ChannelLevelMonitor?

        init(_ value: ChannelLevelMonitor) {
            self.value = value
        }
    }

    private final class WeakCompactMonitor {
        weak var value: AudioLevelMonitor?

        init(_ value: AudioLevelMonitor) {
            self.value = value
        }
    }

    private weak var mixer: AppModel?
    private var monitors: [ObjectIdentifier: WeakMonitor] = [:]
    private var compactMonitors:
        [ObjectIdentifier: WeakCompactMonitor] = [:]
    private var suspensionCounts:
        [MixerVisualRefreshSuspension: Int] = [:]
    private var timer: Timer?
    private var meterTask: Task<Void, Never>?
    private var compactMeterTask: Task<Void, Never>?
    private var meterRevision: UInt64 = 0
    private var compactMeterRevision: UInt64 = 0
    private var lastTickUptime: TimeInterval?
    private var lastMeterPollUptime: TimeInterval = 0
    private var lastCompactMeterPollUptime: TimeInterval = 0

    private(set) var deliveredFrameCount: UInt64 = 0
    private(set) var completedMeterBatchCount: UInt64 = 0
    private(set) var completedCompactMeterCount: UInt64 = 0

    init(mixer: AppModel) {
        self.mixer = mixer
    }

    var activeMonitorCount: Int {
        liveMonitors().count
    }

    var activeCompactMonitorCount: Int {
        liveCompactMonitors().count
    }

    var isTimerRunning: Bool {
        timer?.isValid == true
    }

    var isSuspended: Bool {
        suspensionCounts.values.contains(where: { $0 > 0 })
    }

    func suspensionCount(
        for reason: MixerVisualRefreshSuspension
    ) -> Int {
        suspensionCounts[reason] ?? 0
    }

    func attach(_ monitor: ChannelLevelMonitor) {
        let identifier = ObjectIdentifier(monitor)
        guard monitors[identifier]?.value !== monitor else { return }
        monitors[identifier] = WeakMonitor(monitor)

        let now = ProcessInfo.processInfo.systemUptime
        if lastTickUptime == nil {
            lastTickUptime = now
        }
        if lastMeterPollUptime == 0 {
            lastMeterPollUptime = now - Self.meterPollInterval
        }
        updateTimer()
        if !isSuspended {
            tick(at: now)
        }
    }

    func detach(_ monitor: ChannelLevelMonitor) {
        monitors.removeValue(forKey: ObjectIdentifier(monitor))
        pruneReleasedMonitors()
        if !hasLiveMonitors {
            stopTimer(cancelPendingMeter: true)
            resetClock()
        } else {
            updateTimer()
        }
    }

    func attach(_ monitor: AudioLevelMonitor) {
        let identifier = ObjectIdentifier(monitor)
        guard compactMonitors[identifier]?.value !== monitor else {
            return
        }
        compactMonitors[identifier] = WeakCompactMonitor(monitor)
        monitor.setRefreshPaused(isSuspended)

        let now = ProcessInfo.processInfo.systemUptime
        if lastTickUptime == nil {
            lastTickUptime = now
        }
        if lastCompactMeterPollUptime == 0 {
            lastCompactMeterPollUptime =
                now - AudioLevelMonitor.sampleInterval
        }
        updateTimer()
        if !isSuspended {
            tick(at: now)
        }
    }

    func detach(_ monitor: AudioLevelMonitor) {
        compactMonitors.removeValue(
            forKey: ObjectIdentifier(monitor)
        )
        monitor.setRefreshPaused(true)
        pruneReleasedMonitors()
        if !hasLiveMonitors {
            stopTimer(cancelPendingMeter: true)
            resetClock()
        } else {
            updateTimer()
        }
    }

    func suspend(_ reason: MixerVisualRefreshSuspension) {
        suspensionCounts[reason, default: 0] += 1
        for monitor in liveCompactMonitors() {
            monitor.setRefreshPaused(true)
        }
        stopTimer(cancelPendingMeter: true)
    }

    func resume(_ reason: MixerVisualRefreshSuspension) {
        guard let count = suspensionCounts[reason], count > 0 else {
            return
        }
        if count == 1 {
            suspensionCounts.removeValue(forKey: reason)
        } else {
            suspensionCounts[reason] = count - 1
        }
        guard !isSuspended else { return }
        lastTickUptime = ProcessInfo.processInfo.systemUptime
        for monitor in liveCompactMonitors() {
            monitor.setRefreshPaused(false)
        }
        updateTimer()
    }

    /// Deterministic tick used by the shared Timer and performance tests.
    func tick(at uptime: TimeInterval) {
        guard !isSuspended else { return }
        let live = liveMonitors()
        let compact = liveCompactMonitors()
        guard !live.isEmpty || !compact.isEmpty else {
            updateTimer()
            return
        }

        let elapsed = min(
            max(uptime - (lastTickUptime ?? uptime), 0),
            0.1
        )
        lastTickUptime = uptime
        deliveredFrameCount &+= 1

        if !live.isEmpty {
            for monitor in live {
                monitor.advanceScroll(elapsed: elapsed)
            }

            if uptime - lastMeterPollUptime
                >= Self.meterPollInterval {
                lastMeterPollUptime = uptime
                sampleMeters(for: live)
            }
        }

        if !compact.isEmpty,
           uptime - lastCompactMeterPollUptime
                >= AudioLevelMonitor.sampleInterval {
            lastCompactMeterPollUptime = uptime
            sampleCompactMeter()
        }
    }

    private func sampleMeters(
        for live: [ChannelLevelMonitor]
    ) {
        guard meterTask == nil, let mixer else { return }
        let channelIDs = Set(live.map(\.channelID))
        guard !channelIDs.isEmpty else { return }

        meterRevision &+= 1
        let revision = meterRevision
        let signpost = MixerPerformanceTrace
            .beginVisualMeterBatch(
                kind: "routes",
                channelCount: channelIDs.count
            )
        meterTask = Task { @MainActor [weak self, weak mixer] in
            guard let self else {
                MixerPerformanceTrace.endVisualMeterBatch(
                    signpost,
                    completed: false
                )
                return
            }
            guard let mixer, !Task.isCancelled else {
                self.meterTask = nil
                MixerPerformanceTrace.endVisualMeterBatch(
                    signpost,
                    completed: false
                )
                return
            }
            let snapshots = await mixer.metricsSnapshots(
                forChannelIDs: channelIDs
            )
            guard !Task.isCancelled,
                  self.meterRevision == revision,
                  !self.isSuspended else {
                if self.meterRevision == revision {
                    self.meterTask = nil
                }
                MixerPerformanceTrace.endVisualMeterBatch(
                    signpost,
                    completed: false
                )
                return
            }

            self.meterTask = nil
            self.completedMeterBatchCount &+= 1
            let sampleTime = ProcessInfo.processInfo.systemUptime
            for monitor in self.liveMonitors() {
                guard channelIDs.contains(monitor.channelID),
                      let snapshot = snapshots[monitor.channelID] else {
                    continue
                }
                monitor.ingest(snapshot, at: sampleTime)
            }
            MixerPerformanceTrace.endVisualMeterBatch(
                signpost,
                completed: true
            )
        }
    }

    private func sampleCompactMeter() {
        guard compactMeterTask == nil, let mixer else { return }

        compactMeterRevision &+= 1
        let revision = compactMeterRevision
        let signpost = MixerPerformanceTrace
            .beginVisualMeterBatch(
                kind: "compact",
                channelCount: 1
            )
        compactMeterTask = Task {
            @MainActor [weak self, weak mixer] in
            guard let self else {
                MixerPerformanceTrace.endVisualMeterBatch(
                    signpost,
                    completed: false
                )
                return
            }
            guard let mixer, !Task.isCancelled else {
                self.compactMeterTask = nil
                MixerPerformanceTrace.endVisualMeterBatch(
                    signpost,
                    completed: false
                )
                return
            }
            let peak = await mixer.combinedOutputLevel()
            guard !Task.isCancelled,
                  self.compactMeterRevision == revision,
                  !self.isSuspended else {
                if self.compactMeterRevision == revision {
                    self.compactMeterTask = nil
                }
                MixerPerformanceTrace.endVisualMeterBatch(
                    signpost,
                    completed: false
                )
                return
            }

            self.compactMeterTask = nil
            self.completedCompactMeterCount &+= 1
            for monitor in self.liveCompactMonitors() {
                monitor.ingest(peak: peak)
            }
            MixerPerformanceTrace.endVisualMeterBatch(
                signpost,
                completed: true
            )
        }
    }

    private func updateTimer() {
        pruneReleasedMonitors()
        guard hasLiveMonitors, !isSuspended else {
            stopTimer(cancelPendingMeter: isSuspended)
            return
        }
        guard timer == nil else { return }

        let timer = Timer(
            timeInterval: Self.frameInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick(
                    at: ProcessInfo.processInfo.systemUptime
                )
            }
        }
        timer.tolerance = 0.003
        RunLoop.main.add(timer, forMode: Self.timerRunLoopMode)
        self.timer = timer
    }

    private func stopTimer(cancelPendingMeter: Bool) {
        timer?.invalidate()
        timer = nil
        if cancelPendingMeter {
            meterRevision &+= 1
            meterTask?.cancel()
            meterTask = nil
            compactMeterRevision &+= 1
            compactMeterTask?.cancel()
            compactMeterTask = nil
        }
    }

    private func liveMonitors() -> [ChannelLevelMonitor] {
        pruneReleasedMonitors()
        return monitors.values.compactMap(\.value)
    }

    private func liveCompactMonitors() -> [AudioLevelMonitor] {
        pruneReleasedMonitors()
        return compactMonitors.values.compactMap(\.value)
    }

    private var hasLiveMonitors: Bool {
        !monitors.isEmpty || !compactMonitors.isEmpty
    }

    private func pruneReleasedMonitors() {
        monitors = monitors.filter { $0.value.value != nil }
        compactMonitors = compactMonitors.filter {
            $0.value.value != nil
        }
    }

    private func resetClock() {
        lastTickUptime = nil
        lastMeterPollUptime = 0
        lastCompactMeterPollUptime = 0
    }
}
