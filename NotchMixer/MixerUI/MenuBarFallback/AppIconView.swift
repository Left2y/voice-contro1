import AppKit
import SwiftUI

struct AppIconView: View {
    let channel: AppChannelSnapshot
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let icon = applicationIcon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(.quaternary)
                    .overlay {
                        Text(channel.displayName.prefix(1).uppercased())
                            .font(.caption.weight(.semibold))
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var applicationIcon: NSImage? {
        guard
            let bundleID = channel.bundleID,
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
