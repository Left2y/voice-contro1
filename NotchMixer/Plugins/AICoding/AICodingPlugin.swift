import Foundation
import SwiftUI

@MainActor
final class AICodingPlugin: IslandPlugin {
    nonisolated static let pluginID = "plugin.ai-coding"

    let id: String = pluginID
    let hasCompactLeadingView = true
    let hasCompactTrailingView = true
    let hasSettingsView = true
    let metadata = PluginMetadata(
        name: "AI 编程",
        symbolName: "sparkles",
        summary: "监控 Antigravity/Claude/Codex/Gemini/Cursor/Copilot 配额、Token 费用与本地会话",
        permissionSummary: "仅读取本机各 AI 工具会话日志、本地 RPC 端口、已有登录态配额与可选 Magpie 网关",
        defaultEnabled: true,
        defaultOrder: 1
    )

    let store: AICodingStore
    private weak var eventBus: PluginEventBus?

    init(store: AICodingStore) { self.store = store }

    convenience init(defaults: UserDefaults = .standard) {
        self.init(store: AICodingStore(defaults: defaults))
    }

    var panelLayoutSpec: PluginPanelLayoutSpec? {
        PluginPanelLayoutSpec(preferredWidth: PluginPanelLayoutSpec.wideWidth) { 456 }
    }

    func onEnable(context: PluginContext) {
        eventBus = context.eventBus
        let bus = context.eventBus
        store.onActiveSessionCountChanged = { [weak bus] in bus?.publish(.aiActiveSessionCountChanged($0)) }
        store.onWaitingApprovalChanged = { [weak bus] in bus?.publish(.aiWaitingForApprovalChanged($0)) }
        store.onKeepAwakePreferenceChanged = { [weak bus] active, reason in
            bus?.publish(.keepAwakeStateChanged(isActive: active, reason: reason))
        }
        store.onAudioDuckRequested = { [weak bus] in bus?.publish(.audioDuckRequested(duration: $0)) }
        store.start()
    }

    func onDisable() {
        if store.activeSessionCount > 0 { eventBus?.publish(.aiActiveSessionCountChanged(0)) }
        store.onActiveSessionCountChanged = nil
        store.onWaitingApprovalChanged = nil
        store.onKeepAwakePreferenceChanged = nil
        store.onAudioDuckRequested = nil
        eventBus = nil
        store.stop()
    }

    func onSurfaceVisibilityChanged(isVisible: Bool, isSelectedTab: Bool) {
        store.setSurfaceVisibility(isVisible: isVisible, isSelectedTab: isSelectedTab)
    }
    func onInteractionSuspensionChanged(isSuspended: Bool) { store.setSuspended(isSuspended) }

    func makeCompactLeadingView() -> AnyView? { AnyView(AICompactLeadingView(store: store)) }
    func makeCompactTrailingView() -> AnyView? { AnyView(AICompactWidgetView(store: store)) }
    func makeCompactPeekView() -> AnyView? { AnyView(AICompactPeekView(store: store)) }
    func makePanelTabView() -> AnyView? { AnyView(AICodingTabView(store: store)) }
    func makeSettingsView() -> AnyView? { AnyView(AICodingSettingsView(store: store)) }
}
