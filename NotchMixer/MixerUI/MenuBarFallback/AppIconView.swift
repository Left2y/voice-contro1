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
        guard let bundleID = channel.bundleID else { return nil }
        return AppIconCache.shared.icon(for: bundleID)
    }
}

/// App icons are immutable for the lifetime of this process. Resolving and
/// decoding them from disk inside `View.body` used to contend with the island
/// spring on the main thread whenever expanded content was mounted.
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()

    private let images = NSCache<NSString, NSImage>()

    func prewarm(_ channels: [AppChannelSnapshot]) {
        for bundleID in channels.compactMap(\.bundleID) {
            _ = icon(for: bundleID)
        }
    }

    func icon(for bundleID: String) -> NSImage? {
        let key = bundleID as NSString
        if let cached = images.object(forKey: key) {
            return cached
        }
        guard let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: bundleID
        ) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        images.setObject(icon, forKey: key)
        return icon
    }
}
