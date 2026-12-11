import AppKit
import Combine
import SwiftUI

enum MixerSurfaceStyle: Sendable {
    case notch, menuBar, desktopWindow

    var usesSpaciousLayout: Bool { self != .notch }
}

private struct MixerSurfaceStyleKey: EnvironmentKey { static let defaultValue: MixerSurfaceStyle = .notch }
private struct MixerSurfaceActiveKey: EnvironmentKey { static let defaultValue: Bool = true }

extension EnvironmentValues {
    var mixerSurfaceStyle: MixerSurfaceStyle {
        get { self[MixerSurfaceStyleKey.self] }
        set { self[MixerSurfaceStyleKey.self] = newValue }
    }
    var mixerSurfaceActive: Bool {
        get { self[MixerSurfaceActiveKey.self] }
        set { self[MixerSurfaceActiveKey.self] = newValue }
    }
}

@MainActor
final class AudioMixerPlugin: IslandPlugin {
    nonisolated static let pluginID = "plugin.audio-mixer"
    nonisolated static let accent = PluginPalette.mint

    let id = AudioMixerPlugin.pluginID
    let hasCompactLeadingView = true
    let hasCompactTrailingView = true
    let hasSettingsView = true
    let metadata = PluginMetadata(
        name: "应用音量", symbolName: "waveform",
        summary: "独立调节各发声应用音量、静音、独奏与输出设备",
        permissionSummary: "需要系统音频采集权限（仅本机实时混音，不保存不上传）",
        defaultEnabled: true, defaultOrder: 0
    )

    let nowPlayingMonitor: NowPlayingMonitor
    private weak var model: AppModel?
    private weak var attachedScheduler: PluginScheduler?
    private let takeoverReleaseDelay: Duration
    private var takeoverCancellables: Set<AnyCancellable> = []
    private var takeoverReleaseTask: Task<Void, Never>?

    init(model: AppModel, nowPlayingProvider: (any NowPlayingProviding)? = nil, takeoverReleaseDelay: Duration = .milliseconds(2500)) {
        self.model = model
        self.takeoverReleaseDelay = takeoverReleaseDelay
        let isTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let resolvedProvider = nowPlayingProvider ?? (isTest ? UnavailableNowPlayingProvider() : SystemMediaNowPlayingProvider())
        let settleDelay: Duration = (nowPlayingProvider == nil && !isTest) ? .milliseconds(260) : .zero
        self.nowPlayingMonitor = NowPlayingMonitor(provider: resolvedProvider, transitionSettleDelay: settleDelay)
    }

    var panelLayoutSpec: PluginPanelLayoutSpec? {
        PluginPanelLayoutSpec(preferredWidth: PluginPanelLayoutSpec.compactWidth) { [weak model] in Self.notchBodyHeight(channelCount: model?.visibleChannels.count ?? 0) }
    }

    static func notchBodyHeight(channelCount: Int) -> CGFloat {
        let c = max(0, channelCount)
        return c == 0 ? 336 : min(660, 212 + CGFloat(c) * 80)
    }

    func onEnable(context: PluginContext) {
        attachedScheduler = context.scheduler
        nowPlayingMonitor.attach(to: context.scheduler, pluginID: id)
        takeoverCancellables.removeAll()
        guard let model else { return }
        model.$channels.sink { [weak self] in self?.evaluateLiveMediaTakeover(channels: $0, currentTrack: self?.nowPlayingMonitor.currentTrack) }.store(in: &takeoverCancellables)
        nowPlayingMonitor.$currentTrack.sink { [weak self, weak model] in guard let self, let model else { return }; self.evaluateLiveMediaTakeover(channels: model.channels, currentTrack: $0) }.store(in: &takeoverCancellables)
        evaluateLiveMediaTakeover(channels: model.channels, currentTrack: nowPlayingMonitor.currentTrack)
    }

    func onDisable() {
        takeoverReleaseTask?.cancel(); takeoverReleaseTask = nil
        takeoverCancellables.removeAll()
        model?.pluginRegistry.setLiveMediaTakeoverActive(false)
        if let attachedScheduler { nowPlayingMonitor.detach(from: attachedScheduler) }
        attachedScheduler = nil
        nowPlayingMonitor.clear()
    }

    private func evaluateLiveMediaTakeover(channels: [AppChannelSnapshot], currentTrack: NowPlayingSnapshot?) {
        guard let model else { return }
        let musicChannel = AudioMediaChannelResolver.activeMusicPlayerChannel(in: channels)
        let isPlaying: Bool = if let currentTrack {
            currentTrack.isPlaying || (musicChannel != nil && currentTrack.bundleID?.lowercased() != musicChannel?.bundleID?.lowercased())
        } else { musicChannel != nil }

        if isPlaying {
            takeoverReleaseTask?.cancel(); takeoverReleaseTask = nil
            model.pluginRegistry.setLiveMediaTakeoverActive(true)
        } else if model.pluginRegistry.isLiveMediaTakeoverActive {
            if takeoverReleaseDelay == .zero {
                takeoverReleaseTask?.cancel(); takeoverReleaseTask = nil
                model.pluginRegistry.setLiveMediaTakeoverActive(false)
            } else if takeoverReleaseTask == nil {
                let delay = takeoverReleaseDelay
                takeoverReleaseTask = Task { @MainActor [weak self, weak model] in
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled, let self, let model else { return }
                    self.takeoverReleaseTask = nil
                    model.pluginRegistry.setLiveMediaTakeoverActive(false)
                }
            }
        }
    }

    func onSurfaceVisibilityChanged(isVisible: Bool, isSelectedTab: Bool) { nowPlayingMonitor.setVisibility(isVisible: isVisible, isSelectedTab: isSelectedTab) }
    func onInteractionSuspensionChanged(isSuspended: Bool) { nowPlayingMonitor.setSuspended(isSuspended) }
    func makeCompactLeadingView() -> AnyView? { model.map { AnyView(AudioMixerCompactLeadingView(mixer: $0, nowPlayingMonitor: nowPlayingMonitor, accent: Self.accent)) } }
    func makeCompactTrailingView() -> AnyView? { model.map { AnyView(AudioMixerCompactStatusView(mixer: $0, nowPlayingMonitor: nowPlayingMonitor, accent: Self.accent)) } }
    func makeCompactPeekView() -> AnyView? { model.map { AnyView(AudioMixerCompactPeekView(mixer: $0, nowPlayingMonitor: nowPlayingMonitor, accent: Self.accent)) } }
    func makePanelTabView() -> AnyView? { model.map { AnyView(AudioMixerTabView(mixer: $0, nowPlayingMonitor: nowPlayingMonitor)) } }
    func makeSettingsView() -> AnyView? { model.map { AnyView(AudioMixerSettingsView(mixer: $0, nowPlayingMonitor: nowPlayingMonitor)) } }
}

struct AudioMixerCompactLeadingView: View {
    @ObservedObject var mixer: AppModel
    @ObservedObject var nowPlayingMonitor: NowPlayingMonitor
    let accent: Color

    var body: some View {
        let fallback = AudioMediaChannelResolver.activeMediaChannel(in: mixer.channels)
        let track = nowPlayingMonitor.displayTrack(fallbackChannel: fallback)
        HStack(spacing: 4) {
            if let track {
                if let fallback, track.bundleID == nil || track.bundleID?.caseInsensitiveCompare(fallback.bundleID ?? "") == .orderedSame {
                    PluginAppIconView(bundleID: fallback.bundleID, fallbackTitle: fallback.displayName, size: 15, cornerRadius: 4)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else {
                    PluginAppIconView(bundleID: track.bundleID, fallbackTitle: track.appDisplayName ?? track.title, size: 15, cornerRadius: 4, useMusicSymbolFallback: true, accent: accent)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                AudioReactiveWaveform(mixer: mixer, accent: accent, size: CGSize(width: 24, height: 18))
            } else {
                AudioReactiveWaveform(mixer: mixer, accent: accent, size: CGSize(width: 34, height: 20))
            }
        }
        .allowsHitTesting(false)
    }
}

struct AudioMixerCompactStatusView: View {
    @ObservedObject var mixer: AppModel
    @ObservedObject var nowPlayingMonitor: NowPlayingMonitor
    let accent: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let track = nowPlayingMonitor.displayTrack(fallbackChannel: AudioMediaChannelResolver.activeMediaChannel(in: mixer.channels))
        HStack(spacing: 4) {
            if let track {
                Image(systemName: track.isPlaying ? "play.fill" : "pause.fill")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(track.isPlaying ? accent : .white.opacity(0.55))
                    .contentTransition(.symbolEffect(.replace))
                Text(track.title)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Image(systemName: "music.note").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.white.opacity(0.42))
                Text("待播").font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.46)).lineLimit(1).fixedSize()
            }
        }
        .animation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion), value: track?.title)
        .allowsHitTesting(false)
    }
}

struct AudioMixerCompactPeekView: View {
    @ObservedObject var mixer: AppModel
    @ObservedObject var nowPlayingMonitor: NowPlayingMonitor
    let accent: Color

    var body: some View {
        let track = nowPlayingMonitor.displayTrack(fallbackChannel: AudioMediaChannelResolver.activeMediaChannel(in: mixer.channels))
        let visible = mixer.visibleChannels
        let subParts = [track?.artist?.trimmingCharacters(in: .whitespacesAndNewlines), track?.appDisplayName].compactMap { $0?.isEmpty == false ? $0 : nil }
        let subtitle = subParts.first.map { "\($0) · \(mixer.outputDeviceName)" } ?? mixer.outputDeviceName

        HStack(spacing: 10) {
            if !visible.isEmpty {
                HStack(spacing: -5) {
                    ForEach(Array(visible.prefix(3))) {
                        PluginAppIconView(bundleID: $0.bundleID, fallbackTitle: $0.displayName, size: 24, cornerRadius: 6)
                            .background(Circle().fill(Color.black))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            } else {
                Image(systemName: (track?.isPlaying ?? false) ? "music.note" : "waveform").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent).frame(width: 26, height: 26).background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track?.title ?? "待播媒体").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white).lineLimit(1)
                Text(subtitle).font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.48)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.4))
        }
    }
}

struct AudioMixerTabView: View {
    @ObservedObject var mixer: AppModel
    @ObservedObject var nowPlayingMonitor: NowPlayingMonitor
    @Environment(\.mixerSurfaceStyle) private var surfaceStyle

    private let accent = AudioMixerPlugin.accent

    var body: some View {
        let visible = mixer.visibleChannels
        let isMenuBar = surfaceStyle.usesSpaciousLayout
        VStack(spacing: 0) {
            header(isMenuBar: isMenuBar)
            NowPlayingStripView(monitor: nowPlayingMonitor, fallbackChannel: AudioMediaChannelResolver.activeMediaChannel(in: mixer.channels), accent: accent)
                .padding(.horizontal, isMenuBar ? 18 : 2).padding(.bottom, isMenuBar ? 8 : 6)
            separator(isMenuBar: isMenuBar)
            channelList(visibleChannels: visible, isMenuBar: isMenuBar)
            separator(isMenuBar: isMenuBar)
            footer(isMenuBar: isMenuBar)
        }
        .onAppear { PluginAppIconCache.shared.prewarmAsync(bundleIDs: visible.compactMap(\.bundleID)) }
        .onChange(of: visible.map(\.id)) { _, _ in PluginAppIconCache.shared.prewarmAsync(bundleIDs: mixer.visibleChannels.compactMap(\.bundleID)) }
    }

    private func header(isMenuBar: Bool) -> some View {
        HStack(spacing: 12) {
            if isMenuBar {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(accent.opacity(0.12))
                    Image(systemName: "waveform").font(.system(size: 15, weight: .bold)).foregroundStyle(accent)
                }.frame(width: 34, height: 34)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("应用音量")
                    .font(.system(size: isMenuBar ? 17 : 18, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .mixerGlassTextShadow()
                Text(mixer.activeChannelCount > 0 ? "\(mixer.outputDeviceName) · 独立调音中" : mixer.outputDeviceName)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(isMenuBar ? 0.60 : 0.62))
                    .lineLimit(1)
                    .mixerGlassTextShadow()
            }
            Spacer(minLength: isMenuBar ? 10 : 4)
            MixerGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    if isMenuBar {
                        HStack(spacing: 6) {
                            Circle().fill(mixer.hasRunningOutput ? accent : .white.opacity(0.24)).frame(width: 6, height: 6)
                            Text(mixer.hasRunningOutput ? "LIVE" : "IDLE")
                                .font(.system(size: 8, weight: .bold, design: .rounded))
                                .tracking(0.8)
                                .foregroundStyle(.white.opacity(0.48))
                                .mixerGlassTextShadow()
                        }
                    } else if mixer.soloedChannelID != nil {
                        PluginActionPill(title: "独奏中", color: PluginPalette.amber, fontSize: 9, horizontalPadding: 8, verticalPadding: 4, action: mixer.clearSolo)
                            .help("取消独奏").accessibilityLabel("取消独奏")
                    }
                    AppleRefreshIconButton(
                        size: 28,
                        iconSize: isMenuBar ? 11 : 12,
                        fillOpacity: isMenuBar ? 0.07 : 0.08,
                        help: "刷新音频应用",
                        accessibilityLabel: "刷新音频应用",
                        action: mixer.refresh
                    )
                }
            }
        }
        .padding(.horizontal, isMenuBar ? 18 : 2).padding(.top, isMenuBar ? 8 : 6).padding(.bottom, 6)
    }

    private func separator(isMenuBar: Bool) -> some View {
        PluginHairline(opacity: isMenuBar ? 0.075 : 0.08).padding(.horizontal, isMenuBar ? 16 : 2)
    }

    @ViewBuilder
    private func channelList(visibleChannels: [AppChannelSnapshot], isMenuBar: Bool) -> some View {
        if let message = mixer.errorMessage {
            emptyState("exclamationmark.triangle.fill", "读取音频应用失败", message, isMenuBar: isMenuBar)
        } else if visibleChannels.isEmpty {
            emptyState("waveform", "等待应用发声", "播放音乐、视频或会议音频后会自动出现", isMenuBar: isMenuBar)
        } else {
            let lastID = visibleChannels.last?.id
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: isMenuBar ? 8 : 0) {
                    ForEach(visibleChannels) { ch in
                        MixerChannelRowView(mixer: mixer, channel: ch, accent: AppAccentPalette.color(for: ch)).id(ch.id)
                        if !isMenuBar, ch.id != lastID { PluginHairline(opacity: 0.06).padding(.leading, 38) }
                    }
                }
                .padding(.horizontal, isMenuBar ? 12 : 0).padding(.vertical, isMenuBar ? 8 : 4)
            }
            .scrollIndicators(.never)
            .softEdgeScrollFade(top: 6, bottom: 12)
            .frame(maxHeight: .infinity)
        }
    }

    private func emptyState(_ symbol: String, _ title: String, _ detail: String, isMenuBar: Bool) -> some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: isMenuBar ? 25 : 24, weight: .medium)).foregroundStyle(accent.opacity(0.8))
            Text(title).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.9)).mixerGlassTextShadow()
            Text(detail).font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.42)).multilineTextAlignment(.center).lineLimit(3).mixerGlassTextShadow()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, isMenuBar ? 24 : 30).padding(.vertical, 12)
    }

    private func footer(isMenuBar: Bool) -> some View {
        let ignored = mixer.ignoredChannels
        return HStack(spacing: isMenuBar ? 10 : 12) {
            OutputDeviceMenu(devices: mixer.availableOutputDevices, currentUID: mixer.outputDeviceUID, currentName: mixer.outputDeviceName, currentKind: mixer.outputDeviceKind, onSelect: mixer.selectOutputDevice)
                .equatable().fixedSize().layoutPriority(1)
            if !ignored.isEmpty {
                Menu { ForEach(ignored) { ch in Button("重新显示 \(ch.displayName)") { mixer.unignore(ch) } } } label: {
                    if isMenuBar { Image(systemName: "eye.slash").frame(width: 26, height: 26).contentShape(Rectangle()) }
                    else { Label("已忽略", systemImage: "eye.slash") }
                }
                .menuStyle(.borderlessButton).fixedSize().help("恢复被忽略的应用").accessibilityLabel("恢复被忽略的应用")
            }
            if !isMenuBar {
                Text("⇧⌘M")
                    .foregroundStyle(.white.opacity(0.72))
                    .mixerGlassTextShadow()
            }
            Spacer(minLength: 4)
            if mixer.hasControlledChannels || surfaceStyle == .menuBar {
                MixerGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        if mixer.hasControlledChannels {
                            Button(action: mixer.restoreAllNative) {
                                Text("全部原声")
                                    .padding(.horizontal, isMenuBar ? 9 : 8)
                                    .frame(height: 28)
                                    .mixerGlassControl(
                                        Capsule(),
                                        prominence: .tinted(.orange, opacity: 0.24),
                                        interactive: true
                                    )
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.appleTactile(scale: 0.96, hoverScale: 1.01))
                            .foregroundStyle(Color.orange.opacity(0.95))
                            .mixerGlassTextShadow()
                            .help("恢复所有应用的原始输出")
                        }
                        if surfaceStyle == .menuBar {
                            Button { NSApplication.shared.terminate(nil) } label: {
                                Image(systemName: "power")
                                    .frame(width: 28, height: 28)
                                    .mixerGlassControl(Circle(), prominence: .secondary, interactive: true)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.appleTactile(scale: 0.96, hoverScale: 1.04))
                            .foregroundStyle(.white.opacity(0.72))
                            .help("退出 Voice Contro1")
                            .accessibilityLabel("退出 Voice Contro1")
                        }
                    }
                }
            }
        }
        .font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(isMenuBar ? 0.62 : 0.58))
        .padding(.horizontal, isMenuBar ? 18 : 2).frame(height: isMenuBar ? 50 : 48)
    }
}

private struct MixerChannelRowView: View {
    @ObservedObject var mixer: AppModel
    let channel: AppChannelSnapshot
    let accent: Color

    @Environment(\.mixerSurfaceStyle) private var surfaceStyle
    @Environment(\.mixerSurfaceActive) private var isSurfaceActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mixerLiquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @StateObject private var levelMonitor: ChannelLevelMonitor

    init(mixer: AppModel, channel: AppChannelSnapshot, accent: Color) {
        self.mixer = mixer; self.channel = channel; self.accent = accent
        _levelMonitor = StateObject(wrappedValue: ChannelLevelMonitor(mixer: mixer, channel: channel))
    }

    var body: some View {
        let control = mixer.control(for: channel), isSoloed = mixer.soloedChannelID == channel.id, isFav = mixer.isFavorite(channel), isMenuBar = surfaceStyle.usesSpaciousLayout
        let healthText: String = switch control.health { case .native: "原声"; case .starting: "正在接管"; case .active: "独立控制"; case .recovering: "正在恢复"; case .failed(let m): m }
        let healthColor: Color = switch control.health { case .native: .white.opacity(0.56); case .starting, .recovering: .blue.opacity(0.9); case .active: accent; case .failed: .orange }
        let volSymbol: String = switch control.volume { case ...0.01: "speaker.slash"; case ..<0.34: "speaker.wave.1"; case ..<0.67: "speaker.wave.2"; default: "speaker.wave.3" }
        let snappyMotion = AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)

        VStack(spacing: isMenuBar ? 8 : 5) {
            HStack(spacing: 10) {
                PluginAppIconView(bundleID: channel.bundleID, fallbackTitle: channel.displayName, size: isMenuBar ? 32 : 26)
                VStack(alignment: .leading, spacing: isMenuBar ? 2 : 1) {
                    HStack(spacing: 5) {
                        Text(channel.displayName)
                            .font(.system(size: isMenuBar ? 12 : 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.93))
                            .lineLimit(1)
                            .mixerGlassTextShadow()
                        Circle().fill(channel.isRunningOutput ? accent : .white.opacity(0.2)).frame(width: 5, height: 5)
                            .animation(snappyMotion, value: channel.isRunningOutput)
                    }
                    Text(healthText)
                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                        .foregroundStyle(healthColor)
                        .lineLimit(1)
                        .mixerGlassTextShadow()
                        .animation(snappyMotion, value: healthText)
                }
                Spacer(minLength: 6)
                Button { mixer.toggleSolo(for: channel) } label: {
                    Text("S").font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(isSoloed ? PluginPalette.amber : .white.opacity(0.36))
                        .frame(width: 20, height: 20).background(isSoloed ? PluginPalette.amber.opacity(0.18) : Color.white.opacity(0.05), in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.appleTactile(scale: 0.88))
                .animation(snappyMotion, value: isSoloed)
                .help(isSoloed ? "取消独奏" : "独奏此应用").accessibilityLabel(isSoloed ? "取消独奏 \(channel.displayName)" : "独奏 \(channel.displayName)")

                Button { mixer.toggleFavorite(channel) } label: {
                    Image(systemName: isFav ? "star.fill" : "star").font(.system(size: isMenuBar ? 10 : 9, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: isFav && !reduceMotion)
                        .foregroundStyle(isFav ? accent : .white.opacity(0.32)).frame(width: isMenuBar ? 22 : 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.appleTactile(scale: 0.86))
                .animation(snappyMotion, value: isFav)
                .help(isFav ? "取消置顶" : "收藏并置顶").accessibilityLabel(isFav ? "取消收藏 \(channel.displayName)" : "收藏 \(channel.displayName)")

                Text(control.isMuted ? "静音" : "\(Int(control.volume * 100))%")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(control.isMuted ? Color.orange : .white.opacity(0.62)).frame(width: 38, alignment: .trailing)
                    .mixerGlassTextShadow()
                    .animation(snappyMotion, value: control.isMuted)
            }

            HStack(spacing: 10) {
                Button { mixer.toggleMute(for: channel) } label: {
                    Image(systemName: control.isMuted ? "speaker.slash.fill" : volSymbol).font(.system(size: 11, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace.downUp.byLayer))
                        .foregroundStyle(control.isMuted ? Color.orange : .white.opacity(0.72)).frame(width: isMenuBar ? 30 : 28, height: isMenuBar ? 30 : 28)
                        .background(control.isMuted ? Color.orange.opacity(0.16) : Color.white.opacity(0.07), in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.appleTactile(scale: 0.88))
                .animation(snappyMotion, value: control.isMuted)
                .help(control.isMuted ? "取消静音" : "静音此应用").accessibilityLabel(control.isMuted ? "取消静音 \(channel.displayName)" : "静音 \(channel.displayName)")

                SegmentedVolumeSlider(
                    value: Binding(get: { mixer.control(for: channel).volume }, set: { mixer.setVolume($0, for: channel) }),
                    levelMonitor: levelMonitor, isMuted: control.isMuted, accent: accent, accessibilityLabel: "\(channel.displayName) 音量",
                    onEditingChanged: { editing in
                        if editing { mixer.beginVolumeInteraction(for: channel); levelMonitor.stop() }
                        else if isSurfaceActive { levelMonitor.start() }
                    },
                    onEditingEnded: { mixer.volumeInteractionEnded(for: channel) }
                ).frame(height: 30)
            }

            if case let .failed(msg) = control.health {
                HStack(spacing: 10) {
                    if isMenuBar { Text(msg).font(.system(size: 8.5, weight: .medium, design: .rounded)).foregroundStyle(.orange.opacity(0.88)).lineLimit(1) }
                    Spacer()
                    Button("重试") { mixer.retry(channel) }.disabled(!mixer.canRetry(channel)).foregroundStyle(!isMenuBar ? accent : .white.opacity(0.56))
                    Button("权限设置") { mixer.openAudioCaptureSettings() }.foregroundStyle(.white.opacity(0.58))
                    Button("保持原声") { mixer.restoreNative(channel) }.foregroundStyle(.white.opacity(0.58))
                }.buttonStyle(.plain).font(.system(size: 9, weight: .semibold, design: .rounded))
            }
        }
        .padding(.horizontal, isMenuBar ? 12 : 2).padding(.vertical, isMenuBar ? 10 : 7)
        .background {
            if isMenuBar {
                let liquidActive = liquidGlassEnabled && !reduceTransparency
                Group {
                    if liquidActive {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.black.opacity(MixerLiquidGlassTokens.insetCardFillOpacity))
                    } else if reduceTransparency {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.black.opacity(MixerLiquidGlassTokens.insetCardReducedTransparencyOpacity))
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(white: MixerLiquidGlassTokens.insetCardClassicWhite, opacity: 0.92))
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .overlay {
            if isMenuBar {
                let liquidActive = liquidGlassEnabled && !reduceTransparency
                let hairlineAlpha = colorSchemeContrast == .increased
                    ? MixerLiquidGlassTokens.highContrastBorderOpacity
                    : (liquidActive ? MixerLiquidGlassTokens.cardSubtleBorderOpacity : MixerLiquidGlassTokens.classicBorderOpacity)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(hairlineAlpha), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { if isSurfaceActive { levelMonitor.start() } else { levelMonitor.stop() } }
        .onChange(of: isSurfaceActive) { _, active in if active { levelMonitor.start() } else { levelMonitor.stop() } }
        .onDisappear { levelMonitor.stop() }
        .contextMenu {
            Button(isSoloed ? "取消独奏" : "独奏此应用") { mixer.toggleSolo(for: channel) }
            Button(isFav ? "取消收藏" : "收藏并置顶") { mixer.toggleFavorite(channel) }
            Button("忽略此应用", role: .destructive) { mixer.ignore(channel) }
        }
    }
}

struct AudioMixerSettingsView: View {
    @ObservedObject var mixer: AppModel
    @ObservedObject var nowPlayingMonitor: NowPlayingMonitor
    @ObservedObject private var registry: PluginRegistry
    private let accent = AudioMixerPlugin.accent

    init(mixer: AppModel, nowPlayingMonitor: NowPlayingMonitor? = nil) {
        self.mixer = mixer; self.nowPlayingMonitor = nowPlayingMonitor ?? NowPlayingMonitor(); self.registry = mixer.pluginRegistry
    }

    var body: some View {
        let ignored = mixer.ignoredChannels
        VStack(alignment: .leading, spacing: 10) {
            PluginToggleRow(title: "播放音乐时自动接管刘海", subtitle: "检测到 QQ 音乐、Apple Music、Spotify 等播放器发声时，收起态自动切至当前播放；暂停后恢复原页。", isOn: Binding(get: { registry.autoTakeoverCompactOnMusic }, set: { registry.setAutoTakeoverCompactOnMusic($0) }))
            HStack {
                Text("混音场景").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.84))
                Spacer()
                PluginActionPill(title: "保存当前音量", color: accent, fontSize: 10, horizontalPadding: 8, verticalPadding: 4) { mixer.saveCurrentScene() }
            }
            if mixer.scenes.isEmpty {
                Text("暂无保存的场景").font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.4))
            } else {
                ForEach(mixer.scenes) { s in
                    HStack(spacing: 8) {
                        Text(s.name).font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.88))
                        Text("\(s.channelControls.count) 个应用").font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.42))
                        Spacer()
                        Button("应用") { mixer.applyScene(s) }.buttonStyle(.plain).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(accent)
                        Button { mixer.deleteScene(s) } label: { Image(systemName: "trash").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white.opacity(0.45)) }.buttonStyle(.plain)
                    }.padding(.horizontal, 8).padding(.vertical, 5).background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            if !ignored.isEmpty {
                Text("已忽略应用").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.84))
                ForEach(ignored) { ch in
                    HStack {
                        Text(ch.displayName).font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.76))
                        Spacer()
                        Button("恢复显示") { mixer.unignore(ch) }.buttonStyle(.plain).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(accent)
                    }
                }
            }
            HStack(spacing: 8) {
                PluginActionPill(title: "系统音频权限设置", color: .white.opacity(0.76), fillOpacity: 0.07, fontSize: 10) { mixer.openAudioCaptureSettings() }
                Button { nowPlayingMonitor.requestPermission(.accessibility) } label: {
                    HStack(spacing: 4) {
                        Text("辅助功能权限")
                        Text(nowPlayingMonitor.hasAccessibilityPermission ? "已开启" : "去授权").foregroundStyle(nowPlayingMonitor.hasAccessibilityPermission ? accent : PluginPalette.amber)
                    }
                    .font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.76))
                    .padding(.horizontal, 10).padding(.vertical, 5).background(Color.white.opacity(0.07), in: Capsule())
                }.buttonStyle(.plain)
                if mixer.soloedChannelID != nil { PluginActionPill(title: "取消独奏", color: PluginPalette.amber, fontSize: 10) { mixer.clearSolo() } }
            }
        }
    }
}
