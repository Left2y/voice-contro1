import Combine
import Foundation
import os

enum QuickSwitchID: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case keepAwake, aiKeepAwake, microphoneMute, darkMode, desktopIcons, hiddenFiles, screenClean, lowPowerMode, trackpadRatchet

    private var spec: (title: String, summary: String, symbol: String, activeSymbol: String) {
        switch self {
        case .keepAwake: ("防休眠", "阻止屏幕或系统休眠，支持定时与常亮", "cup.and.saucer", "cup.and.saucer.fill")
        case .aiKeepAwake: ("AI 防休眠", "AI Agent 活跃期间自动保持系统唤醒", "sparkles", "sparkles")
        case .microphoneMute: ("麦克风静音", "一键静音或恢复系统默认麦克风", "mic", "mic.slash.fill")
        case .darkMode: ("深色模式", "快速切换 macOS 浅色与深色外观", "sun.max", "moon.stars.fill")
        case .desktopIcons: ("桌面图标", "隐藏或显示桌面全部图标", "eye.slash", "macwindow.on.rectangle")
        case .hiddenFiles: ("隐藏文件", "切换访达隐藏文件（点文件）显示", "doc.text", "eye.fill")
        case .screenClean: ("屏幕清洁", "30 秒全屏深色哑光遮罩方便擦拭", "rectangle.inset.filled", "sparkles.rectangle.stack.fill")
        case .lowPowerMode: ("省电模式", "显示低电量模式状态并直达电池设置", "battery.100percent", "leaf.fill")
        case .trackpadRatchet: ("棘轮触感", "触控板滚动时提供 EDC 机械棘轮段落反馈", "dial.low", "dial.high.fill")
        }
    }

    var id: String { rawValue }
    var title: String { spec.title }
    var summary: String { spec.summary }
    var symbolName: String { spec.symbol }
    var activeSymbolName: String { spec.activeSymbol }
}

struct QuickSwitchesPreferences: Codable, Equatable, Sendable {
    static let maxPinnedShortcuts = 3, currentSchemaVersion = 2
    var preferencesVersion: Int; var visibleSwitches: [QuickSwitchID]; var pinnedShortcuts: [String]
    var autoKeepAwakeOnAI: Bool; var keepAwakeDuration: KeepAwakeDuration; var keepAwakeAssertionType: KeepAwakeAssertionType
    var trackpadRatchetEnabled: Bool; var trackpadRatchetProfile: TrackpadRatchetProfile
    var trackpadRatchetScope: TrackpadRatchetScope; var trackpadRatchetMomentumGlide: Bool
    static let `default` = QuickSwitchesPreferences()

    private enum CodingKeys: String, CodingKey {
        case preferencesVersion, visibleSwitches, pinnedShortcuts, autoKeepAwakeOnAI, keepAwakeDuration, keepAwakeAssertionType
        case trackpadRatchetEnabled, trackpadRatchetProfile, trackpadRatchetScope, trackpadRatchetMomentumGlide
    }

    init(
        preferencesVersion: Int = QuickSwitchesPreferences.currentSchemaVersion, visibleSwitches: [QuickSwitchID] = QuickSwitchID.allCases,
        pinnedShortcuts: [String] = [], autoKeepAwakeOnAI: Bool = true, keepAwakeDuration: KeepAwakeDuration = .indefinite,
        keepAwakeAssertionType: KeepAwakeAssertionType = .preventDisplaySleep, trackpadRatchetEnabled: Bool = true,
        trackpadRatchetProfile: TrackpadRatchetProfile = .standard, trackpadRatchetScope: TrackpadRatchetScope = .global,
        trackpadRatchetMomentumGlide: Bool = true
    ) {
        self.preferencesVersion = max(Self.currentSchemaVersion, preferencesVersion)
        var seen = Set<QuickSwitchID>(), seenShort = Set<String>()
        self.visibleSwitches = visibleSwitches.filter { seen.insert($0).inserted }
        self.pinnedShortcuts = Array(pinnedShortcuts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seenShort.insert($0).inserted }.prefix(Self.maxPinnedShortcuts))
        self.autoKeepAwakeOnAI = autoKeepAwakeOnAI; self.keepAwakeDuration = keepAwakeDuration; self.keepAwakeAssertionType = keepAwakeAssertionType
        self.trackpadRatchetEnabled = trackpadRatchetEnabled; self.trackpadRatchetProfile = trackpadRatchetProfile
        self.trackpadRatchetScope = trackpadRatchetScope; self.trackpadRatchetMomentumGlide = trackpadRatchetMomentumGlide
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), ver = try c.decodeIfPresent(Int.self, forKey: .preferencesVersion) ?? 1
        var switches = try c.decodeIfPresent([QuickSwitchID].self, forKey: .visibleSwitches) ?? QuickSwitchID.allCases
        if ver < Self.currentSchemaVersion, !switches.contains(.trackpadRatchet) { switches.append(.trackpadRatchet) }
        self.init(
            preferencesVersion: Self.currentSchemaVersion, visibleSwitches: switches,
            pinnedShortcuts: try c.decodeIfPresent([String].self, forKey: .pinnedShortcuts) ?? [],
            autoKeepAwakeOnAI: try c.decodeIfPresent(Bool.self, forKey: .autoKeepAwakeOnAI) ?? true,
            keepAwakeDuration: try c.decodeIfPresent(KeepAwakeDuration.self, forKey: .keepAwakeDuration) ?? .indefinite,
            keepAwakeAssertionType: try c.decodeIfPresent(KeepAwakeAssertionType.self, forKey: .keepAwakeAssertionType) ?? .preventDisplaySleep,
            trackpadRatchetEnabled: try c.decodeIfPresent(Bool.self, forKey: .trackpadRatchetEnabled) ?? true,
            trackpadRatchetProfile: try c.decodeIfPresent(TrackpadRatchetProfile.self, forKey: .trackpadRatchetProfile) ?? .standard,
            trackpadRatchetScope: try c.decodeIfPresent(TrackpadRatchetScope.self, forKey: .trackpadRatchetScope) ?? .global,
            trackpadRatchetMomentumGlide: try c.decodeIfPresent(Bool.self, forKey: .trackpadRatchetMomentumGlide) ?? true
        )
    }

    func normalized() -> QuickSwitchesPreferences {
        QuickSwitchesPreferences(preferencesVersion: Self.currentSchemaVersion, visibleSwitches: visibleSwitches, pinnedShortcuts: pinnedShortcuts, autoKeepAwakeOnAI: autoKeepAwakeOnAI, keepAwakeDuration: keepAwakeDuration, keepAwakeAssertionType: keepAwakeAssertionType, trackpadRatchetEnabled: trackpadRatchetEnabled, trackpadRatchetProfile: trackpadRatchetProfile, trackpadRatchetScope: trackpadRatchetScope, trackpadRatchetMomentumGlide: trackpadRatchetMomentumGlide)
    }
}

protocol QuickSwitchesPreferencesStoring { func load() -> QuickSwitchesPreferences; func save(_ preferences: QuickSwitchesPreferences) }

struct UserDefaultsQuickSwitchesPreferencesStore: QuickSwitchesPreferencesStoring {
    static let defaultKey = "plugin.quickswitches.preferences.v1"
    private let defaults: UserDefaults; private let key: String
    init(defaults: UserDefaults = .standard, key: String = UserDefaultsQuickSwitchesPreferencesStore.defaultKey) { self.defaults = defaults; self.key = key }
    func load() -> QuickSwitchesPreferences {
        guard let d = defaults.data(forKey: key), let decoded = try? JSONDecoder().decode(QuickSwitchesPreferences.self, from: d) else { return .default }
        return decoded.normalized()
    }
    func save(_ preferences: QuickSwitchesPreferences) { if let d = try? JSONEncoder().encode(preferences.normalized()) { defaults.set(d, forKey: key) } }
}

private final class ObserverTokenBag: @unchecked Sendable {
    private let lock = NSLock(); private var defaultTokens: [NSObjectProtocol] = [], distributedTokens: [NSObjectProtocol] = []
    deinit { removeAll() }
    func addDefault(_ t: NSObjectProtocol) { lock.withLock { defaultTokens.append(t) } }
    func addDistributed(_ t: NSObjectProtocol) { lock.withLock { distributedTokens.append(t) } }
    func removeAll() {
        let (d, dist) = lock.withLock { () -> ([NSObjectProtocol], [NSObjectProtocol]) in defer { defaultTokens.removeAll(); distributedTokens.removeAll() }; return (defaultTokens, distributedTokens) }
        d.forEach { NotificationCenter.default.removeObserver($0) }; dist.forEach { DistributedNotificationCenter.default().removeObserver($0) }
    }
}

@MainActor
final class QuickSwitchesStore: ObservableObject {
    static let preferredPanelWidth: CGFloat = 468, timerRunLoopMode: RunLoop.Mode = .default

    @Published private(set) var isDesktopIconsVisible = true
    @Published private(set) var isFinderHiddenFilesVisible = false
    @Published private(set) var isDarkModeEnabled = false
    @Published private(set) var isLowPowerModeEnabled = false
    @Published private(set) var visibleSwitches: [QuickSwitchID]
    @Published private(set) var pinnedShortcuts: [String]
    @Published private(set) var availableShortcuts: [String] = []
    @Published private(set) var isLoadingShortcuts = false
    @Published private(set) var runningShortcutName: String?
    @Published private(set) var lastCompletedShortcutName: String?
    @Published private(set) var autoKeepAwakeOnAI: Bool
    @Published private(set) var aiActiveSessionCount = 0
    @Published private(set) var isBusySwitch: QuickSwitchID?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isEnabled = false
    @Published private(set) var isSurfaceVisible = false
    @Published private(set) var isSelectedTab = false
    @Published private(set) var isInteractionSuspended = false
    @Published private(set) var countdownTickDate = Date()

    var onKeepAwakeStateChanged: ((Bool, String?) -> Void)?, onMicrophoneMuteChanged: ((Bool) -> Void)?
    let keepAwake: KeepAwakeController, microphoneMute: MicrophoneMuteController, screenClean: ScreenCleanOverlayController, trackpadRatchet: TrackpadRatchetController

    private let systemToggles: any SystemToggling, preferencesStore: any QuickSwitchesPreferencesStoring
    private let transitionSettleDelay: Duration
    private var preferences: QuickSwitchesPreferences, cancellables: Set<AnyCancellable> = []
    private let observerBag = ObserverTokenBag()
    private var countdownDisplayTimer: Timer?, activeTasks: [String: Task<Void, Never>] = [:]
    private var lastSystemRefreshAt: Date?
    private var needsSystemRefreshOnResume = false
    private var usesLiveSystemBackends: Bool { (systemToggles is SystemToggleService) || microphoneMute.usesLiveHALBackend }

    init(
        keepAwake: KeepAwakeController? = nil, microphoneMute: MicrophoneMuteController? = nil,
        systemToggles: any SystemToggling = SystemToggleService(), screenClean: ScreenCleanOverlayController? = nil,
        trackpadRatchet: TrackpadRatchetController? = nil, preferencesStore: any QuickSwitchesPreferencesStoring = UserDefaultsQuickSwitchesPreferencesStore(),
        transitionSettleDelay: Duration? = nil
    ) {
        let loaded = preferencesStore.load()
        self.preferences = loaded; self.preferencesStore = preferencesStore; self.systemToggles = systemToggles
        let isTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.transitionSettleDelay = transitionSettleDelay ?? (isTest ? .zero : .milliseconds(260))
        if let keepAwake { keepAwake.applyDefaultConfiguration(assertionType: loaded.keepAwakeAssertionType, defaultDuration: loaded.keepAwakeDuration); self.keepAwake = keepAwake }
        else { self.keepAwake = KeepAwakeController(assertionType: loaded.keepAwakeAssertionType, defaultDuration: loaded.keepAwakeDuration) }
        self.microphoneMute = microphoneMute ?? MicrophoneMuteController()
        self.screenClean = screenClean ?? ScreenCleanOverlayController()
        if let trackpadRatchet {
            trackpadRatchet.applyConfiguration(enabled: loaded.trackpadRatchetEnabled, profile: loaded.trackpadRatchetProfile, scope: loaded.trackpadRatchetScope, includeMomentumGlide: loaded.trackpadRatchetMomentumGlide)
            self.trackpadRatchet = trackpadRatchet
        } else {
            self.trackpadRatchet = TrackpadRatchetController(enabled: loaded.trackpadRatchetEnabled, profile: loaded.trackpadRatchetProfile, scope: loaded.trackpadRatchetScope, includeMomentumGlide: loaded.trackpadRatchetMomentumGlide)
        }
        self.visibleSwitches = loaded.visibleSwitches; self.pinnedShortcuts = loaded.pinnedShortcuts; self.autoKeepAwakeOnAI = loaded.autoKeepAwakeOnAI
        bindChildControllers()
    }

    var isCountdownDisplayTimerRunning: Bool { countdownDisplayTimer?.isValid == true }
    var activeSwitchCount: Int { visibleSwitches.count(where: { isSwitchActive($0) }) }

    func preferredPanelHeight() -> CGFloat {
        let rows = max(1, Int(ceil(Double(visibleSwitches.count) / 2.0)))
        return min(520, max(240, 54 + CGFloat(rows) * 56 + CGFloat(max(rows - 1, 0)) * 8 + 46 + 34))
    }

    func onEnable() {
        guard !isEnabled else { return }; isEnabled = true; microphoneMute.start(); trackpadRatchet.setHostActive(true)
        installSystemObservers(); reconcileAIAgentKeepAwake()
        if usesLiveSystemBackends {
            scheduleSystemStatesRefresh(afterSettle: false, includeMicrophone: false)
        } else {
            refreshSystemStates()
        }
        updateCountdownDisplayTimer()
    }

    func onDisable() {
        isEnabled = false; needsSystemRefreshOnResume = false; stopCountdownDisplayTimer()
        activeTasks.values.forEach { $0.cancel() }; activeTasks.removeAll()
        observerBag.removeAll(); microphoneMute.stop(); keepAwake.cleanup(); screenClean.dismiss(); trackpadRatchet.stop()
        runningShortcutName = nil; isBusySwitch = nil
    }

    func setSurfaceVisibility(isVisible: Bool, isSelectedTab: Bool) {
        self.isSurfaceVisible = isVisible; self.isSelectedTab = isSelectedTab
        if isVisible && isSelectedTab {
            if usesLiveSystemBackends {
                if isInteractionSuspended {
                    needsSystemRefreshOnResume = true
                } else if let last = lastSystemRefreshAt, Date().timeIntervalSince(last) < 1.5 {
                    needsSystemRefreshOnResume = false
                } else {
                    needsSystemRefreshOnResume = false
                    scheduleSystemStatesRefresh(afterSettle: true, includeMicrophone: true)
                }
            } else {
                refreshSystemStates()
            }
        } else {
            needsSystemRefreshOnResume = false
            activeTasks["system.refresh"]?.cancel()
            activeTasks.removeValue(forKey: "system.refresh")
        }
        updateCountdownDisplayTimer()
    }

    func setInteractionSuspended(_ suspended: Bool) {
        trackpadRatchet.setLocalInteractionSuspended(suspended)
        guard isInteractionSuspended != suspended else { return }
        isInteractionSuspended = suspended
        if !suspended, isEnabled, isSurfaceVisible, isSelectedTab, needsSystemRefreshOnResume {
            needsSystemRefreshOnResume = false
            scheduleSystemStatesRefresh(afterSettle: false, includeMicrophone: true)
        }
        updateCountdownDisplayTimer()
    }

    func onAIActiveSessionCountChanged(_ count: Int) { aiActiveSessionCount = max(0, count); reconcileAIAgentKeepAwake() }

    func refreshSystemStates() {
        applySystemToggleStates(
            desktopIcons: systemToggles.isDesktopIconsVisible(),
            hiddenFiles: systemToggles.isFinderHiddenFilesVisible(),
            darkMode: systemToggles.isDarkModeEnabled(),
            lowPower: systemToggles.isLowPowerModeEnabled()
        )
        microphoneMute.refresh()
        lastSystemRefreshAt = Date()
    }

    func scheduleSystemStatesRefresh(afterSettle: Bool = false, includeMicrophone: Bool = true) {
        guard isEnabled else { return }
        let toggles = systemToggles
        let settleDelay = afterSettle ? transitionSettleDelay : .zero
        launchTask(key: "system.refresh") { [weak self] in
            if settleDelay > .zero {
                try? await Task.sleep(for: settleDelay)
            }
            guard !Task.isCancelled, let self, self.isEnabled, !self.isInteractionSuspended else { return }
            let sampled = await Task.detached(priority: .utility) {
                (
                    desktopIcons: toggles.isDesktopIconsVisible(),
                    hiddenFiles: toggles.isFinderHiddenFilesVisible(),
                    darkMode: toggles.isDarkModeEnabled(),
                    lowPower: toggles.isLowPowerModeEnabled()
                )
            }.value
            guard !Task.isCancelled, self.isEnabled else { return }
            self.applySystemToggleStates(
                desktopIcons: sampled.desktopIcons,
                hiddenFiles: sampled.hiddenFiles,
                darkMode: sampled.darkMode,
                lowPower: sampled.lowPower
            )
            if includeMicrophone {
                await self.microphoneMute.refreshAsync()
            }
            self.lastSystemRefreshAt = Date()
        }
    }

    private func applySystemToggleStates(desktopIcons: Bool, hiddenFiles: Bool, darkMode: Bool, lowPower: Bool) {
        if isDesktopIconsVisible != desktopIcons { isDesktopIconsVisible = desktopIcons }
        if isFinderHiddenFilesVisible != hiddenFiles { isFinderHiddenFilesVisible = hiddenFiles }
        if isDarkModeEnabled != darkMode { isDarkModeEnabled = darkMode }
        if isLowPowerModeEnabled != lowPower { isLowPowerModeEnabled = lowPower }
    }

    func isSwitchVisible(_ id: QuickSwitchID) -> Bool { visibleSwitches.contains(id) }

    func isSwitchActive(_ id: QuickSwitchID) -> Bool {
        switch id {
        case .keepAwake: keepAwake.isManualActive
        case .aiKeepAwake: autoKeepAwakeOnAI && (keepAwake.agentAutoHold || aiActiveSessionCount > 0)
        case .microphoneMute: microphoneMute.isMuted
        case .darkMode: isDarkModeEnabled
        case .desktopIcons: !isDesktopIconsVisible
        case .hiddenFiles: isFinderHiddenFilesVisible
        case .screenClean: screenClean.isActive
        case .lowPowerMode: isLowPowerModeEnabled
        case .trackpadRatchet: trackpadRatchet.isEnabled
        }
    }

    func toggleSwitch(_ id: QuickSwitchID) {
        errorMessage = nil
        switch id {
        case .keepAwake: toggleKeepAwake()
        case .aiKeepAwake: setAutoKeepAwakeOnAI(!autoKeepAwakeOnAI)
        case .microphoneMute: microphoneMute.toggleMute(); if let err = microphoneMute.lastError { errorMessage = err }
        case .darkMode: let t = !isDarkModeEnabled; runAsyncToggle(id, set: { try await self.systemToggles.setDarkModeEnabled(t); self.isDarkModeEnabled = t }, reload: { self.isDarkModeEnabled = self.systemToggles.isDarkModeEnabled() })
        case .desktopIcons: let t = !isDesktopIconsVisible; runAsyncToggle(id, set: { try await self.systemToggles.setDesktopIconsVisible(t); self.isDesktopIconsVisible = t }, reload: { self.isDesktopIconsVisible = self.systemToggles.isDesktopIconsVisible() })
        case .hiddenFiles: let t = !isFinderHiddenFilesVisible; runAsyncToggle(id, set: { try await self.systemToggles.setFinderHiddenFilesVisible(t); self.isFinderHiddenFilesVisible = t }, reload: { self.isFinderHiddenFilesVisible = self.systemToggles.isFinderHiddenFilesVisible() })
        case .screenClean: if screenClean.isActive { screenClean.dismiss() } else { screenClean.start() }
        case .lowPowerMode: _ = systemToggles.openBatterySettings()
        case .trackpadRatchet: setTrackpadRatchetEnabled(!trackpadRatchet.isEnabled)
        }
    }

    func toggleKeepAwake(duration: KeepAwakeDuration? = nil) {
        keepAwake.toggleManual(duration: duration ?? preferences.keepAwakeDuration)
        if let err = keepAwake.lastError { errorMessage = err }; updateCountdownDisplayTimer()
    }
    func selectKeepAwakeDuration(_ duration: KeepAwakeDuration) {
        preferences.keepAwakeDuration = duration; savePreferences(); keepAwake.startManual(duration: duration)
        if let err = keepAwake.lastError { errorMessage = err }; updateCountdownDisplayTimer()
    }
    func selectKeepAwakeAssertionType(_ type: KeepAwakeAssertionType) {
        preferences.keepAwakeAssertionType = type; savePreferences(); keepAwake.setAssertionType(type)
        if let err = keepAwake.lastError { errorMessage = err }
    }
    func setAutoKeepAwakeOnAI(_ enabled: Bool) {
        guard autoKeepAwakeOnAI != enabled else { return }; autoKeepAwakeOnAI = enabled; preferences.autoKeepAwakeOnAI = enabled; savePreferences(); reconcileAIAgentKeepAwake()
    }
    func setTrackpadRatchetEnabled(_ enabled: Bool) { preferences.trackpadRatchetEnabled = enabled; savePreferences(); trackpadRatchet.setEnabled(enabled, playFeedback: enabled) }
    func selectTrackpadRatchetProfile(_ profile: TrackpadRatchetProfile) {
        preferences.trackpadRatchetEnabled = true; preferences.trackpadRatchetProfile = profile; savePreferences()
        if !trackpadRatchet.isEnabled { trackpadRatchet.setEnabled(true, playFeedback: false) }; trackpadRatchet.setProfile(profile, playFeedback: true)
    }
    func selectTrackpadRatchetScope(_ scope: TrackpadRatchetScope) { preferences.trackpadRatchetScope = scope; savePreferences(); trackpadRatchet.setScope(scope) }
    func setTrackpadRatchetMomentumGlide(_ enabled: Bool) { preferences.trackpadRatchetMomentumGlide = enabled; savePreferences(); trackpadRatchet.setIncludeMomentumGlide(enabled) }
    func playTrackpadRatchetDemo() { trackpadRatchet.playDemoBurst() }

    func setSwitch(_ id: QuickSwitchID, visible: Bool) {
        var u = visibleSwitches
        if visible { if !u.contains(id) { u = QuickSwitchID.allCases.filter { $0 == id || u.contains($0) } } } else { u.removeAll { $0 == id } }
        preferences.visibleSwitches = u; visibleSwitches = preferences.visibleSwitches; savePreferences()
    }
    func resetVisibleSwitchesToDefault() { preferences.visibleSwitches = QuickSwitchID.allCases; visibleSwitches = preferences.visibleSwitches; savePreferences() }

    func refreshAvailableShortcuts() {
        isLoadingShortcuts = true; errorMessage = nil
        launchTask(key: "shortcuts.list") { [weak self] in
            guard let self else { return }; defer { self.isLoadingShortcuts = false }
            do { let items = try await self.systemToggles.listShortcuts(); if !Task.isCancelled { self.availableShortcuts = items } }
            catch is CancellationError { return } catch { self.errorMessage = error.localizedDescription }
        }
    }

    func pinShortcut(_ name: String) {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !pinnedShortcuts.contains(t), pinnedShortcuts.count < QuickSwitchesPreferences.maxPinnedShortcuts else { return }
        updatePinnedShortcuts(pinnedShortcuts + [t])
    }
    func unpinShortcut(_ name: String) { updatePinnedShortcuts(pinnedShortcuts.filter { $0 != name }) }
    func movePinnedShortcut(_ name: String, offset: Int) {
        guard let i = pinnedShortcuts.firstIndex(of: name), pinnedShortcuts.indices.contains(i + offset) else { return }
        var copy = pinnedShortcuts; copy.swapAt(i, i + offset); updatePinnedShortcuts(copy)
    }

    func runPinnedShortcut(_ name: String) {
        errorMessage = nil; runningShortcutName = name; lastCompletedShortcutName = nil
        launchTask(key: "shortcuts.run") { [weak self] in
            guard let self else { return }; defer { if self.runningShortcutName == name { self.runningShortcutName = nil } }
            do { try await self.systemToggles.runShortcut(named: name); if !Task.isCancelled { self.lastCompletedShortcutName = name } }
            catch is CancellationError { return } catch { self.errorMessage = error.localizedDescription }
        }
    }
    func dismissError() { errorMessage = nil }

    private func updatePinnedShortcuts(_ updated: [String]) {
        preferences.pinnedShortcuts = updated; preferences = preferences.normalized(); pinnedShortcuts = preferences.pinnedShortcuts; savePreferences()
    }

    private func bindChildControllers() {
        keepAwake.onStateChanged = { [weak self] isActive, reason in self?.onKeepAwakeStateChanged?(isActive, reason); self?.updateCountdownDisplayTimer() }
        microphoneMute.onMuteStateChanged = { [weak self] in self?.onMicrophoneMuteChanged?($0) }
        for pub in [keepAwake.objectWillChange, microphoneMute.objectWillChange, screenClean.objectWillChange, trackpadRatchet.objectWillChange] {
            pub.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        }
    }

    private func reconcileAIAgentKeepAwake() { keepAwake.setAgentAutoHold(autoKeepAwakeOnAI && aiActiveSessionCount > 0); if let err = keepAwake.lastError { errorMessage = err } }

    private func runAsyncToggle(_ id: QuickSwitchID, set: @escaping @MainActor @Sendable () async throws -> Void, reload: @escaping @MainActor @Sendable () -> Void) {
        isBusySwitch = id
        launchTask(key: "switch.\(id.rawValue)") { [weak self] in
            guard let self else { return }; defer { if self.isBusySwitch == id { self.isBusySwitch = nil } }
            do { try await set() } catch is CancellationError { return } catch { self.errorMessage = error.localizedDescription; reload() }
        }
    }

    private func launchTask(key: String, work: @escaping @MainActor @Sendable () async -> Void) {
        activeTasks[key]?.cancel(); activeTasks[key] = Task { @MainActor [weak self] in defer { self?.activeTasks.removeValue(forKey: key) }; await work() }
    }
    private func savePreferences() { preferencesStore.save(preferences) }

    private func installSystemObservers() {
        observerBag.removeAll()
        observerBag.addDefault(NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in guard let self, self.isEnabled else { return }; self.isLowPowerModeEnabled = self.systemToggles.isLowPowerModeEnabled() }
        })
        observerBag.addDistributed(DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in guard let self, self.isEnabled else { return }; self.isDarkModeEnabled = self.systemToggles.isDarkModeEnabled() }
        })
    }

    private func updateCountdownDisplayTimer() {
        let needs = isEnabled && isSurfaceVisible && isSelectedTab && !isInteractionSuspended && keepAwake.isManualActive && keepAwake.manualExpiresAt != nil
        guard needs else { stopCountdownDisplayTimer(); return }; guard countdownDisplayTimer == nil else { return }
        countdownTickDate = Date()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] t in guard self != nil else { t.invalidate(); return }; Task { @MainActor [weak self] in self?.countdownTickDate = Date() } }
        timer.tolerance = 0.2; RunLoop.main.add(timer, forMode: Self.timerRunLoopMode); countdownDisplayTimer = timer
    }
    private func stopCountdownDisplayTimer() { countdownDisplayTimer?.invalidate(); countdownDisplayTimer = nil }
}
