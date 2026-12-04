import SwiftUI

@MainActor
struct QuickSwitchesSettingsView: View {
    @ObservedObject var store: QuickSwitchesStore
    private let mint = PluginPalette.mint

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            aiKeepAwakeSection
            trackpadRatchetSection
            visibleSwitchesSection
            shortcutsSection
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("快捷开关插件设置")
    }

    private var aiKeepAwakeSection: some View {
        let aiDesc = store.aiActiveSessionCount > 0
            ? "当前检测到 \(store.aiActiveSessionCount) 个活跃 AI 会话\(store.keepAwake.agentAutoHold ? " · 已持有唤醒锁" : "")"
            : "仅在存在活跃 AI 会话时自动激活，会话结束后自动释放"
        return settingsCard(title: "AI 联动防休眠", symbol: "sparkles") {
            VStack(alignment: .leading, spacing: 10) {
                PluginToggleRow(title: "AI Agent 运行期间自动保持唤醒", subtitle: aiDesc, isOn: Binding(get: { store.autoKeepAwakeOnAI }, set: { store.setAutoKeepAwakeOnAI($0) }))
                PluginHairline(horizontalPadding: 0)
                pickerRow("防休眠模式", selection: Binding(get: { store.keepAwake.assertionType }, set: { store.selectKeepAwakeAssertionType($0) })) {
                    ForEach(KeepAwakeAssertionType.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                pickerRow("默认定时", selection: Binding(get: { store.keepAwake.manualDuration }, set: { store.selectKeepAwakeDuration($0) })) {
                    ForEach(KeepAwakeDuration.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
        }
    }

    private var trackpadRatchetSection: some View {
        settingsCard(title: "触控板 EDC 棘轮滚动", symbol: "dial.high.fill") {
            Button("试手感", action: store.playTrackpadRatchetDemo).buttonStyle(.plain).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(mint)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                PluginToggleRow(title: "触控板滚动 EDC 棘轮触感", subtitle: "双指滚动跨越固定齿距时触发 Force Touch 机械顿挫反馈", isOn: Binding(get: { store.trackpadRatchet.isEnabled }, set: { store.setTrackpadRatchetEnabled($0) }))
                PluginHairline(horizontalPadding: 0)
                pickerRow("棘轮档位", selection: Binding(get: { store.trackpadRatchet.profile }, set: { store.selectTrackpadRatchetProfile($0) })) {
                    ForEach(TrackpadRatchetProfile.allCases) { Text($0.badgeLabel).tag($0) }
                }
                pickerRow("生效范围", selection: Binding(get: { store.trackpadRatchet.scope }, set: { store.selectTrackpadRatchetScope($0) })) {
                    ForEach(TrackpadRatchetScope.allCases) { Text($0.title).tag($0) }
                }
                PluginToggleRow(title: "惯性滑行棘轮衰减", subtitle: "松手惯性滚动时自动拉宽齿距，模拟金属棘轮自由滑行", isOn: Binding(get: { store.trackpadRatchet.includeMomentumGlide }, set: { store.setTrackpadRatchetMomentumGlide($0) }))
            }
        }
    }

    private var visibleSwitchesSection: some View {
        settingsCard(title: "面板显示开关（\(store.visibleSwitches.count)/\(QuickSwitchID.allCases.count)）", symbol: "square.grid.2x2") {
            Button("恢复默认", action: store.resetVisibleSwitchesToDefault).buttonStyle(.plain).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(mint)
        } content: {
            VStack(spacing: 8) {
                ForEach(QuickSwitchID.allCases) { id in
                    HStack(spacing: 10) {
                        Image(systemName: id.activeSymbolName).font(.system(size: 12, weight: .semibold)).foregroundStyle(mint)
                            .frame(width: 24, height: 24).background(Color.white.opacity(0.06), in: Circle())
                        VStack(alignment: .leading, spacing: 1) {
                            Text(id.title).font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.9))
                            Text(id.summary).font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Toggle(id.title, isOn: Binding(get: { store.isSwitchVisible(id) }, set: { store.setSwitch(id, visible: $0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(mint)
                    }
                }
            }
        }
    }

    private var shortcutsSection: some View {
        settingsCard(title: "固定 macOS 快捷指令（\(store.pinnedShortcuts.count)/\(QuickSwitchesPreferences.maxPinnedShortcuts)）", symbol: "bolt.fill") {
            Button(action: store.refreshAvailableShortcuts) {
                HStack(spacing: 4) {
                    if store.isLoadingShortcuts { ProgressView().controlSize(.mini).tint(mint) }
                    else { Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold)) }
                    Text(store.isLoadingShortcuts ? "读取中" : "读取列表").font(.system(size: 10, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(mint)
            }
            .buttonStyle(.plain).disabled(store.isLoadingShortcuts)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if store.pinnedShortcuts.isEmpty {
                    Text("尚未固定快捷指令。点击右上角“读取列表”后可固定最多 3 个常用指令到快捷开关栏。")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.5))
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(store.pinnedShortcuts.enumerated()), id: \.element) { idx, name in
                            HStack(spacing: 8) {
                                Image(systemName: "bolt.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(mint)
                                Text(name).font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                                Spacer()
                                circleIconBtn("chevron.up", enabled: idx > 0) { store.movePinnedShortcut(name, offset: -1) }
                                circleIconBtn("chevron.down", enabled: idx + 1 < store.pinnedShortcuts.count) { store.movePinnedShortcut(name, offset: 1) }
                                circleIconBtn("xmark", enabled: true) { store.unpinShortcut(name) }.accessibilityLabel("取消固定 \(name)")
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6).background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
                if !store.availableShortcuts.isEmpty {
                    PluginHairline(horizontalPadding: 0)
                    Text("系统快捷指令（点击固定或取消）").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.55))
                    LazyVStack(spacing: 6) {
                        ForEach(store.availableShortcuts, id: \.self, content: availableShortcutRow)
                    }
                }
            }
        }
    }

    private func circleIconBtn(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).frame(width: 22, height: 22).background(Color.white.opacity(0.06), in: Circle())
        }
        .buttonStyle(.plain).foregroundStyle(.white.opacity(enabled ? 0.72 : 0.24)).disabled(!enabled)
    }

    private func availableShortcutRow(_ name: String) -> some View {
        let isPinned = store.pinnedShortcuts.contains(name), full = store.pinnedShortcuts.count >= QuickSwitchesPreferences.maxPinnedShortcuts
        return HStack(spacing: 8) {
            Text(name).font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.84)).lineLimit(1)
            Spacer()
            Button { if isPinned { store.unpinShortcut(name) } else { store.pinShortcut(name) } } label: {
                Text(isPinned ? "已固定" : (full ? "已满 3 个" : "固定"))
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(isPinned ? mint : .white.opacity(full ? 0.35 : 0.8))
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(isPinned ? mint.opacity(0.16) : Color.white.opacity(0.07), in: Capsule())
            }
            .buttonStyle(.plain).disabled(!isPinned && full)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
    }

    private func pickerRow<Selection: Hashable, Content: View>(_ title: String, selection: Binding<Selection>, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.75))
            Spacer()
            Picker(title, selection: selection, content: content).labelsHidden().pickerStyle(.segmented).frame(maxWidth: 220)
        }
    }

    private func settingsCard<Content: View, Trailing: View>(
        title: String, symbol: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(mint)
                Text(title).font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                Spacer()
                trailing()
            }
            content()
        }
        .pluginCard(cornerRadius: 14, fillOpacity: 0.05, strokeOpacity: 0.08, padding: 12)
    }
}
