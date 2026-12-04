import Foundation
import SwiftUI

enum PluginSurfaceKind: Hashable, Sendable { case notchCompact, notchExpanded, menuBarPanel }

@MainActor
final class PluginRegistry: ObservableObject {
    enum CompactSlotMode: String, Codable, CaseIterable, Sendable { case followSelectedTab, custom }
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
    @Published var isShowingSettings = false

    let eventBus: PluginEventBus, scheduler: PluginScheduler
    private let userDefaults: UserDefaults, keyPrefix: String
    private weak var visualRefreshCoordinator: MixerVisualRefreshCoordinator?
    private var pluginsByID: [String: any IslandPlugin] = [:], activeSurfaces: Set<PluginSurfaceKind> = [], isInteractionSuspended = false
    private var lastNotifiedVisibility: [String: (isVisible: Bool, isSelectedTab: Bool)] = [:], tabSelectionListeners: [UUID: @MainActor (String?) -> Void] = [:]
    private var preferredStoredTabID, returnTabIDAfterMediaTakeover: String?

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
        if let storedTab = userDefaults.string(forKey: "\(keyPrefix).selectedTab.v1") { preferredStoredTabID = storedTab; selectedTabID = storedTab }
        autoTakeoverCompactOnMusic = userDefaults.object(forKey: "\(keyPrefix).autoTakeoverCompactOnMusic.v1") as? Bool ?? true
    }

    func setVisualRefreshCoordinator(_ coordinator: MixerVisualRefreshCoordinator?) { visualRefreshCoordinator = coordinator }
    var enabledPlugins: [any IslandPlugin] { orderedPlugins.filter { enabledPluginIDs.contains($0.id) } }
    var tabPlugins: [any IslandPlugin] { enabledPlugins.filter { $0.panelLayoutSpec != nil } }
    var selectedPlugin: (any IslandPlugin)? { (selectedTabID.flatMap { id in tabPlugins.first { $0.id == id } }) ?? tabPlugins.first }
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
            enabledPluginIDs.remove(pluginID); lastNotifiedVisibility.removeValue(forKey: pluginID)
            plugin.onSurfaceVisibilityChanged(isVisible: false, isSelectedTab: false); plugin.onDisable(); scheduler.unregisterTasks(forPluginID: pluginID)
            if wasSelected {
                let fallback = tabPlugins.first?.id; preferredStoredTabID = fallback; selectedTabID = fallback
                if let fallback { userDefaults.set(fallback, forKey: key("selectedTab")) } else { userDefaults.removeObject(forKey: key("selectedTab")) }
                notifyTabSelectionListeners()
            }
        }
        reconcileSurfaceVisibility()
    }

    func selectTab(_ pluginID: String) {
        guard enabledPluginIDs.contains(pluginID), pluginsByID[pluginID]?.panelLayoutSpec != nil else { return }
        isShowingSettings = false; returnTabIDAfterMediaTakeover = nil; preferredStoredTabID = pluginID
        if userDefaults.string(forKey: key("selectedTab")) != pluginID { userDefaults.set(pluginID, forKey: key("selectedTab")) }
        guard selectedTabID != pluginID else { return }
        selectedTabID = pluginID; reconcileSurfaceVisibility(); notifyTabSelectionListeners()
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

    func prepareForCompactExpand() {
        guard liveMediaTakeoverPlugin != nil, selectedPlugin?.id != AudioMixerPlugin.pluginID else { return }
        returnTabIDAfterMediaTakeover = selectedTabID; selectedTabID = AudioMixerPlugin.pluginID; reconcileSurfaceVisibility(); notifyTabSelectionListeners()
    }

    func setCompactLeadingPluginID(_ pluginID: String?) { setCompactSlot(.leading, pluginID: pluginID) }
    func setCompactTrailingPluginID(_ pluginID: String?) { setCompactSlot(.trailing, pluginID: pluginID) }

    func setSurface(_ surface: PluginSurfaceKind, active: Bool) {
        if active { guard activeSurfaces.insert(surface).inserted else { return } }
        else { guard activeSurfaces.remove(surface) != nil else { return }; restoreTakeoverIfNotExpanded(shouldRestore: surface == .notchExpanded && !isLiveMediaTakeoverActive) }
        reconcileSurfaceVisibility()
    }

    func notifyInteractionSuspensionChanged(_ isSuspended: Bool) {
        guard isInteractionSuspended != isSuspended else { return }
        isInteractionSuspended = isSuspended; scheduler.setSuspended(isSuspended)
        enabledPlugins.forEach { $0.onInteractionSuspensionChanged(isSuspended: isSuspended) }
    }

    func addTabSelectionListener(_ listener: @escaping @MainActor (String?) -> Void) -> UUID { let t = UUID(); tabSelectionListeners[t] = listener; return t }
    func removeTabSelectionListener(_ token: UUID) { tabSelectionListeners.removeValue(forKey: token) }

    func disableAllForTermination() {
        activeSurfaces.removeAll(); isShowingSettings = false; isLiveMediaTakeoverActive = false; returnTabIDAfterMediaTakeover = nil
        for plugin in enabledPlugins { plugin.onSurfaceVisibilityChanged(isVisible: false, isSelectedTab: false); plugin.onDisable(); scheduler.unregisterTasks(forPluginID: plugin.id) }
        enabledPluginIDs.removeAll(); lastNotifiedVisibility.removeAll(); scheduler.unregisterAll()
    }

    private func enablePluginInstance(_ plugin: any IslandPlugin) {
        enabledPluginIDs.insert(plugin.id)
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
    }

    private func ensureValidSelectedTab(notifyListeners: Bool, persistFallback: Bool) {
        let tabs = tabPlugins; if let selectedTabID, tabs.contains(where: { $0.id == selectedTabID }) { return }
        let next = tabs.first?.id; guard next != selectedTabID else { return }
        selectedTabID = next
        if persistFallback, let next { preferredStoredTabID = next; userDefaults.set(next, forKey: key("selectedTab")) }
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
        let isPanel = activeSurfaces.contains(.notchExpanded) || activeSurfaces.contains(.menuBarPanel), isCompact = activeSurfaces.contains(.notchCompact), curTab = selectedPlugin?.id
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
