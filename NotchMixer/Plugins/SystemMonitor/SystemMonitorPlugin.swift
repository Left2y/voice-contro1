import Foundation
import SwiftUI

@MainActor
final class SystemMonitorPlugin: IslandPlugin {
    nonisolated static let pluginID = "plugin.system-monitor"

    let id: String = pluginID
    let hasCompactLeadingView = true
    let hasCompactTrailingView = true
    let hasSettingsView = true
    let metadata = PluginMetadata(
        name: "系统监控",
        symbolName: "waveform.path.ecg",
        summary: "实时监测 P/E 核心、内存压力、网络去重流量、功耗与蓝牙电量",
        permissionSummary: "纯用户态 Mach/IOKit 只读采样，无需 root 或辅助功能权限",
        defaultEnabled: true,
        defaultOrder: 2
    )

    let store: SystemMonitorStore

    init(store: SystemMonitorStore) { self.store = store }
    convenience init(defaults: UserDefaults = .standard) { self.init(store: SystemMonitorStore(defaults: defaults)) }

    var panelLayoutSpec: PluginPanelLayoutSpec? { PluginPanelLayoutSpec(preferredWidth: PluginPanelLayoutSpec.wideWidth) { 464 } }
    func onEnable(context: PluginContext) { store.setEnabled(true) }
    func onDisable() { store.setEnabled(false); store.stop() }

    func onSurfaceVisibilityChanged(isVisible: Bool, isSelectedTab: Bool) {
        if isVisible && !isSelectedTab {
            store.setCompactWidgetVisible(true)
            store.setActive(isVisible: isVisible, isSelectedTab: isSelectedTab)
        } else {
            store.setActive(isVisible: isVisible, isSelectedTab: isSelectedTab)
            store.setCompactWidgetVisible(false)
        }
    }

    func onInteractionSuspensionChanged(isSuspended: Bool) { store.setSuspended(isSuspended) }
    func makeCompactLeadingView() -> AnyView? { AnyView(SystemCompactLeadingView(store: store)) }
    func makeCompactTrailingView() -> AnyView? { AnyView(SystemCompactWidgetView(store: store)) }
    func makeCompactPeekView() -> AnyView? { AnyView(SystemCompactPeekView(store: store)) }
    func makePanelTabView() -> AnyView? { AnyView(SystemMonitorTabView(store: store)) }
    func makeSettingsView() -> AnyView? { AnyView(SystemMonitorSettingsView(store: store)) }
}
