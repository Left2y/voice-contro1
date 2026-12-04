import Foundation
import SwiftUI

@MainActor
final class SmartCleanerPlugin: IslandPlugin {
    nonisolated static let pluginID = "plugin.smart-cleaner"

    let id: String = pluginID
    let hasCompactLeadingView = true
    let hasCompactTrailingView = true
    let hasSettingsView = true
    let metadata = PluginMetadata(
        name: "安全清理",
        symbolName: "sparkles.rectangle.stack",
        summary: "开发缓存 Dry-Run 预检瘦身与拖放 App 残留移入废纸篓",
        permissionSummary: "仅扫描白名单外开发缓存与用户残留，删除前强制预检并记录审计日志",
        defaultEnabled: true,
        defaultOrder: 4
    )

    let store: SmartCleanerStore

    init(store: SmartCleanerStore) {
        self.store = store
    }

    convenience init(defaults: UserDefaults = .standard) {
        self.init(store: SmartCleanerStore(defaults: defaults))
    }

    var panelLayoutSpec: PluginPanelLayoutSpec? {
        PluginPanelLayoutSpec(preferredWidth: PluginPanelLayoutSpec.wideWidth) {
            472
        }
    }

    func onEnable(context: PluginContext) {
        // Zero-scan-on-init/hidden rule: scanning starts only when surface becomes active/visible.
    }

    func onDisable() {
        store.setSurfaceActive(isVisible: false, isSelectedTab: false)
        store.setCompactWidgetVisible(false)
        store.stopAllScans()
    }

    func onSurfaceVisibilityChanged(isVisible: Bool, isSelectedTab: Bool) {
        if isVisible && !isSelectedTab {
            store.setCompactWidgetVisible(true)
            store.setSurfaceActive(isVisible: isVisible, isSelectedTab: isSelectedTab)
        } else {
            store.setSurfaceActive(isVisible: isVisible, isSelectedTab: isSelectedTab)
            store.setCompactWidgetVisible(false)
        }
    }

    func onInteractionSuspensionChanged(isSuspended: Bool) {
        store.setInteractionSuspended(isSuspended)
    }

    func makeCompactLeadingView() -> AnyView? {
        AnyView(SmartCleanerCompactLeadingView(store: store))
    }

    func makeCompactTrailingView() -> AnyView? {
        AnyView(SmartCleanerCompactTrailingView(store: store))
    }

    func makeCompactPeekView() -> AnyView? {
        AnyView(SmartCleanerCompactPeekView(store: store))
    }

    func makePanelTabView() -> AnyView? {
        AnyView(SmartCleanerTabView(store: store))
    }

    func makeSettingsView() -> AnyView? {
        AnyView(SmartCleanerSettingsView(store: store))
    }
}
