import AppKit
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
    var pressedScale: CGFloat = 0.985
    var hoverScale: CGFloat = 1.01
    var hoverBrightness: Double = 0.04

    func makeBody(configuration: Configuration) -> some View {
        TactileBody(
            configuration: configuration,
            pressedScale: pressedScale,
            hoverScale: hoverScale,
            hoverBrightness: hoverBrightness
        )
    }

    private struct TactileBody: View {
        let configuration: Configuration
        let pressedScale: CGFloat
        let hoverScale: CGFloat
        let hoverBrightness: Double
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            let targetScale: CGFloat = (reduceMotion || !isEnabled)
                ? 1.0
                : (configuration.isPressed ? pressedScale : (isHovered ? hoverScale : 1.0))
            configuration.label
                .brightness(!reduceMotion && isEnabled && isHovered && !configuration.isPressed ? hoverBrightness : 0)
                .opacity(configuration.isPressed && isEnabled ? 0.88 : 1.0)
                .scaleEffect(targetScale)
                .animation(
                    reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.09),
                    value: configuration.isPressed
                )
                .animation(
                    reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.14),
                    value: isHovered
                )
                .onHover { isHovered = $0 }
        }
    }
}

extension ButtonStyle where Self == AppleTactileButtonStyle {
    static func appleTactile(
        scale: CGFloat = 0.985,
        hoverScale: CGFloat = 1.01,
        hoverBrightness: Double = 0.04
    ) -> AppleTactileButtonStyle {
        AppleTactileButtonStyle(
            pressedScale: scale,
            hoverScale: hoverScale,
            hoverBrightness: hoverBrightness
        )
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

    var body: some View {
        let shouldSpin = isRefreshing && !reduceMotion
        Button {
            if !reduceMotion {
                withAnimation(.spring(duration: 0.52, bounce: 0.08)) { spinTurns += 1 }
            }
            action()
        } label: {
            Group {
                if shouldSpin {
                    SpinningRefreshGlyph(iconSize: iconSize)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(.white.opacity(isRefreshing ? 0.42 : 0.80))
                        .rotationEffect(.degrees(Double(spinTurns) * 360))
                }
            }
            .frame(width: size, height: size)
            .mixerGlassControl(Circle(), prominence: .secondary, interactive: !isRefreshing)
            .contentShape(Circle())
        }
        .buttonStyle(.appleTactile(scale: 0.96, hoverScale: 1.04))
        .disabled(isRefreshing)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct SpinningRefreshGlyph: View {
    let iconSize: CGFloat
    @State private var rotating = false

    var body: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(.white.opacity(0.42))
            .rotationEffect(.degrees(rotating ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                    rotating = true
                }
            }
    }
}

enum PluginPalette {
    static let mint = Color(red: 0.35, green: 0.86, blue: 0.72)
    static let amber = Color(red: 0.96, green: 0.68, blue: 0.25)
    static let coral = Color(red: 0.96, green: 0.44, blue: 0.46)
    static let sky = Color(red: 0.35, green: 0.72, blue: 0.98)
}

enum MixerLiquidGlassTokens {
    static let insetCardFillOpacity: Double = 0.22
    static let insetCardReducedTransparencyOpacity: Double = 0.40
    static let insetCardClassicWhite: Double = 0.065

    static let cardSubtleBorderOpacity: Double = 0.07
    static let hairlineOpacity: Double = 0.07
    static let classicBorderOpacity: Double = 0.12
    static let fallbackBorderOpacity: Double = 0.24
    static let highContrastBorderOpacity: Double = 0.30

    static let segmentTrackFillOpacity: Double = 0.28
    static let segmentTrackReducedTransparencyOpacity: Double = 0.44

    static let primaryButtonTintRest: Double = 0.92
    static let primaryButtonTintHover: Double = 0.98
    static let primaryButtonTintPressed: Double = 0.80
    static let primaryButtonTintDisabled: Double = 0.38

    static let secondaryButtonTintRest: Double = 0.06
    static let secondaryButtonTintHover: Double = 0.12
    static let secondaryButtonTintPressed: Double = 0.18
    static let secondaryButtonTintDisabled: Double = 0.03

    static let onPrimaryGlassInk = Color(red: 15.0 / 255.0, green: 15.0 / 255.0, blue: 15.0 / 255.0)
    static let onPrimaryGlassDisabledInk = Color(red: 66.0 / 255.0, green: 66.0 / 255.0, blue: 66.0 / 255.0)

    static let darkTextShadowOpacity: Double = 0.32
    static let lightTextShadowOpacity: Double = 0.45
    static let textShadowRadius: CGFloat = 2
    static let textShadowY: CGFloat = 0.5

    static let groupSpacing: CGFloat = 10
    static let compactGroupSpacing: CGFloat = 6
}

struct MixerGlassTextShadowModifier: ViewModifier {
    @Environment(\.mixerLiquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.mixerGlassColorScheme) private var glassColorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if liquidGlassEnabled && !reduceTransparency {
            content.shadow(
                color: glassColorScheme == .light
                    ? Color.white.opacity(MixerLiquidGlassTokens.lightTextShadowOpacity)
                    : Color.black.opacity(MixerLiquidGlassTokens.darkTextShadowOpacity),
                radius: MixerLiquidGlassTokens.textShadowRadius,
                x: 0,
                y: MixerLiquidGlassTokens.textShadowY
            )
        } else {
            content.shadow(color: .clear, radius: 0, x: 0, y: 0)
        }
    }
}

struct PluginCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var fillOpacity: Double = 0.045
    var strokeOpacity: Double = 0
    var padding: CGFloat = 10

    @Environment(\.mixerLiquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let liquidActive = liquidGlassEnabled && !reduceTransparency
        let darkFillOpacity = min(
            max(MixerLiquidGlassTokens.insetCardFillOpacity + max(fillOpacity - 0.045, 0), 0.20),
            0.26
        )
        let hairlineAlpha = colorSchemeContrast == .increased
            ? MixerLiquidGlassTokens.highContrastBorderOpacity
            : (liquidActive
                ? max(strokeOpacity, MixerLiquidGlassTokens.cardSubtleBorderOpacity)
                : (reduceTransparency ? MixerLiquidGlassTokens.highContrastBorderOpacity : MixerLiquidGlassTokens.classicBorderOpacity))
        content
            .padding(padding)
            .background {
                Group {
                    if liquidActive {
                        shape.fill(Color.black.opacity(darkFillOpacity))
                    } else if reduceTransparency {
                        shape.fill(Color.black.opacity(MixerLiquidGlassTokens.insetCardReducedTransparencyOpacity))
                    } else {
                        shape.fill(Color(white: MixerLiquidGlassTokens.insetCardClassicWhite, opacity: 0.92))
                    }
                }
                .allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(hairlineAlpha), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

enum MixerGlassControlProminence: Equatable, Sendable {
    case secondary
    case primary
    case tinted(Color, opacity: Double, separatesTint: Bool = false)
}

struct MixerGlassControlSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var prominence: MixerGlassControlProminence = .secondary
    var isInteractive: Bool = true

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.mixerLiquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let usesLiquidGlass = liquidGlassEnabled && !reduceTransparency
        surfaceBody(content: content, usesLiquidGlass: usesLiquidGlass)
            .onHover { hovering in
                isHovered = isInteractive ? hovering : false
            }
    }

    @ViewBuilder
    private func surfaceBody(content: Content, usesLiquidGlass: Bool) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), usesLiquidGlass {
            nativeGlassBody(content: content)
                .overlay {
                    if colorSchemeContrast == .increased {
                        shape
                            .strokeBorder(
                                Color.white.opacity(MixerLiquidGlassTokens.highContrastBorderOpacity),
                                lineWidth: 0.5
                            )
                            .allowsHitTesting(false)
                    }
                }
        } else if usesLiquidGlass {
            legacyMaterialBody(content: content)
        } else {
            solidFallbackBody(content: content)
        }
        #else
        if usesLiquidGlass {
            legacyMaterialBody(content: content)
        } else {
            solidFallbackBody(content: content)
        }
        #endif
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    @ViewBuilder
    private func nativeGlassBody(content: Content) -> some View {
        switch prominence {
        case .secondary:
            let tintOpacity = isEnabled
                ? (isHovered && isInteractive ? MixerLiquidGlassTokens.secondaryButtonTintHover : MixerLiquidGlassTokens.secondaryButtonTintRest)
                : MixerLiquidGlassTokens.secondaryButtonTintDisabled
            content
                .glassEffect(.clear.tint(.white.opacity(tintOpacity)).interactive(isInteractive), in: shape)

        case .primary:
            let tintOpacity = isEnabled
                ? (isHovered && isInteractive ? MixerLiquidGlassTokens.primaryButtonTintHover : MixerLiquidGlassTokens.primaryButtonTintRest)
                : MixerLiquidGlassTokens.primaryButtonTintDisabled
            let glowOpacity = isEnabled ? (isHovered && isInteractive ? 0.24 : 0.14) : 0
            content
                .glassEffect(.clear.tint(.white.opacity(tintOpacity)).interactive(isInteractive), in: shape)
                .shadow(color: .white.opacity(glowOpacity), radius: 16, x: 0, y: 4)

        case let .tinted(color, opacity, separatesTint):
            if separatesTint {
                let fillOpacity = isEnabled ? opacity : opacity * 0.55
                content
                    .background {
                        shape.fill(color.opacity(fillOpacity)).allowsHitTesting(false)
                    }
                    .glassEffect(.clear.interactive(isInteractive), in: shape)
            } else {
                let tintOpacity = isEnabled
                    ? (isHovered && isInteractive ? min(opacity + 0.08, 0.55) : opacity)
                    : opacity * 0.45
                content
                    .glassEffect(.clear.tint(color.opacity(tintOpacity)).interactive(isInteractive), in: shape)
            }
        }
    }
    #endif

    private func legacyMaterialBody(content: Content) -> some View {
        let tintFill: Color = switch prominence {
        case .secondary:
            .white.opacity(isEnabled ? (isHovered && isInteractive ? 0.12 : 0.06) : 0.03)
        case .primary:
            .white.opacity(isEnabled ? (isHovered && isInteractive ? 0.94 : 0.88) : 0.38)
        case let .tinted(color, opacity, _):
            color.opacity(isEnabled ? opacity : opacity * 0.45)
        }
        let strokeOpacity = colorSchemeContrast == .increased
            ? MixerLiquidGlassTokens.highContrastBorderOpacity
            : MixerLiquidGlassTokens.fallbackBorderOpacity
        return content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(tintFill)
                }
                .allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(strokeOpacity), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }

    private func solidFallbackBody(content: Content) -> some View {
        let fill: Color = switch prominence {
        case .secondary:
            .white.opacity(isEnabled ? (isHovered && isInteractive ? 0.12 : 0.08) : 0.04)
        case .primary:
            .white.opacity(isEnabled ? (isHovered && isInteractive ? 0.98 : 0.94) : 0.45)
        case let .tinted(color, opacity, _):
            color.opacity(isEnabled ? max(opacity, 0.26) : 0.14)
        }
        let strokeOpacity = (reduceTransparency || colorSchemeContrast == .increased)
            ? MixerLiquidGlassTokens.highContrastBorderOpacity
            : MixerLiquidGlassTokens.classicBorderOpacity
        return content
            .background {
                shape.fill(fill).allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(strokeOpacity), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

struct MixerGlassGroup<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder private let content: Content

    @Environment(\.mixerLiquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(
        spacing: CGFloat = MixerLiquidGlassTokens.groupSpacing,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), liquidGlassEnabled && !reduceTransparency {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct SoftEdgeScrollFade: ViewModifier {
    var top: CGFloat = 6
    var bottom: CGFloat = 12

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                if top > 0 {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: top)
                }
                Color.black
                if bottom > 0 {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: bottom)
                }
            }
        }
    }
}

extension View {
    func mixerGlassControl<S: InsettableShape>(
        _ shape: S,
        prominence: MixerGlassControlProminence = .secondary,
        interactive: Bool = true
    ) -> some View {
        modifier(MixerGlassControlSurface(shape: shape, prominence: prominence, isInteractive: interactive))
    }

    func mixerGlassControl<S: InsettableShape>(
        _ shape: S,
        fillOpacity: Double,
        accentTint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        let resolved: MixerGlassControlProminence = if let accentTint {
            .tinted(accentTint, opacity: fillOpacity)
        } else {
            .secondary
        }
        return modifier(MixerGlassControlSurface(shape: shape, prominence: resolved, isInteractive: interactive))
    }

    func mixerGlassTextShadow() -> some View {
        modifier(MixerGlassTextShadowModifier())
    }

    func softEdgeScrollFade(top: CGFloat = 6, bottom: CGFloat = 12) -> some View {
        modifier(SoftEdgeScrollFade(top: top, bottom: bottom))
    }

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
    var opacity: Double = MixerLiquidGlassTokens.hairlineOpacity
    var horizontalPadding: CGFloat = 0

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let effectiveOpacity = colorSchemeContrast == .increased ? max(opacity, 0.22) : opacity
        Rectangle()
            .fill(Color.white.opacity(effectiveOpacity))
            .frame(height: 0.5)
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
    enum Prominence: Equatable, Sendable {
        case tinted
        case secondary
        case primary
    }

    let title: String
    var systemImage: String? = nil
    var color: Color = PluginPalette.mint
    var fillOpacity: Double = 0.18
    var prominence: Prominence = .tinted
    var fontSize: CGFloat = 10.5
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 5
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var foregroundColor: Color {
        switch prominence {
        case .primary:
            return isDisabled ? MixerLiquidGlassTokens.onPrimaryGlassDisabledInk : MixerLiquidGlassTokens.onPrimaryGlassInk
        case .secondary:
            return Color.white.opacity(isDisabled ? 0.40 : 0.88)
        case .tinted:
            return isDisabled ? Color.white.opacity(0.35) : color
        }
    }

    private var resolvedGlassProminence: MixerGlassControlProminence {
        switch prominence {
        case .primary:
            return .primary
        case .secondary:
            return .secondary
        case .tinted:
            return .tinted(color, opacity: fillOpacity)
        }
    }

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
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .mixerGlassControl(Capsule(), prominence: resolvedGlassProminence, interactive: !isDisabled)
            .contentShape(Capsule())
        }
        .buttonStyle(.appleTactile(scale: 0.985, hoverScale: 1.01))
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

@MainActor
final class PluginTabViewCache: ObservableObject {
    private var cachedTabViews: [String: AnyView] = [:]

    func prune(keeping enabledPluginIDs: Set<String>) {
        if cachedTabViews.keys.contains(where: { !enabledPluginIDs.contains($0) }) {
            cachedTabViews = cachedTabViews.filter { enabledPluginIDs.contains($0.key) }
        }
    }

    func view(for plugin: any IslandPlugin, enabledPluginIDs: Set<String>) -> AnyView? {
        prune(keeping: enabledPluginIDs)
        if let existing = cachedTabViews[plugin.id] {
            return existing
        }
        guard let built = plugin.makePanelTabView() else { return nil }
        cachedTabViews[plugin.id] = built
        return built
    }
}

struct PluginActiveTabContainer: View {
    @ObservedObject var registry: PluginRegistry
    let surfaceStyle: MixerSurfaceStyle
    let isActive: Bool
    var emptyPadding: CGFloat = 0

    @StateObject private var tabViewCache = PluginTabViewCache()

    var body: some View {
        ZStack {
            if registry.isShowingSettings {
                PluginSettingsView(registry: registry, surfaceStyle: surfaceStyle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let activePlugin = registry.selectedPlugin,
                      let tabView = tabViewCache.view(for: activePlugin, enabledPluginIDs: registry.enabledPluginIDs) {
                tabView
                    .id(activePlugin.id)
                    .environment(\.mixerSurfaceStyle, surfaceStyle)
                    .environment(\.mixerSurfaceActive, isActive && !registry.isShowingSettings)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(PluginPalette.mint.opacity(0.8))
                    Text("暂无已启用的插件标签")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.9))
                    PluginActionPill(title: "打开插件设置", color: PluginPalette.mint, verticalPadding: 6) {
                        if !registry.isShowingSettings { registry.isShowingSettings = true }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(emptyPadding)
            }
        }
        .onChange(of: registry.enabledPluginIDs) { _, ids in
            tabViewCache.prune(keeping: ids)
        }
    }
}

private struct PluginSendableImageBox: @unchecked Sendable {
    let image: NSImage
}

/// Non-blocking application icon cache shared by plugin views.
/// O(1) in-memory lookups on `@MainActor`; misses resolve LaunchServices/IconServices off the main thread.
@MainActor
final class PluginAppIconCache {
    static let shared = PluginAppIconCache()

    private let images = NSCache<NSString, NSImage>()
    private var missingKeys: Set<String> = []
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    func cachedIcon(bundleID: String? = nil, filePath: String? = nil) -> NSImage? {
        if let bundleID, !bundleID.isEmpty, let cached = images.object(forKey: Self.key(bundleID: bundleID) as NSString) {
            return cached
        }
        if let filePath, !filePath.isEmpty, let cached = images.object(forKey: Self.key(filePath: filePath) as NSString) {
            return cached
        }
        return nil
    }

    func cachedIcon(forKey key: String) -> NSImage? {
        images.object(forKey: key as NSString)
    }

    func prewarmAsync(bundleIDs: [String] = [], filePaths: [String] = []) {
        let filteredBundleIDs = bundleIDs.filter { !$0.isEmpty }.filter {
            let key = Self.key(bundleID: $0)
            return images.object(forKey: key as NSString) == nil && !missingKeys.contains(key) && inFlight[key] == nil
        }
        let filteredPaths = filePaths.filter { !$0.isEmpty }.filter {
            let key = Self.key(filePath: $0)
            return images.object(forKey: key as NSString) == nil && !missingKeys.contains(key) && inFlight[key] == nil
        }
        for bid in filteredBundleIDs {
            _ = startLoadTask(key: Self.key(bundleID: bid), bundleID: bid, filePath: nil)
        }
        for path in filteredPaths {
            _ = startLoadTask(key: Self.key(filePath: path), bundleID: nil, filePath: path)
        }
    }

    func loadIcon(bundleID: String?, filePath: String? = nil) async -> NSImage? {
        let key: String
        if let bundleID, !bundleID.isEmpty {
            key = Self.key(bundleID: bundleID)
        } else if let filePath, !filePath.isEmpty {
            key = Self.key(filePath: filePath)
        } else {
            return nil
        }
        if let cached = images.object(forKey: key as NSString) {
            return cached
        }
        if let filePath, !filePath.isEmpty, let cachedByPath = images.object(forKey: Self.key(filePath: filePath) as NSString) {
            return cachedByPath
        }
        if missingKeys.contains(key) {
            return nil
        }
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = startLoadTask(key: key, bundleID: bundleID, filePath: filePath)
        return await task.value
    }

    private func startLoadTask(key: String, bundleID: String?, filePath: String?) -> Task<NSImage?, Never> {
        let task = Task<NSImage?, Never> { @MainActor [weak self] in
            let box: PluginSendableImageBox? = await Task.detached(priority: .utility) {
                let targetPath: String? = if let bundleID, !bundleID.isEmpty,
                                             let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                    url.path
                } else {
                    filePath
                }
                guard let targetPath, !targetPath.isEmpty else { return nil }
                return PluginSendableImageBox(image: NSWorkspace.shared.icon(forFile: targetPath))
            }.value

            guard let self else { return box?.image }
            self.inFlight.removeValue(forKey: key)
            if let image = box?.image {
                self.images.setObject(image, forKey: key as NSString)
                if let filePath, !filePath.isEmpty {
                    self.images.setObject(image, forKey: Self.key(filePath: filePath) as NSString)
                }
                return image
            } else {
                self.missingKeys.insert(key)
                return nil
            }
        }
        inFlight[key] = task
        return task
    }

    private static func key(bundleID: String) -> String { "bid:\(bundleID)" }
    private static func key(filePath: String) -> String { "path:\(filePath)" }
}

struct PluginAppIconView: View {
    let bundleID: String?
    var filePath: String? = nil
    let fallbackTitle: String
    var size: CGFloat = 28
    var cornerRadius: CGFloat = 7
    var useMusicSymbolFallback: Bool = false
    var accent: Color = PluginPalette.mint

    @State private var loadedIcon: NSImage?

    private var lookupKey: String {
        "\(bundleID ?? "")|\(filePath ?? "")"
    }

    var body: some View {
        let cached = loadedIcon ?? PluginAppIconCache.shared.cachedIcon(bundleID: bundleID, filePath: filePath)
        Group {
            if let cached {
                Image(nsImage: cached)
                    .resizable()
                    .scaledToFit()
            } else if useMusicSymbolFallback {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(accent.opacity(0.16))
                    Image(systemName: "music.note")
                        .font(.system(size: max(10, size * 0.43), weight: .semibold))
                        .foregroundStyle(accent)
                }
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.quaternary)
                    .overlay {
                        Text(fallbackTitle.prefix(1).uppercased())
                            .font(.caption.weight(.semibold))
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: lookupKey) {
            if let immediate = PluginAppIconCache.shared.cachedIcon(bundleID: bundleID, filePath: filePath) {
                if loadedIcon !== immediate { loadedIcon = immediate }
                return
            }
            let resolved = await PluginAppIconCache.shared.loadIcon(bundleID: bundleID, filePath: filePath)
            if !Task.isCancelled, let resolved {
                loadedIcon = resolved
            }
        }
    }
}
