import AppKit
import SwiftUI

enum AppAccentPalette {
    static let colors: [Color] = [
        Color(red: 0.35, green: 0.86, blue: 0.72),
        Color(red: 0.28, green: 0.82, blue: 0.82),
        Color(red: 0.23, green: 0.74, blue: 0.94),
        Color(red: 0.35, green: 0.62, blue: 0.98),
        Color(red: 0.43, green: 0.51, blue: 0.96),
        Color(red: 0.55, green: 0.47, blue: 0.95),
        Color(red: 0.68, green: 0.45, blue: 0.94),
        Color(red: 0.83, green: 0.45, blue: 0.88),
        Color(red: 0.95, green: 0.45, blue: 0.72),
        Color(red: 0.96, green: 0.50, blue: 0.54),
        Color(red: 0.95, green: 0.68, blue: 0.30),
        Color(red: 0.58, green: 0.84, blue: 0.35)
    ]

    static func color(for channel: AppChannelSnapshot) -> Color {
        colors[index(for: channel)]
    }

    static func index(for channel: AppChannelSnapshot) -> Int {
        index(for: identity(for: channel))
    }

    static func index(for identity: String) -> Int {
        guard !colors.isEmpty else { return 0 }
        return Int(stableHash(identity) % UInt64(colors.count))
    }

    private static func identity(for channel: AppChannelSnapshot) -> String {
        let softwareName = canonicalSoftwareName(channel.displayName)
        if !softwareName.isEmpty, !softwareName.hasPrefix("pid ") {
            return "app:\(softwareName)"
        }
        return channel.bundleID ?? channel.id
    }

    private static func canonicalSoftwareName(_ displayName: String) -> String {
        var name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let helperSuffixes = [
            " Graphics and Media",
            " Networking",
            " Web Content"
        ]

        for suffix in helperSuffixes where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
            break
        }

        return name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func stableHash(_ value: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }
}

struct NotchIslandView: View {
    @ObservedObject var mixer: AppModel
    @ObservedObject var presentation: NotchIslandPresentation

    @State private var diagnosticsCopied = false
    @State private var diagnosticsResetTask: Task<Void, Never>?
    @State private var renderedContentMode: NotchIslandPresentation.Mode = .compact
    @State private var contentTransitionTask: Task<Void, Never>?
    @State private var settledRefreshTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let accent = Color(red: 0.35, green: 0.86, blue: 0.72)

    var body: some View {
        islandSurface
            .frame(
                width: presentation.visibleSize.width,
                height: presentation.visibleSize.height
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onHover(perform: presentation.hoverChanged)
            .onAppear {
                renderedContentMode = presentation.mode
                presentation.updateChannelCount(mixer.visibleChannels.count)
                AppIconCache.shared.prewarm(mixer.visibleChannels)
            }
            .onChange(of: mixer.visibleChannels.count) { _, count in
                presentation.updateChannelCount(count)
                AppIconCache.shared.prewarm(mixer.visibleChannels)
            }
            .onChange(of: presentation.mode) { _, mode in
                stageContent(for: mode)
            }
            .onDisappear {
                diagnosticsResetTask?.cancel()
                diagnosticsResetTask = nil
                contentTransitionTask?.cancel()
                contentTransitionTask = nil
                settledRefreshTask?.cancel()
                settledRefreshTask = nil
            }
    }

    private var islandSurface: some View {
        ZStack(alignment: .top) {
            NotchIslandChromeView(
                surfaceSize: presentation.visibleSize,
                motion: chromeMotion
            )
            .allowsHitTesting(false)

            stagedContent
                .frame(
                    width: presentation.size(for: renderedContentMode).width,
                    height: presentation.size(for: renderedContentMode).height,
                    alignment: .top
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(
                    .opacity
                        .combined(with: .offset(y: -6))
                        .combined(with: .scale(scale: 0.985, anchor: .top))
                )
        }
        .contentShape(
            NotchIslandMorphShape(surfaceSize: presentation.visibleSize)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Notch Mixer 刘海混音面板")
    }

    private var chromeMotion: NotchIslandChromeMotion {
        if reduceMotion {
            return .none
        }
        switch presentation.mode {
        case .compact:
            return .close
        case .peek, .expanded:
            return .open
        }
    }

    @ViewBuilder
    private var stagedContent: some View {
        if renderedContentMode == .expanded {
            expandedContent
        } else {
            Button(action: presentation.expand) {
                if renderedContentMode == .compact {
                    compactContent
                } else {
                    peekContent
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                "展开 Notch Mixer，当前有 \(mixer.runningOutputCount) 个应用发声"
            )
        }
    }

    private func stageContent(for mode: NotchIslandPresentation.Mode) {
        contentTransitionTask?.cancel()
        contentTransitionTask = nil
        settledRefreshTask?.cancel()
        settledRefreshTask = nil

        let delay: Duration
        switch mode {
        case .compact:
            delay = .zero
        case .peek:
            delay = .milliseconds(180)
        case .expanded:
            delay = .milliseconds(300)
        }

        contentTransitionTask = Task { @MainActor in
            if delay != .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, presentation.mode == mode else { return }
            let animation = mode == .compact
                ? NotchIslandAnimation.contentHide
                : NotchIslandAnimation.contentReveal
            withAnimation(reduceMotion ? nil : animation) {
                renderedContentMode = mode
            }
            contentTransitionTask = nil
        }

        guard mode == .expanded else { return }
        settledRefreshTask = Task { @MainActor in
            // Core Audio discovery is synchronous and can take a full 120 Hz
            // frame. Refresh only after the morph and content reveal settle.
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, presentation.mode == .expanded else { return }
            mixer.refresh()
            settledRefreshTask = nil
        }
    }

    private var compactContent: some View {
        topBand(
            leading: AnyView(
                AudioReactiveWaveform(
                    mixer: mixer,
                    accent: accent
                )
            ),
            trailing: AnyView(compactStatus)
        )
    }

    private var compactStatus: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(mixer.hasRunningOutput ? accent : Color.white.opacity(0.3))
                .frame(width: 6, height: 6)
            Text("\(mixer.runningOutputCount) 路")
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.82))
        }
    }

    private var peekContent: some View {
        VStack(spacing: 0) {
            topBand(
                leading: AnyView(
                    HStack(spacing: 6) {
                        AudioReactiveWaveform(
                            mixer: mixer,
                            accent: accent,
                            size: CGSize(width: 19, height: 16)
                        )
                        Text("MIXER")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .tracking(0.8)
                    }
                    .foregroundStyle(accent)
                ),
                trailing: AnyView(compactStatus)
            )

            HStack(spacing: 10) {
                HStack(spacing: -5) {
                    ForEach(Array(mixer.visibleChannels.prefix(4))) { channel in
                        AppIconView(channel: channel, size: 24)
                            .background(Circle().fill(Color.black))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(peekTitle)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(mixer.outputDeviceName)
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 18)
            .frame(height: 62)
        }
    }

    private var expandedContent: some View {
        VStack(spacing: 0) {
            topBand(
                leading: AnyView(
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text("MIXER")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .tracking(0.9)
                    }
                    .foregroundStyle(accent)
                ),
                trailing: AnyView(
                    Button(action: presentation.collapse) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 44, height: 28)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.7))
                    .help("收起")
                    .accessibilityLabel("收起 Notch Mixer")
                )
            )

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("应用音量")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(engineSummary)
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.48))
                }
                Spacer()
                Button(action: mixer.refresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.76))
                .help("刷新音频应用")
                .accessibilityLabel("刷新音频应用")
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 18)

            channelList

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 18)

            footer
        }
    }

    @ViewBuilder
    private var channelList: some View {
        if let message = mixer.errorMessage {
            islandEmptyState(
                symbol: "exclamationmark.triangle.fill",
                title: "读取音频应用失败",
                detail: message
            )
        } else if mixer.visibleChannels.isEmpty {
            islandEmptyState(
                symbol: "waveform",
                title: "等待应用发声",
                detail: "播放音乐、视频或会议音频后会自动出现"
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(mixer.visibleChannels) { channel in
                        ChannelRowView(
                            mixer: mixer,
                            channel: channel,
                            accent: AppAccentPalette.color(for: channel)
                        )
                        .id(channel.id)
                        if channel.id != mixer.visibleChannels.last?.id {
                            Rectangle()
                                .fill(Color.white.opacity(0.06))
                                .frame(height: 1)
                                .padding(.leading, 58)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: .infinity)
        }
    }

    private func islandEmptyState(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(accent.opacity(0.8))
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
            Text(detail)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.42))
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 170)
        .padding(.horizontal, 34)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Menu {
                ForEach(mixer.availableOutputDevices) { device in
                    Button {
                        mixer.selectOutputDevice(device.uid)
                    } label: {
                        if device.uid == mixer.outputDeviceUID {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Text(device.name)
                        }
                    }
                }
            } label: {
                Label(mixer.outputDeviceName, systemImage: "hifispeaker")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("选择系统输出设备")

            Menu {
                Button("保存当前场景", action: mixer.saveCurrentScene)
                if !mixer.scenes.isEmpty {
                    Divider()
                    ForEach(mixer.scenes) { scene in
                        Menu(scene.name) {
                            Button("应用") {
                                mixer.applyScene(scene)
                            }
                            Button("删除", role: .destructive) {
                                mixer.deleteScene(scene)
                            }
                        }
                    }
                }
                if !mixer.ignoredChannels.isEmpty {
                    Divider()
                    Menu("忽略的应用") {
                        ForEach(mixer.ignoredChannels) { channel in
                            Button("重新显示 \(channel.displayName)") {
                                mixer.unignore(channel)
                            }
                        }
                    }
                }
            } label: {
                Label("场景", systemImage: "square.stack.3d.up")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Text("⇧⌘M")
                .foregroundStyle(.white.opacity(0.34))
            Spacer()
            Button {
                copyDiagnostics()
            } label: {
                Label(
                    diagnosticsCopied ? "已复制" : "复制诊断",
                    systemImage: diagnosticsCopied ? "checkmark" : "doc.on.doc"
                )
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(Color.white.opacity(diagnosticsCopied ? 0.1 : 0.06), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(diagnosticsCopied ? accent : Color.white.opacity(0.64))
            .accessibilityLabel(diagnosticsCopied ? "诊断已复制" : "复制诊断")
            if mixer.hasControlledChannels {
                Button(action: mixer.restoreAllNative) {
                    Text("全部原声")
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(Color.orange.opacity(0.1), in: Capsule())
                }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.orange.opacity(0.96))
            }
        }
        .font(.system(size: 9, weight: .semibold, design: .rounded))
        .foregroundStyle(.white.opacity(0.58))
        .padding(.horizontal, 22)
        .frame(height: 48)
    }

    private func topBand(leading: AnyView, trailing: AnyView) -> some View {
        HStack(spacing: 0) {
            leading
                .frame(maxWidth: .infinity)

            if presentation.geometry.hasPhysicalNotch {
                Color.clear
                    .frame(width: presentation.geometry.notchWidth)
                    .accessibilityHidden(true)
            } else {
                Text("NOTCH MIXER")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.74))
                    .frame(width: 104)
            }

            trailing
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 8)
        .frame(height: max(presentation.geometry.notchHeight, 28))
    }

    private var peekTitle: String {
        switch mixer.runningOutputCount {
        case 0: "等待应用发声"
        case 1: "1 个应用正在发声"
        default: "\(mixer.runningOutputCount) 个应用正在发声"
        }
    }

    private var engineSummary: String {
        if mixer.activeChannelCount > 0 {
            return "\(mixer.outputDeviceName) · \(mixer.activeChannelCount) 路已接管"
        }
        if mixer.runningOutputCount > 0 {
            return "\(mixer.outputDeviceName) · \(mixer.runningOutputCount) 个应用发声"
        }
        return "\(mixer.outputDeviceName) · 原声模式"
    }

    private func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(mixer.diagnosticsReport(), forType: .string)
        diagnosticsCopied = true
        diagnosticsResetTask?.cancel()
        diagnosticsResetTask = Task {
            try? await Task.sleep(for: .milliseconds(1_500))
            guard !Task.isCancelled else { return }
            diagnosticsCopied = false
            diagnosticsResetTask = nil
        }
    }
}

private enum NotchIslandAnimation {
    static let contentReveal = Animation.timingCurve(
        0.23,
        1,
        0.32,
        1,
        duration: 0.22
    )
    static let contentHide = Animation.easeOut(duration: 0.08)
}

/// One compact mixer row: app identity on top, segmented volume bar below.
/// The bar scrolls the channel's own live audio history via
/// `ChannelLevelMonitor`.
private struct ChannelRowView: View {
    @ObservedObject var mixer: AppModel
    let channel: AppChannelSnapshot
    let accent: Color

    @StateObject private var levelMonitor: ChannelLevelMonitor

    init(mixer: AppModel, channel: AppChannelSnapshot, accent: Color) {
        self.mixer = mixer
        self.channel = channel
        self.accent = accent
        _levelMonitor = StateObject(
            wrappedValue: ChannelLevelMonitor(mixer: mixer, channel: channel)
        )
    }

    var body: some View {
        let control = mixer.control(for: channel)
        VStack(spacing: 5) {
            HStack(spacing: 10) {
                AppIconView(channel: channel, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(channel.displayName)
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        Circle()
                            .fill(channel.isRunningOutput ? accent : Color.white.opacity(0.2))
                            .frame(width: 5, height: 5)
                    }
                    Text(healthLabel(control.health))
                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                        .foregroundStyle(healthColor(control.health))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button {
                    mixer.toggleFavorite(channel)
                } label: {
                    Image(systemName: mixer.isFavorite(channel) ? "star.fill" : "star")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(
                            mixer.isFavorite(channel)
                                ? accent
                                : Color.white.opacity(0.32)
                        )
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(mixer.isFavorite(channel) ? "取消置顶" : "收藏并置顶")
                .accessibilityLabel(
                    mixer.isFavorite(channel)
                        ? "取消收藏 \(channel.displayName)"
                        : "收藏 \(channel.displayName)"
                )
                Text(control.isMuted ? "静音" : "\(Int(control.volume * 100))%")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(control.isMuted ? Color.orange : Color.white.opacity(0.62))
            }

            HStack(spacing: 10) {
                Button {
                    mixer.toggleMute(for: channel)
                } label: {
                    Image(systemName: control.isMuted ? "speaker.slash.fill" : speakerSymbol(for: control.volume))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(control.isMuted ? Color.orange : Color.white.opacity(0.72))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(control.isMuted ? "取消静音 \(channel.displayName)" : "静音 \(channel.displayName)")

                SegmentedVolumeSlider(
                    value: Binding(
                        get: { mixer.control(for: channel).volume },
                        set: { mixer.setVolume($0, for: channel) }
                    ),
                    waveformSamples: levelMonitor.state.history.samples,
                    scrollProgress: levelMonitor.state.scrollProgress,
                    isMuted: control.isMuted,
                    accent: accent,
                    accessibilityLabel: "\(channel.displayName) 音量",
                    onEditingEnded: {
                        mixer.volumeInteractionEnded(for: channel)
                    }
                )
                .frame(height: 30)
            }

            if case .failed = control.health {
                HStack(spacing: 12) {
                    Spacer()
                    Button("重试") { mixer.retry(channel) }
                        .buttonStyle(.plain)
                        .foregroundStyle(accent)
                        .disabled(!mixer.canRetry(channel))
                    Button("权限设置") { mixer.openAudioCaptureSettings() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.58))
                    Button("保持原声") { mixer.restoreNative(channel) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.58))
                }
                .font(.system(size: 9, weight: .semibold, design: .rounded))
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 7)
        .onAppear {
            levelMonitor.start()
        }
        .onDisappear {
            levelMonitor.stop()
        }
        .contextMenu {
            Button(mixer.isFavorite(channel) ? "取消收藏" : "收藏并置顶") {
                mixer.toggleFavorite(channel)
            }
            Button("忽略此应用", role: .destructive) {
                mixer.ignore(channel)
            }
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
        switch health {
        case .native: "原声"
        case .starting: "正在接管"
        case .active: "独立控制"
        case .recovering: "正在恢复"
        case let .failed(message): message
        }
    }

    private func healthColor(_ health: MixerChannelHealth) -> Color {
        switch health {
        case .native: .white.opacity(0.34)
        case .starting, .recovering: .blue.opacity(0.9)
        case .active: accent
        case .failed: .orange
        }
    }
}
