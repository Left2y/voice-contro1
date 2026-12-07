import Foundation
import SwiftUI

enum PluginSurfaceKind: Hashable, Sendable { case notchCompact, notchExpanded, menuBarPanel, desktopWindow }

enum ControlCenterDestination: Hashable, Sendable {
    case plugin(String)
    case appearance
    case plugins
    case updates
}

@MainActor
final class PluginRegistry: ObservableObject {
    enum CompactSlotMode: String, Codable, CaseIterable, Sendable { case followSelectedTab, custom }
    enum SurfaceMaterial: String, Codable, CaseIterable, Sendable { case liquidGlass, classic }
    private enum CompactSlot { case leading, trailing }
    nonisolated static let disabledCompactSlotToken = "__none__"

    @Published private(set) var orderedPlugins: [any IslandPlugin] = []
    @Published private(set) var enabledPluginIDs: Set<String> = []
    @Published private(set) var selectedTabID: String?
    @Published private(set) var compactSlotMode: CompactSlotMode = .followSelectedTab
    @Published private(set) var compactLeadingPluginID: String?
    @Published private(set) var compactTrailingPluginID: String?
    @Published private(set) var autoTakeoverCompactOnMusic: Bool = true
    @Published private(set) var isLiveMediaTakeoverActive: Bool = false
    @Published private(set) var surfaceMaterial: SurfaceMaterial = .liquidGlass
    @Published private(set) var nativeGlassStyle: MixerNativeGlassStyle = .clear
    @Published private(set) var glassAppearanceMode: MixerGlassAppearanceMode = .dark
    @Published private(set) var glassTintPreset: MixerGlassTintPreset = .none
    @Published private(set) var glassBlur: Double = MixerGlassAppearanceConfig.defaultBlur
    @Published private(set) var glassClarity: Double = MixerGlassAppearanceConfig.defaultClarity
    @Published private(set) var glassDarkTint: Double = MixerGlassAppearanceConfig.defaultDarkTint
    @Published private(set) var glassAppearanceConfig = MixerGlassAppearanceConfig()
    @Published private(set) var availableUpdateTag: String?
    @Published var isShowingSettings = false
    var onRequestOpenControlCenter: ((ControlCenterDestination) -> Void)?

    let eventBus: PluginEventBus, scheduler: PluginScheduler
    private let userDefaults: UserDefaults, keyPrefix: String
    private weak var visualRefreshCoordinator: MixerVisualRefreshCoordinator?
    private var pluginsByID: [String: any IslandPlugin] = [:], activeSurfaces: Set<PluginSurfaceKind> = [], isInteractionSuspended = false
    private var cachedEnabledPlugins: [any IslandPlugin] = [], cachedTabPlugins: [any IslandPlugin] = []
    private var lastNotifiedVisibility: [String: (isVisible: Bool, isSelectedTab: Bool)] = [:], tabSelectionListeners: [UUID: @MainActor (String?) -> Void] = [:]
    private var preferredStoredTabID, persistedSelectedTabID, returnTabIDAfterMediaTakeover: String?

    private func key(_ suffix: String) -> String { "\(keyPrefix).\(suffix).v1" }

    init(
        eventBus: PluginEventBus = PluginEventBus(), scheduler: PluginScheduler = PluginScheduler(),
        userDefaults: UserDefaults = .standard, keyPrefix: String = "notchmixer.plugins", visualRefreshCoordinator: MixerVisualRefreshCoordinator? = nil
    ) {
        self.eventBus = eventBus; self.scheduler = scheduler; self.userDefaults = userDefaults; self.keyPrefix = keyPrefix
        self.visualRefreshCoordinator = visualRefreshCoordinator
        compactLeadingPluginID = userDefaults.string(forKey: "\(keyPrefix).compactLeading.v1")
        compactTrailingPluginID = userDefaults.string(forKey: "\(keyPrefix).compactTrailing.v1")
        if let raw = userDefaults.string(forKey: "\(keyPrefix).compactSlotMode.v1"), let m = CompactSlotMode(rawValue: raw) { compactSlotMode = m }
        else { compactSlotMode = (compactLeadingPluginID != nil || compactTrailingPluginID != nil) ? .custom : .followSelectedTab }
        if let storedTab = userDefaults.string(forKey: "\(keyPrefix).selectedTab.v1") {
            preferredStoredTabID = storedTab
            persistedSelectedTabID = storedTab
            selectedTabID = storedTab
        }
        autoTakeoverCompactOnMusic = userDefaults.object(forKey: "\(keyPrefix).autoTakeoverCompactOnMusic.v1") as? Bool ?? true
        if let rawMaterial = userDefaults.string(forKey: "\(keyPrefix).surfaceMaterial.v1"),
           let storedMaterial = SurfaceMaterial(rawValue: rawMaterial) {
            surfaceMaterial = storedMaterial
        }
        if let rawStyle = userDefaults.string(forKey: "\(keyPrefix).nativeGlassStyle.v1"),
           let storedStyle = MixerNativeGlassStyle(rawValue: rawStyle) {
            nativeGlassStyle = storedStyle
        }
        if let rawAppearance = userDefaults.string(forKey: "\(keyPrefix).glassAppearanceMode.v1"),
           let storedAppearance = MixerGlassAppearanceMode(rawValue: rawAppearance) {
            glassAppearanceMode = storedAppearance
        }
        if let rawTint = userDefaults.string(forKey: "\(keyPrefix).glassTintPreset.v1"),
           let storedTint = MixerGlassTintPreset(rawValue: rawTint) {
            glassTintPreset = storedTint
        }
        if let storedBlur = userDefaults.object(forKey: "\(keyPrefix).glassBlur.v1") as? Double {
            glassBlur = MixerGlassAppearanceConfig.clampBlur(storedBlur)
        }
        if let storedClarity = userDefaults.object(forKey: "\(keyPrefix).glassClarity.v1") as? Double {
            glassClarity = MixerGlassAppearanceConfig.clampClarity(storedClarity)
        }
        if let storedDarkTint = userDefaults.object(forKey: "\(keyPrefix).glassDarkTint.v1") as? Double {
            glassDarkTint = MixerGlassAppearanceConfig.clampDarkTint(storedDarkTint)
        }
        syncGlassAppearanceConfig()
    }

    func setVisualRefreshCoordinator(_ coordinator: MixerVisualRefreshCoordinator?) { visualRefreshCoordinator = coordinator }
    var enabledPlugins: [any IslandPlugin] { cachedEnabledPlugins }
    var tabPlugins: [any IslandPlugin] { cachedTabPlugins }
    var selectedPlugin: (any IslandPlugin)? {
        if let selectedTabID,
           enabledPluginIDs.contains(selectedTabID),
           let candidate = pluginsByID[selectedTabID],
           candidate.panelLayoutSpec != nil {
            return candidate
        }
        return cachedTabPlugins.first
    }
    var liveMediaTakeoverPlugin: (any IslandPlugin)? {
        (compactSlotMode == .followSelectedTab && autoTakeoverCompactOnMusic && isLiveMediaTakeoverActive && enabledPluginIDs.contains(AudioMixerPlugin.pluginID)) ? pluginsByID[AudioMixerPlugin.pluginID] : nil
    }
    var compactLeadingPlugin: (any IslandPlugin)? { compactSlotMode == .followSelectedTab ? (liveMediaTakeoverPlugin ?? selectedPlugin) : resolveCompactPlugin(for: compactLeadingPluginID) }
    var compactTrailingPlugin: (any IslandPlugin)? { compactSlotMode == .followSelectedTab ? (liveMediaTakeoverPlugin ?? selectedPlugin) : resolveCompactPlugin(for: compactTrailingPluginID) }
    var compactPeekPlugin: (any IslandPlugin)? { compactSlotMode == .followSelectedTab ? (liveMediaTakeoverPlugin ?? selectedPlugin) : selectedPlugin }
    func plugin(for id: String) -> (any IslandPlugin)? { pluginsByID[id] }
    func isEnabled(_ pluginID: String) -> Bool { enabledPluginIDs.contains(pluginID) }

    func register(_ plugin: any IslandPlugin) {
        guard pluginsByID[plugin.id] == nil else { return }
        pluginsByID[plugin.id] = plugin; rebuildOrderedPlugins()
        if loadEnabledMap()[plugin.id] ?? plugin.metadata.defaultEnabled { enablePluginInstance(plugin) }
        if let pref = preferredStoredTabID, plugin.id == pref, enabledPluginIDs.contains(plugin.id), plugin.panelLayoutSpec != nil, selectedTabID != plugin.id {
            selectedTabID = plugin.id; notifyTabSelectionListeners()
        }
        ensureValidSelectedTab(notifyListeners: false, persistFallback: false); assignDefaultCompactSlotsIfUnset(for: plugin); reconcileSurfaceVisibility()
    }

    func setEnabled(_ enabled: Bool, for pluginID: String) {
        guard let plugin = pluginsByID[pluginID] else { return }
        var stored = loadEnabledMap(); stored[pluginID] = enabled; userDefaults.set(stored, forKey: key("enabled"))
        if enabled {
            guard !enabledPluginIDs.contains(pluginID) else { return }
            enablePluginInstance(plugin); ensureValidSelectedTab(notifyListeners: true, persistFallback: true)
        } else {
            guard enabledPluginIDs.contains(pluginID) else { return }
            if pluginID == AudioMixerPlugin.pluginID { isLiveMediaTakeoverActive = false; restoreTabAfterMediaTakeoverIfNeeded() }
            else if returnTabIDAfterMediaTakeover == pluginID { returnTabIDAfterMediaTakeover = nil }
            let wasSelected = (selectedTabID == pluginID)
            enabledPluginIDs.remove(pluginID); rebuildPluginCaches(); lastNotifiedVisibility.removeValue(forKey: pluginID)
            plugin.onSurfaceVisibilityChanged(isVisible: false, isSelectedTab: false); plugin.onDisable(); scheduler.unregisterTasks(forPluginID: pluginID)
            if wasSelected {
                let fallback = tabPlugins.first?.id; preferredStoredTabID = fallback; selectedTabID = fallback
                if let fallback { persistedSelectedTabID = fallback; userDefaults.set(fallback, forKey: key("selectedTab")) }
                else { persistedSelectedTabID = nil; userDefaults.removeObject(forKey: key("selectedTab")) }
                notifyTabSelectionListeners()
            }
        }
        reconcileSurfaceVisibility()
    }

    func selectTab(_ pluginID: String) {
        guard enabledPluginIDs.contains(pluginID), pluginsByID[pluginID]?.panelLayoutSpec != nil else { return }
        if isShowingSettings { isShowingSettings = false }
        returnTabIDAfterMediaTakeover = nil
        preferredStoredTabID = pluginID
        if persistedSelectedTabID != pluginID {
            persistedSelectedTabID = pluginID
            userDefaults.set(pluginID, forKey: key("selectedTab"))
        }
        guard selectedTabID != pluginID else { return }
        selectedTabID = pluginID
        notifyTabSelectionListeners()
        reconcileSurfaceVisibility()
    }

    func movePlugin(id: String, by delta: Int) {
        guard let cur = orderedPlugins.firstIndex(where: { $0.id == id }) else { return }
        let tgt = min(max(cur + delta, 0), orderedPlugins.count - 1); guard tgt != cur else { return }
        var ids = orderedPlugins.map(\.id); ids.insert(ids.remove(at: cur), at: tgt); setTabOrder(ids)
    }

    func setTabOrder(_ orderedIDs: [String]) { userDefaults.set(orderedIDs, forKey: key("order")); rebuildOrderedPlugins() }
    func setCompactSlotMode(_ mode: CompactSlotMode) { compactSlotMode = mode; userDefaults.set(mode.rawValue, forKey: key("compactSlotMode")); restoreTakeoverIfNotExpanded(shouldRestore: mode == .custom); reconcileSurfaceVisibility() }
    func setAutoTakeoverCompactOnMusic(_ enabled: Bool) { guard autoTakeoverCompactOnMusic != enabled else { return }; autoTakeoverCompactOnMusic = enabled; userDefaults.set(enabled, forKey: key("autoTakeoverCompactOnMusic")); restoreTakeoverIfNotExpanded(shouldRestore: !enabled); reconcileSurfaceVisibility() }
    func setLiveMediaTakeoverActive(_ active: Bool) { guard isLiveMediaTakeoverActive != active else { return }; isLiveMediaTakeoverActive = active; restoreTakeoverIfNotExpanded(shouldRestore: !active); reconcileSurfaceVisibility() }

    private func syncGlassAppearanceConfig() {
        let updated = MixerGlassAppearanceConfig(
            usesLiquidGlass: surfaceMaterial == .liquidGlass,
            nativeStyle: nativeGlassStyle,
            appearanceMode: glassAppearanceMode,
            tintPreset: glassTintPreset,
            blurAmount: glassBlur,
            clarity: glassClarity,
            darkTint: glassDarkTint
        )
        if glassAppearanceConfig != updated {
            glassAppearanceConfig = updated
        }
    }

    func setSurfaceMaterial(_ material: SurfaceMaterial) {
        guard surfaceMaterial != material else { return }
        surfaceMaterial = material
        userDefaults.set(material.rawValue, forKey: key("surfaceMaterial"))
        syncGlassAppearanceConfig()
    }

    func setNativeGlassStyle(_ style: MixerNativeGlassStyle) {
        guard nativeGlassStyle != style else { return }
        nativeGlassStyle = style
        userDefaults.set(style.rawValue, forKey: key("nativeGlassStyle"))
        syncGlassAppearanceConfig()
    }

    func setGlassAppearanceMode(_ mode: MixerGlassAppearanceMode) {
        guard glassAppearanceMode != mode else { return }
        glassAppearanceMode = mode
        userDefaults.set(mode.rawValue, forKey: key("glassAppearanceMode"))
        syncGlassAppearanceConfig()
    }

    func setGlassTintPreset(_ preset: MixerGlassTintPreset) {
        guard glassTintPreset != preset else { return }
        glassTintPreset = preset
        userDefaults.set(preset.rawValue, forKey: key("glassTintPreset"))
        syncGlassAppearanceConfig()
    }

    func setGlassBlur(_ blur: Double) {
        let clamped = MixerGlassAppearanceConfig.clampBlur(blur)
        guard abs(glassBlur - clamped) > 0.0005 else { return }
        glassBlur = clamped
        userDefaults.set(clamped, forKey: key("glassBlur"))
        syncGlassAppearanceConfig()
    }

    func setGlassClarity(_ clarity: Double) {
        let clamped = MixerGlassAppearanceConfig.clampClarity(clarity)
        guard abs(glassClarity - clamped) > 0.0005 else { return }
        glassClarity = clamped
        userDefaults.set(clamped, forKey: key("glassClarity"))
        syncGlassAppearanceConfig()
    }

    func setGlassDarkTint(_ tint: Double) {
        let clamped = MixerGlassAppearanceConfig.clampDarkTint(tint)
        guard abs(glassDarkTint - clamped) > 0.0005 else { return }
        glassDarkTint = clamped
        userDefaults.set(clamped, forKey: key("glassDarkTint"))
        syncGlassAppearanceConfig()
    }

    func resetGlassAppearanceToDefaults() {
        surfaceMaterial = .liquidGlass
        nativeGlassStyle = .clear
        glassAppearanceMode = .dark
        glassTintPreset = .none
        glassBlur = MixerGlassAppearanceConfig.defaultBlur
        glassClarity = MixerGlassAppearanceConfig.defaultClarity
        glassDarkTint = MixerGlassAppearanceConfig.defaultDarkTint
        userDefaults.set(surfaceMaterial.rawValue, forKey: key("surfaceMaterial"))
        userDefaults.set(nativeGlassStyle.rawValue, forKey: key("nativeGlassStyle"))
        userDefaults.set(glassAppearanceMode.rawValue, forKey: key("glassAppearanceMode"))
        userDefaults.set(glassTintPreset.rawValue, forKey: key("glassTintPreset"))
        userDefaults.set(glassBlur, forKey: key("glassBlur"))
        userDefaults.set(glassClarity, forKey: key("glassClarity"))
        userDefaults.set(glassDarkTint, forKey: key("glassDarkTint"))
        syncGlassAppearanceConfig()
    }

    func setAvailableUpdateTag(_ tag: String?) {
        let normalized = tag?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = (normalized?.isEmpty == false) ? normalized : nil
        guard availableUpdateTag != resolved else { return }
        availableUpdateTag = resolved
    }

    func requestOpenControlCenter(_ destination: ControlCenterDestination? = nil) {
        let resolved: ControlCenterDestination
        if let destination {
            resolved = destination
        } else if isShowingSettings {
            resolved = .plugins
        } else {
            resolved = .plugin(selectedTabID ?? AudioMixerPlugin.pluginID)
        }
        if case let .plugin(pluginID) = resolved {
            if isShowingSettings { isShowingSettings = false }
            selectTab(pluginID)
        }
        onRequestOpenControlCenter?(resolved)
    }

    func prepareForCompactExpand() {
        guard liveMediaTakeoverPlugin != nil, selectedPlugin?.id != AudioMixerPlugin.pluginID else { return }
        returnTabIDAfterMediaTakeover = selectedTabID; selectedTabID = AudioMixerPlugin.pluginID; notifyTabSelectionListeners(); reconcileSurfaceVisibility()
    }

    func setCompactLeadingPluginID(_ pluginID: String?) { setCompactSlot(.leading, pluginID: pluginID) }
    func setCompactTrailingPluginID(_ pluginID: String?) { setCompactSlot(.trailing, pluginID: pluginID) }

    func setSurface(_ surface: PluginSurfaceKind, active: Bool) {
        if active { guard activeSurfaces.insert(surface).inserted else { return } }
        else { guard activeSurfaces.remove(surface) != nil else { return }; restoreTakeoverIfNotExpanded(shouldRestore: surface == .notchExpanded && !isLiveMediaTakeoverActive) }
        reconcileSurfaceVisibility()
    }

    func isSurfaceActive(_ surface: PluginSurfaceKind) -> Bool {
        activeSurfaces.contains(surface)
    }

    func notifyInteractionSuspensionChanged(_ isSuspended: Bool) {
        guard isInteractionSuspended != isSuspended else { return }
        isInteractionSuspended = isSuspended; scheduler.setSuspended(isSuspended)
        enabledPlugins.forEach { $0.onInteractionSuspensionChanged(isSuspended: isSuspended) }
    }

    func addTabSelectionListener(_ listener: @escaping @MainActor (String?) -> Void) -> UUID { let t = UUID(); tabSelectionListeners[t] = listener; return t }
    func removeTabSelectionListener(_ token: UUID) { tabSelectionListeners.removeValue(forKey: token) }

    func disableAllForTermination() {
        activeSurfaces.removeAll()
        if isShowingSettings { isShowingSettings = false }
        if isLiveMediaTakeoverActive { isLiveMediaTakeoverActive = false }
        returnTabIDAfterMediaTakeover = nil
        for plugin in cachedEnabledPlugins { plugin.onSurfaceVisibilityChanged(isVisible: false, isSelectedTab: false); plugin.onDisable(); scheduler.unregisterTasks(forPluginID: plugin.id) }
        enabledPluginIDs.removeAll(); rebuildPluginCaches(); lastNotifiedVisibility.removeAll(); scheduler.unregisterAll()
    }

    private func enablePluginInstance(_ plugin: any IslandPlugin) {
        enabledPluginIDs.insert(plugin.id)
        rebuildPluginCaches()
        plugin.onEnable(context: PluginContext(eventBus: eventBus, scheduler: scheduler, userDefaults: userDefaults, visualRefreshCoordinator: visualRefreshCoordinator))
        if isInteractionSuspended { plugin.onInteractionSuspensionChanged(isSuspended: true) }
    }

    private func setCompactSlot(_ slot: CompactSlot, pluginID: String?) {
        let p = pluginID ?? Self.disabledCompactSlotToken; compactSlotMode = .custom; userDefaults.set(CompactSlotMode.custom.rawValue, forKey: key("compactSlotMode"))
        switch slot {
        case .leading: compactLeadingPluginID = p; userDefaults.set(p, forKey: key("compactLeading"))
        case .trailing: compactTrailingPluginID = p; userDefaults.set(p, forKey: key("compactTrailing"))
        }
        reconcileSurfaceVisibility()
    }

    private func restoreTakeoverIfNotExpanded(shouldRestore: Bool) { if shouldRestore, !activeSurfaces.contains(.notchExpanded) { restoreTabAfterMediaTakeoverIfNeeded() } }

    private func restoreTabAfterMediaTakeoverIfNeeded() {
        guard let ret = returnTabIDAfterMediaTakeover else { return }
        returnTabIDAfterMediaTakeover = nil
        guard enabledPluginIDs.contains(ret), pluginsByID[ret]?.panelLayoutSpec != nil, selectedTabID != ret else { return }
        selectedTabID = ret; notifyTabSelectionListeners()
    }

    private func rebuildOrderedPlugins() {
        let idx = Dictionary((userDefaults.stringArray(forKey: key("order")) ?? []).enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        orderedPlugins = pluginsByID.values.sorted { l, r in
            switch (idx[l.id], idx[r.id]) {
            case let (a?, b?): return a < b; case (_?, nil): return true; case (nil, _?): return false
            case (nil, nil): return l.metadata.defaultOrder != r.metadata.defaultOrder ? l.metadata.defaultOrder < r.metadata.defaultOrder : l.id < r.id
            }
        }
        rebuildPluginCaches()
    }

    private func rebuildPluginCaches() {
        let enabled = orderedPlugins.filter { enabledPluginIDs.contains($0.id) }
        cachedEnabledPlugins = enabled
        cachedTabPlugins = enabled.filter { $0.panelLayoutSpec != nil }
    }

    private func ensureValidSelectedTab(notifyListeners: Bool, persistFallback: Bool) {
        let tabs = tabPlugins; if let selectedTabID, tabs.contains(where: { $0.id == selectedTabID }) { return }
        let next = tabs.first?.id; guard next != selectedTabID else { return }
        selectedTabID = next
        if persistFallback, let next { preferredStoredTabID = next; persistedSelectedTabID = next; userDefaults.set(next, forKey: key("selectedTab")) }
        if notifyListeners { notifyTabSelectionListeners() }
    }

    private func assignDefaultCompactSlotsIfUnset(for plugin: any IslandPlugin) {
        guard enabledPluginIDs.contains(plugin.id) else { return }
        if userDefaults.string(forKey: key("compactLeading")) == nil, plugin.hasCompactLeadingView, compactLeadingPluginID == nil || plugin.id == AudioMixerPlugin.pluginID { compactLeadingPluginID = plugin.id }
        if userDefaults.string(forKey: key("compactTrailing")) == nil, plugin.hasCompactTrailingView, compactTrailingPluginID == nil || plugin.id == AudioMixerPlugin.pluginID { compactTrailingPluginID = plugin.id }
    }

    private func resolveCompactPlugin(for configuredID: String?) -> (any IslandPlugin)? {
        guard let configuredID, configuredID != Self.disabledCompactSlotToken, enabledPluginIDs.contains(configuredID) else { return nil }
        return pluginsByID[configuredID]
    }

    private func reconcileSurfaceVisibility() {
        let isPanel = activeSurfaces.contains(.notchExpanded) || activeSurfaces.contains(.menuBarPanel) || activeSurfaces.contains(.desktopWindow), isCompact = activeSurfaces.contains(.notchCompact), curTab = selectedPlugin?.id
        var compactIDs = Set<String>()
        if isCompact { if let id = compactLeadingPlugin?.id { compactIDs.insert(id) }; if let id = compactTrailingPlugin?.id { compactIDs.insert(id) } }
        scheduler.updateVisibility(isPanelVisible: isPanel, isCompactVisible: isCompact, selectedPluginID: curTab, compactPluginIDs: compactIDs)
        for p in enabledPlugins {
            let sel = isPanel && (p.id == curTab), vis = sel || compactIDs.contains(p.id), prev = lastNotifiedVisibility[p.id]
            if prev?.isVisible != vis || prev?.isSelectedTab != sel { lastNotifiedVisibility[p.id] = (vis, sel); p.onSurfaceVisibilityChanged(isVisible: vis, isSelectedTab: sel) }
        }
    }

    private func notifyTabSelectionListeners() { let cur = selectedPlugin?.id; tabSelectionListeners.values.forEach { $0(cur) } }
    private func loadEnabledMap() -> [String: Bool] { (userDefaults.dictionary(forKey: key("enabled")) ?? [:]).compactMapValues { $0 as? Bool } }
}
