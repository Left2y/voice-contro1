import SwiftUI

enum NotchIslandCollapsedHeaderLayout {
    static func headerWidth(
        compactChromeSize: CGSize,
        centerWidth: CGFloat
    ) -> CGFloat {
        let inset = NotchIslandShape.hostingHorizontalInset(
            for: compactChromeSize
        )
        return max(
            compactChromeSize.width - inset * 2,
            centerWidth
        )
    }

    static func sideSlotWidth(
        headerWidth: CGFloat,
        centerWidth: CGFloat
    ) -> CGFloat {
        max((headerWidth - centerWidth) / 2, 0)
    }

    static func frame(
        inside containerFrame: CGRect,
        headerWidth: CGFloat,
        height: CGFloat
    ) -> CGRect {
        CGRect(
            x: containerFrame.midX - headerWidth / 2,
            y: containerFrame.maxY - height,
            width: headerWidth,
            height: height
        )
    }
}

struct NotchIslandCompactStatusSnapshot: Equatable {
    let routeCount: Int
    let hasActivity: Bool
    let accessibilityDescription: String

    init(controlledChannelCount: Int, runningOutputCount: Int) {
        let controlled = max(controlledChannelCount, 0)
        let running = max(runningOutputCount, 0)

        if controlled > 0 {
            routeCount = controlled
            hasActivity = true
            accessibilityDescription = "当前有 \(controlled) 路应用已接管"
        } else {
            routeCount = running
            hasActivity = running > 0
            accessibilityDescription = running > 0
                ? "当前有 \(running) 个应用发声"
                : "当前没有应用发声"
        }
    }
}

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

    @State private var renderedContentMode: NotchIslandPresentation.Mode = .compact

    private let accent = Color(red: 0.35, green: 0.86, blue: 0.72)

    var body: some View {
        islandSurface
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
    }

    private var islandSurface: some View {
        ZStack(alignment: .top) {
            stagedContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        // The hosting window is already a safe opaque rectangle wholly inside
        // the visual silhouette. Keep its complete body interactive; applying
        // a second notch shape here would unnecessarily cut input away from
        // native controls near the footer and rounded edges.
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Voice Contro1 刘海混音面板")
    }

    @ViewBuilder
    private var stagedContent: some View {
        if renderedContentMode == .expanded {
            expandedContent
        } else {
            Button(action: presentation.expand) {
                Color.clear
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .top
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: .top
            )
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                collapsedContent
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .top
                    )
                    .allowsHitTesting(false)
            }
            .accessibilityLabel(
                "展开 Voice Contro1，\(compactStatusSnapshot.accessibilityDescription)"
            )
        }
    }

    private func stageContent(for mode: NotchIslandPresentation.Mode) {
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            renderedContentMode = mode
        }
    }

    private var collapsedContent: some View {
        Color.clear
            .overlay(alignment: .top) {
                if renderedContentMode == .peek {
                    peekDetails
                        .offset(y: collapsedHeaderHeight)
                }
            }
            .overlay(alignment: .top) {
                // Keep this exact view identity in compact and peek. Replacing
                // it used to restart the audio monitor, shrink the pixel
                // matrix, and move both status items while the shell opened.
                // The visual tree is outside the Button label too: adding the
                // 62-point preview must never change the label's ideal height
                // and make AppKit centre/crop this top band.
                collapsedTopBand
                    .transaction { transaction in
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
            }
    }

    private var compactStatus: some View {
        let status = compactStatusSnapshot

        return HStack(spacing: 5) {
            Circle()
                .fill(status.hasActivity ? accent : Color.white.opacity(0.3))
                .frame(width: 6, height: 6)
            Text("\(status.routeCount) 路")
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.82))
                // The compact side slot is narrower than this label. Wrapping
                // pushes "路" onto a second line that the notch bottom clips;
                // keep one line at ideal width and pin it to the outer edge.
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var compactStatusSnapshot: NotchIslandCompactStatusSnapshot {
        NotchIslandCompactStatusSnapshot(
            controlledChannelCount: mixer.controlledChannelCount,
            runningOutputCount: mixer.runningOutputCount
        )
    }

    private var collapsedTopBand: some View {
        let centerWidth = collapsedHeaderCenterWidth
        let headerWidth = NotchIslandCollapsedHeaderLayout.headerWidth(
            compactChromeSize: presentation.size(for: .compact),
            centerWidth: centerWidth
        )
        let sideWidth = NotchIslandCollapsedHeaderLayout.sideSlotWidth(
            headerWidth: headerWidth,
            centerWidth: centerWidth
        )

        return HStack(spacing: 0) {
            AudioReactiveWaveform(
                mixer: mixer,
                accent: accent,
                size: CGSize(width: 36, height: 22)
            )
            .frame(width: sideWidth, alignment: .leading)

            if presentation.geometry.hasPhysicalNotch {
                Color.clear
                    .frame(width: centerWidth)
                    .accessibilityHidden(true)
            } else {
                Text("VOICE CONTRO1")
                    .font(
                        .system(
                            size: 9,
                            weight: .bold,
                            design: .rounded
                        )
                    )
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.74))
                    .frame(width: centerWidth)
            }

            compactStatus
                .frame(width: sideWidth, alignment: .trailing)
        }
        .frame(width: headerWidth)
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: collapsedHeaderHeight)
    }

    private var peekDetails: some View {
        HStack(spacing: 10) {
            HStack(spacing: -5) {
                ForEach(Array(mixer.visibleChannels.prefix(4))) { channel in
                    AppIconView(channel: channel, size: 24)
                        .background(Circle().fill(Color.black))
                        .clipShape(
                            RoundedRectangle(
                                cornerRadius: 6,
                                style: .continuous
                            )
                        )
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(peekTitle)
                    .font(
                        .system(
                            size: 12,
                            weight: .semibold,
                            design: .rounded
                        )
                    )
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(mixer.outputDeviceStatusLabel)
                    .font(
                        .system(
                            size: 9,
                            weight: .medium,
                            design: .rounded
                        )
                    )
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.4))
        }
        .padding(.horizontal, 18)
        .frame(height: 62)
    }

    private var collapsedHeaderCenterWidth: CGFloat {
        if presentation.geometry.hasPhysicalNotch {
            return presentation.geometry.notchWidth
        }
        return 104
    }

    private var collapsedHeaderHeight: CGFloat {
        max(presentation.geometry.notchHeight, 28)
    }

    private var expandedContent: some View {
        VStack(spacing: 0) {
            topBand(
                leading: AnyView(
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text("VOICE")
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
                    .accessibilityLabel("收起 Voice Contro1")
                ),
                horizontalPadding: 2,
                outward: true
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
            .padding(.horizontal, 2)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 2)

            if let issue = mixer.surfaceIssue,
               !issue.replacesChannelContent {
                MixerIssueBanner(
                    issue: issue,
                    onDismiss: mixer.dismissSurfaceIssue
                )
                .padding(.horizontal, 2)
                .padding(.top, 9)
            }

            channelList

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 2)

            footer
        }
    }

    @ViewBuilder
    private var channelList: some View {
        if let issue = mixer.surfaceIssue,
           issue.replacesChannelContent {
            islandEmptyState(
                symbol: issue.systemImageName,
                title: issue.title,
                detail: issue.message
            )
        } else if mixer.visibleChannels.isEmpty {
            islandEmptyState(
                symbol: "waveform",
                title: mixer.shouldShowFirstSuccessGuide
                    ? "首次使用 · 播放一段音频"
                    : "等待应用发声",
                detail: mixer.shouldShowFirstSuccessGuide
                    ? "打开音乐、视频或会议音频，发声应用会自动出现。音频只在本机实时处理。"
                    : "播放音乐、视频或会议音频后会自动出现"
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
                                .padding(.leading, 38)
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
            OutputDeviceMenu(
                devices: mixer.availableOutputDevices,
                currentUID: mixer.outputDeviceUID,
                currentName: mixer.outputDeviceName,
                currentKind: mixer.outputDeviceKind,
                currentSupport: mixer.outputDeviceControlSupport,
                onSelect: mixer.selectOutputDevice
            )
            .equatable()
            .fixedSize()

            if !mixer.ignoredChannels.isEmpty {
                Menu {
                    ForEach(mixer.ignoredChannels) { channel in
                        Button("重新显示 \(channel.displayName)") {
                            mixer.unignore(channel)
                        }
                    }
                } label: {
                    Label("已忽略", systemImage: "eye.slash")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("恢复被忽略的应用")
            }

            Text("⇧⌘M")
                .foregroundStyle(.white.opacity(0.34))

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

            Spacer()
            if mixer.soloChannelID != nil {
                Button(action: mixer.restoreSolo) {
                    Text("恢复 Solo")
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(accent.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
            } else if mixer.hasControlledChannels {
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
        .padding(.horizontal, 2)
        .frame(height: 48)
    }

    private func topBand(
        leading: AnyView,
        trailing: AnyView,
        horizontalPadding: CGFloat = 8,
        outward: Bool = false
    ) -> some View {
        HStack(spacing: 0) {
            leading
                .frame(
                    maxWidth: .infinity,
                    alignment: outward ? .leading : .center
                )

            if presentation.geometry.hasPhysicalNotch {
                Color.clear
                    .frame(width: presentation.geometry.notchWidth)
                    .accessibilityHidden(true)
            } else {
                Text("VOICE CONTRO1")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.74))
                    .frame(width: 104)
            }

            trailing
                .frame(
                    maxWidth: .infinity,
                    alignment: outward ? .trailing : .center
                )
        }
        .padding(.horizontal, horizontalPadding)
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
        if mixer.shouldShowFirstSuccessGuide {
            switch mixer.firstSuccessStep {
            case .adjustOneApp:
                return "\(mixer.outputDeviceStatusLabel) · 第 2 步：调节任一应用"
            case .reviewPermission:
                return "检查系统音频录制权限后重试"
            case .playAudio, .complete:
                break
            }
        }
        if mixer.activeChannelCount > 0 {
            return "\(mixer.outputDeviceStatusLabel) · \(mixer.activeChannelCount) 路已接管"
        }
        if mixer.runningOutputCount > 0 {
            return "\(mixer.outputDeviceStatusLabel) · \(mixer.runningOutputCount) 个应用发声"
        }
        return "\(mixer.outputDeviceStatusLabel) · 原声模式"
    }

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

                Button {
                    mixer.toggleSolo(for: channel)
                } label: {
                    Text("SOLO")
                        .font(.system(size: 7.5, weight: .bold, design: .rounded))
                        .tracking(0.4)
                        .foregroundStyle(
                            mixer.isSoloed(channel)
                                ? Color.black.opacity(0.82)
                                : Color.white.opacity(0.58)
                        )
                        .frame(width: 34, height: 28)
                        .background(
                            mixer.isSoloed(channel)
                                ? accent
                                : Color.white.opacity(0.07),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!mixer.canSolo(channel) && !mixer.isSoloed(channel))
                .opacity(
                    mixer.canSolo(channel) || mixer.isSoloed(channel)
                        ? 1
                        : 0.38
                )
                .help(
                    mixer.canSolo(channel) || mixer.isSoloed(channel)
                        ? "仅保留此应用，恢复时不改写长期偏好"
                        : "至少接管两路应用后可用"
                )
                .accessibilityLabel(
                    mixer.isSoloed(channel)
                        ? "恢复 Solo"
                        : "Solo \(channel.displayName)"
                )

                SegmentedVolumeSlider(
                    value: Binding(
                        get: { mixer.control(for: channel).volume },
                        set: { mixer.setVolume($0, for: channel) }
                    ),
                    levelMonitor: levelMonitor,
                    isMuted: control.isMuted,
                    accent: accent,
                    accessibilityLabel: "\(channel.displayName) 音量",
                    onEditingChanged: { isEditing in
                        if isEditing {
                            mixer.beginVolumeInteraction(for: channel)
                            levelMonitor.stop()
                        } else {
                            levelMonitor.start()
                        }
                    },
                    onEditingEnded: {
                        mixer.volumeInteractionEnded(for: channel)
                    }
                )
                .frame(height: 30)
            }

            if case let .failed(failure) = control.health {
                HStack(spacing: 12) {
                    Spacer()
                    Button("重试") { mixer.retry(channel) }
                        .buttonStyle(.plain)
                        .foregroundStyle(accent)
                        .disabled(!mixer.canRetry(channel))
                    if failure.offersPermissionSettings {
                        Button("权限设置") { mixer.openAudioCaptureSettings() }
                            .buttonStyle(.plain)
                            .foregroundStyle(.white.opacity(0.58))
                    }
                    Button("保持原声") { mixer.restoreNative(channel) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.58))
                }
                .font(.system(size: 9, weight: .semibold, design: .rounded))
            }
        }
        .padding(.horizontal, 2)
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
        if mixer.shouldShowFirstSuccessGuide,
           mixer.firstSuccessStep == .adjustOneApp,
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
        case .starting, .recovering: .blue.opacity(0.9)
        case .active: accent
        case .failed: .orange
        }
    }
}
