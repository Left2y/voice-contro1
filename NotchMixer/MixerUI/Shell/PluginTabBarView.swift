import SwiftUI

struct PluginTabBarView: View {
    @ObservedObject var registry: PluginRegistry
    var surfaceStyle: MixerSurfaceStyle = .notch

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabPillNamespace
    private let accent = AudioMixerPlugin.accent

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(registry.tabPlugins, id: \.id) { plugin in
                    let isSelected = !registry.isShowingSettings
                        && registry.selectedPlugin?.id == plugin.id
                    Button {
                        withAnimation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)) {
                            registry.selectTab(plugin.id)
                        }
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
            .background(Color.black.opacity(0.36), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.16), .white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }

            Spacer(minLength: 6)

            Button {
                withAnimation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)) {
                    registry.isShowingSettings.toggle()
                }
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
                    .background(
                        registry.isShowingSettings
                            ? accent.opacity(0.22)
                            : Color.black.opacity(0.36),
                        in: Circle()
                    )
                    .overlay {
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        (registry.isShowingSettings ? accent : Color.white).opacity(0.28),
                                        .white.opacity(0.08)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                            .allowsHitTesting(false)
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.appleTactile(scale: 0.90))
            .help("插件与刘海槽位设置")
            .accessibilityLabel("插件与刘海槽位设置")
        }
        .padding(.horizontal, surfaceStyle == .menuBar ? 18 : 2)
        .padding(.top, surfaceStyle == .menuBar ? 10 : 4)
        .padding(.bottom, surfaceStyle == .menuBar ? 6 : 2)
    }
}
