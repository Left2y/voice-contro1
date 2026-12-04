import Foundation
import SwiftUI

struct PluginMetadata: Equatable, Sendable {
    let name: String
    let symbolName: String
    let summary: String
    let permissionSummary: String
    let defaultEnabled: Bool
    let defaultOrder: Int

    init(
        name: String,
        symbolName: String,
        summary: String,
        permissionSummary: String = "无需额外系统权限",
        defaultEnabled: Bool = true,
        defaultOrder: Int = 0
    ) {
        self.name = name
        self.symbolName = symbolName
        self.summary = summary
        self.permissionSummary = permissionSummary
        self.defaultEnabled = defaultEnabled
        self.defaultOrder = defaultOrder
    }
}

@MainActor
struct PluginPanelLayoutSpec {
    nonisolated static let compactWidth: CGFloat = 468
    nonisolated static let wideWidth: CGFloat = 600

    let preferredWidth: CGFloat
    let heightProvider: @MainActor () -> CGFloat

    init(
        preferredWidth: CGFloat = PluginPanelLayoutSpec.compactWidth,
        heightProvider: @escaping @MainActor () -> CGFloat
    ) {
        self.preferredWidth = preferredWidth
        self.heightProvider = heightProvider
    }
}

@MainActor
struct PluginContext {
    let eventBus: PluginEventBus
    let scheduler: PluginScheduler
    let userDefaults: UserDefaults
    let visualRefreshCoordinator: MixerVisualRefreshCoordinator?

    init(
        eventBus: PluginEventBus,
        scheduler: PluginScheduler,
        userDefaults: UserDefaults = .standard,
        visualRefreshCoordinator: MixerVisualRefreshCoordinator? = nil
    ) {
        self.eventBus = eventBus
        self.scheduler = scheduler
        self.userDefaults = userDefaults
        self.visualRefreshCoordinator = visualRefreshCoordinator
    }
}

/// Core contract implemented by every built-in or adapted island extension.
@MainActor
protocol IslandPlugin: AnyObject, Identifiable {
    var id: String { get }
    var metadata: PluginMetadata { get }
    var panelLayoutSpec: PluginPanelLayoutSpec? { get }

    var hasCompactLeadingView: Bool { get }
    var hasCompactTrailingView: Bool { get }
    var hasSettingsView: Bool { get }

    func onEnable(context: PluginContext)
    func onDisable()
    func onSurfaceVisibilityChanged(isVisible: Bool, isSelectedTab: Bool)
    func onInteractionSuspensionChanged(isSuspended: Bool)

    func makeCompactLeadingView() -> AnyView?
    func makeCompactTrailingView() -> AnyView?
    func makeCompactPeekView() -> AnyView?
    func makePanelTabView() -> AnyView?
    func makeSettingsView() -> AnyView?
}

extension IslandPlugin {
    var panelLayoutSpec: PluginPanelLayoutSpec? { nil }
    var hasCompactLeadingView: Bool { makeCompactLeadingView() != nil }
    var hasCompactTrailingView: Bool { makeCompactTrailingView() != nil }
    var hasSettingsView: Bool { makeSettingsView() != nil }

    func onSurfaceVisibilityChanged(isVisible _: Bool, isSelectedTab _: Bool) {}
    func onInteractionSuspensionChanged(isSuspended _: Bool) {}

    func makeCompactLeadingView() -> AnyView? { nil }
    func makeCompactTrailingView() -> AnyView? { nil }
    func makeCompactPeekView() -> AnyView? { nil }
    func makePanelTabView() -> AnyView? { nil }
    func makeSettingsView() -> AnyView? { nil }
}
