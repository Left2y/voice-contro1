import SwiftUI

struct ControlCenterMainView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var registry: PluginRegistry
    @ObservedObject var viewState: ControlCenterViewState

    @StateObject private var tabViewCache = PluginTabViewCache()
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private let accent = PluginPalette.mint

    var body: some View {
        Group {
            if viewState.isPresented {
                HStack(spacing: 0) {
                    sidebar
                        .frame(width: 228)
                        .frame(maxHeight: .infinity)
                        .background(Color.black.opacity(reduceTransparency ? 0.40 : 0.22))

                    Rectangle()
                        .fill(
                            Color.white.opacity(
                                colorSchemeContrast == .increased
                                    ? MixerLiquidGlassTokens.highContrastBorderOpacity
                                    : MixerLiquidGlassTokens.hairlineOpacity
                            )
                        )
                        .frame(width: 0.5)
                        .frame(maxHeight: .infinity)

                    workspace
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.colorScheme, .dark)
                .environment(\.mixerSurfaceStyle, .desktopWindow)
                .environment(\.mixerGlassColorScheme, registry.glassAppearanceMode.resolvedColorScheme())
                .environment(\.mixerLiquidGlassEnabled, registry.surfaceMaterial == .liquidGlass && !reduceTransparency)
                .onChange(of: registry.enabledPluginIDs) { _, ids in
                    tabViewCache.prune(keeping: ids)
                }
            } else {
                Color.clear
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Voice Contro1")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("控制中心 · v\(model.updateManager.currentVersion.shortString)")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
            .padding(.top, 40)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        sidebarSectionTitle("功能面板")
                        ForEach(registry.enabledPlugins, id: \.id) { plugin in
                            sidebarItem(
                                title: plugin.metadata.name,
                                symbolName: plugin.metadata.symbolName,
                                tint: accent,
                                isSelected: viewState.destination == .plugin(plugin.id)
                            ) {
                                if registry.isShowingSettings {
                                    registry.isShowingSettings = false
                                }
                                registry.selectTab(plugin.id)
                                viewState.destination = .plugin(plugin.id)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        sidebarSectionTitle("外观与扩展")
                        sidebarItem(
                            title: "外观与液态玻璃",
                            symbolName: "sparkles",
                            tint: accent,
                            isSelected: viewState.destination == .appearance
                        ) {
                            viewState.destination = .appearance
                        }
                        sidebarItem(
                            title: "插件与刘海槽位",
                            symbolName: "puzzlepiece.extension",
                            tint: PluginPalette.sky,
                            isSelected: viewState.destination == .plugins
                        ) {
                            viewState.destination = .plugins
                        }
                        sidebarItem(
                            title: "软件更新",
                            symbolName: "arrow.down.circle",
                            tint: accent,
                            isSelected: viewState.destination == .updates,
                            showsBadgeDot: registry.availableUpdateTag != nil
                        ) {
                            viewState.destination = .updates
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)

            Spacer(minLength: 8)

            PluginHairline(horizontalPadding: 14)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.hasRunningOutput ? accent : Color.white.opacity(0.32))
                        .frame(width: 6, height: 6)
                    Text(model.hasRunningOutput ? "\(model.runningOutputCount) 个发声应用" : "等待应用发声")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.84))
                }
                Text(model.outputDeviceName)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.50))
                    .lineLimit(1)

                MixerGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        PluginActionPill(title: "唤起刘海 (⇧⌘M)", color: accent, verticalPadding: 6) {
                            viewState.onRevealNotch?()
                        }
                        Spacer(minLength: 4)
                        AppleRefreshIconButton(
                            size: 28,
                            iconSize: 11,
                            fillOpacity: 0.16,
                            help: "刷新发声应用与输出设备",
                            accessibilityLabel: "刷新发声应用与输出设备",
                            action: { model.refresh() }
                        )
                    }
                }
            }
            .padding(14)
        }
    }

    private func sidebarSectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.45))
            .padding(.horizontal, 8)
            .padding(.bottom, 2)
    }

    private func sidebarItem(
        title: String,
        symbolName: String,
        tint: Color,
        isSelected: Bool,
        showsBadgeDot: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isSelected ? tint : .white.opacity(0.68))
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium, design: .rounded))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.76))
                Spacer()
                if showsBadgeDot {
                    Circle()
                        .fill(accent)
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? tint.opacity(0.18) : Color.clear)
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tint.opacity(0.32), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var workspace: some View {
        switch viewState.destination {
        case let .plugin(pluginID):
            if let plugin = registry.enabledPlugins.first(where: { $0.id == pluginID }),
               let pluginView = tabViewCache.view(for: plugin, enabledPluginIDs: registry.enabledPluginIDs) {
                pluginView
                    .id(plugin.id)
                    .environment(\.mixerSurfaceStyle, .desktopWindow)
                    .environment(\.mixerSurfaceActive, viewState.isPresented)
                    .padding(pluginID == AudioMixerPlugin.pluginID ? 8 : 18)
                    .padding(.top, pluginID == AudioMixerPlugin.pluginID ? 14 : 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(accent.opacity(0.8))
                    Text("该插件未启用")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.9))
                    PluginActionPill(title: "前往插件与槽位管理", color: accent, verticalPadding: 6) {
                        viewState.destination = .plugins
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .appearance:
            LiquidGlassAppearanceStudioView(registry: registry)
                .padding(.top, 14)
        case .plugins:
            PluginSettingsView(
                registry: registry,
                surfaceStyle: .desktopWindow,
                showsGlassAppearanceCard: false
            )
            .padding(.top, 16)
            .padding(.horizontal, 8)
        case .updates:
            SoftwareUpdateWorkspaceView(updateManager: model.updateManager)
                .padding(.top, 14)
        }
    }
}

private struct LiquidGlassAppearanceStudioView: View {
    @ObservedObject var registry: PluginRegistry

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var previewScene: PreviewBackdropScene = .aurora
    private let accent = PluginPalette.mint

    private enum PreviewBackdropScene: String, CaseIterable {
        case aurora = "极光夜色"
        case daylight = "日间渐变"
        case studio = "暖橙霓虹"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("外观与液态玻璃")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("按 macOS 原生 Liquid Glass 调节模糊度、风格、深浅与着色，实时同步所有形态")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.56))
                }
                Spacer()
                PluginActionPill(title: "恢复默认", prominence: .secondary, verticalPadding: 6) {
                    registry.resetGlassAppearanceToDefaults()
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 12)

            PluginHairline(horizontalPadding: 24)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    livePreviewCard
                    nativeStyleCard
                    appearanceAndTintCard
                    opticalSlidersCard
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .softEdgeScrollFade()
            .scrollIndicators(.never)
        }
    }

    private var livePreviewCard: some View {
        let previewWidth: CGFloat = 268
        let previewHeight: CGFloat = 116
        let previewBodyWidth = previewWidth - NotchIslandShape.topCurl * 2
        let previewCornerRadius = NotchIslandShape.bottomCornerRadius(
            in: CGRect(x: 0, y: 0, width: previewWidth, height: previewHeight)
        )
        let config = registry.glassAppearanceConfig
        let liquidActive = config.usesLiquidGlass && !reduceTransparency

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("刘海光学实时预览")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.84))
                Spacer()
                HStack(spacing: 4) {
                    ForEach(PreviewBackdropScene.allCases, id: \.self) { scene in
                        Button {
                            previewScene = scene
                        } label: {
                            Text(scene.rawValue)
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(previewScene == scene ? .white : .white.opacity(0.55))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(previewScene == scene ? accent.opacity(0.26) : Color.white.opacity(0.06))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .top) {
                    previewWallpaper(scene: previewScene)
                        .frame(width: geo.size.width, height: geo.size.height)

                    ZStack(alignment: .top) {
                        liveNotchGlassSurface(
                            config: config,
                            liquidActive: liquidActive,
                            bodyWidth: previewBodyWidth,
                            height: previewHeight,
                            cornerRadius: previewCornerRadius
                        )
                        liveNotchFeatherAndRim(
                            config: config,
                            liquidActive: liquidActive,
                            width: previewWidth,
                            height: previewHeight
                        )
                        simulatedNotchContent
                            .environment(\.mixerGlassColorScheme, config.appearanceMode.resolvedColorScheme())
                            .environment(\.mixerLiquidGlassEnabled, liquidActive)
                    }
                    .frame(width: previewWidth, height: previewHeight, alignment: .top)
                }
            }
            .frame(height: 136)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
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
        }
        .pluginCard(cornerRadius: 20, padding: 10)
    }

    @ViewBuilder
    private func previewWallpaper(scene: PreviewBackdropScene) -> some View {
        switch scene {
        case .aurora:
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.16, blue: 0.30),
                    Color(red: 0.18, green: 0.38, blue: 0.46),
                    Color(red: 0.28, green: 0.18, blue: 0.42)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .overlay {
                HStack(spacing: 28) {
                    Circle().fill(accent.opacity(0.65)).frame(width: 68, height: 68)
                    Circle().fill(PluginPalette.sky.opacity(0.72)).frame(width: 84, height: 84)
                    Circle().fill(Color.purple.opacity(0.62)).frame(width: 60, height: 60)
                }
                .offset(y: 22)
            }
        case .daylight:
            LinearGradient(
                colors: [
                    Color(red: 0.44, green: 0.76, blue: 0.96),
                    Color(red: 0.64, green: 0.88, blue: 0.92),
                    Color(red: 0.88, green: 0.78, blue: 0.86)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .overlay {
                HStack(spacing: 34) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.72)).frame(width: 72, height: 42)
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.yellow.opacity(0.58)).frame(width: 86, height: 50)
                }
                .offset(y: 24)
            }
        case .studio:
            LinearGradient(
                colors: [
                    Color(red: 0.24, green: 0.11, blue: 0.28),
                    Color(red: 0.68, green: 0.28, blue: 0.24),
                    Color(red: 0.94, green: 0.58, blue: 0.26)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .overlay {
                HStack(spacing: 26) {
                    Circle().fill(Color.orange.opacity(0.76)).frame(width: 74, height: 74)
                    Circle().fill(Color.pink.opacity(0.68)).frame(width: 76, height: 76)
                }
                .offset(y: 22)
            }
        }
    }

    @ViewBuilder
    private func liveNotchGlassSurface(
        config: MixerGlassAppearanceConfig,
        liquidActive: Bool,
        bodyWidth: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat
    ) -> some View {
        if liquidActive {
            let glassShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let resolvedScheme = config.appearanceMode.resolvedColorScheme()
            let blur = MixerGlassAppearanceConfig.clampBlur(config.blurAmount)
            let regularWeight: Double = {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    if config.nativeStyle == .clear {
                        return blur <= 0.005 ? 0 : min(max(blur / 0.60, 0), 1)
                    }
                    return 0
                }
                #endif
                return 0
            }()
            let frostWeight: Double = {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    if config.nativeStyle == .clear {
                        return blur <= 0.45 ? 0 : min(max((blur - 0.45) / 0.55, 0), 1) * 0.72
                    }
                    return blur <= 0.005 ? 0 : min(max(blur, 0), 1) * 0.78
                }
                #endif
                return 0.65 + blur * 0.30
            }()

            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let tintColor = config.tintPreset.nsTintColor.map { Color(nsColor: $0) }
                let basePrimary: Glass = config.nativeStyle == .regular ? .regular : .clear
                let primaryGlass: Glass = tintColor.map { basePrimary.tint($0) } ?? basePrimary
                let blendGlass: Glass = tintColor.map { Glass.regular.tint($0) } ?? .regular

                ZStack(alignment: .top) {
                    if regularWeight < 0.999 {
                        Color.clear
                            .glassEffect(primaryGlass.interactive(false), in: glassShape)
                    }
                    if regularWeight > 0.005 {
                        Color.clear
                            .glassEffect(blendGlass.interactive(false), in: glassShape)
                            .opacity(regularWeight)
                    }
                    if frostWeight > 0.005 {
                        glassShape
                            .fill(.ultraThinMaterial)
                            .opacity(frostWeight)
                    }
                }
                .clipShape(glassShape)
                .frame(width: bodyWidth, height: height + cornerRadius)
                .offset(y: -cornerRadius)
                .environment(\.colorScheme, resolvedScheme)
                .allowsHitTesting(false)
            } else {
                legacyPreviewGlass(
                    config: config,
                    bodyWidth: bodyWidth,
                    height: height,
                    cornerRadius: cornerRadius,
                    frostWeight: frostWeight
                )
            }
            #else
            legacyPreviewGlass(
                config: config,
                bodyWidth: bodyWidth,
                height: height,
                cornerRadius: cornerRadius,
                frostWeight: frostWeight
            )
            #endif
        }
    }

    private func legacyPreviewGlass(
        config: MixerGlassAppearanceConfig,
        bodyWidth: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat,
        frostWeight: Double
    ) -> some View {
        let tintColor = config.tintPreset.nsTintColor.map { Color(nsColor: $0) } ?? .clear
        return RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(tintColor)
            }
            .opacity(max(frostWeight, 0.72))
            .frame(width: bodyWidth, height: height + cornerRadius)
            .offset(y: -cornerRadius)
            .environment(\.colorScheme, config.appearanceMode.resolvedColorScheme())
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func liveNotchFeatherAndRim(
        config: MixerGlassAppearanceConfig,
        liquidActive: Bool,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        if liquidActive {
            let feather = MixerLiquidGlassFeather.notchStops(
                height: 240,
                notchHeight: 38,
                clarity: config.clarity,
                darkTint: config.darkTint
            )
            let stops = feather.stops.map {
                Gradient.Stop(color: Color.black.opacity($0.alpha), location: $0.location)
            }
            let usesNativeMacOS26Glass: Bool = {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) { return true }
                #endif
                return false
            }()

            NotchIslandShape()
                .fill(LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom))
                .frame(width: width, height: height)
                .overlay {
                    if !usesNativeMacOS26Glass || colorSchemeContrast == .increased {
                        let rimAlpha = colorSchemeContrast == .increased
                            ? MixerLiquidGlassTokens.highContrastBorderOpacity
                            : MixerLiquidGlassTokens.fallbackBorderOpacity
                        NotchIslandShape(inset: 0.5)
                            .stroke(
                                LinearGradient(
                                    colors: [.clear, .clear, .white.opacity(rimAlpha * 0.55), .white.opacity(rimAlpha)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.5
                            )
                    }
                }
                .allowsHitTesting(false)
        } else {
            let rimAlpha = (reduceTransparency || colorSchemeContrast == .increased)
                ? MixerLiquidGlassTokens.highContrastBorderOpacity
                : MixerLiquidGlassTokens.classicBorderOpacity
            NotchIslandShape()
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black, location: 0.26),
                            .init(color: Color(red: 0.047, green: 0.055, blue: 0.075), location: 0.44),
                            .init(color: Color(red: 0.047, green: 0.055, blue: 0.075), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: width, height: height)
                .overlay {
                    NotchIslandShape(inset: 0.5)
                        .stroke(
                            LinearGradient(
                                colors: [.clear, .clear, .white.opacity(rimAlpha * 0.65), .white.opacity(rimAlpha)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.5
                        )
                }
                .allowsHitTesting(false)
        }
    }

    private var simulatedNotchContent: some View {
        VStack(spacing: 10) {
            Capsule()
                .fill(Color.black)
                .frame(width: 92, height: 18)
                .overlay(alignment: .trailing) {
                    Circle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 6, height: 6)
                        .padding(.trailing, 8)
                }
                .padding(.top, 5)

            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(accent.opacity(0.28))
                    .frame(width: 24, height: 24)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text("应用音量 · 液态玻璃预览")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .mixerGlassTextShadow()
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(0.24))
                        .frame(width: 140, height: 5)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(accent)
                                .frame(width: 96, height: 5)
                        }
                }
                Spacer()
                Text("72%")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
                    .mixerGlassTextShadow()
            }
            .padding(.horizontal, 26)
        }
    }

    private var nativeStyleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("玻璃材质模式 (macOS 原生风格)")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.84))

            HStack(spacing: 10) {
                styleChoiceCard(
                    title: "清透玻璃",
                    subtitle: "Clear · 晶莹透镜边缘",
                    isSelected: registry.surfaceMaterial == .liquidGlass && registry.nativeGlassStyle == .clear
                ) {
                    registry.setSurfaceMaterial(.liquidGlass)
                    registry.setNativeGlassStyle(.clear)
                }
                styleChoiceCard(
                    title: "标准玻璃",
                    subtitle: "Regular · 柔和磨砂质地",
                    isSelected: registry.surfaceMaterial == .liquidGlass && registry.nativeGlassStyle == .regular
                ) {
                    registry.setSurfaceMaterial(.liquidGlass)
                    registry.setNativeGlassStyle(.regular)
                }
                styleChoiceCard(
                    title: "经典纯色",
                    subtitle: "Classic · 纯黑高对比",
                    isSelected: registry.surfaceMaterial == .classic
                ) {
                    registry.setSurfaceMaterial(.classic)
                }
            }
        }
        .pluginCard(cornerRadius: 20, padding: 10)
    }

    private func styleChoiceCard(
        title: String,
        subtitle: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(accent)
                    }
                }
                Text(subtitle)
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.56))
                    .lineLimit(2)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? accent.opacity(0.18) : Color.white.opacity(0.05))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? accent.opacity(0.55) : Color.white.opacity(MixerLiquidGlassTokens.cardSubtleBorderOpacity), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.appleTactile(scale: 0.985, hoverScale: 1.01))
    }

    private var appearanceAndTintCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("玻璃明暗外观 (NSGlassEffectView.appearance)")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.84))
                Picker(
                    "玻璃明暗外观",
                    selection: Binding(
                        get: { registry.glassAppearanceMode },
                        set: { registry.setGlassAppearanceMode($0) }
                    )
                ) {
                    ForEach(MixerGlassAppearanceMode.allCases, id: \.self) { mode in
                        Text(mode.displayTitle).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(registry.surfaceMaterial != .liquidGlass)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("原生光学着色 (tintColor)")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.84))
                HStack(spacing: 10) {
                    ForEach(MixerGlassTintPreset.allCases, id: \.self) { preset in
                        let selected = registry.glassTintPreset == preset
                        Button {
                            registry.setGlassTintPreset(preset)
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(preset.swatchColor)
                                    .frame(width: 11, height: 11)
                                    .overlay {
                                        Circle().stroke(Color.white.opacity(0.35), lineWidth: 0.75)
                                    }
                                Text(preset.displayTitle)
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(selected ? .white : .white.opacity(0.70))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background {
                                Capsule().fill(selected ? Color.white.opacity(0.16) : Color.white.opacity(0.05))
                            }
                            .overlay {
                                Capsule().stroke(selected ? accent.opacity(0.65) : Color.white.opacity(0.08), lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .disabled(registry.surfaceMaterial != .liquidGlass)
            }
        }
        .opacity(registry.surfaceMaterial == .liquidGlass ? 1 : 0.45)
        .pluginCard(padding: 14)
    }

    private var opticalSlidersCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("光学细腻度与可读性调节")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.84))

            if registry.surfaceMaterial == .liquidGlass {
                sliderRow(
                    title: "玻璃模糊度",
                    leadingLabel: "原生清透 0%",
                    trailingLabel: "强模糊 100%",
                    valueText: "\(Int((registry.glassBlur * 100).rounded()))%",
                    value: Binding(get: { registry.glassBlur }, set: { registry.setGlassBlur($0) }),
                    range: MixerGlassAppearanceConfig.blurRange
                )
                sliderRow(
                    title: "玻璃通透度 (刘海渐隐带)",
                    leadingLabel: "偏黑",
                    trailingLabel: "通透",
                    valueText: "\(Int((((registry.glassClarity - MixerGlassAppearanceConfig.clarityRange.lowerBound) / (MixerGlassAppearanceConfig.clarityRange.upperBound - MixerGlassAppearanceConfig.clarityRange.lowerBound)) * 100).rounded()))%",
                    value: Binding(get: { registry.glassClarity }, set: { registry.setGlassClarity($0) }),
                    range: MixerGlassAppearanceConfig.clarityRange
                )
                sliderRow(
                    title: "底部深色晕染 (文字对比度)",
                    leadingLabel: "清透 0%",
                    trailingLabel: "深邃 45%",
                    valueText: "\(Int((registry.glassDarkTint * 100).rounded()))%",
                    value: Binding(get: { registry.glassDarkTint }, set: { registry.setGlassDarkTint($0) }),
                    range: MixerGlassAppearanceConfig.darkTintRange
                )
            } else {
                Text("当前处于「经典纯色」模式，切换到「清透玻璃」或「标准玻璃」后可微调模糊度与光学折射效果。")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .pluginCard(padding: 14)
    }

    private func sliderRow(
        title: String,
        leadingLabel: String,
        trailingLabel: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.82))
                Spacer()
                Text(valueText)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(accent)
            }
            HStack(spacing: 10) {
                Text(leadingLabel)
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
                Slider(value: value, in: range)
                    .tint(accent)
                    .accessibilityLabel(title)
                Text(trailingLabel)
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
            }
        }
    }
}

private struct SoftwareUpdateWorkspaceView: View {
    @ObservedObject var updateManager: AppUpdateManager

    private let accent = PluginPalette.mint

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("软件更新")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("通过 GitHub Releases（\(updateManager.repository)）在线检查、校验并分发更新")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.56))
                }
                Spacer()
                PluginActionPill(
                    title: isBusyCheckingOrInstalling ? "处理中..." : "检查更新",
                    color: accent,
                    verticalPadding: 6
                ) {
                    updateManager.checkForUpdates(userInitiated: true)
                }
                .disabled(isBusyCheckingOrInstalling)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 12)

            PluginHairline(horizontalPadding: 24)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    versionOverviewCard
                    statusCard
                    preferencesCard
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .softEdgeScrollFade()
            .scrollIndicators(.never)
        }
    }

    private var isBusyCheckingOrInstalling: Bool {
        switch updateManager.state {
        case .checking, .downloading, .verifying, .installing:
            return true
        case .idle, .upToDate, .available, .readyToInstall, .failed:
            return false
        }
    }

    private var versionOverviewCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90.circle.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(accent)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("Voice Contro1")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    PluginPillBadge(
                        text: updateManager.currentVersion.displayString,
                        textOpacity: 0.90,
                        fillOpacity: 0.14,
                        design: .monospaced,
                        horizontalPadding: 7,
                        verticalPadding: 2
                    )
                }
                if let checkedAt = updateManager.lastCheckedAt {
                    Text("上次检查：\(formattedDate(checkedAt))")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.52))
                } else {
                    Text("尚未执行在线版本检查")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.52))
                }
            }

            Spacer()

            PluginActionPill(
                title: "GitHub Releases",
                prominence: .secondary,
                verticalPadding: 5
            ) {
                updateManager.openReleasesPage()
            }
        }
        .pluginCard(padding: 14)
    }

    @ViewBuilder
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch updateManager.state {
            case .idle:
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("准备就绪")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("点击「检查更新」向 GitHub 查询最新发布安装包与更新日志。")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.56))
                    }
                    Spacer()
                    PluginActionPill(title: "立即检查", prominence: .primary, verticalPadding: 6) {
                        updateManager.checkForUpdates(userInitiated: true)
                    }
                }

            case .checking:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在连接 GitHub Releases 检查新版本...")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.88))
                    Spacer()
                    PluginActionPill(title: "取消", prominence: .secondary, verticalPadding: 5) {
                        updateManager.cancelDownload()
                    }
                }

            case let .upToDate(checkedAt, latestTag):
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前已是最新版本")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        let latestNote = latestTag.map { "线上最新：\($0) · " } ?? ""
                        Text("\(latestNote)检查时间：\(formattedDate(checkedAt))")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.56))
                    }
                    Spacer()
                }

            case let .available(release):
                availableReleaseView(release)

            case let .downloading(release, progress, downloadedBytes, totalBytes):
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("正在下载 \(release.tagName)")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Spacer()
                        Text(downloadProgressText(progress: progress, downloadedBytes: downloadedBytes, totalBytes: totalBytes))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(accent)
                    }
                    if totalBytes > 0 {
                        ProgressView(value: progress, total: 1.0)
                            .tint(accent)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    HStack {
                        if let assetName = release.preferredAsset?.name {
                            Text(assetName)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.52))
                        }
                        Spacer()
                        PluginActionPill(title: "取消下载", prominence: .secondary, verticalPadding: 5) {
                            updateManager.cancelDownload()
                        }
                    }
                }

            case let .verifying(release):
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在校验安装包完整性...")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("正在验证 \(release.preferredAsset?.name ?? release.tagName) 的 SHA-256 摘要、Bundle ID 与严格签名")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }

            case let .readyToInstall(release, _, mode):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("校验通过：\(release.tagName) 已就绪")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                            Text(
                                mode == .inPlaceReplace
                                    ? "将在退出当前实例后自动原地替换为新版本并重新打开。"
                                    : "当前运行目录不可直接覆盖，点击下方按钮在「下载」文件夹中显示安装包并手动拖入替换。"
                            )
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.60))
                        }
                    }
                    MixerGlassGroup(spacing: 10) {
                        HStack(spacing: 10) {
                            PluginActionPill(
                                title: mode == .inPlaceReplace ? "立即重启并更新" : "在 Finder 中显示安装包",
                                prominence: .primary,
                                verticalPadding: 6
                            ) {
                                updateManager.installPreparedUpdate()
                            }
                            PluginActionPill(title: "稍后再说", prominence: .secondary, verticalPadding: 6) {
                                updateManager.cancelDownload()
                            }
                        }
                    }
                }

            case let .installing(release):
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在退出并升级到 \(release.tagName)，随后将自动重启...")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }

            case let .failed(message, release):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(PluginPalette.amber)
                        Text("更新失败")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    Text(message)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.76))
                        .fixedSize(horizontal: false, vertical: true)
                    MixerGlassGroup(spacing: 10) {
                        HStack(spacing: 10) {
                            PluginActionPill(title: "重试", prominence: .primary, verticalPadding: 5) {
                                if release != nil {
                                    updateManager.downloadAndPrepareUpdate()
                                } else {
                                    updateManager.checkForUpdates(userInitiated: true)
                                }
                            }
                            PluginActionPill(title: "前往 GitHub 手动下载", prominence: .secondary, verticalPadding: 5) {
                                if let release {
                                    updateManager.openRelease(release)
                                } else {
                                    updateManager.openReleasesPage()
                                }
                            }
                        }
                    }
                }
            }
        }
        .pluginCard(padding: 14)
    }

    private func availableReleaseView(_ release: AppReleaseInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("发现新版本：\(release.title)")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        if release.isPrerelease {
                            PluginPillBadge(text: "Pre-release", textOpacity: 0.90, fillOpacity: 0.18, design: .rounded, horizontalPadding: 6, verticalPadding: 1.5)
                                .foregroundStyle(PluginPalette.amber)
                        }
                    }
                    HStack(spacing: 8) {
                        Text(release.version.displayString)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(accent)
                        if let sizeText = release.formattedSize {
                            Text("· \(sizeText)")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .foregroundStyle(.white.opacity(0.56))
                        }
                        if release.preferredAsset?.sha256Digest != nil || release.checksumAssetURL != nil {
                            PluginPillBadge(text: "SHA-256", textOpacity: 0.72, fillOpacity: 0.10, design: .monospaced, horizontalPadding: 5, verticalPadding: 1.5)
                        }
                    }
                }
                Spacer()
            }

            ScrollView(.vertical, showsIndicators: true) {
                Text(release.releaseNotes.isEmpty ? "该 Release 暂未填写更新说明。" : release.releaseNotes)
                    .font(.system(size: 11, weight: .regular, design: .rounded))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 160)
            .padding(10)
            .background(
                Color.black.opacity(MixerLiquidGlassTokens.insetCardFillOpacity),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        Color.white.opacity(MixerLiquidGlassTokens.cardSubtleBorderOpacity),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }

            MixerGlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    if release.preferredAsset != nil {
                        PluginActionPill(title: "下载更新", prominence: .primary, verticalPadding: 6) {
                            updateManager.downloadAndPrepareUpdate()
                        }
                    }
                    PluginActionPill(title: "跳过此版本", prominence: .secondary, verticalPadding: 6) {
                        updateManager.skipRelease(release)
                    }
                    Spacer()
                    PluginActionPill(title: "在 GitHub 查看", prominence: .secondary, verticalPadding: 6) {
                        updateManager.openRelease(release)
                    }
                }
            }
        }
    }

    private var preferencesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("更新策略与校验")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.84))

            PluginToggleRow(
                title: "启动时自动检查更新",
                subtitle: "每 24 小时向 GitHub Releases 检查一次新版本",
                isOn: $updateManager.automaticallyChecksForUpdates
            )

            PluginToggleRow(
                title: "包含预发布版本 (Pre-release)",
                subtitle: "允许检查并安装标记为预发布的测试构建",
                isOn: $updateManager.includePrereleases
            )

            PluginHairline()

            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 10, weight: .semibold))
                Text("分发安全：仅限 HTTPS GitHub 官方域名 · SHA-256 摘要校验 · Bundle ID 与严格 codesign 验签")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
            }
            .foregroundStyle(.white.opacity(0.48))
        }
        .pluginCard(padding: 14)
    }

    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private func downloadProgressText(progress: Double, downloadedBytes: Int64, totalBytes: Int64) -> String {
        let downloaded = ByteCountFormatter.string(fromByteCount: downloadedBytes, countStyle: .file)
        if totalBytes > 0 {
            let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            return "\(downloaded) / \(total) (\(Int((progress * 100).rounded()))%)"
        }
        return downloaded
    }
}
