import AppKit
import SwiftUI

/// The programmable status-bar surface used on every Mac and as the primary
/// mixer on displays without a physical notch.
struct MenuBarContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var panelState: MenuBarPanelViewState

    private let accent = Color(red: 0.35, green: 0.86, blue: 0.72)

    var body: some View {
        VStack(spacing: 0) {
            header
            statusStrip
            if let issue = model.surfaceIssue,
               !issue.replacesChannelContent {
                MixerIssueBanner(
                    issue: issue,
                    onDismiss: model.dismissSurfaceIssue
                )
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            }
            separator
            channelList
            separator
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: MenuBarPanelPalette.background))
        .onAppear {
            AppIconCache.shared.prewarm(model.visibleChannels)
        }
        .onChange(of: model.visibleChannels.map(\.id)) { _, _ in
            AppIconCache.shared.prewarm(model.visibleChannels)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Voice Contro1 状态栏混音面板")
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(accent.opacity(0.12))
                Image(systemName: "waveform")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(accent)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text("应用音量")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text(engineSummary)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.46))
                    .lineLimit(1)
            }

            Spacer(minLength: 10)

            HStack(spacing: 6) {
                Circle()
                    .fill(model.hasRunningOutput ? accent : Color.white.opacity(0.24))
                    .frame(width: 6, height: 6)
                Text(model.hasRunningOutput ? "LIVE" : "IDLE")
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.48))
            }

            Button(action: model.refresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.07), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("刷新音频应用")
            .accessibilityLabel("刷新音频应用")
        }
        .padding(.horizontal, 18)
        .padding(.top, 17)
        .padding(.bottom, 12)
    }

    private var statusStrip: some View {
        HStack(spacing: 8) {
            statusChip(
                symbol: model.outputDeviceBattery?.systemImageName
                    ?? model.outputDeviceKind.systemImageName,
                text: model.outputDeviceStatusLabel
            )
            .layoutPriority(1)

            statusChip(
                symbol: "waveform.path",
                text: "\(model.runningOutputCount) 路发声"
            )

            if model.activeChannelCount > 0 {
                statusChip(
                    symbol: "slider.horizontal.3",
                    text: "\(model.activeChannelCount) 路独立"
                )
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 13)
    }

    private func statusChip(symbol: String, text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.58))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color.white.opacity(0.055), in: Capsule())
    }

    private var separator: some View {
        Rectangle()
            .fill(Color.white.opacity(0.075))
            .frame(height: 1)
            .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var channelList: some View {
        if let issue = model.surfaceIssue,
           issue.replacesChannelContent {
            emptyState(
                symbol: issue.systemImageName,
                title: issue.title,
                detail: issue.message
            )
        } else if model.visibleChannels.isEmpty {
            emptyState(
                symbol: "waveform",
                title: model.shouldShowFirstSuccessGuide
                    ? "首次使用 · 播放一段音频"
                    : "等待应用发声",
                detail: model.shouldShowFirstSuccessGuide
                    ? "打开音乐、视频或会议音频，发声应用会自动出现。音频只在本机实时处理。"
                    : "播放音乐、视频或会议音频后会自动出现"
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(model.visibleChannels) { channel in
                        MenuBarChannelRow(
                            model: model,
                            channel: channel,
                            panelState: panelState,
                            accent: AppAccentPalette.color(for: channel)
                        )
                        .id(channel.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: .infinity)
        }
    }

    private func emptyState(
        symbol: String,
        title: String,
        detail: String
    ) -> some View {
        VStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(accent.opacity(0.78))
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.90))
            Text(detail)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.42))
                .multilineTextAlignment(.center)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            OutputDeviceMenu(
                devices: model.availableOutputDevices,
                currentUID: model.outputDeviceUID,
                currentName: model.outputDeviceName,
                currentKind: model.outputDeviceKind,
                currentSupport: model.outputDeviceControlSupport,
                onSelect: model.selectOutputDevice
            )
            .equatable()
            .fixedSize()
            .layoutPriority(1)

            if !model.ignoredChannels.isEmpty {
                Menu {
                    ForEach(model.ignoredChannels) { channel in
                        Button("重新显示 \(channel.displayName)") {
                            model.unignore(channel)
                        }
                    }
                } label: {
                    Image(systemName: "eye.slash")
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("恢复被忽略的应用")
                .accessibilityLabel("恢复被忽略的应用")
            }

            Button {
                NotchMixerAppDelegate.current?.showTrustCenter()
            } label: {
                Image(systemName: "checkmark.shield")
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.56))
            .help("信任与诊断")
            .accessibilityLabel("打开信任与诊断")

            Spacer(minLength: 4)

            if model.soloChannelID != nil {
                Button(action: model.restoreSolo) {
                    Text("恢复 Solo")
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(accent.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
                .help("恢复 Solo 前每个应用的静音状态")
            } else if model.hasControlledChannels {
                Button(action: model.restoreAllNative) {
                    Text("全部原声")
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(Color.orange.opacity(0.11), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.orange.opacity(0.94))
                .help("恢复所有应用的原始输出")
            }

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.06), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.58))
            .help("退出 Voice Contro1")
            .accessibilityLabel("退出 Voice Contro1")
        }
        .font(.system(size: 9, weight: .semibold, design: .rounded))
        .foregroundStyle(.white.opacity(0.62))
        .padding(.horizontal, 18)
        .frame(height: 54)
    }

    private var engineSummary: String {
        if model.shouldShowFirstSuccessGuide {
            switch model.firstSuccessStep {
            case .adjustOneApp:
                return "\(model.outputDeviceStatusLabel) · 第 2 步：调节任一应用"
            case .reviewPermission:
                return "检查系统音频录制权限后重试"
            case .playAudio, .complete:
                break
            }
        }
        if model.activeChannelCount > 0 {
            return "\(model.outputDeviceStatusLabel) · \(model.activeChannelCount) 路已接管"
        }
        if model.runningOutputCount > 0 {
            return "\(model.outputDeviceStatusLabel) · \(model.runningOutputCount) 个应用发声"
        }
        return "\(model.outputDeviceStatusLabel) · 原声模式"
    }
}

private struct MenuBarChannelRow: View {
    @ObservedObject var model: AppModel
    let channel: AppChannelSnapshot
    @ObservedObject var panelState: MenuBarPanelViewState
    let accent: Color

    @StateObject private var levelMonitor: ChannelLevelMonitor

    init(
        model: AppModel,
        channel: AppChannelSnapshot,
        panelState: MenuBarPanelViewState,
        accent: Color
    ) {
        self.model = model
        self.channel = channel
        self.panelState = panelState
        self.accent = accent
        _levelMonitor = StateObject(
            wrappedValue: ChannelLevelMonitor(
                mixer: model,
                channel: channel
            )
        )
    }

    var body: some View {
        let control = model.control(for: channel)

        VStack(spacing: 8) {
            HStack(spacing: 10) {
                AppIconView(channel: channel, size: 32)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(channel.displayName)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.93))
                            .lineLimit(1)
                        Circle()
                            .fill(
                                channel.isRunningOutput
                                    ? accent
                                    : Color.white.opacity(0.20)
                            )
                            .frame(width: 5, height: 5)
                    }
                    Text(healthLabel(control.health))
                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                        .foregroundStyle(healthColor(control.health))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button {
                    model.toggleFavorite(channel)
                } label: {
                    Image(systemName: model.isFavorite(channel) ? "star.fill" : "star")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(
                            model.isFavorite(channel)
                                ? accent
                                : Color.white.opacity(0.30)
                        )
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(model.isFavorite(channel) ? "取消置顶" : "收藏并置顶")
                .accessibilityLabel(
                    model.isFavorite(channel)
                        ? "取消收藏 \(channel.displayName)"
                        : "收藏 \(channel.displayName)"
                )

                Text(control.isMuted ? "静音" : "\(Int(control.volume * 100))%")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        control.isMuted
                            ? Color.orange
                            : Color.white.opacity(0.62)
                    )
                    .frame(width: 42, alignment: .trailing)
            }

            HStack(spacing: 10) {
                Button {
                    model.toggleMute(for: channel)
                } label: {
                    Image(
                        systemName: control.isMuted
                            ? "speaker.slash.fill"
                            : speakerSymbol(for: control.volume)
                    )
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(
                        control.isMuted
                            ? Color.orange
                            : Color.white.opacity(0.72)
                    )
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.07), in: Circle())
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(control.isMuted ? "取消静音" : "静音此应用")
                .accessibilityLabel(
                    control.isMuted
                        ? "取消静音 \(channel.displayName)"
                        : "静音 \(channel.displayName)"
                )

                Button {
                    model.toggleSolo(for: channel)
                } label: {
                    Text("SOLO")
                        .font(.system(size: 7.5, weight: .bold, design: .rounded))
                        .tracking(0.4)
                        .foregroundStyle(
                            model.isSoloed(channel)
                                ? Color.black.opacity(0.82)
                                : Color.white.opacity(0.58)
                        )
                        .frame(width: 36, height: 28)
                        .background(
                            model.isSoloed(channel)
                                ? accent
                                : Color.white.opacity(0.07),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!model.canSolo(channel) && !model.isSoloed(channel))
                .opacity(
                    model.canSolo(channel) || model.isSoloed(channel)
                        ? 1
                        : 0.38
                )
                .help(
                    model.canSolo(channel) || model.isSoloed(channel)
                        ? "仅保留此应用，恢复时不改写长期偏好"
                        : "至少接管两路应用后可用"
                )
                .accessibilityLabel(
                    model.isSoloed(channel)
                        ? "恢复 Solo"
                        : "Solo \(channel.displayName)"
                )

                SegmentedVolumeSlider(
                    value: Binding(
                        get: { model.control(for: channel).volume },
                        set: { model.setVolume($0, for: channel) }
                    ),
                    levelMonitor: levelMonitor,
                    isMuted: control.isMuted,
                    accent: accent,
                    accessibilityLabel: "\(channel.displayName) 音量",
                    onEditingChanged: { isEditing in
                        if isEditing {
                            model.beginVolumeInteraction(for: channel)
                            levelMonitor.stop()
                        } else if panelState.isPresented {
                            levelMonitor.start()
                        }
                    },
                    onEditingEnded: {
                        model.volumeInteractionEnded(for: channel)
                    }
                )
                .frame(height: 30)
            }

            if case let .failed(failure) = control.health {
                HStack(spacing: 10) {
                    Text(failure.message)
                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.orange.opacity(0.88))
                        .lineLimit(1)
                    Spacer()
                    Button("重试") { model.retry(channel) }
                        .disabled(!model.canRetry(channel))
                    if failure.offersPermissionSettings {
                        Button("权限设置") { model.openAudioCaptureSettings() }
                    }
                    Button("保持原声") { model.restoreNative(channel) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.56))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Color.white.opacity(0.045))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.white.opacity(0.055), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .onAppear {
            updateMeterState(isPresented: panelState.isPresented)
        }
        .onChange(of: panelState.isPresented) { _, isPresented in
            updateMeterState(isPresented: isPresented)
        }
        .onDisappear {
            levelMonitor.stop()
        }
        .contextMenu {
            Button(model.isFavorite(channel) ? "取消收藏" : "收藏并置顶") {
                model.toggleFavorite(channel)
            }
            Button("忽略此应用", role: .destructive) {
                model.ignore(channel)
            }
        }
    }

    private func updateMeterState(isPresented: Bool) {
        if isPresented {
            levelMonitor.start()
        } else {
            levelMonitor.stop()
        }
    }

    private func speakerSymbol(for volume: Float) -> String {
        switch volume {
        case ...0.01: "speaker.slash"
        case ..<0.34: "speaker.wave.1"
        case ..<0.67: "speaker.wave.2"
        default: "speaker.wave.3"
        }
    }

    private func healthLabel(_ health: MixerChannelHealth) -> String {
        if model.shouldShowFirstSuccessGuide,
           model.firstSuccessStep == .adjustOneApp,
           channel.isRunningOutput,
           health == .native {
            return "第 2 步 · 拖动下方音量条"
        }
        return switch health {
        case .native: "原声"
        case .starting: "正在接管"
        case .active: "独立控制"
        case .recovering: "正在恢复"
        case let .failed(failure): failure.message
        }
    }

    private func healthColor(_ health: MixerChannelHealth) -> Color {
        return switch health {
        case .native: .white.opacity(0.34)
        case .starting, .recovering: .blue.opacity(0.90)
        case .active: accent
        case .failed: .orange
        }
    }
}
