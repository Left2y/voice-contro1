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
        .frame(width: 380)
        .onAppear(perform: model.refresh)
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Notch Mixer")
                    .font(.headline)
                Text("Audio Process Spike")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(model.runningOutputCount) 发声")
                .font(.caption.weight(.medium))
                .foregroundStyle(model.hasRunningOutput ? .green : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary, in: Capsule())
            Button(action: model.refresh) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("刷新音频进程")
            .accessibilityLabel("刷新音频进程")
        }
        .padding(14)
    }

    @ViewBuilder
    private var content: some View {
        if let errorMessage = model.errorMessage {
            ContentUnavailableView(
                "无法读取音频进程",
                systemImage: "exclamationmark.triangle",
                description: Text(errorMessage)
            )
            .frame(minHeight: 220)
        } else if model.channels.isEmpty {
            ContentUnavailableView(
                "等待音频应用",
                systemImage: "waveform",
                description: Text("打开音乐、会议或浏览器音频后刷新。")
            )
            .frame(minHeight: 220)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.channels) { channel in
                        channelRow(channel)
                        if channel.id != model.channels.last?.id {
                            Divider().padding(.leading, 54)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(minHeight: 180, maxHeight: 400)
        }
    }

    private func channelRow(_ channel: AppChannelSnapshot) -> some View {
        HStack(spacing: 12) {
            AppIconView(channel: channel)
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.displayName)
                    .lineLimit(1)
                Text(channel.bundleID ?? "PID \(channel.processIDs.sorted().map(String.init).joined(separator: ", "))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if channel.processIDs.count > 1 {
                Text("\(channel.processIDs.count) 进程")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Circle()
                .fill(channel.isRunningOutput ? Color.green : Color.secondary.opacity(0.28))
                .frame(width: 7, height: 7)
                .accessibilityLabel(channel.isRunningOutput ? "正在输出音频" : "当前未输出")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("当前仅枚举进程，尚未接管音频")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let date = model.lastUpdatedAt {
                    Text("更新于 \(date.formatted(date: .omitted, time: .standard))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
    }
}
