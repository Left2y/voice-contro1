import SwiftUI

struct PluginTabBarView: View {
    @ObservedObject var registry: PluginRegistry
    var surfaceStyle: MixerSurfaceStyle = .notch

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Namespace private var tabPillNamespace
    private let accent = AudioMixerPlugin.accent

    var body: some View {
        let pillMotion = AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(registry.tabPlugins, id: \.id) { plugin in
                    let isSelected = !registry.isShowingSettings
                        && registry.selectedPlugin?.id == plugin.id
                    Button {
                        registry.selectTab(plugin.id)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: plugin.metadata.symbolName)
                                .font(.system(size: 10.5, weight: .semibold))
                            if isSelected {
                                Text(plugin.metadata.name)
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92, anchor: .leading)))
                            }
                        }
                        .foregroundStyle(isSelected ? accent : Color.white.opacity(0.62))
                        .padding(.horizontal, isSelected ? 9 : 8)
                        .frame(height: 24)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [.white.opacity(0.20), accent.opacity(0.20)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .overlay {
                                        Capsule()
                                            .strokeBorder(
                                                LinearGradient(
                                                    colors: [.white.opacity(0.38), accent.opacity(0.36)],
                                                    startPoint: .top,
                                                    endPoint: .bottom
                                                ),
                                                lineWidth: 0.8
                                            )
                                            .allowsHitTesting(false)
                                    }
                                    .shadow(color: accent.opacity(0.18), radius: 6, x: 0, y: 1)
                                    .matchedGeometryEffect(id: "activeTabPill", in: tabPillNamespace)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.appleTactile(scale: 0.95))
                    .help(plugin.metadata.name)
                    .accessibilityLabel(plugin.metadata.name)
                }
            }
            .padding(2)
            .background(
                Color.black.opacity(
                    reduceTransparency
                        ? MixerLiquidGlassTokens.segmentTrackReducedTransparencyOpacity
                        : MixerLiquidGlassTokens.segmentTrackFillOpacity
                ),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        Color.white.opacity(
                            colorSchemeContrast == .increased
                                ? MixerLiquidGlassTokens.highContrastBorderOpacity
                                : MixerLiquidGlassTokens.cardSubtleBorderOpacity
                        ),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
            .animation(pillMotion, value: registry.selectedTabID)
            .animation(pillMotion, value: registry.isShowingSettings)

            Spacer(minLength: 6)

            MixerGlassGroup(spacing: MixerLiquidGlassTokens.compactGroupSpacing) {
                HStack(spacing: MixerLiquidGlassTokens.compactGroupSpacing) {
                    if surfaceStyle != .desktopWindow {
                        Button {
                            registry.requestOpenControlCenter()
                        } label: {
                            Image(systemName: "macwindow")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.76))
                                .frame(width: 28, height: 28)
                                .mixerGlassControl(Circle(), prominence: .secondary, interactive: true)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.appleTactile(scale: 0.96, hoverScale: 1.04))
                        .help("在独立窗口中打开控制中心")
                        .accessibilityLabel("在独立窗口中打开控制中心")
                    }

                    Button {
                        registry.isShowingSettings.toggle()
                    } label: {
                        Image(systemName: registry.isShowingSettings ? "gearshape.fill" : "gearshape")
                            .font(.system(size: 11, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                            .rotationEffect(.degrees(reduceMotion ? 0 : (registry.isShowingSettings ? 60 : 0)))
                            .foregroundStyle(
                                registry.isShowingSettings
                                    ? accent
                                    : Color.white.opacity(0.76)
                            )
                            .frame(width: 28, height: 28)
                            .mixerGlassControl(
                                Circle(),
                                prominence: registry.isShowingSettings
                                    ? .tinted(accent, opacity: 0.24)
                                    : .secondary,
                                interactive: true
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.appleTactile(scale: 0.96, hoverScale: 1.04))
                    .animation(pillMotion, value: registry.isShowingSettings)
                    .help("插件与刘海槽位设置")
                    .accessibilityLabel("插件与刘海槽位设置")
                }
            }
        }
        .padding(.horizontal, surfaceStyle == .menuBar ? 18 : 2)
        .padding(.top, surfaceStyle == .menuBar ? 10 : 4)
        .padding(.bottom, surfaceStyle == .menuBar ? 6 : 2)
    }
}
