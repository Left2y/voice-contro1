import SwiftUI

enum AppleMotion {
    static let micro = Animation.spring(duration: 0.16, bounce: 0.0)
    static let snappy = Animation.spring(duration: 0.24, bounce: 0.06)
    static let smooth = Animation.spring(duration: 0.34, bounce: 0.0)
    static let fluid = Animation.spring(duration: 0.44, bounce: 0.04)
    static let gentleFade = Animation.easeOut(duration: 0.16)

    static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? gentleFade : animation
    }

    static func geometry(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

struct AppleTactileButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96
    var hoverBrightness: Double = 0.05

    func makeBody(configuration: Configuration) -> some View {
        TactileBody(configuration: configuration, pressedScale: pressedScale, hoverBrightness: hoverBrightness)
    }

    private struct TactileBody: View {
        let configuration: Configuration
        let pressedScale: CGFloat
        let hoverBrightness: Double
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .brightness(!reduceMotion && isEnabled && isHovered && !configuration.isPressed ? hoverBrightness : 0)
                .opacity(configuration.isPressed && isEnabled ? 0.86 : 1.0)
                .scaleEffect(reduceMotion || !isEnabled ? 1.0 : (configuration.isPressed ? pressedScale : 1.0))
                .animation(AppleMotion.resolve(AppleMotion.micro, reduceMotion: reduceMotion), value: configuration.isPressed)
                .animation(AppleMotion.resolve(AppleMotion.micro, reduceMotion: reduceMotion), value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}

extension ButtonStyle where Self == AppleTactileButtonStyle {
    static func appleTactile(scale: CGFloat = 0.96, hoverBrightness: Double = 0.05) -> AppleTactileButtonStyle {
        AppleTactileButtonStyle(pressedScale: scale, hoverBrightness: hoverBrightness)
    }
}

struct AppleRefreshIconButton: View {
    var isRefreshing: Bool = false
    var size: CGFloat = 26
    var iconSize: CGFloat = 11
    var fillOpacity: Double = 0.08
    let help: String
    let accessibilityLabel: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinTurns: Int = 0
    @State private var continuousSpin = false

    var body: some View {
        let shouldSpin = isRefreshing && !reduceMotion
        Button {
            if !reduceMotion {
                withAnimation(.spring(duration: 0.52, bounce: 0.08)) { spinTurns += 1 }
            }
            action()
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.white.opacity(isRefreshing ? 0.42 : 0.76))
                .rotationEffect(.degrees(Double(spinTurns) * 360))
                .rotationEffect(.degrees(shouldSpin && continuousSpin ? 360 : 0))
                .animation(shouldSpin ? .linear(duration: 0.9).repeatForever(autoreverses: false) : nil, value: continuousSpin)
                .frame(width: size, height: size)
                .background(Color.black.opacity(max(0.32, fillOpacity * 3.5)), in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.24), .white.opacity(0.06), .white.opacity(0.14)],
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
        .disabled(isRefreshing)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .onAppear { updateSpin(shouldSpin) }
        .onChange(of: shouldSpin) { _, active in updateSpin(active) }
    }

    private func updateSpin(_ active: Bool) {
        if active {
            continuousSpin = true
        } else {
            var tx = Transaction(); tx.animation = nil
            withTransaction(tx) { continuousSpin = false }
        }
    }
}

enum PluginPalette {
    static let mint = Color(red: 0.35, green: 0.86, blue: 0.72)
    static let amber = Color(red: 0.96, green: 0.68, blue: 0.25)
    static let coral = Color(red: 0.96, green: 0.44, blue: 0.46)
    static let sky = Color(red: 0.35, green: 0.72, blue: 0.98)
}

struct PluginCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var fillOpacity: Double = 0.045
    var strokeOpacity: Double = 0
    var padding: CGFloat = 10

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let darkFillOpacity = min(max(0.30 + fillOpacity * 2.4, 0.34), 0.56)
        let topRimAlpha = max(strokeOpacity * 2.2, 0.20)
        content
            .padding(padding)
            .background {
                ZStack {
                    shape.fill(Color.black.opacity(darkFillOpacity))
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(0.055), .white.opacity(0.015), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(topRimAlpha),
                            .white.opacity(max(strokeOpacity, 0.065)),
                            .white.opacity(max(strokeOpacity * 1.4, 0.12))
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
            }
    }
}

extension View {
    func pluginCard(
        cornerRadius: CGFloat = 14,
        fillOpacity: Double = 0.045,
        strokeOpacity: Double = 0,
        padding: CGFloat = 10
    ) -> some View {
        modifier(PluginCardModifier(
            cornerRadius: cornerRadius,
            fillOpacity: fillOpacity,
            strokeOpacity: strokeOpacity,
            padding: padding
        ))
    }
}

struct PluginHairline: View {
    var opacity: Double = 0.08
    var horizontalPadding: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(opacity))
            .frame(height: 1)
            .padding(.horizontal, horizontalPadding)
    }
}

struct PluginPillBadge: View {
    let text: String
    var color: Color = .white
    var textOpacity: Double = 0.9
    var fillOpacity: Double = 0.12
    var fontSize: CGFloat = 8.5
    var design: Font.Design = .rounded
    var horizontalPadding: CGFloat = 6
    var verticalPadding: CGFloat = 2

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold, design: design))
            .foregroundStyle(color.opacity(textOpacity))
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(color.opacity(fillOpacity), in: Capsule())
    }
}

struct PluginActionPill: View {
    let title: String
    var systemImage: String? = nil
    var color: Color = PluginPalette.mint
    var fillOpacity: Double = 0.14
    var fontSize: CGFloat = 10.5
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 5
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: fontSize - 1, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            .foregroundStyle(isDisabled ? Color.white.opacity(0.35) : color)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                ZStack {
                    Capsule().fill(Color.black.opacity(0.32))
                    Capsule().fill((isDisabled ? Color.white : color).opacity(fillOpacity))
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                (isDisabled ? Color.white : color).opacity(isDisabled ? 0.12 : 0.34),
                                .white.opacity(0.08)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.appleTactile(scale: 0.96))
        .animation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion), value: isDisabled)
        .disabled(isDisabled)
    }
}

struct PluginToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.88))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
    }
}

struct PluginActiveTabContainer: View {
    @ObservedObject var registry: PluginRegistry
    let surfaceStyle: MixerSurfaceStyle
    let isActive: Bool
    var emptyPadding: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let transitionKey = registry.isShowingSettings ? "__settings__" : (registry.selectedPlugin?.id ?? "__empty__")
        ZStack {
            if registry.isShowingSettings {
                PluginSettingsView(registry: registry, surfaceStyle: surfaceStyle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else if let activePlugin = registry.selectedPlugin,
                      let tabView = activePlugin.makePanelTabView() {
                tabView
                    .id(activePlugin.id)
                    .environment(\.mixerSurfaceStyle, surfaceStyle)
                    .environment(\.mixerSurfaceActive, isActive)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(PluginPalette.mint.opacity(0.8))
                    Text("暂无已启用的插件标签")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.9))
                    PluginActionPill(title: "打开插件设置", color: PluginPalette.mint, verticalPadding: 6) {
                        withAnimation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)) {
                            registry.isShowingSettings = true
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(emptyPadding)
                .transition(.opacity)
            }
        }
        .animation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion), value: transitionKey)
    }
}
