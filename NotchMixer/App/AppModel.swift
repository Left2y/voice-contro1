import AppKit
import Foundation

enum MixerDeferredRefreshAction: Equatable {
    case none
    case process
    case topology
}

/// Prevents discovery and topology publications from replacing SwiftUI rows
/// while AppKit owns a native Slider tracking sequence.
///
/// A topology rebuild already includes a process refresh, so it supersedes a
/// pending process-only refresh when the final interaction ends.
struct MixerInteractionRefreshGate {
    private(set) var activeChannelIDs: Set<String> = []
    private(set) var hasDeferredProcessRefresh = false
    private(set) var hasDeferredTopologyRefresh = false

    var hasActiveInteractions: Bool {
        !activeChannelIDs.isEmpty
    }

    mutating func begin(channelID: String) {
        activeChannelIDs.insert(channelID)
    }

    mutating func deferProcessRefresh() {
        hasDeferredProcessRefresh = true
    }

    mutating func deferTopologyRefresh() {
        hasDeferredTopologyRefresh = true
    }

    mutating func shouldRunProcessRefreshNow() -> Bool {
        guard !hasActiveInteractions else {
            deferProcessRefresh()
            return false
        }
        return true
    }

    mutating func shouldRunTopologyRefreshNow() -> Bool {
        guard !hasActiveInteractions else {
            deferTopologyRefresh()
            return false
        }
        return true
    }

    mutating func end(channelID: String) -> MixerDeferredRefreshAction {
        activeChannelIDs.remove(channelID)
        guard !hasActiveInteractions else { return .none }

        let action: MixerDeferredRefreshAction
        if hasDeferredTopologyRefresh {
            action = .topology
        } else if hasDeferredProcessRefresh {
            action = .process
        } else {
            action = .none
        }
        hasDeferredProcessRefresh = false
        hasDeferredTopologyRefresh = false
        return action
    }
}

struct MixerSoloSession: Equatable {
    let targetChannelID: String
    let originalMuteStates: [String: Bool]

    static func make(
        targetChannelID: String,
        activeChannelIDs: Set<String>,
        controls: [String: MixerChannelControl]
    ) -> MixerSoloSession? {
        guard activeChannelIDs.count > 1,
              activeChannelIDs.contains(targetChannelID) else {
            return nil
        }
        let muteStates = Dictionary(
            uniqueKeysWithValues: activeChannelIDs.compactMap { channelID in
                controls[channelID].map { (channelID, $0.isMuted) }
            }
        )
        guard muteStates.count == activeChannelIDs.count else { return nil }
        return MixerSoloSession(
            targetChannelID: targetChannelID,
            originalMuteStates: muteStates
        )
    }

    var isolatedMuteStates: [String: Bool] {
        originalMuteStates.mapValues { _ in true }
            .merging([targetChannelID: false]) { _, targetValue in
                targetValue
            }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var channels: [AppChannelSnapshot] = []
    @Published private(set) var controls: [String: MixerChannelControl] = [:]
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var surfaceIssue: MixerSurfaceIssue?
    @Published private(set) var audioCaptureAccessState: AudioCaptureAccessState = .unknown
    @Published private(set) var outputDeviceName: String = "系统默认输出"
    @Published private(set) var outputDeviceUID: String?
    @Published private(set) var outputDeviceKind: HALAudioOutputDevice.Kind = .speaker
    @Published private(set) var outputDeviceBattery: OutputDeviceBatterySnapshot?
    @Published private(set) var outputDeviceControlSupport:
        HALAudioOutputDevice.IndependentControlSupport = .supported
    @Published private(set) var availableOutputDevices: [HALAudioOutputDevice.Snapshot] = []
    @Published private(set) var scenes: [MixerScene] = []
    @Published private(set) var isSystemSuspended = false
    @Published private(set) var productExperience: ProductExperienceSnapshot
    @Published private(set) var soloChannelID: String?

    private static let channelStartTimeout: Duration = .seconds(30)
    private static let outputDeviceBatteryRefreshInterval: TimeInterval = 60

    private let discovery: any AudioProcessDiscovering
    private let processMonitor: HALAudioProcessMonitor
    private let topologyMonitor: HALAudioTopologyMonitor
    private let outputDevices: any AudioOutputDeviceManaging
    private let outputDeviceBatteryProvider: any OutputDeviceBatteryProviding
    private let settingsStore: any MixerSettingsStoring
    private let sceneStore: any MixerSceneStoring
    private let productExperienceStore: any ProductExperienceStoring
    private let audioGraph = SharedAudioGraph()
    private let restoresStoredChannels: Bool
    private var storedSettings: [String: StoredMixerSetting]
    private var activeChannels: [String: ActiveChannel] = [:]
    private var pendingStarts: [String: PendingChannelStart] = [:]
    private var rebuildTasks: [String: Task<Void, Never>] = [:]
    private var suspendedAutoRestoreIDs: Set<String> = []
    private var watchdogTimer: Timer?
    private var outputDeviceBatteryRefreshTask: Task<Void, Never>?
    private var lastOutputDeviceBatteryRefreshAt: Date?
    private var currentOutputDevice: HALAudioOutputDevice.Snapshot?
    private var topologyRebuildTask: Task<Void, Never>?
    private var processRefreshTask: Task<Void, Never>?
    private var settingsSaveTask: Task<Void, Never>?
    private var controlDispatchTasks: [String: Task<Void, Never>] = [:]
    private var controlRevisions: [String: UInt64] = [:]
    private var stoppingChannels: [String: PendingChannelStop] = [:]
    private var queuedActivations: [String: QueuedChannelActivation] = [:]
    private var interactionRefreshGate = MixerInteractionRefreshGate()
    private var soloSession: MixerSoloSession?
    lazy var visualRefreshCoordinator =
        MixerVisualRefreshCoordinator(mixer: self)

    init(
        discovery: any AudioProcessDiscovering = HALAudioProcessDiscovery(),
        processMonitor: HALAudioProcessMonitor = HALAudioProcessMonitor(),
        topologyMonitor: HALAudioTopologyMonitor = HALAudioTopologyMonitor(),
        outputDevices: any AudioOutputDeviceManaging = HALAudioOutputDeviceManager(),
        outputDeviceBatteryProvider: any OutputDeviceBatteryProviding =
            OutputDeviceBatteryProviderFactory.makeDefault(),
        settingsStore: any MixerSettingsStoring = UserDefaultsMixerSettingsStore(),
        sceneStore: any MixerSceneStoring = UserDefaultsMixerSceneStore(),
        productExperienceStore: any ProductExperienceStoring =
            ProductExperienceStoreFactory.makeDefault(),
        startsMonitoring: Bool = true,
        restoresStoredChannels: Bool = true
    ) {
        self.discovery = discovery
        self.processMonitor = processMonitor
        self.topologyMonitor = topologyMonitor
        self.outputDevices = outputDevices
        self.outputDeviceBatteryProvider = outputDeviceBatteryProvider
        self.settingsStore = settingsStore
        self.sceneStore = sceneStore
        self.productExperienceStore = productExperienceStore
        self.restoresStoredChannels = restoresStoredChannels
        storedSettings = settingsStore.load()
        scenes = sceneStore.load()
        productExperience = productExperienceStore.load()
        refresh()
        if startsMonitoring {
            startMonitoring()
            startWatchdog()
        }
    }

    var hasRunningOutput: Bool {
        channels.contains(where: \.isRunningOutput)
    }

    var outputDeviceStatusLabel: String {
        guard let batteryLabel = outputDeviceBattery?.compactLabel else {
            return outputDeviceName
        }
        return "\(outputDeviceName) · \(batteryLabel)"
    }

    /// Compatibility shim for diagnostics and older tests. New UI must use
    /// `surfaceIssue` so an output-device warning never replaces the app list
    /// with an unrelated discovery error state.
    var errorMessage: String? {
        surfaceIssue?.message
    }

    var runningOutputCount: Int {
        channels.count(where: \.isRunningOutput)
    }

    var activeChannelCount: Int {
        controls.values.count(where: { $0.health == .active })
    }

    var controlledChannelCount: Int {
        controls.values.count(where: { $0.health.isControlled })
    }

    var hasControlledChannels: Bool {
        !activeChannels.isEmpty
            || pendingStarts.values.contains(where: { !$0.cancelled })
            || !rebuildTasks.isEmpty
    }

    var firstSuccessStep: FirstSuccessStep {
        if productExperience.hasCompletedFirstSuccess {
            return .complete
        }
        if audioCaptureAccessState == .needsReview {
            return .reviewPermission
        }
        if runningOutputCount == 0 {
            return .playAudio
        }
        return .adjustOneApp
    }

    var shouldShowFirstSuccessGuide: Bool {
        firstSuccessStep != .complete
    }

    var soloEligibleChannels: [AppChannelSnapshot] {
        visibleChannels.filter { channel in
            controls[channel.id]?.health == .active
        }
    }

    var visibleChannels: [AppChannelSnapshot] {
        channels.filter { channel in
            let setting = storedSettings[channel.id]
            guard setting?.isIgnored != true else { return false }
            return channel.isRunningOutput
                || setting?.isEnabled == true
                || setting?.isFavorite == true
                || setting?.lastUsedAt.map { Date().timeIntervalSince($0) < 600 } == true
                || controls[channel.id]?.health.isControlled == true
                || controls[channel.id]?.health.isFailed == true
        }
        .sorted { lhs, rhs in
            let lhsSetting = storedSettings[lhs.id]
            let rhsSetting = storedSettings[rhs.id]
            let lhsIsFavorite = lhsSetting?.isFavorite == true
            let rhsIsFavorite = rhsSetting?.isFavorite == true
            if lhsIsFavorite != rhsIsFavorite {
                return lhsIsFavorite
            }
            if lhs.isRunningOutput != rhs.isRunningOutput {
                return lhs.isRunningOutput
            }
            let nameOrder = lhs.displayName.localizedCaseInsensitiveCompare(
                rhs.displayName
            )
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    var ignoredChannels: [AppChannelSnapshot] {
        channels
            .filter { storedSettings[$0.id]?.isIgnored == true }
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
                    == .orderedAscending
            }
    }

    func control(for channel: AppChannelSnapshot) -> MixerChannelControl {
        if let control = controls[channel.id] {
            return control
        }
        let setting = storedSettings[channel.id] ?? .native
        let deviceControl = setting.control(forDeviceUID: outputDeviceUID)
        return MixerChannelControl(
            volume: deviceControl.volume,
            isMuted: deviceControl.isMuted,
            peak: 0,
            health: .native
        )
    }

    func isFavorite(_ channel: AppChannelSnapshot) -> Bool {
        storedSettings[channel.id]?.isFavorite == true
    }

    func toggleFavorite(_ channel: AppChannelSnapshot) {
        var setting = storedSettings[channel.id] ?? .native
        setting.isFavorite.toggle()
        setting.isIgnored = false
        setting.lastUsedAt = Date()
        storedSettings[channel.id] = setting
        saveSettingsImmediately()
        objectWillChange.send()
    }

    func canSolo(_ channel: AppChannelSnapshot) -> Bool {
        controls[channel.id]?.health == .active
            && soloEligibleChannels.count > 1
    }

    func isSoloed(_ channel: AppChannelSnapshot) -> Bool {
        soloChannelID == channel.id
    }

    /// Temporarily isolates one already-controlled application. The original
    /// mute states stay in memory and are never written into long-term mixer
    /// preferences, so Solo can always return to the exact prior state.
    func toggleSolo(for channel: AppChannelSnapshot) {
        if soloChannelID == channel.id {
            restoreSolo()
            return
        }

        restoreSolo()
        let eligibleChannels = soloEligibleChannels
        guard eligibleChannels.count > 1,
              eligibleChannels.contains(where: { $0.id == channel.id }) else {
            return
        }

        guard let session = MixerSoloSession.make(
            targetChannelID: channel.id,
            activeChannelIDs: Set(eligibleChannels.map(\.id)),
            controls: controls
        ) else {
            return
        }
        soloSession = session
        soloChannelID = channel.id

        for (channelID, isMuted) in session.isolatedMuteStates {
            applyTransientMute(isMuted, channelID: channelID)
        }
        recordProductSignal(.soloStarted)
    }

    func restoreSolo() {
        guard let session = soloSession else { return }
        soloSession = nil
        soloChannelID = nil

        for (channelID, wasMuted) in session.originalMuteStates {
            applyTransientMute(wasMuted, channelID: channelID)
        }
    }

    func ignore(_ channel: AppChannelSnapshot) {
        restoreSoloIfNeeded(for: channel.id)
        queuedActivations.removeValue(forKey: channel.id)
        cancelControlUpdate(channel.id)
        cancelPendingStart(channel.id, restoreNative: true)
        cancelRebuild(channel.id)
        stopChannel(channel.id, gracefully: true, updateControl: false)
        var setting = storedSettings[channel.id] ?? .native
        setting.isIgnored = true
        setting.isFavorite = false
        setting.isEnabled = false
        storedSettings[channel.id] = setting
        controls[channel.id] = .native
        saveSettingsImmediately()
    }

    func unignore(_ channel: AppChannelSnapshot) {
        var setting = storedSettings[channel.id] ?? .native
        setting.isIgnored = false
        setting.lastUsedAt = Date()
        storedSettings[channel.id] = setting
        saveSettingsImmediately()
        objectWillChange.send()
    }

    func selectOutputDevice(_ uid: String) {
        guard uid != outputDeviceUID else {
            if surfaceIssue?.kind == .outputDeviceSwitch {
                surfaceIssue = nil
            }
            reconcileOutputCompatibilityIssue()
            return
        }

        // Solo belongs to the current output route. Restore its transient
        // state before loading the next device's durable per-app settings.
        restoreSolo()

        let status = outputDevices.select(uid: uid)
        guard status == noErr else {
            surfaceIssue = MixerSurfaceIssue(
                kind: .outputDeviceSwitch,
                title: "播放设备切换失败",
                message: "系统保留在上一个输出设备（OSStatus \(status)）。"
            )
            Diagnostics.recovery.error(
                "Failed to select output device \(uid, privacy: .public): \(status, privacy: .public)"
            )
            return
        }

        // Reflect the synchronous HAL change immediately. The topology
        // listener normally schedules the rebuild too, but explicitly
        // enqueueing it here keeps manual selection reliable if the device
        // notification is coalesced while the shared graph is active.
        updateOutputDevices()
        scheduleTopologyRebuild()
        Diagnostics.recovery.notice(
            "Selected output device \(uid, privacy: .public)"
        )
    }

    func dismissSurfaceIssue() {
        guard surfaceIssue?.kind != .discovery else { return }
        surfaceIssue = nil
    }

    func openAudioCaptureSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func saveCurrentScene() {
        let channelControls = Dictionary(
            uniqueKeysWithValues: visibleChannels.map { channel in
                let control = control(for: channel)
                return (
                    channel.id,
                    StoredDeviceControl(volume: control.volume, isMuted: control.isMuted)
                )
            }
        )
        guard !channelControls.isEmpty else { return }
        scenes.append(
            MixerScene(name: nextSceneName(), channelControls: channelControls)
        )
        sceneStore.save(scenes)
    }

    func applyScene(_ scene: MixerScene) {
        let channelsByID = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, $0) })
        for (channelID, storedSceneControl) in scene.channelControls {
            let sceneControl = storedSceneControl.normalized
            var setting = storedSettings[channelID] ?? .native
            setting.volume = sceneControl.volume
            setting.isMuted = sceneControl.isMuted
            setting.isEnabled = true
            setting.isIgnored = false
            setting.lastUsedAt = Date()
            if let outputDeviceUID {
                setting.deviceControls[outputDeviceUID] = sceneControl
            }
            storedSettings[channelID] = setting

            guard let channel = channelsByID[channelID] else { continue }
            var control = control(for: channel)
            control.volume = sceneControl.volume
            control.isMuted = sceneControl.isMuted
            controls[channelID] = control
            if let active = activeChannels[channelID] {
                scheduleControlUpdate(channelID: channelID, worker: active.worker)
            } else if channel.isRunningOutput {
                activate(channel)
            }
        }
        saveSettingsImmediately()
    }

    func deleteScene(_ scene: MixerScene) {
        scenes.removeAll(where: { $0.id == scene.id })
        sceneStore.save(scenes)
    }

    private func nextSceneName() -> String {
        let existingNames = Set(scenes.map(\.name))
        var index = 1
        while existingNames.contains("场景 \(index)") {
            index += 1
        }
        return "场景 \(index)"
    }

    func canRetry(_ channel: AppChannelSnapshot) -> Bool {
        pendingStarts[channel.id] == nil && rebuildTasks[channel.id] == nil
    }

    func metricsSnapshot(for channel: AppChannelSnapshot) async -> AudioChannelMetricsSnapshot? {
        await metricsSnapshot(forChannelID: channel.id)
    }

    func metricsSnapshot(forChannelID channelID: String) async -> AudioChannelMetricsSnapshot? {
        guard let active = activeChannels[channelID] else { return nil }
        return await active.worker.metrics()
    }

    func metricsSnapshots(
        forChannelIDs channelIDs: Set<String>
    ) async -> [String: AudioChannelMetricsSnapshot] {
        let activeIDs = channelIDs.filter {
            activeChannels[$0] != nil
        }
        guard !activeIDs.isEmpty else { return [:] }
        return await audioGraph.metrics(
            channelIDs: activeIDs.sorted()
        )
    }

    func combinedOutputLevel() async -> Float {
        let channelIDs = activeChannels.keys.sorted()
        guard !channelIDs.isEmpty else { return 0 }
        let snapshots = await audioGraph.metrics(
            channelIDs: channelIDs
        )
        let level = snapshots.values.reduce(Float.zero) {
            max($0, $1.meterOutputRMS)
        }
        return min(max(level, 0), 1)
    }

    func refresh() {
        do {
            let processes = try discovery.discoverProcesses()
            let projectedChannels = AppChannelProjector.project(processes)
            channels = projectedChannels
            if surfaceIssue?.kind == .discovery {
                surfaceIssue = nil
            }
            updateOutputDevices()
            updateRecentUsage(for: projectedChannels)
            initializeControls(for: projectedChannels)
            if restoresStoredChannels {
                reconcileActiveChannels(with: projectedChannels)
            }
            lastUpdatedAt = Date()
            Diagnostics.discovery.info(
                "Refreshed process list: \(processes.count, privacy: .public) processes, \(self.channels.count, privacy: .public) logical apps"
            )
        } catch {
            surfaceIssue = MixerSurfaceIssue(
                kind: .discovery,
                title: "读取音频应用失败",
                message: error.localizedDescription
            )
            Diagnostics.discovery.error("Process discovery failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setVolume(_ volume: Float, for channel: AppChannelSnapshot) {
        restoreSoloIfNeeded(for: channel.id)
        let clampedVolume = min(max(volume, 0), 1)
        var control = control(for: channel)
        control.volume = clampedVolume
        if clampedVolume > 0, control.isMuted {
            control.isMuted = false
        }
        controls[channel.id] = control
        persist(control, enabled: true, for: channel.id)

        if let active = activeChannels[channel.id] {
            scheduleControlUpdate(channelID: channel.id, worker: active.worker)
        } else {
            activate(channel)
        }
    }

    func beginVolumeInteraction(for channel: AppChannelSnapshot) {
        let hadActiveInteraction =
            interactionRefreshGate.hasActiveInteractions
        interactionRefreshGate.begin(channelID: channel.id)
        if !hadActiveInteraction {
            visualRefreshCoordinator.suspend(
                .nativeControlTracking
            )
        }
        MixerPerformanceTrace.nativeControlTracking(
            channelID: channel.id,
            isTracking: true
        )

        if processRefreshTask != nil {
            processRefreshTask?.cancel()
            processRefreshTask = nil
            interactionRefreshGate.deferProcessRefresh()
        }
        if topologyRebuildTask != nil {
            topologyRebuildTask?.cancel()
            topologyRebuildTask = nil
            interactionRefreshGate.deferTopologyRefresh()
        }
    }

    func toggleMute(for channel: AppChannelSnapshot) {
        restoreSoloIfNeeded(for: channel.id)
        var control = control(for: channel)
        control.isMuted.toggle()
        controls[channel.id] = control
        persist(control, enabled: true, for: channel.id)

        if let active = activeChannels[channel.id] {
            scheduleControlUpdate(channelID: channel.id, worker: active.worker)
        } else {
            activate(channel)
        }
        recordProductSignal(.muteToggle)
    }

    func volumeInteractionEnded(for channel: AppChannelSnapshot) {
        if storedSettings[channel.id] != nil {
            saveSettingsImmediately()
        }

        let deferredAction = interactionRefreshGate.end(
            channelID: channel.id
        )
        if !interactionRefreshGate.hasActiveInteractions {
            visualRefreshCoordinator.resume(
                .nativeControlTracking
            )
        }
        MixerPerformanceTrace.nativeControlTracking(
            channelID: channel.id,
            isTracking: false
        )

        switch deferredAction {
        case .none:
            break
        case .process:
            scheduleProcessRefresh()
        case .topology:
            scheduleTopologyRebuild()
        }
        recordProductSignal(.volumeAdjustment)
    }

    func retry(_ channel: AppChannelSnapshot) {
        restoreSoloIfNeeded(for: channel.id)
        guard canRetry(channel) else { return }
        stopChannel(channel.id, gracefully: false, updateControl: false)
        suspendedAutoRestoreIDs.remove(channel.id)
        if var setting = storedSettings[channel.id] {
            setting.isEnabled = true
            storedSettings[channel.id] = setting
            saveSettingsImmediately()
        }
        activate(channel)
    }

    func restoreNative(_ channel: AppChannelSnapshot) {
        restoreSoloIfNeeded(for: channel.id)
        queuedActivations.removeValue(forKey: channel.id)
        cancelControlUpdate(channel.id)
        cancelPendingStart(channel.id, restoreNative: true)
        cancelRebuild(channel.id)
        stopChannel(channel.id, gracefully: true, updateControl: false)
        controls[channel.id] = .native
        var setting = storedSettings[channel.id] ?? .native
        setting.volume = 1
        setting.isMuted = false
        setting.isEnabled = false
        if let outputDeviceUID {
            setting.deviceControls[outputDeviceUID] = StoredDeviceControl(
                volume: 1,
                isMuted: false
            )
        }
        storedSettings[channel.id] = setting
        saveSettingsImmediately()
        recordProductSignal(.recovery)
    }

    func restoreAllNative() {
        soloSession = nil
        soloChannelID = nil
        queuedActivations.removeAll()
        cancelAllControlUpdates()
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
            var setting = storedSettings[channelID] ?? .native
            setting.volume = 1
            setting.isMuted = false
            setting.isEnabled = false
            if let outputDeviceUID {
                setting.deviceControls[outputDeviceUID] = StoredDeviceControl(
                    volume: 1,
                    isMuted: false
                )
            }
            storedSettings[channelID] = setting
        }
        for channel in channels {
            controls[channel.id] = .native
        }
        saveSettingsImmediately()
        recordProductSignal(.recovery)
        Diagnostics.recovery.notice("Restored all channels to native audio")
    }

    /// Stops every tap for process shutdown without erasing the user's saved
    /// per-application volume, mute, or auto-restore preferences.
    func stopAllAudioPreservingPreferences() {
        restoreSolo()
        queuedActivations.removeAll()
        cancelAllControlUpdates()
        saveSettingsImmediately()
        for channelID in Array(pendingStarts.keys) {
            cancelPendingStart(channelID, restoreNative: true)
        }
        for channelID in Array(rebuildTasks.keys) {
            cancelRebuild(channelID)
        }
        for channelID in Array(activeChannels.keys) {
            stopChannel(channelID, gracefully: true, updateControl: false)
        }
        Diagnostics.recovery.notice(
            "Stopped all audio channels while preserving mixer preferences"
        )
    }

    func prepareForSystemSleep() {
        guard !isSystemSuspended else { return }
        isSystemSuspended = true
        processRefreshTask?.cancel()
        processRefreshTask = nil
        topologyRebuildTask?.cancel()
        topologyRebuildTask = nil
        visualRefreshCoordinator.suspend(.systemSleep)
        stopAllAudioPreservingPreferences()
        Diagnostics.recovery.notice(
            "Prepared audio graph for system sleep"
        )
    }

    func resumeAfterSystemWake() {
        guard isSystemSuspended else { return }
        isSystemSuspended = false
        visualRefreshCoordinator.resume(.systemSleep)
        refresh()
        scheduleTopologyRebuild()
        Diagnostics.recovery.notice(
            "Scheduled audio graph recovery after system wake"
        )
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
            "Voice Contro1 diagnostics",
            "generated=\(Date().ISO8601Format())",
            "outputDevice=\(outputDeviceName)",
            "outputDeviceBattery=\(outputDeviceBattery?.detailLabel ?? "unavailable")",
            "outputDeviceIndependentControl=\(outputDeviceControlSupport.isSupported)",
            "audioCaptureAccess=\(audioCaptureAccessState)",
            "systemSuspended=\(isSystemSuspended)",
            "surfaceIssue=\(surfaceIssue.map { String(describing: $0.kind) } ?? "none")",
            "activeChannels=\(activeChannels.count)",
            "pendingStarts=\(pendingStarts.count)",
            "visibleProcesses=\(channels.count)",
            "soloActive=\(soloSession != nil)",
            "localSignals.volumeAdjustments=\(productExperience.volumeAdjustmentCount)",
            "localSignals.muteToggles=\(productExperience.muteToggleCount)",
            "localSignals.soloSessions=\(productExperience.soloSessionCount)",
            "localSignals.recoveries=\(productExperience.recoveryCount)",
            "localSignals.independentControlStarts=\(productExperience.independentControlStartCount)",
            "firstSuccessCompleted=\(productExperience.hasCompletedFirstSuccess)",
            "---"
        ] + channelLines).joined(separator: "\n")
    }

    private func initializeControls(for channels: [AppChannelSnapshot]) {
        for channel in channels where controls[channel.id] == nil {
            let setting = storedSettings[channel.id] ?? .native
            let deviceControl = setting.control(forDeviceUID: outputDeviceUID)
            controls[channel.id] = MixerChannelControl(
                volume: deviceControl.volume,
                isMuted: deviceControl.isMuted,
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
        guard !isSystemSuspended else { return }
        guard outputDeviceControlSupport.isSupported else {
            let reason = outputDeviceControlSupport.reason
                ?? "当前输出设备暂不支持分应用音量控制。"
            var control = control(for: channel)
            control.peak = 0
            control.health = .failed(
                MixerChannelFailure(
                    kind: .unsupportedOutput,
                    message: "\(reason) 已保持系统原声。"
                )
            )
            controls[channel.id] = control
            disableAutoRestore(for: channel.id)
            Diagnostics.engine.notice(
                "Skipped unsupported output device for channel \(channel.id, privacy: .public)"
            )
            return
        }
        if stoppingChannels[channel.id] != nil {
            queuedActivations[channel.id] = QueuedChannelActivation(
                channel: channel,
                recoveryAttempts: recoveryAttempts
            )
            return
        }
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
        if audioCaptureAccessState != .available {
            audioCaptureAccessState = .requesting
        }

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

                await self?.finishSuccessfulStart(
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
                    failure: MixerChannelFailure.from(error)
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
    ) async {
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

        let latestControl = control(for: channel)
        await worker.setControl(
            volume: latestControl.volume,
            muted: latestControl.isMuted
        )
        guard let currentPending = pendingStarts[channel.id],
              currentPending.token == token,
              !currentPending.timedOut,
              !currentPending.cancelled else {
            await worker.stopImmediately()
            finishCancelledStart(channelID: channel.id, token: token)
            return
        }

        pendingStarts.removeValue(forKey: channel.id)
        activeChannels[channel.id] = ActiveChannel(
            worker: worker,
            processObjectIDs: channel.processObjectIDs,
            recoveryAttempts: recoveryAttempts
        )
        var control = latestControl
        control.health = .active
        controls[channel.id] = control
        audioCaptureAccessState = .available
        suspendedAutoRestoreIDs.remove(channel.id)
        persist(control, enabled: true, for: channel.id)
        recordProductSignal(.independentControlStarted)
        Diagnostics.engine.notice("Started audio channel: \(channel.id, privacy: .public)")
    }

    private func finishFailedStart(
        channelID: String,
        token: UUID,
        failure: MixerChannelFailure
    ) {
        guard let pending = pendingStarts[channelID], pending.token == token else { return }
        restoreSoloIfNeeded(for: channelID)
        pending.timeoutTask?.cancel()
        pendingStarts.removeValue(forKey: channelID)

        guard !pending.cancelled else { return }
        var control = controls[channelID] ?? .native
        control.peak = 0
        if pending.timedOut {
            control.health = .failed(.timeout(
                message: "启动超时，已恢复原声，可重试。"
            ))
        } else {
            control.health = .failed(failure)
        }
        if failure.kind == .permission {
            audioCaptureAccessState = .needsReview
        } else if audioCaptureAccessState == .requesting {
            audioCaptureAccessState = .unknown
        }
        controls[channelID] = control
        disableAutoRestore(for: channelID)
        Diagnostics.engine.error(
            "Failed to start audio channel \(channelID, privacy: .public): \(failure.message, privacy: .public)"
        )
    }

    private func finishCancelledStart(channelID: String, token: UUID) {
        guard let pending = pendingStarts[channelID], pending.token == token else { return }
        pending.timeoutTask?.cancel()
        pendingStarts.removeValue(forKey: channelID)

        guard pending.timedOut, !pending.cancelled else { return }
        var control = controls[channelID] ?? .native
        control.health = .failed(.timeout(
            message: "启动超时，已恢复原声，可重试。"
        ))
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
        control.health = .failed(.timeout(
            message: "启动超时，正在后台安全清理；原声保持不变。"
        ))
        if audioCaptureAccessState == .requesting {
            audioCaptureAccessState = .unknown
        }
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
        if audioCaptureAccessState == .requesting,
           !pendingStarts.values.contains(where: { !$0.cancelled }) {
            audioCaptureAccessState = .unknown
        }
        if restoreNative {
            controls[channelID] = .native
        }
    }

    private func rebuild(
        _ channel: AppChannelSnapshot,
        reason: String,
        recoveryAttempts: Int = 0
    ) {
        restoreSoloIfNeeded(for: channel.id)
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
        restoreSoloIfNeeded(for: channelID)
        cancelControlUpdate(channelID)
        guard let active = activeChannels.removeValue(forKey: channelID) else { return }
        let pendingStop = PendingChannelStop()
        stoppingChannels[channelID] = pendingStop
        pendingStop.task = Task { [weak self, pendingStop] in
            if gracefully {
                await active.worker.stopGracefully()
            } else {
                await active.worker.stopImmediately()
            }
            guard !Task.isCancelled else { return }
            self?.finishStop(channelID: channelID, token: pendingStop.token)
        }
        if updateControl, var control = controls[channelID] {
            control.health = .native
            control.peak = 0
            controls[channelID] = control
        }
    }

    private func finishStop(channelID: String, token: UUID) {
        guard stoppingChannels[channelID]?.token == token else { return }
        stoppingChannels.removeValue(forKey: channelID)
        guard let queued = queuedActivations.removeValue(forKey: channelID) else {
            return
        }
        activate(queued.channel, recoveryAttempts: queued.recoveryAttempts)
    }

    private func persist(_ control: MixerChannelControl, enabled: Bool, for channelID: String) {
        var setting = storedSettings[channelID] ?? .native
        setting.volume = control.volume
        setting.isMuted = control.isMuted
        setting.isEnabled = enabled
        setting.isIgnored = false
        setting.lastUsedAt = Date()
        if let outputDeviceUID {
            setting.deviceControls[outputDeviceUID] = StoredDeviceControl(
                volume: control.volume,
                isMuted: control.isMuted
            )
        }
        storedSettings[channelID] = setting
        scheduleSettingsSave()
    }

    private func restoreSoloIfNeeded(for channelID: String) {
        guard soloSession?.originalMuteStates[channelID] != nil else { return }
        restoreSolo()
    }

    private func applyTransientMute(_ isMuted: Bool, channelID: String) {
        guard var control = controls[channelID] else { return }
        control.isMuted = isMuted
        controls[channelID] = control
        guard let active = activeChannels[channelID] else { return }
        scheduleControlUpdate(channelID: channelID, worker: active.worker)
    }

    private func recordProductSignal(_ signal: LocalProductSignal) {
        productExperience.record(signal)
        productExperienceStore.save(productExperience)
    }

    private func updateOutputDevices() {
        let previousUID = outputDeviceUID
        let current = outputDevices.current()
        currentOutputDevice = current
        outputDeviceName = current?.name ?? "系统默认输出"
        outputDeviceUID = current?.uid
        outputDeviceKind = current?.kind ?? .speaker
        outputDeviceControlSupport = current?.independentControlSupport
            ?? .unavailable(reason: "无法读取当前输出设备能力。")
        availableOutputDevices = outputDevices.available()
        scheduleOutputDeviceBatteryRefresh(
            for: current,
            force: previousUID != current?.uid
        )
        reconcileOutputCompatibilityIssue()

        guard previousUID != nil, previousUID != outputDeviceUID else { return }
        for channel in channels {
            guard let setting = storedSettings[channel.id] else { continue }
            let deviceControl = setting.control(forDeviceUID: outputDeviceUID)
            var control = controls[channel.id] ?? .native
            control.volume = deviceControl.volume
            control.isMuted = deviceControl.isMuted
            controls[channel.id] = control
        }
    }

    private func reconcileOutputCompatibilityIssue() {
        switch outputDeviceControlSupport {
        case .supported:
            if surfaceIssue?.kind == .outputCompatibility {
                surfaceIssue = nil
            }
        case let .unavailable(reason):
            guard surfaceIssue?.kind != .discovery,
                  surfaceIssue?.kind != .outputDeviceSwitch else {
                return
            }
            surfaceIssue = MixerSurfaceIssue(
                kind: .outputCompatibility,
                title: "当前设备仅支持系统原声",
                message: reason
            )
        }
    }

    private func scheduleOutputDeviceBatteryRefresh(
        for device: HALAudioOutputDevice.Snapshot?,
        force: Bool = false
    ) {
        guard let device, device.supportsAccessoryBattery else {
            outputDeviceBatteryRefreshTask?.cancel()
            outputDeviceBatteryRefreshTask = nil
            lastOutputDeviceBatteryRefreshAt = nil
            outputDeviceBattery = nil
            return
        }

        let now = Date()
        if !force {
            guard outputDeviceBatteryRefreshTask == nil else { return }
            if let lastOutputDeviceBatteryRefreshAt,
               now.timeIntervalSince(lastOutputDeviceBatteryRefreshAt)
                    < Self.outputDeviceBatteryRefreshInterval {
                return
            }
        }

        outputDeviceBatteryRefreshTask?.cancel()
        lastOutputDeviceBatteryRefreshAt = now
        let provider = outputDeviceBatteryProvider
        let expectedUID = device.uid
        outputDeviceBatteryRefreshTask = Task { [weak self] in
            let battery = await provider.battery(for: device)
            guard !Task.isCancelled, let self,
                  self.outputDeviceUID == expectedUID else {
                return
            }
            self.outputDeviceBatteryRefreshTask = nil
            self.outputDeviceBattery = battery
        }
    }

    private func updateRecentUsage(for channels: [AppChannelSnapshot]) {
        let now = Date()
        var changed = false
        for channel in channels where channel.isRunningOutput {
            var setting = storedSettings[channel.id] ?? .native
            if setting.lastUsedAt.map({ now.timeIntervalSince($0) >= 60 }) ?? true {
                setting.lastUsedAt = now
                storedSettings[channel.id] = setting
                changed = true
            }
        }
        if changed {
            scheduleSettingsSave()
        }
    }

    private func scheduleSettingsSave() {
        settingsSaveTask?.cancel()
        settingsSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.settingsSaveTask = nil
            self.settingsStore.save(self.storedSettings)
        }
    }

    private func saveSettingsImmediately() {
        settingsSaveTask?.cancel()
        settingsSaveTask = nil
        settingsStore.save(storedSettings)
    }

    private func scheduleControlUpdate(
        channelID: String,
        worker: AudioChannelWorker
    ) {
        let revision = (controlRevisions[channelID] ?? 0) &+ 1
        controlRevisions[channelID] = revision
        controlDispatchTasks.removeValue(forKey: channelID)?.cancel()
        controlDispatchTasks[channelID] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled,
                  let self,
                  self.controlRevisions[channelID] == revision,
                  let control = self.controls[channelID] else {
                return
            }
            await worker.setControl(
                volume: control.volume,
                muted: control.isMuted
            )
            guard self.controlRevisions[channelID] == revision else { return }
            self.controlDispatchTasks.removeValue(forKey: channelID)
        }
    }

    private func cancelControlUpdate(_ channelID: String) {
        controlDispatchTasks.removeValue(forKey: channelID)?.cancel()
        controlRevisions[channelID] = (controlRevisions[channelID] ?? 0) &+ 1
    }

    private func cancelAllControlUpdates() {
        for task in controlDispatchTasks.values {
            task.cancel()
        }
        controlDispatchTasks.removeAll()
        for channelID in controlRevisions.keys {
            controlRevisions[channelID] = (controlRevisions[channelID] ?? 0) &+ 1
        }
    }

    private func disableAutoRestore(for channelID: String) {
        suspendedAutoRestoreIDs.insert(channelID)
    }

    private func startMonitoring() {
        do {
            try processMonitor.start { [weak self] in
                Task { @MainActor in
                    self?.scheduleProcessRefresh()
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

    private func scheduleProcessRefresh() {
        guard interactionRefreshGate.shouldRunProcessRefreshNow() else {
            return
        }
        processRefreshTask?.cancel()
        processRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            self.processRefreshTask = nil
            guard self.interactionRefreshGate
                .shouldRunProcessRefreshNow() else {
                return
            }
            self.refresh()
        }
    }

    private func scheduleTopologyRebuild() {
        guard interactionRefreshGate.shouldRunTopologyRefreshNow() else {
            return
        }
        topologyRebuildTask?.cancel()
        topologyRebuildTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            self.topologyRebuildTask = nil
            guard self.interactionRefreshGate
                .shouldRunTopologyRefreshNow() else {
                return
            }
            refresh()
            rebuildAll(reason: "output topology changed")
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
        scheduleOutputDeviceBatteryRefresh(for: currentOutputDevice)
        let channelsByID = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, $0) })
        for (channelID, active) in activeChannels {
            let metrics = await active.worker.metrics()
            guard activeChannels[channelID] === active else { continue }

            var control = controls[channelID] ?? .native
            // Per-channel waveform views read the worker meter directly.
            // Publishing the legacy `peak` field here rebuilt the entire
            // mixer model once per second even though no current UI consumes
            // it, including while the user was moving between controls.

            guard channelsByID[channelID]?.isRunningOutput == true else {
                active.stalledPollCount = 0
                active.stablePollCount = 0
                active.lastCallbackCount = metrics.callbackCount
                active.lastValidFrameCount = metrics.validFrameCount
                active.lastEmptyBufferCount = metrics.emptyBufferCount
                continue
            }

            let callbackAdvanced = metrics.callbackCount > active.lastCallbackCount
            let validAudioAdvanced = metrics.validFrameCount > active.lastValidFrameCount
            let emptyBuffersAdvanced = metrics.emptyBufferCount > active.lastEmptyBufferCount

            if !callbackAdvanced || (!validAudioAdvanced && emptyBuffersAdvanced) {
                active.stalledPollCount += 1
                active.stablePollCount = 0
            } else {
                active.stalledPollCount = 0
                active.stablePollCount += 1
                // A single callback after a rebuild is not enough evidence to
                // erase the retry budget. Require 30 seconds of stable valid
                // PCM before considering the route recovered.
                if active.stablePollCount >= 30 {
                    active.recoveryAttempts = 0
                }
            }
            active.lastCallbackCount = metrics.callbackCount
            active.lastValidFrameCount = metrics.validFrameCount
            active.lastEmptyBufferCount = metrics.emptyBufferCount

            guard active.stalledPollCount >= 3, let channel = channelsByID[channelID] else { continue }
            if active.recoveryAttempts >= 2 {
                stopChannel(channelID, gracefully: false, updateControl: false)
                control.health = .failed(.stalled(
                    message: "音频回调持续停滞，已恢复原声。"
                ))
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
    let validFrameCount: UInt64
    let emptyBufferCount: UInt64
    let lastValidHostTime: UInt64
    let meterUpdateCount: UInt64
    let inputPeak: Float
    let outputPeak: Float
    let inputRMS: Float
    let outputRMS: Float
    let meterInputPeak: Float
    let meterOutputPeak: Float
    let meterInputRMS: Float
    let meterOutputRMS: Float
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
        snapshot(channelID: channelID)
    }

    func metrics(
        channelIDs: [String]
    ) -> [String: AudioChannelMetricsSnapshot] {
        Dictionary(
            uniqueKeysWithValues: channelIDs.map { channelID in
                (channelID, snapshot(channelID: channelID))
            }
        )
    }

    private func snapshot(
        channelID: String
    ) -> AudioChannelMetricsSnapshot {
        let metrics = engine.metrics(channelID: channelID)
        return AudioChannelMetricsSnapshot(
            callbackCount: metrics.callbackCount,
            lastCallbackHostTime: metrics.lastCallbackHostTime,
            invalidSampleCount: metrics.invalidSampleCount,
            validFrameCount: metrics.validFrameCount,
            emptyBufferCount: metrics.emptyBufferCount,
            lastValidHostTime: metrics.lastValidHostTime,
            meterUpdateCount: metrics.meterUpdateCount,
            inputPeak: metrics.inputPeak,
            outputPeak: metrics.outputPeak,
            inputRMS: metrics.inputRMS,
            outputRMS: metrics.outputRMS,
            meterInputPeak: metrics.meterInputPeak,
            meterOutputPeak: metrics.meterOutputPeak,
            meterInputRMS: metrics.meterInputRMS,
            meterOutputRMS: metrics.meterOutputRMS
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
private final class PendingChannelStop {
    let token = UUID()
    var task: Task<Void, Never>?
}

private struct QueuedChannelActivation {
    let channel: AppChannelSnapshot
    let recoveryAttempts: Int
}

@MainActor
private final class ActiveChannel {
    let worker: AudioChannelWorker
    var processObjectIDs: Set<UInt32>
    var lastCallbackCount: UInt64 = 0
    var lastValidFrameCount: UInt64 = 0
    var lastEmptyBufferCount: UInt64 = 0
    var stalledPollCount = 0
    var stablePollCount = 0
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
        case let .failed(failure): "failed(\(failure.kind): \(failure.message))"
        }
    }
}
