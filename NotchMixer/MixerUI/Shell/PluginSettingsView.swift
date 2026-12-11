import SwiftUI

struct PluginSettingsView: View {
    @ObservedObject var registry: PluginRegistry
    var surfaceStyle: MixerSurfaceStyle = .notch
    var showsGlassAppearanceCard: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedPluginID: String?
    private let accent = PluginPalette.mint

    private enum InlineGlassMode: Hashable {
        case clear, regular, classic
    }

    private var inlineGlassMode: InlineGlassMode {
        guard registry.surfaceMaterial == .liquidGlass else { return .classic }
        return registry.nativeGlassStyle == .regular ? .regular : .clear
    }

    var body: some View {
        let isSpacious = surfaceStyle.usesSpaciousLayout
        let sidePad: CGFloat = isSpacious ? 16 : 2
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(surfaceStyle == .desktopWindow ? "插件与刘海槽位" : "扩展与槽位")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("开关插件、调整标签顺序与刘海左右微件")
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.46))
                }
                Spacer()
                if surfaceStyle != .desktopWindow {
                    MixerGlassGroup(spacing: MixerLiquidGlassTokens.compactGroupSpacing) {
                        HStack(spacing: MixerLiquidGlassTokens.compactGroupSpacing) {
                            PluginActionPill(title: "独立窗口", prominence: .secondary, verticalPadding: 6) {
                                registry.requestOpenControlCenter(.appearance)
                            }
                            PluginActionPill(title: "完成", color: accent, prominence: .tinted, verticalPadding: 6) {
                                if registry.isShowingSettings { registry.isShowingSettings = false }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, isSpacious ? 18 : 2)
            .padding(.vertical, 8)

            PluginHairline(horizontalPadding: sidePad)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    if showsGlassAppearanceCard {
                        glassAppearanceCard
                    }
                    if surfaceStyle != .desktopWindow {
                        softwareUpdateCard
                    }
                    compactSlotsCard
                    Text("已注册插件").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.76))
                    ForEach(Array(registry.orderedPlugins.enumerated()), id: \.element.id) { index, plugin in
                        pluginRow(plugin: plugin, index: index, total: registry.orderedPlugins.count)
                    }
                }
                .padding(.horizontal, sidePad)
                .padding(.vertical, 10)
            }
            .softEdgeScrollFade()
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity)
        }
    }

    private var softwareUpdateCard: some View {
        let current = AppSemanticVersion.current()
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("软件更新")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.88))
                    if let availableTag = registry.availableUpdateTag {
                        PluginPillBadge(
                            text: "新版本 \(availableTag)",
                            textOpacity: 0.96,
                            fillOpacity: 0.22,
                            design: .rounded,
                            horizontalPadding: 6,
                            verticalPadding: 1.5
                        )
                        .foregroundStyle(accent)
                    }
                }
                Text("当前版本 \(current.displayString) · GitHub 分发")
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
            }
            Spacer(minLength: 6)
            PluginActionPill(
                title: registry.availableUpdateTag != nil ? "查看更新" : "检查更新",
                color: accent,
                fillOpacity: 0.16,
                fontSize: 9.5,
                horizontalPadding: 9,
                verticalPadding: 4
            ) {
                registry.requestOpenControlCenter(.updates)
            }
        }
        .pluginCard()
    }

    private var glassAppearanceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("外观与液态玻璃").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.84))
                Spacer()
                if registry.surfaceMaterial == .liquidGlass {
                    Button("恢复默认") {
                        registry.resetGlassAppearanceToDefaults()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent.opacity(0.88))
                }
            }

            Picker(
                "外观材质",
                selection: Binding<InlineGlassMode>(
                    get: { inlineGlassMode },
                    set: { next in
                        switch next {
                        case .clear:
                            registry.setSurfaceMaterial(.liquidGlass)
                            registry.setNativeGlassStyle(.clear)
                        case .regular:
                            registry.setSurfaceMaterial(.liquidGlass)
                            registry.setNativeGlassStyle(.regular)
                        case .classic:
                            registry.setSurfaceMaterial(.classic)
                        }
                    }
                )
            ) {
                Text("清透玻璃").tag(InlineGlassMode.clear)
                Text("标准玻璃").tag(InlineGlassMode.regular)
                Text("经典纯色").tag(InlineGlassMode.classic)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if registry.surfaceMaterial == .liquidGlass {
                HStack(spacing: 8) {
                    Picker(
                        "深浅",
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

                    HStack(spacing: 4) {
                        ForEach(MixerGlassTintPreset.allCases, id: \.self) { preset in
                            let selected = registry.glassTintPreset == preset
                            Button {
                                registry.setGlassTintPreset(preset)
                            } label: {
                                Circle()
                                    .fill(preset.swatchColor)
                                    .frame(width: 12, height: 12)
                                    .overlay {
                                        Circle()
                                            .stroke(selected ? Color.white : Color.white.opacity(0.25), lineWidth: selected ? 1.5 : 0.75)
                                    }
                            }
                            .buttonStyle(.plain)
                            .help(preset.displayTitle)
                            .accessibilityLabel("着色 \(preset.displayTitle)")
                        }
                    }
                }

                glassSliderRow(
                    title: "玻璃模糊度",
                    leadingLabel: "清透",
                    trailingLabel: "强模糊",
                    valueText: "\(Int((registry.glassBlur * 100).rounded()))%",
                    value: Binding(get: { registry.glassBlur }, set: { registry.setGlassBlur($0) }),
                    range: MixerGlassAppearanceConfig.blurRange
                )
                glassSliderRow(
                    title: "玻璃通透度",
                    leadingLabel: "偏黑",
                    trailingLabel: "通透",
                    valueText: "\(Int((((registry.glassClarity - MixerGlassAppearanceConfig.clarityRange.lowerBound) / (MixerGlassAppearanceConfig.clarityRange.upperBound - MixerGlassAppearanceConfig.clarityRange.lowerBound)) * 100).rounded()))%",
                    value: Binding(get: { registry.glassClarity }, set: { registry.setGlassClarity($0) }),
                    range: MixerGlassAppearanceConfig.clarityRange
                )
                glassSliderRow(
                    title: "底部深色晕染",
                    leadingLabel: "清透",
                    trailingLabel: "深邃",
                    valueText: "\(Int((registry.glassDarkTint * 100).rounded()))%",
                    value: Binding(get: { registry.glassDarkTint }, set: { registry.setGlassDarkTint($0) }),
                    range: MixerGlassAppearanceConfig.darkTintRange
                )
            } else {
                Text("当前使用纯黑经典卡片外观，可随时切回原生液态玻璃")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
            }
        }
        .pluginCard()
    }

    private func glassSliderRow(
        title: String,
        leadingLabel: String,
        trailingLabel: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.76))
                Spacer()
                Text(valueText)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.62))
            }
            HStack(spacing: 8) {
                Text(leadingLabel)
                    .font(.system(size: 8.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
                Slider(value: value, in: range)
                    .controlSize(.mini)
                    .tint(accent)
                    .accessibilityLabel(title)
                Text(trailingLabel)
                    .font(.system(size: 8.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
            }
        }
        .padding(.top, 2)
    }

    private var compactSlotsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("刘海紧凑态显示模式").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.76))
            Picker("刘海紧凑态显示模式", selection: Binding(get: { registry.compactSlotMode }, set: { registry.setCompactSlotMode($0) })) {
                Text("跟随当前页").tag(PluginRegistry.CompactSlotMode.followSelectedTab)
                Text("自定义固定").tag(PluginRegistry.CompactSlotMode.custom)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if registry.compactSlotMode == .followSelectedTab {
                Text("收起时自动展示当前展开标签页的核心信息")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
                PluginToggleRow(
                    title: "播放音乐时自动接管刘海",
                    subtitle: "检测到音乐播放时，收起态自动切至当前播放；暂停后恢复原标签页",
                    isOn: Binding(get: { registry.autoTakeoverCompactOnMusic }, set: { registry.setAutoTakeoverCompactOnMusic($0) })
                ).padding(.top, 2)
            } else {
                HStack(spacing: 10) {
                    slotPicker(
                        title: "左侧槽位",
                        selectedID: registry.compactLeadingPlugin?.id,
                        candidates: registry.enabledPlugins.filter(\.hasCompactLeadingView),
                        onSelect: registry.setCompactLeadingPluginID
                    )
                    slotPicker(
                        title: "右侧槽位",
                        selectedID: registry.compactTrailingPlugin?.id,
                        candidates: registry.enabledPlugins.filter(\.hasCompactTrailingView),
                        onSelect: registry.setCompactTrailingPluginID
                    )
                }
            }
        }
        .pluginCard()
    }

    private func slotPicker(title: String, selectedID: String?, candidates: [any IslandPlugin], onSelect: @escaping (String?) -> Void) -> some View {
        let selectedName = candidates.first(where: { $0.id == selectedID })?.metadata.name ?? "关闭"
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.45))
            Menu {
                Button("关闭") { onSelect(nil) }
                ForEach(candidates, id: \.id) { plugin in
                    Button { onSelect(plugin.id) } label: { Label(plugin.metadata.name, systemImage: plugin.metadata.symbolName) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(selectedName).font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.88)).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pluginRow(plugin: any IslandPlugin, index: Int, total: Int) -> some View {
        let isEnabled = registry.isEnabled(plugin.id)
        let hasSettings = isEnabled && plugin.hasSettingsView
        let isExpanded = expandedPluginID == plugin.id && hasSettings

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: plugin.metadata.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isEnabled ? accent : Color.white.opacity(0.36))
                    .frame(width: 26, height: 26)
                    .background((isEnabled ? accent : Color.white).opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(plugin.metadata.name).font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(isEnabled ? 0.92 : 0.48))
                        if let width = plugin.panelLayoutSpec?.preferredWidth {
                            PluginPillBadge(text: "\(Int(width))pt", textOpacity: 0.38, fillOpacity: 0.06, design: .monospaced, horizontalPadding: 5, verticalPadding: 1)
                        }
                    }
                    Text(plugin.metadata.summary).font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.48)).lineLimit(2)
                }

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    reorderButton(symbol: "chevron.up", label: "上移 \(plugin.metadata.name)", enabled: index > 0) {
                        withAnimation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)) {
                            registry.movePlugin(id: plugin.id, by: -1)
                        }
                    }
                    reorderButton(symbol: "chevron.down", label: "下移 \(plugin.metadata.name)", enabled: index < total - 1) {
                        withAnimation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)) {
                            registry.movePlugin(id: plugin.id, by: 1)
                        }
                    }
                }

                Toggle("", isOn: Binding(get: { registry.isEnabled(plugin.id) }, set: { registry.setEnabled($0, for: plugin.id) }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .accessibilityLabel("启用 \(plugin.metadata.name)")
            }

            HStack(spacing: 6) {
                Image(systemName: "lock.shield").font(.system(size: 8.5, weight: .medium))
                Text(plugin.metadata.permissionSummary).font(.system(size: 9, weight: .medium, design: .rounded)).lineLimit(2)
                Spacer(minLength: 6)
                if hasSettings {
                    PluginActionPill(title: isExpanded ? "收起配置" : "配置", color: accent, fillOpacity: 0.12, fontSize: 9, horizontalPadding: 7, verticalPadding: 3) {
                        withAnimation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)) {
                            expandedPluginID = isExpanded ? nil : plugin.id
                        }
                    }
                }
            }
            .foregroundStyle(.white.opacity(0.42))

            if isExpanded, let settingsView = plugin.makeSettingsView() {
                VStack(alignment: .leading, spacing: 8) {
                    PluginHairline()
                    settingsView.padding(.top, 2)
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                .clipped()
            }
        }
        .pluginCard()
    }

    private func reorderButton(symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.appleTactile(scale: 0.88))
        .foregroundStyle(.white.opacity(enabled ? 0.65 : 0.2))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}
