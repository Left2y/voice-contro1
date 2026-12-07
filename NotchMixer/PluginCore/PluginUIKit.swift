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
            .mixerGlassControl(Circle(), fillOpacity: max(0.20, fillOpacity * 2.5))
            .contentShape(Circle())
        }
        .buttonStyle(.appleTactile(scale: 0.90))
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

struct PluginCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var fillOpacity: Double = 0.045
    var strokeOpacity: Double = 0
    var padding: CGFloat = 10

    @Environment(\.mixerLiquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let liquidActive = liquidGlassEnabled && !reduceTransparency
        let darkFillOpacity = liquidActive
            ? min(max(0.36 + fillOpacity * 1.4, 0.38), 0.52)
            : min(max(0.72 + fillOpacity * 0.8, 0.74), 0.86)
        let topRimAlpha = max(strokeOpacity * 2.0, 0.18)
        content
            .padding(padding)
            .background {
                ZStack {
                    shape.fill(Color.black.opacity(darkFillOpacity))
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(0.045), .white.opacity(0.010), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
                .allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(topRimAlpha),
                            .white.opacity(max(strokeOpacity, 0.05)),
                            .white.opacity(max(strokeOpacity * 1.2, 0.09))
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
            }
    }
}

struct MixerGlassControlSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var fillOpacity: Double = 0.22
    var accentTint: Color? = nil

    @Environment(\.mixerLiquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let usesLiquidGlass = liquidGlassEnabled && !reduceTransparency
        let tintBase = accentTint ?? .black
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), usesLiquidGlass {
            content
                .background {
                    shape
                        .fill(tintBase.opacity(fillOpacity))
                        .allowsHitTesting(false)
                }
                .glassEffect(.clear, in: shape)
        } else {
            fallbackBody(content: content, tintBase: tintBase)
        }
        #else
        fallbackBody(content: content, tintBase: tintBase)
        #endif
    }

    private func fallbackBody(content: Content, tintBase: Color) -> some View {
        content
            .background {
                shape
                    .fill(tintBase.opacity(max(fillOpacity, 0.34)))
                    .allowsHitTesting(false)
            }
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.24), .white.opacity(0.06), .white.opacity(0.14)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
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
        fillOpacity: Double = 0.22,
        accentTint: Color? = nil
    ) -> some View {
        modifier(MixerGlassControlSurface(shape: shape, fillOpacity: fillOpacity, accentTint: accentTint))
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
