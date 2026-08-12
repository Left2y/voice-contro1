import AppKit
import SwiftUI

@MainActor
final class TrustCenterWindowController {
    private let window: NSWindow

    init(model: AppModel) {
        let contentSize = CGSize(width: 520, height: 620)
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Voice Contro1 · 信任与诊断"
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 480, height: 520)
        window.contentView = NSHostingView(
            rootView: TrustCenterView(model: model)
                .environment(\.colorScheme, .dark)
        )
        window.center()
    }

    func show() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func invalidate() {
        window.orderOut(nil)
    }
}

private struct TrustCenterView: View {
    @ObservedObject var model: AppModel

    private let accent = Color(red: 0.35, green: 0.86, blue: 0.72)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                privacySection
                healthSection
                localSignalsSection
                actions
            }
            .padding(26)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: NSColor(red: 0.055, green: 0.06, blue: 0.07, alpha: 1)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Voice Contro1 信任与诊断")
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(accent.opacity(0.14))
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: 54, height: 54)

            VStack(alignment: .leading, spacing: 3) {
                Text("声音救场，边界透明")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text("Voice Contro1 \(versionLabel)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
            }
        }
    }

    private var privacySection: some View {
        trustCard(title: "隐私承诺", symbol: "lock.fill") {
            VStack(spacing: 10) {
                trustRow("音频只在本机实时处理", detail: "不保存、不上传声音内容")
                trustRow("偏好只保存在本机", detail: "音量、静音、收藏与分设备设置")
                trustRow("设备电量只读系统状态", detail: "仅匹配当前蓝牙输出，不保存其他设备列表")
                trustRow("没有自动遥测", detail: "本机计数仅在你复制诊断时导出")
            }
        }
    }

    private var healthSection: some View {
        trustCard(title: "当前健康", symbol: "waveform.path.ecg") {
            VStack(spacing: 9) {
                valueRow("系统音频权限", value: permissionLabel)
                valueRow("当前输出", value: model.outputDeviceStatusLabel)
                if let batteryDetail = model.outputDeviceBattery?.detailLabel,
                   batteryDetail != model.outputDeviceBattery?.compactLabel {
                    valueRow("设备电量", value: batteryDetail)
                }
                valueRow("独立控制", value: "\(model.activeChannelCount) 路")
                valueRow(
                    "首次成功",
                    value: model.productExperience.hasCompletedFirstSuccess
                        ? "已完成"
                        : "待完成"
                )
                valueRow("更新方式", value: "当前为手动更新")
            }
        }
    }

    private var localSignalsSection: some View {
        let signals = model.productExperience
        return trustCard(title: "本机试用信号", symbol: "chart.bar.xaxis") {
            VStack(spacing: 9) {
                valueRow("独立控制启动", value: "\(signals.independentControlStartCount)")
                valueRow("音量调节", value: "\(signals.volumeAdjustmentCount)")
                valueRow("静音切换", value: "\(signals.muteToggleCount)")
                valueRow("Solo 会话", value: "\(signals.soloSessionCount)")
                valueRow("原声恢复", value: "\(signals.recoveryCount)")
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button("打开权限设置") {
                    model.openAudioCaptureSettings()
                }
                .buttonStyle(.bordered)

                Button("复制诊断") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(
                        model.diagnosticsReport(),
                        forType: .string
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
            }

            Text("诊断不含音频内容或用户文件，但会列出可见应用名称、Bundle ID 与本机聚合计数；只有点击“复制诊断”后才会进入剪贴板。")
                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.40))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func trustCard<Content: View>(
        title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.82))
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.045))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func trustRow(_ title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                Text(detail)
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.42))
            }
            Spacer()
        }
    }

    private func valueRow(_ title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .foregroundStyle(.white.opacity(0.48))
            Spacer()
            Text(value)
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.system(size: 10.5, weight: .medium, design: .rounded))
    }

    private var versionLabel: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    private var permissionLabel: String {
        switch model.audioCaptureAccessState {
        case .unknown: "尚未请求"
        case .requesting: "正在请求"
        case .available: "已允许"
        case .needsReview: "需要检查"
        }
    }
}
