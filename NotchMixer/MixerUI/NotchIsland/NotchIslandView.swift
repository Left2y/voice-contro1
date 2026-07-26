import AppKit
import SwiftUI

struct NotchIslandView: View {
    @ObservedObject var mixer: AppModel
    @ObservedObject var presentation: NotchIslandPresentation

    @State private var diagnosticsCopied = false
    @State private var diagnosticsResetTask: Task<Void, Never>?

    private let accent = Color(red: 0.35, green: 0.86, blue: 0.72)

    var body: some View {
        VStack(spacing: 0) {
            islandSurface
                .frame(width: presentation.visibleSize.width, height: presentation.visibleSize.height)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            presentation.updateChannelCount(mixer.visibleChannels.count)
        }
        .onChange(of: mixer.visibleChannels.count) { _, count in
            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                presentation.updateChannelCount(count)
            }
        }
        .onHover { inside in
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                presentation.hoverChanged(inside)
            }
        }
        .onDisappear {
            diagnosticsResetTask?.cancel()
            diagnosticsResetTask = nil
        }
    }

    private var islandSurface: some View {
        ZStack(alignment: .top) {
            NotchIslandShape()
                .fill(Color.black.opacity(0.985))
                .overlay {
                    NotchIslandShape()
                        .stroke(Color.white.opacity(0.12), lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(presentation.mode == .expanded ? 0.42 : 0.22), radius: 24, y: 12)

            if presentation.mode == .expanded {
                expandedContent
            } else {
                Button(action: presentation.expand) {
                    if presentation.mode == .compact {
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
        .contentShape(NotchIslandShape())
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: presentation.mode)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: presentation.geometry)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Notch Mixer 刘海混音面板")
    }

    private var compactContent: some View {
        topBand(
            leading: AnyView(
                Image(systemName: "waveform")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)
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
                        Image(systemName: "waveform")
                            .font(.system(size: 13, weight: .semibold))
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
                            .frame(width: 32, height: 24)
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
        .onAppear(perform: mixer.refresh)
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
                        islandChannelRow(channel)
                        if channel.id != mixer.visibleChannels.last?.id {
                            Rectangle()
                                .fill(Color.white.opacity(0.06))
                                .frame(height: 1)
                                .padding(.leading, 62)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: 278)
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

    private func islandChannelRow(_ channel: AppChannelSnapshot) -> some View {
        let control = mixer.control(for: channel)
        return VStack(spacing: 8) {
            HStack(spacing: 11) {
                AppIconView(channel: channel, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(channel.displayName)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        Circle()
                            .fill(channel.isRunningOutput ? accent : Color.white.opacity(0.2))
                            .frame(width: 5, height: 5)
                    }
                    Text(healthLabel(control.health))
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundStyle(healthColor(control.health))
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(control.isMuted ? "静音" : "\(Int(control.volume * 100))%")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(control.isMuted ? Color.orange : Color.white.opacity(0.62))
                    peakMeter(control.peak)
                }
                .frame(width: 38, alignment: .trailing)
            }

            HStack(spacing: 10) {
                Button {
                    mixer.toggleMute(for: channel)
                } label: {
                    Image(systemName: control.isMuted ? "speaker.slash.fill" : speakerSymbol(for: control.volume))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(control.isMuted ? Color.orange : Color.white.opacity(0.72))
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(control.isMuted ? "取消静音 \(channel.displayName)" : "静音 \(channel.displayName)")

                ZStack {
                    Capsule()
                        .fill(Color.white.opacity(0.16))
                        .frame(height: 4)
                        .accessibilityHidden(true)
                    Slider(
                        value: Binding(
                            get: { Double(mixer.control(for: channel).volume) },
                            set: { mixer.setVolume(Float($0), for: channel) }
                        ),
                        in: 0...1
                    )
                    .tint(accent)
                    .accessibilityLabel("\(channel.displayName) 音量")
                    .accessibilityValue("\(Int(control.volume * 100))%")
                }
                .frame(minHeight: 24)
            }

            if case .failed = control.health {
                HStack(spacing: 12) {
                    Spacer()
                    Button("重试") { mixer.retry(channel) }
                        .buttonStyle(.plain)
                        .foregroundStyle(accent)
                        .disabled(!mixer.canRetry(channel))
                    Button("保持原声") { mixer.restoreNative(channel) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.58))
                }
                .font(.system(size: 9, weight: .semibold, design: .rounded))
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
    }

    private func peakMeter(_ peak: Float) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.09))
                Capsule()
                    .fill(peak > 0.85 ? Color.orange : accent)
                    .frame(width: proxy.size.width * CGFloat(min(max(peak, 0), 1)))
            }
        }
        .frame(width: 38, height: 3)
        .accessibilityHidden(true)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text(mixer.outputDeviceName)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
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
