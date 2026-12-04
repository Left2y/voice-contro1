import SwiftUI

@MainActor
struct QuickSwitchesTabView: View {
    @ObservedObject var store: QuickSwitchesStore
    var onOpenSettings: (@MainActor @Sendable () -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
    private let mint = PluginPalette.mint

    var body: some View {
        let smoothMotion = AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)
        VStack(spacing: 10) {
            header
            if let errorMessage = store.errorMessage {
                errorBanner(errorMessage)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            }
            if store.visibleSwitches.isEmpty { emptySwitchesState } else { switchesGrid }
            pinnedShortcutsStrip
        }
        .padding(.horizontal, 2).padding(.top, 10).padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .top)
        .animation(smoothMotion, value: store.errorMessage != nil)
        .animation(smoothMotion, value: store.isLowPowerModeEnabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("快捷开关面板")
    }

    private var header: some View {
        let active = store.activeSwitchCount
        let subtitle = (active > 0 ? ["\(active) 项激活"] : ["即点即用 · 零高危权限"])
            + (store.keepAwake.agentAutoHold ? ["AI 唤醒保护中"] : [])
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("快捷开关").font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    if store.isLowPowerModeEnabled {
                        HStack(spacing: 4) {
                            Image(systemName: "leaf.fill").font(.system(size: 8.5, weight: .bold))
                            Text("省电").font(.system(size: 9, weight: .bold, design: .rounded))
                        }
                        .foregroundStyle(Color(red: 0.96, green: 0.78, blue: 0.28))
                        .padding(.horizontal, 7).frame(height: 18)
                        .background(Color(red: 0.96, green: 0.78, blue: 0.28).opacity(0.16), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color(red: 0.96, green: 0.78, blue: 0.28).opacity(0.35), lineWidth: 1))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
                    }
                }
                Text(subtitle.joined(separator: " · "))
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 8)
            if let onOpenSettings { headerCircleButton("slider.horizontal.3", help: "自定义快捷开关", action: onOpenSettings) }
            AppleRefreshIconButton(size: 28, iconSize: 11, help: "刷新系统开关状态", accessibilityLabel: "刷新系统开关状态", action: store.refreshSystemStates)
        }
    }

    private func headerCircleButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.74))
                .frame(width: 28, height: 28).background(Color.white.opacity(0.08), in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.appleTactile(scale: 0.90)).help(help).accessibilityLabel(help)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange)
            Text(message).font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.88)).lineLimit(2)
            Spacer(minLength: 4)
            Button(action: store.dismissError) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.6)).frame(width: 20, height: 20).contentShape(Circle())
            }
            .buttonStyle(.appleTactile(scale: 0.90)).accessibilityLabel("关闭错误提示")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.34), lineWidth: 1))
    }

    private var emptySwitchesState: some View {
        VStack(spacing: 8) {
            Text("当前未显示任何开关").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.84))
            PluginActionPill(title: "恢复全部 \(QuickSwitchID.allCases.count) 项默认开关", color: mint, fontSize: 11, horizontalPadding: 12, verticalPadding: 6, action: store.resetVisibleSwitchesToDefault)
        }
        .frame(maxWidth: .infinity, minHeight: 116)
    }

    private var switchesGrid: some View {
        let switches = store.visibleSwitches
        let paired = switches.count.isMultiple(of: 2) ? switches.count : switches.count - 1
        return VStack(spacing: 8) {
            if paired > 0 { LazyVGrid(columns: columns, spacing: 8) { ForEach(switches.prefix(paired), content: switchTile) } }
            if let trailing = switches.dropFirst(paired).first { switchTile(for: trailing) }
        }
    }

    @ViewBuilder
    private func switchTile(for id: QuickSwitchID) -> some View {
        switch id {
        case .keepAwake:
            splitCapsuleTile(id: .keepAwake, isActive: store.keepAwake.isActive, subtitle: keepAwakeSubtitle, a11y: "切换防休眠，当前\(keepAwakeSubtitle)", badgeTitle: store.keepAwake.manualDuration.badgeLabel, badgeActive: store.keepAwake.isManualActive, menuHelp: "选择防休眠时长与模式", menuA11y: "选择防休眠时长") {
                ForEach(KeepAwakeDuration.allCases, id: \.self) { d in
                    menuCheckItem(d.label, checked: store.keepAwake.manualDuration == d && store.keepAwake.isManualActive) { store.selectKeepAwakeDuration(d) }
                }
                Divider()
                ForEach(KeepAwakeAssertionType.allCases, id: \.self) { t in
                    menuCheckItem(t.title, checked: store.keepAwake.assertionType == t) { store.selectKeepAwakeAssertionType(t) }
                }
            }
        case .trackpadRatchet:
            splitCapsuleTile(id: .trackpadRatchet, isActive: store.trackpadRatchet.isEnabled, subtitle: subtitle(for: .trackpadRatchet), a11y: "切换棘轮触感，当前\(subtitle(for: .trackpadRatchet))", badgeTitle: store.trackpadRatchet.profile.badgeLabel, badgeActive: store.trackpadRatchet.isEnabled, menuHelp: "选择触控板棘轮档位与范围", menuA11y: "选择触控板棘轮档位") {
                ForEach(TrackpadRatchetProfile.allCases) { p in
                    menuCheckItem(p.title, checked: store.trackpadRatchet.profile == p && store.trackpadRatchet.isEnabled) { store.selectTrackpadRatchetProfile(p) }
                }
                Divider()
                ForEach(TrackpadRatchetScope.allCases) { s in
                    menuCheckItem(s.title, checked: store.trackpadRatchet.scope == s) { store.selectTrackpadRatchetScope(s) }
                }
                Divider()
                menuCheckItem("惯性滑行棘轮", checked: store.trackpadRatchet.includeMomentumGlide) { store.setTrackpadRatchetMomentumGlide(!store.trackpadRatchet.includeMomentumGlide) }
            }
        default:
            standardCapsuleTile(for: id)
        }
    }

    private func splitCapsuleTile<MenuContent: View>(
        id: QuickSwitchID, isActive: Bool, subtitle: String, a11y: String,
        badgeTitle: String, badgeActive: Bool, menuHelp: String, menuA11y: String,
        @ViewBuilder menuContent: () -> MenuContent
    ) -> some View {
        let accent = tileAccent(for: id)
        let snappy = AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)
        return HStack(spacing: 0) {
            Button { store.toggleSwitch(id) } label: {
                HStack(spacing: 9) {
                    tileIconBadge(symbolName: isActive ? id.activeSymbolName : id.symbolName, isActive: isActive, accent: accent, isBusy: false)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(id.title).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.94)).lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 9.5, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundStyle(isActive ? accent.opacity(0.95) : .white.opacity(0.46))
                            .lineLimit(1)
                            .contentTransition(.numericText(countsDown: id == .keepAwake))
                    }
                    Spacer(minLength: 2)
                }
                .padding(.leading, 9).padding(.trailing, 4).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.appleTactile(scale: 0.965)).accessibilityLabel(a11y)

            Menu(content: menuContent) {
                HStack(spacing: 3) {
                    Text(badgeTitle).font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold))
                }
                .foregroundStyle(badgeActive ? accent : .white.opacity(0.62))
                .padding(.horizontal, 8).frame(height: 26)
                .background(badgeActive ? accent.opacity(0.18) : Color.white.opacity(0.08), in: Capsule())
            }
            .menuStyle(.borderlessButton).fixedSize().padding(.trailing, 8).help(menuHelp).accessibilityLabel(menuA11y)
        }
        .frame(height: 54).background(capsuleBackground(isActive: isActive, accent: accent))
        .shadow(color: isActive ? accent.opacity(0.26) : .clear, radius: isActive ? 8 : 0, x: 0, y: 2)
        .animation(snappy, value: isActive)
        .animation(snappy, value: badgeActive)
    }

    @ViewBuilder
    private func menuCheckItem(_ title: String, checked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { if checked { Label(title, systemImage: "checkmark") } else { Text(title) } }
    }

    private func standardCapsuleTile(for id: QuickSwitchID) -> some View {
        let isActive = store.isSwitchActive(id), accent = tileAccent(for: id), isDisabled = (id == .microphoneMute && !store.microphoneMute.isAvailable)
        let snappy = AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)
        return Button { store.toggleSwitch(id) } label: {
            HStack(spacing: 9) {
                tileIconBadge(symbolName: isActive ? id.activeSymbolName : id.symbolName, isActive: isActive, accent: accent, isBusy: store.isBusySwitch == id)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(id.title).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(isDisabled ? 0.45 : 0.94)).lineLimit(1)
                    Text(subtitle(for: id))
                        .font(.system(size: 9.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(isActive ? accent.opacity(0.95) : .white.opacity(isDisabled ? 0.34 : 0.46))
                        .lineLimit(1)
                        .contentTransition(.numericText(countsDown: id == .screenClean))
                }
                Spacer(minLength: 4)
                if id == .lowPowerMode {
                    Image(systemName: "arrow.up.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(isActive ? accent : .white.opacity(0.4)).padding(.trailing, 3)
                } else {
                    Circle()
                        .fill(isActive ? accent : Color.white.opacity(0.18))
                        .frame(width: 7, height: 7)
                        .scaleEffect(reduceMotion ? 1.0 : (isActive ? 1.0 : 0.78))
                        .padding(.trailing, 4)
                }
            }
            .padding(.horizontal, 9).frame(maxWidth: .infinity).frame(height: 54)
            .background(capsuleBackground(isActive: isActive, accent: accent)).contentShape(Capsule())
        }
        .buttonStyle(.appleTactile(scale: 0.965)).disabled(isDisabled)
        .shadow(color: isActive ? accent.opacity(0.26) : .clear, radius: isActive ? 8 : 0, x: 0, y: 2)
        .animation(snappy, value: isActive)
        .accessibilityLabel("\(id.title)，\(subtitle(for: id))")
    }

    private func tileIconBadge(symbolName: String, isActive: Bool, accent: Color, isBusy: Bool) -> some View {
        ZStack {
            Circle().fill(isActive ? accent.opacity(0.24) : Color.white.opacity(0.08))
            if isBusy { ProgressView().controlSize(.small).tint(accent) }
            else {
                Image(systemName: symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isActive ? accent : .white.opacity(0.76))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: isActive && !reduceMotion)
            }
        }
        .frame(width: 34, height: 34)
    }

    private func capsuleBackground(isActive: Bool, accent: Color) -> some View {
        let shape = Capsule(style: .continuous)
        return ZStack {
            shape.fill(Color.black.opacity(isActive ? 0.34 : 0.40))
            if isActive {
                shape.fill(accent.opacity(0.18))
            } else {
                shape.fill(LinearGradient(colors: [.white.opacity(0.05), .clear], startPoint: .top, endPoint: .bottom))
            }
        }
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: isActive ? [accent.opacity(0.62), accent.opacity(0.28)] : [.white.opacity(0.18), .white.opacity(0.07)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.85
            )
            .allowsHitTesting(false)
        }
    }

    private var pinnedShortcutsStrip: some View {
        Group {
            if store.pinnedShortcuts.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.horizontal.circle").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.44))
                    Text("快捷指令栏：可在设置中固定 1–3 个常用 macOS 快捷指令").font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.46)).lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 12).frame(height: 36).background(Color.white.opacity(0.045), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
            } else {
                HStack(spacing: 8) {
                    ForEach(store.pinnedShortcuts, id: \.self, content: pinnedShortcutButton)
                }
            }
        }
    }

    private func pinnedShortcutButton(_ name: String) -> some View {
        let isRunning = store.runningShortcutName == name
        let done = store.lastCompletedShortcutName == name && !isRunning
        let snappy = AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)
        return Button { store.runPinnedShortcut(name) } label: {
            HStack(spacing: 6) {
                if isRunning { ProgressView().controlSize(.mini).tint(mint) }
                else {
                    Image(systemName: done ? "checkmark.circle.fill" : "bolt.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(mint)
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(name).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
            }
            .padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: 36)
            .background(isRunning ? mint.opacity(0.16) : Color.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(isRunning ? mint.opacity(0.45) : Color.white.opacity(0.1), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.appleTactile(scale: 0.96))
        .animation(snappy, value: isRunning)
        .animation(snappy, value: done)
        .disabled(isRunning).accessibilityLabel("运行快捷指令 \(name)")
    }

    private var keepAwakeSubtitle: String {
        if store.keepAwake.isManualActive {
            if let cd = store.keepAwake.remainingLabel(at: store.countdownTickDate) {
                return store.keepAwake.agentAutoHold ? "\(cd) · +AI" : cd
            }
            return store.keepAwake.assertionType.shortTitle
        }
        return store.keepAwake.agentAutoHold ? "AI 唤醒中" : "已关闭"
    }

    private func subtitle(for id: QuickSwitchID) -> String {
        switch id {
        case .keepAwake: keepAwakeSubtitle
        case .aiKeepAwake: !store.autoKeepAwakeOnAI ? "已停用" : (store.aiActiveSessionCount > 0 ? "守护 \(store.aiActiveSessionCount) 路会话" : "联动待命")
        case .microphoneMute: !store.microphoneMute.isAvailable ? "无可用麦克风" : (store.microphoneMute.isMuted ? "已静音" : store.microphoneMute.deviceName)
        case .darkMode: store.isDarkModeEnabled ? "深色外观" : "浅色外观"
        case .desktopIcons: store.isDesktopIconsVisible ? "图标显示中" : "图标已隐藏"
        case .hiddenFiles: store.isFinderHiddenFilesVisible ? "显示隐藏文件" : "默认隐藏"
        case .screenClean: store.screenClean.isActive ? "清洁中 \(store.screenClean.remainingSeconds)s" : "30s 哑光遮罩"
        case .lowPowerMode: store.isLowPowerModeEnabled ? "已开启 · 电池设置" : "未开启 · 电池设置"
        case .trackpadRatchet: store.trackpadRatchet.isEnabled ? "\(store.trackpadRatchet.scope.shortTitle) · \(store.trackpadRatchet.profile.title)" : "已关闭"
        }
    }

    private func tileAccent(for id: QuickSwitchID) -> Color {
        switch id {
        case .keepAwake: PluginPalette.amber
        case .aiKeepAwake, .screenClean: mint
        case .microphoneMute: PluginPalette.coral
        case .darkMode: Color(red: 0.55, green: 0.47, blue: 0.95)
        case .desktopIcons: Color(red: 0.28, green: 0.82, blue: 0.82)
        case .hiddenFiles: PluginPalette.sky
        case .lowPowerMode: Color(red: 0.96, green: 0.78, blue: 0.28)
        case .trackpadRatchet: Color(red: 0.92, green: 0.74, blue: 0.34)
        }
    }
}
