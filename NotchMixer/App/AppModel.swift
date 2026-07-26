import Foundation

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var channels: [AppChannelSnapshot] = []
    @Published private(set) var controls: [String: MixerChannelControl] = [:]
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var errorMessage: String?
    @Published private(set) var outputDeviceName: String = "系统默认输出"

    private static let channelStartTimeout: Duration = .seconds(30)

    private let discovery: any AudioProcessDiscovering
    private let processMonitor: HALAudioProcessMonitor
    private let topologyMonitor: HALAudioTopologyMonitor
    private let settingsStore: any MixerSettingsStoring
    private let audioGraph = SharedAudioGraph()
    private let restoresStoredChannels: Bool
    private var storedSettings: [String: StoredMixerSetting]
    private var activeChannels: [String: ActiveChannel] = [:]
    private var pendingStarts: [String: PendingChannelStart] = [:]
    private var rebuildTasks: [String: Task<Void, Never>] = [:]
    private var suspendedAutoRestoreIDs: Set<String> = []
    private var watchdogTimer: Timer?
    private var topologyRebuildTask: Task<Void, Never>?

    init(
        discovery: any AudioProcessDiscovering = HALAudioProcessDiscovery(),
        processMonitor: HALAudioProcessMonitor = HALAudioProcessMonitor(),
        topologyMonitor: HALAudioTopologyMonitor = HALAudioTopologyMonitor(),
        settingsStore: any MixerSettingsStoring = UserDefaultsMixerSettingsStore(),
        startsMonitoring: Bool = true,
        restoresStoredChannels: Bool = true
    ) {
        self.discovery = discovery
        self.processMonitor = processMonitor
        self.topologyMonitor = topologyMonitor
        self.settingsStore = settingsStore
        self.restoresStoredChannels = restoresStoredChannels
        storedSettings = settingsStore.load()
        refresh()
        if startsMonitoring {
            startMonitoring()
            startWatchdog()
        }
    }

    var hasRunningOutput: Bool {
        channels.contains(where: \.isRunningOutput)
    }

    var runningOutputCount: Int {
        channels.count(where: \.isRunningOutput)
    }

    var activeChannelCount: Int {
        controls.values.count(where: { $0.health == .active })
    }

    var hasControlledChannels: Bool {
        !activeChannels.isEmpty
            || pendingStarts.values.contains(where: { !$0.cancelled })
            || !rebuildTasks.isEmpty
    }

    var visibleChannels: [AppChannelSnapshot] {
        channels.filter { channel in
            let setting = storedSettings[channel.id]
            return channel.isRunningOutput
                || setting?.isEnabled == true
                || controls[channel.id]?.health.isControlled == true
                || controls[channel.id]?.health.isFailed == true
        }
    }

    func control(for channel: AppChannelSnapshot) -> MixerChannelControl {
        if let control = controls[channel.id] {
            return control
        }
        let setting = storedSettings[channel.id] ?? .native
        return MixerChannelControl(
            volume: setting.volume,
            isMuted: setting.isMuted,
            peak: 0,
            health: .native
        )
    }

    func canRetry(_ channel: AppChannelSnapshot) -> Bool {
        pendingStarts[channel.id] == nil && rebuildTasks[channel.id] == nil
    }

    func metricsSnapshot(for channel: AppChannelSnapshot) async -> AudioChannelMetricsSnapshot? {
        guard let active = activeChannels[channel.id] else { return nil }
        return await active.worker.metrics()
    }

    func combinedOutputLevel() async -> Float {
        let workers = activeChannels.values.map(\.worker)
        var level: Float = 0
        for worker in workers {
            level = max(level, await worker.metrics().outputRMS)
        }
        return min(max(level, 0), 1)
    }

    func refresh() {
        do {
            let processes = try discovery.discoverProcesses()
            let projectedChannels = AppChannelProjector.project(processes)
            channels = projectedChannels
            outputDeviceName = HALAudioOutputDevice.currentName() ?? "系统默认输出"
            initializeControls(for: projectedChannels)
            if restoresStoredChannels {
                reconcileActiveChannels(with: projectedChannels)
            }
            lastUpdatedAt = Date()
            errorMessage = nil
            Diagnostics.discovery.info(
                "Refreshed process list: \(processes.count, privacy: .public) processes, \(self.channels.count, privacy: .public) logical apps"
            )
        } catch {
            errorMessage = error.localizedDescription
            Diagnostics.discovery.error("Process discovery failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setVolume(_ volume: Float, for channel: AppChannelSnapshot) {
        let clampedVolume = min(max(volume, 0), 1)
        var control = control(for: channel)
        control.volume = clampedVolume
        if clampedVolume > 0, control.isMuted {
            control.isMuted = false
        }
        controls[channel.id] = control
        persist(control, enabled: true, for: channel.id)

        if let active = activeChannels[channel.id] {
            Task {
                await active.worker.setControl(volume: control.volume, muted: control.isMuted)
            }
        } else {
            activate(channel)
        }
    }

    func toggleMute(for channel: AppChannelSnapshot) {
        var control = control(for: channel)
        control.isMuted.toggle()
        controls[channel.id] = control
        persist(control, enabled: true, for: channel.id)

        if let active = activeChannels[channel.id] {
            Task {
                await active.worker.setControl(volume: control.volume, muted: control.isMuted)
            }
        } else {
            activate(channel)
        }
    }

    func retry(_ channel: AppChannelSnapshot) {
        guard canRetry(channel) else { return }
        stopChannel(channel.id, gracefully: false, updateControl: false)
        suspendedAutoRestoreIDs.remove(channel.id)
        if var setting = storedSettings[channel.id] {
            setting.isEnabled = true
            storedSettings[channel.id] = setting
            settingsStore.save(storedSettings)
        }
        activate(channel)
    }

    func restoreNative(_ channel: AppChannelSnapshot) {
        cancelPendingStart(channel.id, restoreNative: true)
        cancelRebuild(channel.id)
        stopChannel(channel.id, gracefully: true, updateControl: false)
        controls[channel.id] = .native
        storedSettings[channel.id] = .native
        settingsStore.save(storedSettings)
    }

    func restoreAllNative() {
        for channelID in Array(pendingStarts.keys) {
            cancelPendingStart(channelID, restoreNative: true)
        }
        for channelID in Array(rebuildTasks.keys) {
            cancelRebuild(channelID)
        }
        for channelID in Array(activeChannels.keys) {
            stopChannel(channelID, gracefully: true, updateControl: false)
        }
        for channelID in storedSettings.keys {
            storedSettings[channelID] = .native
        }
        for channel in channels {
            controls[channel.id] = .native
        }
        settingsStore.save(storedSettings)
        Diagnostics.recovery.notice("Restored all channels to native audio")
    }

    func diagnosticsReport() -> String {
        let channelLines = channels.map { channel in
            let control = control(for: channel)
            return [
                channel.displayName,
                channel.bundleID ?? channel.id,
                channel.isRunningOutput ? "output=running" : "output=idle",
                "volume=\(Int(control.volume * 100))",
                "muted=\(control.isMuted)",
                "health=\(control.health.diagnosticLabel)"
            ].joined(separator: " | ")
        }
        return ([
            "Notch Mixer diagnostics",
            "generated=\(Date().ISO8601Format())",
            "outputDevice=\(outputDeviceName)",
            "activeChannels=\(activeChannels.count)",
            "pendingStarts=\(pendingStarts.count)",
            "visibleProcesses=\(channels.count)",
            "---"
        ] + channelLines).joined(separator: "\n")
    }

    private func initializeControls(for channels: [AppChannelSnapshot]) {
        for channel in channels where controls[channel.id] == nil {
            let setting = storedSettings[channel.id] ?? .native
            controls[channel.id] = MixerChannelControl(
                volume: setting.volume,
                isMuted: setting.isMuted,
                peak: 0,
                health: .native
            )
        }
    }

    private func reconcileActiveChannels(with channels: [AppChannelSnapshot]) {
        let channelsByID = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, $0) })
        let activeIDs = Array(activeChannels.keys)

        for channelID in activeIDs {
            guard let current = channelsByID[channelID] else {
                stopChannel(channelID, gracefully: true, updateControl: false)
                continue
            }
            guard activeChannels[channelID]?.processObjectIDs != current.processObjectIDs else { continue }
            rebuild(current, reason: "audio process set changed")
        }

        for channel in channels where activeChannels[channel.id] == nil {
            guard pendingStarts[channel.id] == nil, rebuildTasks[channel.id] == nil else { continue }
            guard !suspendedAutoRestoreIDs.contains(channel.id) else { continue }
            guard storedSettings[channel.id]?.isEnabled == true, channel.isRunningOutput else { continue }
            activate(channel)
        }
    }

    private func activate(_ channel: AppChannelSnapshot, recoveryAttempts: Int = 0) {
        guard !channel.processObjectIDs.isEmpty else { return }
        guard activeChannels[channel.id] == nil,
              pendingStarts[channel.id] == nil,
              rebuildTasks[channel.id] == nil else { return }

        var control = control(for: channel)
        control.health = .starting
        control.peak = 0
        controls[channel.id] = control

        let worker = AudioChannelWorker(graph: audioGraph, channelID: channel.id)
        let pending = PendingChannelStart(worker: worker)
        pendingStarts[channel.id] = pending

        pending.startTask = Task { [weak self, pending] in
            do {
                try await worker.start(
                    channelID: channel.id,
                    processObjectIDs: channel.processObjectIDs,
                    volume: control.volume,
                    muted: control.isMuted
                )

                if Task.isCancelled {
                    await worker.stopImmediately()
                    self?.finishCancelledStart(channelID: channel.id, token: pending.token)
                    return
                }

                self?.finishSuccessfulStart(
                    channel: channel,
                    token: pending.token,
                    worker: worker,
                    recoveryAttempts: recoveryAttempts
                )
            } catch {
                await worker.stopImmediately()
                self?.finishFailedStart(
                    channelID: channel.id,
                    token: pending.token,
                    message: error.localizedDescription
                )
            }
        }

        pending.timeoutTask = Task { [weak self, pending] in
            do {
                try await Task.sleep(for: Self.channelStartTimeout)
            } catch {
                return
            }
            self?.markStartTimedOut(channelID: channel.id, token: pending.token)
        }
    }

    private func finishSuccessfulStart(
        channel: AppChannelSnapshot,
        token: UUID,
        worker: AudioChannelWorker,
        recoveryAttempts: Int
    ) {
        guard let pending = pendingStarts[channel.id], pending.token == token else {
            Task { await worker.stopImmediately() }
            return
        }

        pending.timeoutTask?.cancel()
        if pending.timedOut || pending.cancelled {
            pending.startTask?.cancel()
            Task {
                await worker.stopImmediately()
                finishCancelledStart(channelID: channel.id, token: token)
            }
            return
        }

        pendingStarts.removeValue(forKey: channel.id)
        activeChannels[channel.id] = ActiveChannel(
            worker: worker,
            processObjectIDs: channel.processObjectIDs,
            recoveryAttempts: recoveryAttempts
        )
        var control = control(for: channel)
        control.health = .active
        controls[channel.id] = control
        suspendedAutoRestoreIDs.remove(channel.id)
        persist(control, enabled: true, for: channel.id)
        Diagnostics.engine.notice("Started audio channel: \(channel.id, privacy: .public)")
    }

    private func finishFailedStart(channelID: String, token: UUID, message: String) {
        guard let pending = pendingStarts[channelID], pending.token == token else { return }
        pending.timeoutTask?.cancel()
        pendingStarts.removeValue(forKey: channelID)

        guard !pending.cancelled else { return }
        var control = controls[channelID] ?? .native
        control.peak = 0
        if pending.timedOut {
            control.health = .failed("启动超时，已恢复原声，可重试。")
        } else {
            control.health = .failed(message)
        }
        controls[channelID] = control
        disableAutoRestore(for: channelID)
        Diagnostics.engine.error(
            "Failed to start audio channel \(channelID, privacy: .public): \(message, privacy: .public)"
        )
    }

    private func finishCancelledStart(channelID: String, token: UUID) {
        guard let pending = pendingStarts[channelID], pending.token == token else { return }
        pending.timeoutTask?.cancel()
        pendingStarts.removeValue(forKey: channelID)

        guard pending.timedOut, !pending.cancelled else { return }
        var control = controls[channelID] ?? .native
        control.health = .failed("启动超时，已恢复原声，可重试。")
        control.peak = 0
        controls[channelID] = control
        Diagnostics.recovery.notice(
            "Late audio channel start cleaned up: \(channelID, privacy: .public)"
        )
    }

    private func markStartTimedOut(channelID: String, token: UUID) {
        guard let pending = pendingStarts[channelID], pending.token == token else { return }
        pending.timedOut = true
        pending.startTask?.cancel()

        var control = controls[channelID] ?? .native
        control.health = .failed("启动超时，正在后台安全清理；原声保持不变。")
        control.peak = 0
        controls[channelID] = control
        disableAutoRestore(for: channelID)
        Diagnostics.recovery.fault(
            "Audio channel start timed out; cleanup queued: \(channelID, privacy: .public)"
        )
    }

    private func cancelPendingStart(_ channelID: String, restoreNative: Bool) {
        guard let pending = pendingStarts[channelID] else { return }
        pending.cancelled = true
        pending.startTask?.cancel()
        pending.timeoutTask?.cancel()
        if restoreNative {
            controls[channelID] = .native
        }
    }

    private func rebuild(
        _ channel: AppChannelSnapshot,
        reason: String,
        recoveryAttempts: Int = 0
    ) {
        guard pendingStarts[channel.id] == nil, rebuildTasks[channel.id] == nil else { return }
        guard let active = activeChannels.removeValue(forKey: channel.id) else {
            activate(channel, recoveryAttempts: recoveryAttempts)
            return
        }

        var control = control(for: channel)
        control.health = .recovering
        control.peak = 0
        controls[channel.id] = control
        Diagnostics.recovery.notice(
            "Rebuilding channel \(channel.id, privacy: .public): \(reason, privacy: .public)"
        )

        rebuildTasks[channel.id] = Task { [weak self] in
            await active.worker.stopImmediately()
            guard !Task.isCancelled, let self else { return }
            self.rebuildTasks.removeValue(forKey: channel.id)
            self.activate(channel, recoveryAttempts: recoveryAttempts)
        }
    }

    private func cancelRebuild(_ channelID: String) {
        rebuildTasks.removeValue(forKey: channelID)?.cancel()
    }

    private func rebuildAll(reason: String) {
        let activeIDs = Set(activeChannels.keys)
        for channel in channels where activeIDs.contains(channel.id) {
            rebuild(channel, reason: reason)
        }
    }

    private func stopChannel(_ channelID: String, gracefully: Bool, updateControl: Bool) {
        guard let active = activeChannels.removeValue(forKey: channelID) else { return }
        Task {
            if gracefully {
                await active.worker.stopGracefully()
            } else {
                await active.worker.stopImmediately()
            }
        }
        if updateControl, var control = controls[channelID] {
            control.health = .native
            control.peak = 0
            controls[channelID] = control
        }
    }

    private func persist(_ control: MixerChannelControl, enabled: Bool, for channelID: String) {
        storedSettings[channelID] = StoredMixerSetting(
            volume: control.volume,
            isMuted: control.isMuted,
            isEnabled: enabled
        )
        settingsStore.save(storedSettings)
    }

    private func disableAutoRestore(for channelID: String) {
        suspendedAutoRestoreIDs.insert(channelID)
    }

    private func startMonitoring() {
        do {
            try processMonitor.start { [weak self] in
                Task { @MainActor in
                    self?.refresh()
                }
            }
        } catch {
            Diagnostics.discovery.error("Process monitor unavailable: \(error.localizedDescription, privacy: .public)")
        }

        do {
            try topologyMonitor.start { [weak self] in
                Task { @MainActor in
                    self?.scheduleTopologyRebuild()
                }
            }
        } catch {
            Diagnostics.recovery.error("Device monitor unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func scheduleTopologyRebuild() {
        topologyRebuildTask?.cancel()
        topologyRebuildTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            rebuildAll(reason: "output topology changed")
            refresh()
        }
    }

    private func startWatchdog() {
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.pollHealth()
            }
        }
        watchdogTimer?.tolerance = 0.2
    }

    private func pollHealth() async {
        let channelsByID = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, $0) })
        for (channelID, active) in activeChannels {
            let metrics = await active.worker.metrics()
            guard activeChannels[channelID] === active else { continue }

            var control = controls[channelID] ?? .native
            control.peak = min(max(metrics.outputPeak, 0), 1)
            controls[channelID] = control

            guard channelsByID[channelID]?.isRunningOutput == true else {
                active.stalledPollCount = 0
                active.lastCallbackCount = metrics.callbackCount
                continue
            }

            if metrics.callbackCount == active.lastCallbackCount {
                active.stalledPollCount += 1
            } else {
                active.stalledPollCount = 0
                active.recoveryAttempts = 0
                active.lastCallbackCount = metrics.callbackCount
            }

            guard active.stalledPollCount >= 3, let channel = channelsByID[channelID] else { continue }
            if active.recoveryAttempts >= 2 {
                stopChannel(channelID, gracefully: false, updateControl: false)
                control.health = .failed("音频回调持续停滞，已恢复原声。")
                control.peak = 0
                controls[channelID] = control
                disableAutoRestore(for: channelID)
                Diagnostics.recovery.fault(
                    "Channel \(channelID, privacy: .public) stalled repeatedly; native audio restored"
                )
                return
            } else {
                rebuild(
                    channel,
                    reason: "IOProc heartbeat stalled",
                    recoveryAttempts: active.recoveryAttempts + 1
                )
                return
            }
        }
    }
}

struct AudioChannelMetricsSnapshot: Sendable {
    let callbackCount: UInt64
    let lastCallbackHostTime: UInt64
    let invalidSampleCount: UInt64
    let inputPeak: Float
    let outputPeak: Float
    let inputRMS: Float
    let outputRMS: Float
}

private actor SharedAudioGraph {
    private let engine = NMAudioGraphEngine()

    func addChannel(
        channelID: String,
        processObjectIDs: Set<UInt32>,
        volume: Float,
        muted: Bool
    ) throws {
        try engine.addChannel(
            channelID: channelID,
            processObjectIDs: processObjectIDs.sorted().map(NSNumber.init(value:)),
            volume: volume,
            muted: muted
        )
    }

    func setControl(channelID: String, volume: Float, muted: Bool) {
        engine.setControl(volume: volume, muted: muted, channelID: channelID)
    }

    func metrics(channelID: String) -> AudioChannelMetricsSnapshot {
        let metrics = engine.metrics(channelID: channelID)
        return AudioChannelMetricsSnapshot(
            callbackCount: metrics.callbackCount,
            lastCallbackHostTime: metrics.lastCallbackHostTime,
            invalidSampleCount: metrics.invalidSampleCount,
            inputPeak: metrics.inputPeak,
            outputPeak: metrics.outputPeak,
            inputRMS: metrics.inputRMS,
            outputRMS: metrics.outputRMS
        )
    }

    func removeChannel(channelID: String, gracefully: Bool) {
        engine.removeChannel(channelID: channelID, gracefully: gracefully)
    }
}

private actor AudioChannelWorker {
    private let graph: SharedAudioGraph
    private let channelID: String

    init(graph: SharedAudioGraph, channelID: String) {
        self.graph = graph
        self.channelID = channelID
    }

    func start(
        channelID: String,
        processObjectIDs: Set<UInt32>,
        volume: Float,
        muted: Bool
    ) async throws {
        guard channelID == self.channelID else { return }
        try await graph.addChannel(
            channelID: channelID,
            processObjectIDs: processObjectIDs,
            volume: volume,
            muted: muted
        )
    }

    func setControl(volume: Float, muted: Bool) async {
        await graph.setControl(channelID: channelID, volume: volume, muted: muted)
    }

    func metrics() async -> AudioChannelMetricsSnapshot {
        await graph.metrics(channelID: channelID)
    }

    func stopGracefully() async {
        await graph.removeChannel(channelID: channelID, gracefully: true)
    }

    func stopImmediately() async {
        await graph.removeChannel(channelID: channelID, gracefully: false)
    }
}

@MainActor
private final class PendingChannelStart {
    let token = UUID()
    let worker: AudioChannelWorker
    var startTask: Task<Void, Never>?
    var timeoutTask: Task<Void, Never>?
    var timedOut = false
    var cancelled = false

    init(worker: AudioChannelWorker) {
        self.worker = worker
    }
}

@MainActor
private final class ActiveChannel {
    let worker: AudioChannelWorker
    var processObjectIDs: Set<UInt32>
    var lastCallbackCount: UInt64 = 0
    var stalledPollCount = 0
    var recoveryAttempts = 0

    init(
        worker: AudioChannelWorker,
        processObjectIDs: Set<UInt32>,
        recoveryAttempts: Int = 0
    ) {
        self.worker = worker
        self.processObjectIDs = processObjectIDs
        self.recoveryAttempts = recoveryAttempts
    }
}

private extension MixerChannelHealth {
    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var diagnosticLabel: String {
        switch self {
        case .native: "native"
        case .starting: "starting"
        case .active: "active"
        case .recovering: "recovering"
        case let .failed(message): "failed(\(message))"
        }
    }
}
