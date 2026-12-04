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

    static func color(for channel: AppChannelSnapshot) -> Color { colors[index(for: channel)] }
    static func index(for channel: AppChannelSnapshot) -> Int { index(for: identity(for: channel)) }

    static func index(for identity: String) -> Int {
        guard !colors.isEmpty else { return 0 }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in identity.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int(hash % UInt64(colors.count))
    }

    private static func identity(for channel: AppChannelSnapshot) -> String {
        var name = channel.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" Graphics and Media", " Networking", " Web Content"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
            break
        }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (!clean.isEmpty && !clean.hasPrefix("pid ")) ? "app:\(clean)" : (channel.bundleID ?? channel.id)
    }
}

struct NotchIslandView: View {
    let mixer: AppModel
    @ObservedObject var presentation: NotchIslandPresentation
    @ObservedObject private var registry: PluginRegistry

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var renderedContentMode: NotchIslandPresentation.Mode = .compact
    @State private var stageOpacity: Double = 1.0
    @State private var peekBodyOpacity: Double = 1.0
    @State private var revealTask: Task<Void, Never>?
    private let accent = PluginPalette.mint

    init(mixer: AppModel, presentation: NotchIslandPresentation) {
        self.mixer = mixer
        self.presentation = presentation
        self.registry = mixer.pluginRegistry
    }

    var body: some View {
        ZStack(alignment: .top) {
            stagedContent.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Voice Contro1 刘海混音面板")
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onHover(perform: presentation.hoverChanged)
        .onAppear {
            renderedContentMode = presentation.mode
            stageOpacity = 1.0
            peekBodyOpacity = 1.0
            syncChannels()
        }
        .onDisappear {
            revealTask?.cancel()
            revealTask = nil
        }
        .onReceive(mixer.$channels) { _ in syncChannels() }
        .onReceive(mixer.$controls) { _ in
            if presentation.channelCount != mixer.visibleChannels.count { syncChannels() }
        }
        .onChange(of: presentation.mode) { _, mode in
            handleModeTransition(to: mode)
        }
    }

    private func handleModeTransition(to mode: NotchIslandPresentation.Mode) {
        revealTask?.cancel()
        revealTask = nil

        var tx = Transaction()
        tx.animation = nil
        withTransaction(tx) {
            renderedContentMode = mode
            if !reduceMotion, mode == .expanded {
                stageOpacity = 0.16
                peekBodyOpacity = 1.0
            } else if !reduceMotion, mode == .peek {
                stageOpacity = 1.0
                peekBodyOpacity = 0.0
            } else {
                stageOpacity = 1.0
                peekBodyOpacity = 1.0
            }
        }

        guard !reduceMotion, mode != .compact else { return }
        revealTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            if mode == .expanded {
                withAnimation(.easeOut(duration: 0.20)) { stageOpacity = 1.0 }
            } else if mode == .peek {
                withAnimation(.easeOut(duration: 0.18)) { peekBodyOpacity = 1.0 }
            }
        }
    }

    private func syncChannels() {
        let visible = mixer.visibleChannels
        presentation.updateChannelCount(visible.count)
        AppIconCache.shared.prewarm(visible)
    }

    @ViewBuilder
    private var stagedContent: some View {
        if renderedContentMode == .expanded {
            expandedContent
                .opacity(stageOpacity)
        } else {
            Button(action: presentation.expand) {
                Group {
                    if renderedContentMode == .compact {
                        compactContent
                    } else {
                        peekContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .accessibilityLabel("展开 Voice Contro1")
        }
    }

    private var compactContent: some View {
        let leading = registry.compactLeadingPlugin
        let trailing = registry.compactTrailingPlugin
        return topBand(
            leading: (leading?.makeCompactLeadingView() ?? AnyView(EmptyView())).id("compact-leading-\(leading?.id ?? "none")"),
            trailing: (trailing?.makeCompactTrailingView() ?? AnyView(EmptyView())).id("compact-trailing-\(trailing?.id ?? "none")"),
            horizontalPadding: 2
        )
    }

    private var peekContent: some View {
        let activePlugin = registry.compactPeekPlugin
        let trailing = registry.compactTrailingPlugin
        let peekLeading: some View = Group {
            if let activePlugin, activePlugin.id != AudioMixerPlugin.pluginID {
                HStack(spacing: 5) {
                    Image(systemName: activePlugin.metadata.symbolName).font(.system(size: 11, weight: .semibold))
                    Text(activePlugin.metadata.name).font(.system(size: 9.5, weight: .bold, design: .rounded)).lineLimit(1)
                }
            } else {
                HStack(spacing: 6) {
                    AudioReactiveWaveform(mixer: mixer, accent: accent, size: CGSize(width: 19, height: 16))
                    Text("VOICE").font(.system(size: 9, weight: .bold, design: .rounded)).tracking(0.8)
                }
            }
        }.foregroundStyle(accent)

        return VStack(spacing: 0) {
            topBand(
                leading: peekLeading,
                trailing: (trailing?.makeCompactTrailingView() ?? AnyView(EmptyView())).id("peek-trailing-\(trailing?.id ?? "none")"),
                horizontalPadding: 8
            )
            Group {
                if let customPeek = activePlugin?.makeCompactPeekView() {
                    customPeek.id("peek-body-\(activePlugin?.id ?? "none")").padding(.horizontal, 18).frame(height: 62)
                } else {
                    NotchDefaultPeekBody(mixer: mixer)
                }
            }
            .opacity(peekBodyOpacity)
        }
    }

    private var expandedContent: some View {
        let activePlugin = registry.selectedPlugin
        let brandTitle = (activePlugin == nil || activePlugin?.id == AudioMixerPlugin.pluginID) ? "VOICE" : (activePlugin?.metadata.name.uppercased() ?? "VOICE")
        return VStack(spacing: 0) {
            topBand(
                leading: HStack(spacing: 5) {
                    Image(systemName: activePlugin?.metadata.symbolName ?? "waveform.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                    Text(brandTitle)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(0.8)
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Color.black.opacity(0.38), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.24), .white.opacity(0.06), .white.opacity(0.14)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                }
                .animation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion), value: activePlugin?.id),
                trailing: Button(action: presentation.collapse) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(Color.black.opacity(0.38), in: Circle())
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(0.24), .white.opacity(0.07), .white.opacity(0.15)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.75
                                )
                                .allowsHitTesting(false)
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.appleTactile(scale: 0.92))
                .foregroundStyle(.white.opacity(0.82))
                .help("收起")
                .accessibilityLabel("收起 Voice Contro1"),
                horizontalPadding: 2
            )
            PluginTabBarView(registry: registry, surfaceStyle: .notch)
            PluginActiveTabContainer(registry: registry, surfaceStyle: .notch, isActive: renderedContentMode == .expanded)
        }
    }

    private func topBand<L: View, T: View>(leading: L, trailing: T, horizontalPadding: CGFloat = 8) -> some View {
        HStack(spacing: 0) {
            leading.frame(maxWidth: .infinity, alignment: .leading)
            if presentation.geometry.hasPhysicalNotch {
                Color.clear.frame(width: presentation.geometry.notchWidth).accessibilityHidden(true)
            } else {
                Text("VOICE CONTRO1")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.74))
                    .frame(width: 104)
            }
            trailing.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, horizontalPadding)
        .frame(height: max(presentation.geometry.notchHeight, 28))
    }
}

private struct NotchDefaultPeekBody: View {
    @ObservedObject var mixer: AppModel

    var body: some View {
        let running = mixer.runningOutputCount
        let title = running == 0 ? "等待应用发声" : (running == 1 ? "1 个应用正在发声" : "\(running) 个应用正在发声")
        return HStack(spacing: 10) {
            HStack(spacing: -5) {
                ForEach(Array(mixer.visibleChannels.prefix(4))) { channel in
                    AppIconView(channel: channel, size: 24)
                        .background(Circle().fill(Color.black))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white).lineLimit(1)
                Text(mixer.outputDeviceName).font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.4))
        }
        .padding(.horizontal, 18)
        .frame(height: 62)
    }
}
