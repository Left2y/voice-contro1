import AppKit
import Combine
import Foundation

enum MixerDeferredRefreshAction: Equatable { case none, process, topology }

struct MixerInteractionRefreshGate {
    private(set) var activeChannelIDs: Set<String> = []
    private(set) var hasDeferredProcessRefresh = false
    private(set) var hasDeferredTopologyRefresh = false

    var hasActiveInteractions: Bool { !activeChannelIDs.isEmpty }
    func isInteracting(channelID: String) -> Bool { activeChannelIDs.contains(channelID) }
    mutating func begin(channelID: String) { activeChannelIDs.insert(channelID) }
    mutating func deferProcessRefresh() { hasDeferredProcessRefresh = true }
    mutating func deferTopologyRefresh() { hasDeferredTopologyRefresh = true }
    mutating func shouldRunProcessRefreshNow() -> Bool { guard !hasActiveInteractions else { deferProcessRefresh(); return false }; return true }
    mutating func shouldRunTopologyRefreshNow() -> Bool { guard !hasActiveInteractions else { deferTopologyRefresh(); return false }; return true }

    mutating func end(channelID: String) -> MixerDeferredRefreshAction {
        activeChannelIDs.remove(channelID); guard !hasActiveInteractions else { return .none }
        let action: MixerDeferredRefreshAction = hasDeferredTopologyRefresh ? .topology : (hasDeferredProcessRefresh ? .process : .none)
        hasDeferredProcessRefresh = false; hasDeferredTopologyRefresh = false
        return action
    }
}

protocol AudioGraphControlling: AnyObject, Sendable {
    func addChannel(channelID: String, processObjectIDs: Set<UInt32>, volume: Float, muted: Bool) async throws
    func removeChannel(channelID: String, gracefully: Bool) async
    func stopAllChannels() async
    func stopImmediatelySynchronously()
    func setControlSynchronously(channelID: String, volume: Float, muted: Bool)
    func metricsSnapshotSynchronously(channelID: String) -> AudioChannelMetricsSnapshot
    func metricsSnapshotsSynchronously(channelIDs: [String]) -> [String: AudioChannelMetricsSnapshot]
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var channels: [AppChannelSnapshot] = []
    @Published private(set) var controls: [String: MixerChannelControl] = [:]
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var errorMessage: String?
    @Published private(set) var outputDeviceName: String = "系统默认输出"
    @Published private(set) var outputDeviceUID: String?
    @Published private(set) var outputDeviceKind: HALAudioOutputDevice.Kind = .speaker
    @Published private(set) var availableOutputDevices: [HALAudioOutputDevice.Snapshot] = []
    @Published private(set) var scenes: [MixerScene] = []
    @Published private(set) var soloedChannelID: String?
    @Published private(set) var isDucking = false

    private static let channelStartTimeout: Duration = .seconds(30), duckAttenuationFactor: Float = 0.25
    private nonisolated static let unityVolumeThreshold: Float = 0.999
    private static let maxRecoveryAttempts = 2
    private static let recoveryWindow: Duration = .seconds(30)
    private static let maxRebuildsInWindow = 3

    let pluginEventBus: PluginEventBus, pluginScheduler: PluginScheduler, pluginRegistry: PluginRegistry
    let updateManager: AppUpdateManager
    private let discovery: any AudioProcessDiscovering, processMonitor: HALAudioProcessMonitor, topologyMonitor: any AudioTopologyMonitoring
    private let outputDevices: any AudioOutputDeviceManaging, settingsStore: any MixerSettingsStoring, sceneStore: any MixerSceneStoring
    private let audioGraph: any AudioGraphControlling, startsMonitoring: Bool, restoresStoredChannels: Bool
    private let recoveryBackoff: @Sendable (Int) -> Duration
    private let clock = ContinuousClock()

    private var storedSettings: [String: StoredMixerSetting], activeChannels: [String: ActiveChannel] = [:], pendingStarts: [String: PendingChannelStart] = [:]
    private var rebuildTasks: [String: Task<Void, Never>] = [:], suspendedAutoRestoreIDs: Set<String> = [], watchdogTimer: Timer?
    private var recoveryStates: [String: ChannelRecoveryState] = [:]
    private var runningProcessObjectIDsByChannel: [String: Set<UInt32>] = [:]
    private var topologyRebuildTask: Task<Void, Never>?, topologyRebuildGeneration: UInt64 = 0
    private var processRefreshTask, settingsSaveTask, duckRestoreTask: Task<Void, Never>?
    private var stoppingChannels: [String: PendingChannelStop] = [:], queuedActivations: [String: QueuedChannelActivation] = [:]
    private var preSoloStates: [String: PreSoloChannelState] = [:], preDuckVolumes: [String: Float] = [:]
    private var duckEventSubscription: PluginEventSubscription?, updateBadgeSubscription: AnyCancellable?, interactionRefreshGate = MixerInteractionRefreshGate()
    lazy var visualRefreshCoordinator = MixerVisualRefreshCoordinator(mixer: self)

    nonisolated static func defaultRecoveryBackoff(attempt: Int) -> Duration {
        switch attempt {
        case ...0: .zero
        case 1: .milliseconds(200)
        case 2: .milliseconds(800)
        default: .milliseconds(1_500)
        }
    }

    nonisolated static func requiresTap(volume: Float, isMuted: Bool) -> Bool {
        isMuted || !volume.isFinite || volume < unityVolumeThreshold
    }

    init(
        discovery: any AudioProcessDiscovering = HALAudioProcessDiscovery(), processMonitor: HALAudioProcessMonitor = HALAudioProcessMonitor(),
        topologyMonitor: any AudioTopologyMonitoring = HALAudioTopologyMonitor(), outputDevices: any AudioOutputDeviceManaging = HALAudioOutputDeviceManager(),
        settingsStore: any MixerSettingsStoring = UserDefaultsMixerSettingsStore(), sceneStore: any MixerSceneStoring = UserDefaultsMixerSceneStore(),
        startsMonitoring: Bool = true, restoresStoredChannels: Bool = true, pluginDefaults: UserDefaults = .standard, registersDefaultPlugins: Bool = true,
        audioGraph: any AudioGraphControlling = SharedAudioGraph(), recoveryBackoff: @escaping @Sendable (Int) -> Duration = AppModel.defaultRecoveryBackoff
    ) {
        self.discovery = discovery; self.processMonitor = processMonitor; self.topologyMonitor = topologyMonitor
        self.outputDevices = outputDevices; self.settingsStore = settingsStore; self.sceneStore = sceneStore
        self.startsMonitoring = startsMonitoring; self.restoresStoredChannels = restoresStoredChannels
        self.audioGraph = audioGraph; self.recoveryBackoff = recoveryBackoff

        let bus = PluginEventBus(), scheduler = PluginScheduler()
        self.pluginEventBus = bus; self.pluginScheduler = scheduler
        let registry = PluginRegistry(eventBus: bus, scheduler: scheduler, userDefaults: pluginDefaults)
        self.pluginRegistry = registry
        let updater = AppUpdateManager(userDefaults: pluginDefaults)
        self.updateManager = updater
        storedSettings = settingsStore.load(); scenes = sceneStore.load()
        pluginRegistry.setVisualRefreshCoordinator(visualRefreshCoordinator)
        visualRefreshCoordinator.onSuspensionChanged = { [weak self] in self?.pluginRegistry.notifyInteractionSuspensionChanged($0) }
        updateBadgeSubscription = updater.objectWillChange.sink { [weak updater, weak registry] _ in
            Task { @MainActor in
                registry?.setAvailableUpdateTag(updater?.availableUpdateTag)
            }
        }
        registry.setAvailableUpdateTag(updater.availableUpdateTag)
        duckEventSubscription = bus.subscribe { [weak self] event in
            if case let .audioDuckRequested(duration) = event { self?.duckActiveChannelsTemporarily(duration: duration) }
        }
        refresh()
        if registersDefaultPlugins { pluginRegistry.register(AudioMixerPlugin(model: self)) }
        if startsMonitoring { startMonitoring(); updateWatchdogTimer() }
    }

    var hasRunningOutput: Bool { channels.contains(where: \.isRunningOutput) }
    var runningOutputCount: Int { channels.count(where: \.isRunningOutput) }
    var activeChannelCount: Int { controls.values.count(where: { $0.health == .active }) }
    var hasControlledChannels: Bool {
        !activeChannels.isEmpty || !pendingStarts.isEmpty || !rebuildTasks.isEmpty || !queuedActivations.isEmpty
            || recoveryStates.values.contains(where: { $0.backoffTask != nil })
    }

    var visibleChannels: [AppChannelSnapshot] {
        let now = Date()
        return channels.filter { ch in
            let s = storedSettings[ch.id]; guard s?.isIgnored != true else { return false }
            return ch.isRunningOutput || s?.isEnabled == true || s?.isFavorite == true || s?.lastUsedAt.map { now.timeIntervalSince($0) < 600 } == true || controls[ch.id]?.health.isControlled == true || controls[ch.id]?.health.isFailed == true
        }.sorted { l, r in
            let lf = storedSettings[l.id]?.isFavorite == true, rf = storedSettings[r.id]?.isFavorite == true
            if lf != rf { return lf }; if l.isRunningOutput != r.isRunningOutput { return l.isRunningOutput }
            let cmp = l.displayName.localizedCaseInsensitiveCompare(r.displayName)
            return cmp != .orderedSame ? cmp == .orderedAscending : l.id < r.id
        }
    }

    var ignoredChannels: [AppChannelSnapshot] {
        channels.filter { storedSettings[$0.id]?.isIgnored == true }.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    func control(for channel: AppChannelSnapshot) -> MixerChannelControl { controls[channel.id] ?? storedControlFallback(for: channel.id) }
    func isFavorite(_ channel: AppChannelSnapshot) -> Bool { storedSettings[channel.id]?.isFavorite == true }

    func toggleFavorite(_ channel: AppChannelSnapshot) {
        var s = storedSettings[channel.id] ?? .native; s.isFavorite.toggle(); s.isIgnored = false; s.lastUsedAt = Date()
        storedSettings[channel.id] = s; saveSettingsImmediately(); objectWillChange.send()
    }

    func ignore(_ channel: AppChannelSnapshot) {
        clearChannelRuntimeState(channel.id, cancelRebuildTask: true); stopChannel(channel.id, gracefully: true, updateControl: false)
        var s = storedSettings[channel.id] ?? .native; s.isIgnored = true; s.isFavorite = false; s.isEnabled = false
        storedSettings[channel.id] = s; controls[channel.id] = .native; saveSettingsImmediately()
    }

    func unignore(_ channel: AppChannelSnapshot) {
        var s = storedSettings[channel.id] ?? .native; s.isIgnored = false; s.lastUsedAt = Date()
        storedSettings[channel.id] = s; saveSettingsImmediately(); objectWillChange.send()
    }

    func selectOutputDevice(_ uid: String) {
        guard uid != outputDeviceUID else { errorMessage = nil; return }
        let status = outputDevices.select(uid: uid)
        guard status == noErr else {
            errorMessage = "无法切换输出设备（OSStatus \(status)）。"
            Diagnostics.recovery.error("Failed to select output device \(uid, privacy: .public): \(status, privacy: .public)"); return
        }
        updateOutputDevices()
        if hasControlledChannels { scheduleTopologyRebuild(reason: "output device changed") }
        errorMessage = nil
        Diagnostics.recovery.notice("Selected output device \(uid, privacy: .public)")
    }

    func openAudioCaptureSettings() { if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(u) } }

    func saveCurrentScene() {
        let ctrls = Dictionary(visibleChannels.map { ch -> (String, StoredDeviceControl) in
            let c = control(for: ch)
            return (ch.id, StoredDeviceControl(volume: preDuckVolumes[ch.id] ?? c.volume, isMuted: preSoloStates[ch.id]?.isMuted ?? c.isMuted))
        }, uniquingKeysWith: { _, latest in latest })
        guard !ctrls.isEmpty else { return }
        let existing = Set(scenes.map(\.name)); var idx = 1; while existing.contains("场景 \(idx)") { idx += 1 }
        scenes.append(MixerScene(name: "场景 \(idx)", channelControls: ctrls)); sceneStore.save(scenes)
    }

    func applyScene(_ scene: MixerScene) {
        clearSolo(); cancelTemporaryDuck(restoreVolumes: false)
        let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        for (cid, raw) in scene.channelControls {
            let sc = raw.normalized; let needsTap = Self.requiresTap(volume: sc.volume, isMuted: sc.isMuted)
            var s = storedSettings[cid] ?? .native
            s.volume = sc.volume; s.isMuted = sc.isMuted; s.isEnabled = needsTap; s.isIgnored = false; s.lastUsedAt = Date()
            if let outputDeviceUID { s.deviceControls[outputDeviceUID] = sc }
            storedSettings[cid] = s
            guard let ch = byID[cid] else { continue }
            var next = control(for: ch); next.volume = sc.volume; next.isMuted = sc.isMuted
            if !needsTap {
                releaseToNative(channelID: cid, volume: sc.volume, isMuted: sc.isMuted)
            } else {
                controls[cid] = next; suspendedAutoRestoreIDs.remove(cid); recoveryStates[cid]?.reset()
                if activeChannels[cid] != nil { audioGraph.setControlSynchronously(channelID: cid, volume: next.volume, muted: next.isMuted) }
                else if ch.isRunningOutput { activate(ch) }
            }
        }
        saveSettingsImmediately()
    }

    func deleteScene(_ scene: MixerScene) { scenes.removeAll { $0.id == scene.id }; sceneStore.save(scenes) }
    func canRetry(_ channel: AppChannelSnapshot) -> Bool {
        pendingStarts[channel.id] == nil && rebuildTasks[channel.id] == nil && recoveryStates[channel.id]?.backoffTask == nil
    }

    func metricsSnapshotsSynchronously(forChannelIDs ids: Set<String>) -> [String: AudioChannelMetricsSnapshot] {
        let active = ids.filter { activeChannels[$0] != nil }; return active.isEmpty ? [:] : audioGraph.metricsSnapshotsSynchronously(channelIDs: Array(active))
    }

    func combinedOutputLevelSynchronously() -> Float {
        let ids = activeChannels.keys.filter { controls[$0]?.isMuted != true }; guard !ids.isEmpty else { return 0 }
        return min(max(audioGraph.metricsSnapshotsSynchronously(channelIDs: Array(ids)).values.reduce(Float.zero) { max($0, max($1.meterInputPeak, $1.meterOutputRMS)) }, 0), 1)
    }

    func metricsSnapshot(for channel: AppChannelSnapshot) async -> AudioChannelMetricsSnapshot? { await metricsSnapshot(forChannelID: channel.id) }
    func metricsSnapshot(forChannelID id: String) async -> AudioChannelMetricsSnapshot? { activeChannels[id] != nil ? audioGraph.metricsSnapshotSynchronously(channelID: id) : nil }
    func metricsSnapshots(forChannelIDs ids: Set<String>) async -> [String: AudioChannelMetricsSnapshot] { metricsSnapshotsSynchronously(forChannelIDs: ids) }
    func combinedOutputLevel() async -> Float { combinedOutputLevelSynchronously() }

    func refresh() { refresh(reconcile: true) }

    private func refresh(reconcile: Bool) {
        do {
            let processes = try discovery.discoverProcesses(), projected = AppChannelProjector.project(processes)
            runningProcessObjectIDsByChannel = Self.runningObjectIDsByChannel(from: processes)
            if channels != projected { channels = projected }
            updateOutputDevices(); updateRecentUsage(for: projected); initializeControls(for: projected)
            if reconcile, restoresStoredChannels { reconcileActiveChannels(with: projected) }
            lastUpdatedAt = Date(); errorMessage = nil
            Diagnostics.discovery.info("Refreshed process list: \(processes.count, privacy: .public) processes, \(self.channels.count, privacy: .public) logical apps")
        } catch {
            errorMessage = error.localizedDescription
            Diagnostics.discovery.error("Process discovery failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setVolume(_ volume: Float, for channel: AppChannelSnapshot) {
        guard volume.isFinite else { return }
        let clamped = min(max(volume, 0), 1); var next = control(for: channel); next.volume = clamped
        if clamped > 0, next.isMuted {
            next.isMuted = false; if preSoloStates[channel.id] != nil { preSoloStates[channel.id] = PreSoloChannelState(volume: clamped, isMuted: false) }
        }
        preDuckVolumes.removeValue(forKey: channel.id); applyControlOrActivate(next, for: channel)
    }

    func beginVolumeInteraction(for channel: AppChannelSnapshot) {
        let had = interactionRefreshGate.hasActiveInteractions; interactionRefreshGate.begin(channelID: channel.id)
        if !had { visualRefreshCoordinator.suspend(.nativeControlTracking) }
        MixerPerformanceTrace.nativeControlTracking(channelID: channel.id, isTracking: true)
        if processRefreshTask != nil { processRefreshTask?.cancel(); processRefreshTask = nil; interactionRefreshGate.deferProcessRefresh() }
        if topologyRebuildTask != nil { topologyRebuildTask?.cancel(); topologyRebuildTask = nil; interactionRefreshGate.deferTopologyRefresh() }
    }

    func volumeInteractionEnded(for channel: AppChannelSnapshot) {
        let deferred = interactionRefreshGate.end(channelID: channel.id)
        if !interactionRefreshGate.hasActiveInteractions { visualRefreshCoordinator.resume(.nativeControlTracking) }
        MixerPerformanceTrace.nativeControlTracking(channelID: channel.id, isTracking: false)

        let current = control(for: channel)
        if !Self.requiresTap(volume: current.volume, isMuted: current.isMuted) {
            releaseToNative(channelID: channel.id, volume: current.volume, isMuted: current.isMuted)
            persist(current, enabled: false, for: channel.id)
        }
        if storedSettings[channel.id] != nil { saveSettingsImmediately() }
        switch deferred { case .none: break; case .process: scheduleProcessRefresh(); case .topology: scheduleTopologyRebuild() }
    }

    func toggleMute(for channel: AppChannelSnapshot) {
        var next = control(for: channel); next.isMuted.toggle()
        if preSoloStates[channel.id] != nil { preSoloStates[channel.id] = PreSoloChannelState(volume: preDuckVolumes[channel.id] ?? next.volume, isMuted: next.isMuted) }
        applyControlOrActivate(next, for: channel)
    }

    func toggleSolo(for channel: AppChannelSnapshot) {
        if soloedChannelID == channel.id { clearSolo(); return }
        if soloedChannelID != nil { restorePreSoloStates() }
        let targetID = channel.id
        var ids = Set(controls.keys); ids.formUnion(channels.map(\.id)); ids.formUnion(activeChannels.keys); ids.formUnion(pendingStarts.keys)
        var captured: [String: PreSoloChannelState] = [:]
        for id in ids where id == targetID || isControlledChannel(id) {
            let cur = controls[id] ?? storedControlFallback(for: id); captured[id] = PreSoloChannelState(volume: cur.volume, isMuted: cur.isMuted)
        }
        preSoloStates = captured; soloedChannelID = targetID
        var target = controls[targetID] ?? storedControlFallback(for: targetID)
        if target.isMuted { target.isMuted = false; syncControl(id: targetID, control: target) }
        for id in captured.keys where id != targetID {
            var other = controls[id] ?? storedControlFallback(for: id); other.isMuted = true; syncControl(id: id, control: other)
        }
    }

    func clearSolo() { if soloedChannelID != nil || !preSoloStates.isEmpty { restorePreSoloStates() } }

    func duckActiveChannelsTemporarily(duration: TimeInterval) {
        guard duration > 0 else { return }
        let clamped = min(max(duration, 0.05), 30.0)
        if !isDucking {
            var ids = Set(controls.keys); ids.formUnion(activeChannels.keys); ids.formUnion(pendingStarts.keys); ids.formUnion(storedSettings.keys)
            var captured: [String: Float] = [:]
            for id in ids where isControlledChannel(id) {
                let cur = controls[id] ?? storedControlFallback(for: id); captured[id] = cur.volume
                var ducked = cur; ducked.volume = cur.volume * Self.duckAttenuationFactor; syncControl(id: id, control: ducked)
            }
            guard !captured.isEmpty else { return }; preDuckVolumes = captured; isDucking = true
        }
        duckRestoreTask?.cancel(); let ms = Int64(ceil(clamped * 1_000))
        duckRestoreTask = Task { @MainActor [weak self] in do { try await Task.sleep(for: .milliseconds(ms)) } catch { return }; self?.restoreDuckedVolumes() }
    }

    func retry(_ channel: AppChannelSnapshot) {
        guard canRetry(channel) else { return }
        let cur = control(for: channel)
        guard Self.requiresTap(volume: cur.volume, isMuted: cur.isMuted) else {
            releaseToNative(channelID: channel.id, volume: cur.volume, isMuted: cur.isMuted)
            persist(cur, enabled: false, for: channel.id)
            return
        }
        stopChannel(channel.id, gracefully: false, updateControl: false)
        suspendedAutoRestoreIDs.remove(channel.id)
        recoveryStates[channel.id]?.reset()
        if var s = storedSettings[channel.id] { s.isEnabled = true; storedSettings[channel.id] = s; saveSettingsImmediately() }
        activate(channel)
    }

    func restoreNative(_ channel: AppChannelSnapshot) {
        clearChannelRuntimeState(channel.id, cancelRebuildTask: true); stopChannel(channel.id, gracefully: true, updateControl: false)
        recoveryStates[channel.id]?.reset()
        controls[channel.id] = .native; resetStoredSettingToNative(for: channel.id); saveSettingsImmediately()
    }

    func restoreAllNative() {
        cancelTemporaryDuck(restoreVolumes: false); soloedChannelID = nil; preSoloStates.removeAll(); queuedActivations.removeAll()
        for id in Array(pendingStarts.keys) { cancelPendingStart(id, restoreNative: true) }
        for id in Array(rebuildTasks.keys) { cancelRebuild(id) }
        for state in recoveryStates.values { state.reset() }
        for id in Array(activeChannels.keys) { stopChannel(id, gracefully: true, updateControl: false) }
        for id in storedSettings.keys { resetStoredSettingToNative(for: id) }
        for ch in channels { controls[ch.id] = .native }
        saveSettingsImmediately(); Diagnostics.recovery.notice("Restored all channels to native audio")
    }

    func stopAllAudioPreservingPreferences() {
        cancelTemporaryDuck(restoreVolumes: true); clearSolo(); queuedActivations.removeAll()
        processRefreshTask?.cancel(); processRefreshTask = nil; topologyRebuildTask?.cancel(); topologyRebuildTask = nil; topologyRebuildGeneration &+= 1
        saveSettingsImmediately()
        for id in Array(pendingStarts.keys) { cancelPendingStart(id, restoreNative: true) }
        for id in Array(rebuildTasks.keys) { cancelRebuild(id) }
        for state in recoveryStates.values { state.reset() }
        activeChannels.removeAll(); stoppingChannels.removeAll(); updateWatchdogTimer(); audioGraph.stopImmediatelySynchronously()
        Diagnostics.recovery.notice("Stopped all audio channels while preserving mixer preferences")
    }

    func diagnosticsReport() -> String {
        (["Voice Contro1 diagnostics", "generated=\(Date().ISO8601Format())", "outputDevice=\(outputDeviceName)", "activeChannels=\(activeChannels.count)", "pendingStarts=\(pendingStarts.count)", "visibleProcesses=\(channels.count)", "---"]
         + channels.map { ch in let c = control(for: ch); return "\(ch.displayName) | \(ch.bundleID ?? ch.id) | \(ch.isRunningOutput ? "output=running" : "output=idle") | volume=\(Int(c.volume * 100)) | muted=\(c.isMuted) | health=\(c.health.diagnosticLabel)" }).joined(separator: "\n")
    }

    func pollHealthTickForTesting() {
        pollHealth()
    }

    private func applyControlOrActivate(_ next: MixerChannelControl, for channel: AppChannelSnapshot) {
        let needsTap = Self.requiresTap(volume: next.volume, isMuted: next.isMuted)
        let isInteracting = interactionRefreshGate.isInteracting(channelID: channel.id)
        controls[channel.id] = next
        persist(next, enabled: needsTap, for: channel.id)

        if needsTap {
            suspendedAutoRestoreIDs.remove(channel.id)
            recoveryStates[channel.id]?.reset()
            if activeChannels[channel.id] != nil {
                audioGraph.setControlSynchronously(channelID: channel.id, volume: next.volume, muted: next.isMuted)
            } else {
                activate(channel)
            }
            return
        }

        if isInteracting {
            if activeChannels[channel.id] != nil {
                audioGraph.setControlSynchronously(channelID: channel.id, volume: 1.0, muted: false)
            }
            return
        }

        releaseToNative(channelID: channel.id, volume: next.volume, isMuted: next.isMuted)
    }

    private func releaseToNative(channelID: String, volume: Float, isMuted: Bool) {
        clearChannelRuntimeState(channelID, cancelRebuildTask: true, preserveTransientModifiers: true)
        stopChannel(channelID, gracefully: true, updateControl: false)
        controls[channelID] = MixerChannelControl(volume: volume, isMuted: isMuted, peak: 0, health: .native)
    }

    private func syncControl(id: String, control next: MixerChannelControl) {
        controls[id] = next
        if activeChannels[id] != nil { audioGraph.setControlSynchronously(channelID: id, volume: next.volume, muted: next.isMuted) }
    }

    private func initializeControls(for channels: [AppChannelSnapshot]) { for ch in channels where controls[ch.id] == nil { controls[ch.id] = storedControlFallback(for: ch.id) } }

    private func reconcileActiveChannels(with channels: [AppChannelSnapshot]) {
        let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        for cid in Array(activeChannels.keys) {
            guard let cur = byID[cid] else { stopChannel(cid, gracefully: true, updateControl: true); continue }
            let curCtrl = control(for: cur)
            if !Self.requiresTap(volume: curCtrl.volume, isMuted: curCtrl.isMuted),
               !interactionRefreshGate.isInteracting(channelID: cid),
               preDuckVolumes[cid] == nil,
               preSoloStates[cid] == nil {
                releaseToNative(channelID: cid, volume: curCtrl.volume, isMuted: curCtrl.isMuted)
                persist(curCtrl, enabled: false, for: cid)
                continue
            }
            guard let active = activeChannels[cid], active.processObjectIDs != cur.processObjectIDs else { continue }
            let runningIDs = runningProcessObjectIDsByChannel[cid] ?? []
            if !cur.isRunningOutput {
                if active.processObjectIDs.isDisjoint(with: cur.processObjectIDs) {
                    stopChannel(cid, gracefully: false, updateControl: true)
                }
                continue
            }
            let uncoveredRunning = !runningIDs.isEmpty && !runningIDs.isSubset(of: active.processObjectIDs)
            let tappedExited = active.processObjectIDs.isDisjoint(with: cur.processObjectIDs)
            if uncoveredRunning || tappedExited {
                rebuild(cur, reason: "audio process set changed", recoveryAttempts: active.recoveryAttempts + 1)
            }
        }

        for ch in channels {
            let curCtrl = control(for: ch)
            let needsTap = Self.requiresTap(volume: curCtrl.volume, isMuted: curCtrl.isMuted)
            if storedSettings[ch.id]?.isEnabled == true && !needsTap {
                var updated = storedSettings[ch.id] ?? .native
                updated.isEnabled = false
                storedSettings[ch.id] = updated
                scheduleSettingsSave()
                if controls[ch.id]?.health.isControlled == true && !interactionRefreshGate.isInteracting(channelID: ch.id) {
                    controls[ch.id]?.health = .native
                    controls[ch.id]?.peak = 0
                }
                continue
            }
            guard activeChannels[ch.id] == nil,
                  pendingStarts[ch.id] == nil,
                  rebuildTasks[ch.id] == nil,
                  stoppingChannels[ch.id] == nil,
                  recoveryStates[ch.id]?.backoffTask == nil,
                  !suspendedAutoRestoreIDs.contains(ch.id),
                  storedSettings[ch.id]?.isEnabled == true,
                  storedSettings[ch.id]?.isIgnored != true,
                  ch.isRunningOutput,
                  needsTap else { continue }
            activate(ch, isAutoRestore: true)
        }
    }

    private func activate(_ channel: AppChannelSnapshot, recoveryAttempts: Int = 0, isAutoRestore: Bool = false) {
        guard !channel.processObjectIDs.isEmpty else { return }
        var initial = control(for: channel)
        guard Self.requiresTap(volume: initial.volume, isMuted: initial.isMuted) else {
            initial.health = .native; initial.peak = 0; controls[channel.id] = initial
            return
        }
        if stoppingChannels[channel.id] != nil {
            initial.health = .starting; initial.peak = 0; controls[channel.id] = initial
            queuedActivations[channel.id] = QueuedChannelActivation(channel: channel, recoveryAttempts: recoveryAttempts, isAutoRestore: isAutoRestore)
            return
        }
        guard activeChannels[channel.id] == nil, pendingStarts[channel.id] == nil, rebuildTasks[channel.id] == nil else { return }
        initial.health = .starting; initial.peak = 0; controls[channel.id] = initial
        let pending = PendingChannelStart(recoveryAttempts: recoveryAttempts, isAutoRestore: isAutoRestore)
        pendingStarts[channel.id] = pending
        pending.startTask = Task { [weak self, pending] in
            guard let self else { return }
            do {
                try await self.audioGraph.addChannel(channelID: channel.id, processObjectIDs: channel.processObjectIDs, volume: initial.volume, muted: initial.isMuted)
                if Task.isCancelled || pending.cancelled {
                    await self.audioGraph.removeChannel(channelID: channel.id, gracefully: false)
                    self.finishCancelledStart(channelID: channel.id, token: pending.token)
                    return
                }
                await self.finishSuccessfulStart(channel: channel, token: pending.token, recoveryAttempts: recoveryAttempts)
            } catch {
                await self.audioGraph.removeChannel(channelID: channel.id, gracefully: false)
                self.finishFailedStart(channelID: channel.id, token: pending.token, message: error.localizedDescription)
            }
        }
        pending.timeoutTask = Task { [weak self, pending] in do { try await Task.sleep(for: Self.channelStartTimeout) } catch { return }; self?.markStartTimedOut(channelID: channel.id, token: pending.token) }
    }

    private func finishSuccessfulStart(channel: AppChannelSnapshot, token: UUID, recoveryAttempts: Int) async {
        guard let pending = pendingStarts[channel.id], pending.token == token else { await audioGraph.removeChannel(channelID: channel.id, gracefully: false); return }
        pending.timeoutTask?.cancel()
        if pending.timedOut || pending.cancelled { pending.startTask?.cancel(); await audioGraph.removeChannel(channelID: channel.id, gracefully: false); finishCancelledStart(channelID: channel.id, token: token); return }
        var latest = control(for: channel)
        guard Self.requiresTap(volume: latest.volume, isMuted: latest.isMuted) || interactionRefreshGate.isInteracting(channelID: channel.id) else {
            pendingStarts.removeValue(forKey: channel.id)
            await audioGraph.removeChannel(channelID: channel.id, gracefully: false)
            latest.health = .native; latest.peak = 0; controls[channel.id] = latest
            return
        }
        audioGraph.setControlSynchronously(channelID: channel.id, volume: latest.volume, muted: latest.isMuted)
        pendingStarts.removeValue(forKey: channel.id)
        activeChannels[channel.id] = ActiveChannel(processObjectIDs: channel.processObjectIDs, recoveryAttempts: recoveryAttempts)
        latest.health = .active; controls[channel.id] = latest; suspendedAutoRestoreIDs.remove(channel.id); persist(latest, enabled: true, for: channel.id); updateWatchdogTimer()
        Diagnostics.engine.notice("Started audio channel: \(channel.id, privacy: .public)")
    }

    private func finishFailedStart(channelID: String, token: UUID, message: String) {
        if let stop = stoppingChannels[channelID], stop.token == token {
            finishStop(channelID: channelID, token: token)
            return
        }
        guard let p = pendingStarts[channelID], p.token == token else { return }
        p.timeoutTask?.cancel(); pendingStarts.removeValue(forKey: channelID)
        guard !p.cancelled else { return }
        if p.recoveryAttempts > 0 || p.isAutoRestore {
            tripRecoveryCircuitBreaker(for: channelID, reason: message)
            return
        }
        var next = controls[channelID] ?? .native; next.peak = 0
        next.health = p.timedOut ? .failed("启动超时，已恢复原声，可重试。") : .failed(message)
        controls[channelID] = next; disableAutoRestore(for: channelID)
        Diagnostics.engine.error("Failed to start audio channel \(channelID, privacy: .public): \(message, privacy: .public)")
    }

    private func finishCancelledStart(channelID: String, token: UUID) {
        if let stop = stoppingChannels[channelID], stop.token == token {
            finishStop(channelID: channelID, token: token)
            return
        }
        guard let p = pendingStarts[channelID], p.token == token else { return }
        p.timeoutTask?.cancel(); pendingStarts.removeValue(forKey: channelID)
        guard p.timedOut, !p.cancelled else { return }
        if p.recoveryAttempts > 0 || p.isAutoRestore {
            tripRecoveryCircuitBreaker(for: channelID, reason: "start timed out")
            return
        }
        var next = controls[channelID] ?? .native; next.health = .failed("启动超时，已恢复原声，可重试。"); next.peak = 0; controls[channelID] = next
        Diagnostics.recovery.notice("Late audio channel start cleaned up: \(channelID, privacy: .public)")
    }

    private func markStartTimedOut(channelID: String, token: UUID) {
        guard let p = pendingStarts[channelID], p.token == token else { return }
        p.timedOut = true; p.startTask?.cancel()
        if p.recoveryAttempts > 0 || p.isAutoRestore {
            tripRecoveryCircuitBreaker(for: channelID, reason: "Audio channel start timed out")
            return
        }
        var next = controls[channelID] ?? .native
        next.health = .failed("启动超时，正在后台安全清理；原声保持不变。"); next.peak = 0; controls[channelID] = next; disableAutoRestore(for: channelID)
        Diagnostics.recovery.fault("Audio channel start timed out; cleanup queued: \(channelID, privacy: .public)")
    }

    private func cancelPendingStart(_ cid: String, restoreNative: Bool) {
        guard let p = pendingStarts.removeValue(forKey: cid) else { return }
        p.cancelled = true; p.startTask?.cancel(); p.timeoutTask?.cancel()
        if stoppingChannels[cid] == nil {
            stoppingChannels[cid] = PendingChannelStop(token: p.token)
        }
        if restoreNative { controls[cid] = .native }
    }

    private func rebuild(_ channel: AppChannelSnapshot, reason: String, recoveryAttempts: Int = 1) {
        let curCtrl = control(for: channel)
        guard Self.requiresTap(volume: curCtrl.volume, isMuted: curCtrl.isMuted) else {
            releaseToNative(channelID: channel.id, volume: curCtrl.volume, isMuted: curCtrl.isMuted)
            persist(curCtrl, enabled: false, for: channel.id)
            return
        }
        guard pendingStarts[channel.id] == nil, rebuildTasks[channel.id] == nil, recoveryStates[channel.id]?.backoffTask == nil else { return }
        let state = recoveryState(for: channel.id)
        let rebuildCount = state.recordRebuildAttempt(at: clock.now, window: Self.recoveryWindow)
        guard recoveryAttempts <= Self.maxRecoveryAttempts, rebuildCount <= Self.maxRebuildsInWindow else {
            tripRecoveryCircuitBreaker(for: channel.id, reason: "\(reason) (attempts=\(recoveryAttempts), windowCount=\(rebuildCount))")
            return
        }
        guard activeChannels.removeValue(forKey: channel.id) != nil else {
            activate(channel, recoveryAttempts: recoveryAttempts, isAutoRestore: true)
            return
        }
        updateWatchdogTimer(); var next = curCtrl; next.health = .recovering; next.peak = 0; controls[channel.id] = next
        Diagnostics.recovery.notice("Rebuilding channel \(channel.id, privacy: .public) (attempt \(recoveryAttempts, privacy: .public)): \(reason, privacy: .public)")
        let backoff = recoveryBackoff(recoveryAttempts)
        rebuildTasks[channel.id] = Task { [weak self] in
            guard let self else { return }
            await self.audioGraph.removeChannel(channelID: channel.id, gracefully: false)
            if backoff > .zero {
                do { try await Task.sleep(for: backoff) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self.rebuildTasks.removeValue(forKey: channel.id)
            guard let latest = self.channels.first(where: { $0.id == channel.id }),
                  latest.isRunningOutput,
                  !self.suspendedAutoRestoreIDs.contains(channel.id),
                  Self.requiresTap(volume: self.control(for: latest).volume, isMuted: self.control(for: latest).isMuted) else {
                var settled = self.controls[channel.id] ?? .native
                settled.health = .native; settled.peak = 0; self.controls[channel.id] = settled
                return
            }
            self.activate(latest, recoveryAttempts: recoveryAttempts, isAutoRestore: true)
        }
    }

    private func cancelRebuild(_ cid: String) {
        rebuildTasks.removeValue(forKey: cid)?.cancel()
        recoveryStates[cid]?.backoffTask?.cancel()
        recoveryStates[cid]?.backoffTask = nil
    }

    private func rebuildAllSynchronouslyQueued(reason: String) {
        var targetAttempts: [String: Int] = [:]
        for (cid, active) in activeChannels {
            targetAttempts[cid] = active.recoveryAttempts + 1
        }
        for (cid, pending) in pendingStarts where !pending.cancelled {
            targetAttempts[cid] = max(targetAttempts[cid] ?? 0, pending.recoveryAttempts + 1)
        }
        guard !targetAttempts.isEmpty else { return }

        var survivingTargets: [String: Int] = [:]
        var trippedTargets: [String] = []
        let now = clock.now
        for (cid, nextAttempt) in targetAttempts {
            let curCtrl = controls[cid] ?? storedControlFallback(for: cid)
            guard Self.requiresTap(volume: curCtrl.volume, isMuted: curCtrl.isMuted) else {
                releaseToNative(channelID: cid, volume: curCtrl.volume, isMuted: curCtrl.isMuted)
                persist(curCtrl, enabled: false, for: cid)
                continue
            }
            let state = recoveryState(for: cid)
            let rebuildCount = state.recordRebuildAttempt(at: now, window: Self.recoveryWindow)
            if nextAttempt > Self.maxRecoveryAttempts || rebuildCount > Self.maxRebuildsInWindow {
                trippedTargets.append(cid)
            } else {
                cancelPendingStart(cid, restoreNative: false); cancelRebuild(cid); activeChannels.removeValue(forKey: cid)
                var next = curCtrl; next.health = .recovering; next.peak = 0; controls[cid] = next
                survivingTargets[cid] = nextAttempt
            }
        }
        for cid in trippedTargets {
            tripRecoveryCircuitBreaker(for: cid, reason: reason)
        }
        updateWatchdogTimer()
        guard !survivingTargets.isEmpty else { return }
        let maxAttempt = survivingTargets.values.max() ?? 1
        let backoff = maxAttempt > 1 ? recoveryBackoff(maxAttempt) : .zero
        Diagnostics.recovery.notice("Rebuilding \(survivingTargets.count, privacy: .public) channels: \(reason, privacy: .public)")
        topologyRebuildGeneration &+= 1; let gen = topologyRebuildGeneration
        topologyRebuildTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.audioGraph.stopAllChannels()
            if backoff > .zero {
                do { try await Task.sleep(for: backoff) } catch { return }
            }
            guard !Task.isCancelled, self.topologyRebuildGeneration == gen else { return }
            self.refresh(reconcile: false)
            let byID = Dictionary(self.channels.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            for (cid, attempt) in survivingTargets {
                guard let ch = byID[cid],
                      ch.isRunningOutput,
                      !self.suspendedAutoRestoreIDs.contains(cid),
                      Self.requiresTap(volume: self.control(for: ch).volume, isMuted: self.control(for: ch).isMuted) else {
                    var settled = self.controls[cid] ?? .native
                    settled.health = .native; settled.peak = 0; self.controls[cid] = settled
                    continue
                }
                self.activate(ch, recoveryAttempts: attempt, isAutoRestore: true)
            }
            if self.restoresStoredChannels {
                self.reconcileActiveChannels(with: self.channels)
            }
        }
    }

    private func tripRecoveryCircuitBreaker(for cid: String, reason: String) {
        clearChannelRuntimeState(cid, cancelRebuildTask: true, preserveTransientModifiers: true)
        if activeChannels.removeValue(forKey: cid) != nil {
            updateWatchdogTimer()
            let stop = PendingChannelStop(); stoppingChannels[cid] = stop
            stop.task = Task { [weak self, stop] in
                guard let self else { return }
                await self.audioGraph.removeChannel(channelID: cid, gracefully: false)
                if !Task.isCancelled { self.finishStop(channelID: cid, token: stop.token) }
            }
        }
        disableAutoRestore(for: cid)
        recoveryStates[cid]?.reset()
        controls[cid] = .native
        resetStoredSettingToNative(for: cid)
        saveSettingsImmediately()
        Diagnostics.recovery.fault("Circuit breaker restored native audio for \(cid, privacy: .public): \(reason, privacy: .public)")
    }

    private func stopChannel(_ cid: String, gracefully: Bool, updateControl: Bool) {
        if activeChannels.removeValue(forKey: cid) != nil {
            updateWatchdogTimer()
            let stop = PendingChannelStop(); stoppingChannels[cid] = stop
            stop.task = Task { [weak self, stop] in guard let self else { return }; await self.audioGraph.removeChannel(channelID: cid, gracefully: gracefully); if !Task.isCancelled { self.finishStop(channelID: cid, token: stop.token) } }
        }
        if updateControl {
            var next = controls[cid] ?? .native
            next.health = .native; next.peak = 0; controls[cid] = next
        }
    }

    private func finishStop(channelID: String, token: UUID) {
        guard stoppingChannels[channelID]?.token == token else { return }; stoppingChannels.removeValue(forKey: channelID)
        if let q = queuedActivations.removeValue(forKey: channelID) { activate(q.channel, recoveryAttempts: q.recoveryAttempts, isAutoRestore: q.isAutoRestore) }
    }

    private func clearChannelRuntimeState(_ cid: String, cancelRebuildTask: Bool, preserveTransientModifiers: Bool = false) {
        if !preserveTransientModifiers {
            if soloedChannelID == cid { clearSolo() } else { preSoloStates.removeValue(forKey: cid) }
            preDuckVolumes.removeValue(forKey: cid)
        }
        queuedActivations.removeValue(forKey: cid)
        cancelPendingStart(cid, restoreNative: !preserveTransientModifiers)
        if cancelRebuildTask { cancelRebuild(cid) }
    }

    private func resetStoredSettingToNative(for cid: String) {
        var s = storedSettings[cid] ?? .native; s.volume = 1; s.isMuted = false; s.isEnabled = false
        if let outputDeviceUID { s.deviceControls[outputDeviceUID] = StoredDeviceControl(volume: 1, isMuted: false) }
        storedSettings[cid] = s
    }

    private func persist(_ control: MixerChannelControl, enabled: Bool, for cid: String) {
        let vol = preDuckVolumes[cid] ?? control.volume, muted = preSoloStates[cid]?.isMuted ?? control.isMuted
        var s = storedSettings[cid] ?? .native; s.volume = vol; s.isMuted = muted; s.isEnabled = enabled; s.isIgnored = false; s.lastUsedAt = Date()
        if let outputDeviceUID { s.deviceControls[outputDeviceUID] = StoredDeviceControl(volume: vol, isMuted: muted) }
        storedSettings[cid] = s; scheduleSettingsSave()
    }

    private func updateOutputDevices() {
        let prevUID = outputDeviceUID, cur = outputDevices.current()
        let nextName = cur?.name ?? "系统默认输出", nextUID = cur?.uid, nextKind = cur?.kind ?? .speaker, nextAvailable = outputDevices.available()
        if outputDeviceName != nextName { outputDeviceName = nextName }
        if outputDeviceUID != nextUID { outputDeviceUID = nextUID }
        if outputDeviceKind != nextKind { outputDeviceKind = nextKind }
        if availableOutputDevices != nextAvailable { availableOutputDevices = nextAvailable }
        guard prevUID != nil, prevUID != outputDeviceUID else { return }
        clearSolo(); cancelTemporaryDuck(restoreVolumes: false)
        for ch in channels {
            guard let s = storedSettings[ch.id] else { continue }; let dc = s.control(forDeviceUID: outputDeviceUID)
            var next = controls[ch.id] ?? .native; next.volume = dc.volume; next.isMuted = dc.isMuted
            if !Self.requiresTap(volume: dc.volume, isMuted: dc.isMuted) {
                releaseToNative(channelID: ch.id, volume: dc.volume, isMuted: dc.isMuted)
                var updated = s; updated.volume = dc.volume; updated.isMuted = dc.isMuted; updated.isEnabled = false
                storedSettings[ch.id] = updated; scheduleSettingsSave()
            } else {
                controls[ch.id] = next
            }
        }
    }

    private func isControlledChannel(_ cid: String) -> Bool {
        activeChannels[cid] != nil || pendingStarts[cid] != nil || rebuildTasks[cid] != nil || queuedActivations[cid] != nil
            || controls[cid]?.health.isControlled == true || storedSettings[cid]?.isEnabled == true
    }

    private func storedControlFallback(for cid: String) -> MixerChannelControl {
        let dc = (storedSettings[cid] ?? .native).control(forDeviceUID: outputDeviceUID)
        return MixerChannelControl(volume: dc.volume, isMuted: dc.isMuted, peak: 0, health: .native)
    }

    private func restorePreSoloStates() {
        let snap = preSoloStates; preSoloStates.removeAll(); soloedChannelID = nil
        for (id, saved) in snap {
            guard var cur = controls[id] else { continue }
            cur.isMuted = saved.isMuted
            if !Self.requiresTap(volume: cur.volume, isMuted: cur.isMuted),
               !interactionRefreshGate.isInteracting(channelID: id),
               preDuckVolumes[id] == nil {
                releaseToNative(channelID: id, volume: cur.volume, isMuted: cur.isMuted)
            } else {
                syncControl(id: id, control: cur)
            }
        }
    }

    private func restoreDuckedVolumes() {
        duckRestoreTask = nil; let snap = preDuckVolumes; preDuckVolumes.removeAll(); isDucking = false
        for (id, vol) in snap {
            guard var cur = controls[id] else { continue }
            cur.volume = vol
            if !Self.requiresTap(volume: cur.volume, isMuted: cur.isMuted),
               !interactionRefreshGate.isInteracting(channelID: id),
               soloedChannelID == nil {
                releaseToNative(channelID: id, volume: cur.volume, isMuted: cur.isMuted)
            } else {
                syncControl(id: id, control: cur)
            }
        }
    }

    private func cancelTemporaryDuck(restoreVolumes: Bool) {
        duckRestoreTask?.cancel(); duckRestoreTask = nil
        if restoreVolumes { restoreDuckedVolumes() } else { preDuckVolumes.removeAll(); isDucking = false }
    }

    private func updateRecentUsage(for channels: [AppChannelSnapshot]) {
        let now = Date(); var changed = false
        for ch in channels where ch.isRunningOutput {
            var s = storedSettings[ch.id] ?? .native
            if s.lastUsedAt.map({ now.timeIntervalSince($0) >= 60 }) ?? true { s.lastUsedAt = now; storedSettings[ch.id] = s; changed = true }
        }
        if changed { scheduleSettingsSave() }
    }

    private func scheduleSettingsSave() {
        settingsSaveTask?.cancel()
        settingsSaveTask = Task { [weak self] in try? await Task.sleep(for: .milliseconds(350)); guard !Task.isCancelled, let self else { return }; self.settingsSaveTask = nil; self.settingsStore.save(self.persistableSettings()) }
    }

    private func saveSettingsImmediately() { settingsSaveTask?.cancel(); settingsSaveTask = nil; settingsStore.save(persistableSettings()) }
    private func persistableSettings() -> [String: StoredMixerSetting] { storedSettings.filter { !$0.key.hasPrefix("pid:") } }
    private func disableAutoRestore(for cid: String) { suspendedAutoRestoreIDs.insert(cid) }

    private func recoveryState(for cid: String) -> ChannelRecoveryState {
        if let existing = recoveryStates[cid] { return existing }
        let created = ChannelRecoveryState()
        recoveryStates[cid] = created
        return created
    }

    private static func runningObjectIDsByChannel(from processes: [AudioProcessSnapshot]) -> [String: Set<UInt32>] {
        var map: [String: Set<UInt32>] = [:]
        for process in processes where process.isRunningOutput {
            let key = process.bundleID ?? "pid:\(process.processID)"
            map[key, default: []].insert(process.objectID)
        }
        return map
    }

    private func startMonitoring() {
        do { try processMonitor.start { [weak self] in Task { @MainActor in self?.scheduleProcessRefresh() } } } catch { Diagnostics.discovery.error("Process monitor unavailable: \(error.localizedDescription, privacy: .public)") }
        do { try topologyMonitor.start { [weak self] event in Task { @MainActor in self?.handleTopologyEvent(event) } } } catch { Diagnostics.recovery.error("Device monitor unavailable: \(error.localizedDescription, privacy: .public)") }
    }

    private func handleTopologyEvent(_ event: HALAudioTopologyMonitor.TopologyChangeKind) {
        switch event {
        case .availableDevicesChanged:
            if interactionRefreshGate.shouldRunProcessRefreshNow() {
                updateOutputDevices()
            }
        case .outputTopologyChanged:
            scheduleTopologyRebuild(reason: "output topology changed")
        case .serviceRestarted:
            scheduleTopologyRebuild(reason: "coreaudiod restarted")
        }
    }

    private func scheduleProcessRefresh() {
        guard interactionRefreshGate.shouldRunProcessRefreshNow() else { return }; processRefreshTask?.cancel()
        processRefreshTask = Task { [weak self] in try? await Task.sleep(for: .milliseconds(80)); guard !Task.isCancelled, let self else { return }; self.processRefreshTask = nil; if self.interactionRefreshGate.shouldRunProcessRefreshNow() { self.refresh() } }
    }

    private func scheduleTopologyRebuild(reason: String = "output topology changed") {
        guard interactionRefreshGate.shouldRunTopologyRefreshNow() else { return }; topologyRebuildTask?.cancel()
        topologyRebuildTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            self.topologyRebuildTask = nil
            guard self.interactionRefreshGate.shouldRunTopologyRefreshNow() else { return }
            if self.activeChannels.isEmpty && self.pendingStarts.isEmpty && self.rebuildTasks.isEmpty {
                self.refresh()
            } else {
                self.rebuildAllSynchronouslyQueued(reason: reason)
            }
        }
    }

    private func updateWatchdogTimer() {
        guard startsMonitoring, !activeChannels.isEmpty else { watchdogTimer?.invalidate(); watchdogTimer = nil; return }
        guard watchdogTimer?.isValid != true else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in guard let self else { timer.invalidate(); return }; MainActor.assumeIsolated { self.pollHealth() } }
        t.tolerance = 0.2; watchdogTimer = t
    }

    private func pollHealth() {
        guard !activeChannels.isEmpty else { updateWatchdogTimer(); return }
        let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let snapshots = audioGraph.metricsSnapshotsSynchronously(channelIDs: Array(activeChannels.keys))
        var trippedIDs: [String] = []
        var stalledChannels: [(AppChannelSnapshot, Int)] = []

        for (cid, active) in activeChannels {
            let m = snapshots[cid] ?? AudioChannelMetricsSnapshot()
            guard byID[cid]?.isRunningOutput == true else {
                active.stalledPollCount = 0; active.stablePollCount = 0; active.hasObservedInitialSample = false
                active.lastCallbackCount = m.callbackCount; active.lastValidFrameCount = m.validFrameCount; active.lastEmptyBufferCount = m.emptyBufferCount; continue
            }
            if !active.hasObservedInitialSample {
                active.hasObservedInitialSample = true
                active.lastCallbackCount = m.callbackCount; active.lastValidFrameCount = m.validFrameCount; active.lastEmptyBufferCount = m.emptyBufferCount
                continue
            }
            let cbAdv = m.callbackCount > active.lastCallbackCount
            active.lastCallbackCount = m.callbackCount; active.lastValidFrameCount = m.validFrameCount; active.lastEmptyBufferCount = m.emptyBufferCount
            if !cbAdv {
                active.stalledPollCount += 1; active.stablePollCount = 0
            } else {
                active.stalledPollCount = 0; active.stablePollCount += 1
                if active.stablePollCount >= 30 {
                    active.recoveryAttempts = 0
                    recoveryStates[cid]?.reset()
                }
            }
            guard active.stalledPollCount >= 3, let ch = byID[cid] else { continue }
            if active.recoveryAttempts >= Self.maxRecoveryAttempts {
                trippedIDs.append(cid)
            } else {
                stalledChannels.append((ch, active.recoveryAttempts + 1))
            }
        }

        for cid in trippedIDs {
            tripRecoveryCircuitBreaker(for: cid, reason: "IOProc heartbeat stalled repeatedly")
        }
        for (ch, nextAttempt) in stalledChannels {
            rebuild(ch, reason: "IOProc heartbeat stalled", recoveryAttempts: nextAttempt)
        }
    }
}

struct AudioChannelMetricsSnapshot: Sendable {
    var callbackCount: UInt64, lastCallbackHostTime: UInt64, invalidSampleCount: UInt64, validFrameCount: UInt64, emptyBufferCount: UInt64, lastValidHostTime: UInt64, meterUpdateCount: UInt64
    var inputPeak, outputPeak, inputRMS, outputRMS, meterInputPeak, meterOutputPeak, meterInputRMS, meterOutputRMS: Float

    init(
        callbackCount: UInt64 = 0, lastCallbackHostTime: UInt64 = 0, invalidSampleCount: UInt64 = 0, validFrameCount: UInt64 = 0,
        emptyBufferCount: UInt64 = 0, lastValidHostTime: UInt64 = 0, meterUpdateCount: UInt64 = 0,
        inputPeak: Float = 0, outputPeak: Float = 0, inputRMS: Float = 0, outputRMS: Float = 0,
        meterInputPeak: Float = 0, meterOutputPeak: Float = 0, meterInputRMS: Float = 0, meterOutputRMS: Float = 0
    ) {
        self.callbackCount = callbackCount; self.lastCallbackHostTime = lastCallbackHostTime; self.invalidSampleCount = invalidSampleCount
        self.validFrameCount = validFrameCount; self.emptyBufferCount = emptyBufferCount; self.lastValidHostTime = lastValidHostTime
        self.meterUpdateCount = meterUpdateCount; self.inputPeak = inputPeak; self.outputPeak = outputPeak; self.inputRMS = inputRMS
        self.outputRMS = outputRMS; self.meterInputPeak = meterInputPeak; self.meterOutputPeak = meterOutputPeak; self.meterInputRMS = meterInputRMS; self.meterOutputRMS = meterOutputRMS
    }

    init(_ r: NMAudioChannelMetricsSnapshot) {
        self.init(callbackCount: r.callbackCount, lastCallbackHostTime: r.lastCallbackHostTime, invalidSampleCount: r.invalidSampleCount, validFrameCount: r.validFrameCount, emptyBufferCount: r.emptyBufferCount, lastValidHostTime: r.lastValidHostTime, meterUpdateCount: r.meterUpdateCount, inputPeak: r.inputPeak, outputPeak: r.outputPeak, inputRMS: r.inputRMS, outputRMS: r.outputRMS, meterInputPeak: r.meterInputPeak, meterOutputPeak: r.meterOutputPeak, meterInputRMS: r.meterInputRMS, meterOutputRMS: r.meterOutputRMS)
    }
}

private final class SharedAudioGraph: AudioGraphControlling, @unchecked Sendable {
    private let lifecycleQueue = DispatchQueue(label: "com.cyleft.NotchMixer.audio-graph", qos: .userInitiated), engine = NMAudioGraphEngine()
    func addChannel(channelID: String, processObjectIDs: Set<UInt32>, volume: Float, muted: Bool) async throws {
        let sorted = processObjectIDs.sorted().map(NSNumber.init(value:))
        try await withCheckedThrowingContinuation { cont in
            lifecycleQueue.async { do { try self.engine.addChannel(channelID: channelID, processObjectIDs: sorted, volume: volume, muted: muted); cont.resume() } catch { cont.resume(throwing: error) } }
        }
    }
    func removeChannel(channelID: String, gracefully: Bool) async { await withCheckedContinuation { cont in lifecycleQueue.async { self.engine.removeChannel(channelID: channelID, gracefully: gracefully); cont.resume() } } }
    func stopAllChannels() async { await withCheckedContinuation { cont in lifecycleQueue.async { self.engine.stopImmediately(); cont.resume() } } }
    func stopImmediatelySynchronously() { lifecycleQueue.sync { engine.stopImmediately() } }
    func setControlSynchronously(channelID: String, volume: Float, muted: Bool) { engine.setControlSynchronously(volume: volume, muted: muted, channelID: channelID) }
    func metricsSnapshotSynchronously(channelID: String) -> AudioChannelMetricsSnapshot { var r = NMAudioChannelMetricsSnapshot(); return engine.copyMetricsSnapshot(&r, forChannelID: channelID) ? AudioChannelMetricsSnapshot(r) : AudioChannelMetricsSnapshot() }
    func metricsSnapshotsSynchronously(channelIDs: [String]) -> [String: AudioChannelMetricsSnapshot] {
        var out: [String: AudioChannelMetricsSnapshot] = [:], r = NMAudioChannelMetricsSnapshot()
        for id in channelIDs { out[id] = engine.copyMetricsSnapshot(&r, forChannelID: id) ? AudioChannelMetricsSnapshot(r) : AudioChannelMetricsSnapshot() }
        return out
    }
}

@MainActor private final class PendingChannelStart {
    let token = UUID()
    let recoveryAttempts: Int
    let isAutoRestore: Bool
    var startTask, timeoutTask: Task<Void, Never>?
    var timedOut = false, cancelled = false
    init(recoveryAttempts: Int = 0, isAutoRestore: Bool = false) {
        self.recoveryAttempts = recoveryAttempts
        self.isAutoRestore = isAutoRestore
    }
}
@MainActor private final class PendingChannelStop {
    let token: UUID
    var task: Task<Void, Never>?
    init(token: UUID = UUID()) { self.token = token }
}
private struct QueuedChannelActivation { let channel: AppChannelSnapshot; let recoveryAttempts: Int; let isAutoRestore: Bool }
private struct PreSoloChannelState { let volume: Float; let isMuted: Bool }
@MainActor private final class ActiveChannel {
    var processObjectIDs: Set<UInt32>, lastCallbackCount: UInt64 = 0, lastValidFrameCount: UInt64 = 0, lastEmptyBufferCount: UInt64 = 0
    var stalledPollCount = 0, stablePollCount = 0, recoveryAttempts: Int
    var hasObservedInitialSample = false
    init(processObjectIDs: Set<UInt32>, recoveryAttempts: Int = 0) { self.processObjectIDs = processObjectIDs; self.recoveryAttempts = recoveryAttempts }
}
@MainActor private final class ChannelRecoveryState {
    var rebuildTimestamps: [ContinuousClock.Instant] = []
    var backoffTask: Task<Void, Never>?

    func recordRebuildAttempt(at now: ContinuousClock.Instant, window: Duration) -> Int {
        rebuildTimestamps.removeAll { now - $0 > window }
        rebuildTimestamps.append(now)
        return rebuildTimestamps.count
    }

    func reset() {
        rebuildTimestamps.removeAll()
        backoffTask?.cancel()
        backoffTask = nil
    }
}
private extension MixerChannelHealth {
    var isFailed: Bool { if case .failed = self { return true }; return false }
    var diagnosticLabel: String { switch self { case .native: "native"; case .starting: "starting"; case .active: "active"; case .recovering: "recovering"; case let .failed(m): "failed(\(m))" } }
}
