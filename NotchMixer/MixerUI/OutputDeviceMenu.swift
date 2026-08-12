import AppKit
import SwiftUI

/// A stable subtree for the native output-device menu.
///
/// Active channels publish meter and health updates while the menu is open.
/// Keeping this view equatable prevents those unrelated updates from
/// rebuilding the tracked NSMenu between mouse-down and item selection.
struct OutputDeviceMenu: View, @MainActor Equatable {
    static let controlSize = CGSize(width: 190, height: 28)
    static var minimumHitHeight: CGFloat { controlSize.height }

    let devices: [HALAudioOutputDevice.Snapshot]
    let currentUID: String?
    let currentName: String
    let currentKind: HALAudioOutputDevice.Kind
    let currentSupport: HALAudioOutputDevice.IndependentControlSupport
    let onSelect: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.devices == rhs.devices
            && lhs.currentUID == rhs.currentUID
            && lhs.currentName == rhs.currentName
            && lhs.currentKind == rhs.currentKind
            && lhs.currentSupport == rhs.currentSupport
    }

    var body: some View {
        OutputDevicePopUpButton(
            devices: devices,
            currentUID: currentUID,
            currentName: currentName,
            currentKind: currentKind,
            currentSupport: currentSupport,
            onSelect: onSelect
        )
        // The NSViewRepresentable is the NSPopUpButton itself. Its complete
        // visible frame is therefore also AppKit's real tracking rectangle;
        // there is no SwiftUI overlay or undersized hidden button to miss.
        .frame(
            width: Self.controlSize.width,
            height: Self.controlSize.height
        )
        .help("选择系统输出设备")
    }
}

@MainActor
private struct OutputDevicePopUpButton: NSViewRepresentable {
    let devices: [HALAudioOutputDevice.Snapshot]
    let currentUID: String?
    let currentName: String
    let currentKind: HALAudioOutputDevice.Kind
    let currentSupport: HALAudioOutputDevice.IndependentControlSupport
    let onSelect: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(
            frame: NSRect(
                origin: .zero,
                size: OutputDeviceMenu.controlSize
            ),
            pullsDown: false
        )
        button.target = context.coordinator
        button.action = #selector(Coordinator.selectDevice(_:))
        button.isBordered = false
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11, weight: .semibold)
        button.alignment = .left
        button.imagePosition = .imageLeading
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = NSColor.white.withAlphaComponent(0.68)
        button.refusesFirstResponder = true
        button.setAccessibilityIdentifier(
            "notch-mixer.output-device-menu"
        )
        context.coordinator.apply(
            devices: devices,
            currentUID: currentUID,
            currentName: currentName,
            currentKind: currentKind,
            currentSupport: currentSupport,
            to: button
        )
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.onSelect = onSelect
        context.coordinator.apply(
            devices: devices,
            currentUID: currentUID,
            currentName: currentName,
            currentKind: currentKind,
            currentSupport: currentSupport,
            to: button
        )
    }

    @MainActor
    final class Coordinator: NSObject {
        struct Configuration: Equatable {
            let devices: [HALAudioOutputDevice.Snapshot]
            let currentUID: String?
            let currentName: String
            let currentKind: HALAudioOutputDevice.Kind
            let currentSupport: HALAudioOutputDevice.IndependentControlSupport
        }

        var onSelect: (String) -> Void
        private var configuration: Configuration?

        init(onSelect: @escaping (String) -> Void) {
            self.onSelect = onSelect
        }

        func apply(
            devices: [HALAudioOutputDevice.Snapshot],
            currentUID: String?,
            currentName: String,
            currentKind: HALAudioOutputDevice.Kind,
            currentSupport: HALAudioOutputDevice.IndependentControlSupport,
            to button: NSPopUpButton
        ) {
            let next = Configuration(
                devices: devices,
                currentUID: currentUID,
                currentName: currentName,
                currentKind: currentKind,
                currentSupport: currentSupport
            )
            guard next != configuration else { return }
            configuration = next

            button.removeAllItems()
            let containsCurrentDevice = devices.contains {
                $0.uid == currentUID
            }
            if !containsCurrentDevice {
                addItem(
                    name: currentName,
                    uid: currentUID,
                    kind: currentKind,
                    support: currentSupport,
                    to: button
                )
            }
            for device in devices {
                addItem(
                    name: device.name,
                    uid: device.uid,
                    kind: device.kind,
                    support: device.independentControlSupport,
                    to: button
                )
            }

            if let currentUID,
               let index = button.itemArray.firstIndex(where: {
                   ($0.representedObject as? String) == currentUID
               }) {
                button.selectItem(at: index)
            } else if !button.itemArray.isEmpty {
                button.selectItem(at: 0)
            }
            button.setAccessibilityLabel(
                "选择播放设备，当前为 \(currentName)"
            )
            if let reason = currentSupport.reason {
                button.setAccessibilityValue("仅系统原声。\(reason)")
            } else {
                button.setAccessibilityValue("支持分应用音量")
            }
            button.toolTip = "选择系统输出设备"
        }

        @objc
        func selectDevice(_ sender: NSPopUpButton) {
            guard let uid = sender.selectedItem?.representedObject
                as? String else {
                return
            }
            onSelect(uid)
        }

        private func addItem(
            name: String,
            uid: String?,
            kind: HALAudioOutputDevice.Kind,
            support: HALAudioOutputDevice.IndependentControlSupport = .supported,
            to button: NSPopUpButton
        ) {
            let title = support.isSupported ? name : "\(name) · 仅原声"
            button.addItem(withTitle: title)
            guard let item = button.lastItem else { return }
            item.representedObject = uid
            item.toolTip = support.reason
            item.image = NSImage(
                systemSymbolName: kind.systemImageName,
                accessibilityDescription: nil
            )
            item.image?.isTemplate = true
        }
    }
}

/// Non-blocking recovery feedback shared by the notch and status-bar
/// surfaces. Device warnings must stay inside the visible opaque content and
/// must never replace or overlay native sliders and menus.
struct MixerIssueBanner: View {
    let issue: MixerSurfaceIssue
    let onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: issue.systemImageName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(issue.title)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.88))
                Text(issue.message)
                    .font(.system(size: 8.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.52))
                    .lineLimit(2)
            }

            Spacer(minLength: 6)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.42))
                .accessibilityLabel("关闭提示")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(tint.opacity(0.18), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        switch issue.kind {
        case .discovery, .outputDeviceSwitch:
            .orange
        case .outputCompatibility:
            Color(red: 0.35, green: 0.86, blue: 0.72)
        }
    }
}
