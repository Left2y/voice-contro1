import Foundation
import SwiftUI

@MainActor
final class QuickSwitchesPlugin: IslandPlugin {
    nonisolated static let pluginID = "plugin.quick-switches"

    let id: String = pluginID
    let hasCompactLeadingView = true
    let hasCompactTrailingView = true
    let hasSettingsView = true
    let metadata = PluginMetadata(
        name: "快捷开关",
        symbolName: "switch.2",
        summary: "防休眠、触控板棘轮、AI 联动唤醒、全局麦克风静音与屏幕清洁",
        permissionSummary: "通过原生 CoreAudio/IOPMAssertion 与系统命令控制，无需辅助功能权限",
        defaultEnabled: true,
        defaultOrder: 3
    )

    let store: QuickSwitchesStore
    private let onOpenSettings: (@MainActor @Sendable () -> Void)?
    private var eventSubscription: PluginEventSubscription?

    init(store: QuickSwitchesStore? = nil, defaults: UserDefaults = .standard, onOpenSettings: (@MainActor @Sendable () -> Void)? = nil) {
        self.store = store ?? QuickSwitchesStore(preferencesStore: UserDefaultsQuickSwitchesPreferencesStore(defaults: defaults))
        self.onOpenSettings = onOpenSettings
    }

    var panelLayoutSpec: PluginPanelLayoutSpec? {
        PluginPanelLayoutSpec(preferredWidth: PluginPanelLayoutSpec.compactWidth) { [weak store] in store?.preferredPanelHeight() ?? 340 }
    }

    func onEnable(context: PluginContext) {
        let bus = context.eventBus
        store.onKeepAwakeStateChanged = { [weak bus] active, reason in bus?.publish(.keepAwakeStateChanged(isActive: active, reason: reason)) }
        store.onMicrophoneMuteChanged = { [weak bus] muted in bus?.publish(.microphoneMuteChanged(muted)) }
        eventSubscription?.cancel()
        eventSubscription = bus.subscribe { [weak store] event in
            if case let .aiActiveSessionCountChanged(count) = event { store?.onAIActiveSessionCountChanged(count) }
        }
        store.onEnable()
    }

    func onDisable() {
        eventSubscription?.cancel(); eventSubscription = nil
        store.onKeepAwakeStateChanged = nil; store.onMicrophoneMuteChanged = nil
        store.onDisable()
    }

    func onSurfaceVisibilityChanged(isVisible: Bool, isSelectedTab: Bool) { store.setSurfaceVisibility(isVisible: isVisible, isSelectedTab: isSelectedTab) }
    func onInteractionSuspensionChanged(isSuspended: Bool) { store.setInteractionSuspended(isSuspended) }
    func makeCompactLeadingView() -> AnyView? { AnyView(QuickSwitchesCompactLeadingView(store: store)) }
    func makeCompactTrailingView() -> AnyView? { AnyView(QuickSwitchesCompactTrailingView(store: store)) }
    func makeCompactPeekView() -> AnyView? { AnyView(QuickSwitchesCompactPeekView(store: store)) }
    func makePanelTabView() -> AnyView? { AnyView(QuickSwitchesTabView(store: store, onOpenSettings: onOpenSettings)) }
    func makeSettingsView() -> AnyView? { AnyView(QuickSwitchesSettingsView(store: store)) }
}
