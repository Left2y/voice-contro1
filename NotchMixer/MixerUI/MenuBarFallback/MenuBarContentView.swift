import AppKit
import SwiftUI

struct MenuBarContentView: View {
    let model: AppModel
    @ObservedObject var panelState: MenuBarPanelViewState
    @ObservedObject private var registry: PluginRegistry

    init(model: AppModel, panelState: MenuBarPanelViewState) {
        self.model = model
        self.panelState = panelState
        self.registry = model.pluginRegistry
    }

    var body: some View {
        VStack(spacing: 0) {
            PluginTabBarView(registry: registry, surfaceStyle: .menuBar)
            PluginHairline(opacity: 0.075, horizontalPadding: 16)
            PluginActiveTabContainer(registry: registry, surfaceStyle: .menuBar, isActive: panelState.isPresented, emptyPadding: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .scrollIndicators(.never)
        .onAppear { AppIconCache.shared.prewarm(model.visibleChannels) }
        .onChange(of: panelState.isPresented) { _, presented in
            if presented { AppIconCache.shared.prewarm(model.visibleChannels) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Voice Contro1 状态栏混音面板")
    }
}
