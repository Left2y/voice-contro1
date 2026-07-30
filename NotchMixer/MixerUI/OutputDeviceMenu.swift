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
    let onSelect: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.devices == rhs.devices
            && lhs.currentUID == rhs.currentUID
            && lhs.currentName == rhs.currentName
            && lhs.currentKind == rhs.currentKind
    }

    var body: some View {
        OutputDevicePopUpButton(
            devices: devices,
            currentUID: currentUID,
            currentName: currentName,
            currentKind: currentKind,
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
            to button: NSPopUpButton
        ) {
            let next = Configuration(
                devices: devices,
                currentUID: currentUID,
                currentName: currentName,
                currentKind: currentKind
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
                    to: button
                )
            }
            for device in devices {
                addItem(
                    name: device.name,
                    uid: device.uid,
                    kind: device.kind,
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
            to button: NSPopUpButton
        ) {
            button.addItem(withTitle: name)
            guard let item = button.lastItem else { return }
            item.representedObject = uid
            item.image = NSImage(
                systemSymbolName: kind.systemImageName,
                accessibilityDescription: nil
            )
            item.image?.isTemplate = true
        }
    }
}
