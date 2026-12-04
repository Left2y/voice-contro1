import SwiftUI

struct PluginSettingsView: View {
    @ObservedObject var registry: PluginRegistry
    var surfaceStyle: MixerSurfaceStyle = .notch

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedPluginID: String?
    private let accent = PluginPalette.mint

    var body: some View {
        let sidePad: CGFloat = surfaceStyle == .menuBar ? 16 : 2
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("扩展与槽位").font(.system(size: 16, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    Text("开关插件、调整标签顺序与刘海左右微件").font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.46))
                }
                Spacer()
                PluginActionPill(title: "完成", color: accent, verticalPadding: 6) {
                    withAnimation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)) {
                        registry.isShowingSettings = false
                    }
                }
            }
            .padding(.horizontal, surfaceStyle == .menuBar ? 18 : 2)
            .padding(.vertical, 8)

            PluginHairline(horizontalPadding: sidePad)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    compactSlotsCard
                    Text("已注册插件").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.76))
                    ForEach(Array(registry.orderedPlugins.enumerated()), id: \.element.id) { index, plugin in
                        pluginRow(plugin: plugin, index: index, total: registry.orderedPlugins.count)
                    }
                }
                .padding(.horizontal, sidePad)
                .padding(.vertical, 10)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity)
        }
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
        .animation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion), value: registry.compactSlotMode)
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
        .animation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion), value: isEnabled)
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
