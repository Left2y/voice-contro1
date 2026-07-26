import AppKit
import SwiftUI

struct MenuBarContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 420)
        .onAppear(perform: model.refresh)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.circle.fill")
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(model.hasControlledChannels ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Notch Mixer")
                    .font(.headline)
                Text(engineSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: model.refresh) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("刷新音频应用")
            .accessibilityLabel("刷新音频应用")
        }
        .padding(14)
    }

    @ViewBuilder
    private var content: some View {
        if let errorMessage = model.errorMessage {
            ContentUnavailableView(
                "无法读取音频应用",
                systemImage: "exclamationmark.triangle",
                description: Text(errorMessage)
            )
            .frame(minHeight: 220)
        } else if model.visibleChannels.isEmpty {
            ContentUnavailableView(
                "等待音频应用",
                systemImage: "waveform",
                description: Text("播放音乐、视频或会议音频后，可在这里单独调节。")
            )
            .frame(minHeight: 220)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.visibleChannels) { channel in
                        channelRow(channel)
                        if channel.id != model.visibleChannels.last?.id {
                            Divider().padding(.leading, 58)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(minHeight: 180, maxHeight: 440)
        }
    }

    private func channelRow(_ channel: AppChannelSnapshot) -> some View {
        let control = model.control(for: channel)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                AppIconView(channel: channel)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(channel.displayName)
                            .lineLimit(1)
                        Circle()
                            .fill(channel.isRunningOutput ? Color.green : Color.secondary.opacity(0.28))
                            .frame(width: 6, height: 6)
                            .accessibilityLabel(channel.isRunningOutput ? "正在输出音频" : "当前未输出")
                    }
                    Text(channel.bundleID ?? "PID \(channel.processIDs.sorted().map(String.init).joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                healthBadge(control.health)
            }

            HStack(spacing: 10) {
                Button {
                    model.toggleMute(for: channel)
                } label: {
                    Image(systemName: control.isMuted ? "speaker.slash.fill" : speakerSymbol(for: control.volume))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.borderless)
                .help(control.isMuted ? "取消静音" : "静音此应用")
                .accessibilityLabel(control.isMuted ? "取消静音 \(channel.displayName)" : "静音 \(channel.displayName)")

                Slider(
                    value: Binding(
                        get: { Double(control.volume) },
                        set: { model.setVolume(Float($0), for: channel) }
                    ),
                    in: 0...1
                )
                .accessibilityLabel("\(channel.displayName) 音量")
                .accessibilityValue("\(Int(control.volume * 100))%")

                Text(control.isMuted ? "静音" : "\(Int(control.volume * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(control.isMuted ? Color.red : .secondary)
                    .frame(width: 42, alignment: .trailing)
            }

            if case let .failed(message) = control.health {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("重试") { model.retry(channel) }
                        .buttonStyle(.borderless)
                        .disabled(!model.canRetry(channel))
                    Button("原声") { model.restoreNative(channel) }
                        .buttonStyle(.borderless)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func healthBadge(_ health: MixerChannelHealth) -> some View {
        HStack(spacing: 4) {
            if health == .starting || health == .recovering {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Circle()
                    .fill(healthColor(health))
                    .frame(width: 6, height: 6)
            }
            Text(healthLabel(health))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        VStack(spacing: 9) {
            if !model.hasControlledChannels {
                Label("首次调节时，macOS 会请求“系统音频录制”权限。", systemImage: "hand.raised")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if let date = model.lastUpdatedAt {
                    Text("更新于 \(date.formatted(date: .omitted, time: .standard))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button("复制诊断") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.diagnosticsReport(), forType: .string)
                }
                .buttonStyle(.borderless)
                if model.hasControlledChannels {
                    Button("全部恢复原声", action: model.restoreAllNative)
                        .buttonStyle(.borderless)
                }
                Button("退出") {
                    model.restoreAllNative()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(14)
    }

    private var engineSummary: String {
        if model.activeChannelCount > 0 {
            return "\(model.outputDeviceName) · \(model.activeChannelCount) 路混音"
        }
        if model.runningOutputCount > 0 {
            return "\(model.outputDeviceName) · \(model.runningOutputCount) 个应用发声"
        }
        return "\(model.outputDeviceName) · 原声模式"
    }

    private func speakerSymbol(for volume: Float) -> String {
        switch volume {
        case ...0.01: "speaker.slash"
        case ..<0.34: "speaker.wave.1"
        case ..<0.67: "speaker.wave.2"
        default: "speaker.wave.3"
        }
    }

    private func healthColor(_ health: MixerChannelHealth) -> Color {
        switch health {
        case .active: .green
        case .failed: .orange
        case .native: .secondary.opacity(0.5)
        case .starting, .recovering: .blue
        }
    }

    private func healthLabel(_ health: MixerChannelHealth) -> String {
        switch health {
        case .native: "原声"
        case .starting: "启动中"
        case .active: "已接管"
        case .recovering: "恢复中"
        case .failed: "已回退"
        }
    }
}
