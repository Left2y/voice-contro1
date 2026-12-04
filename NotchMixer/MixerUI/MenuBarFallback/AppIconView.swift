import AppKit
import SwiftUI

struct AppIconView: View {
    let channel: AppChannelSnapshot
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let bundleID = channel.bundleID, let icon = AppIconCache.shared.icon(for: bundleID) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(.quaternary)
                    .overlay {
                        Text(channel.displayName.prefix(1).uppercased()).font(.caption.weight(.semibold))
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// App icons are immutable for the lifetime of this process.
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private let images = NSCache<NSString, NSImage>()
    private var missingBundleIDs: Set<String> = []

    func prewarm(_ channels: [AppChannelSnapshot]) {
        for bundleID in channels.compactMap(\.bundleID) { _ = icon(for: bundleID) }
    }

    func icon(for bundleID: String) -> NSImage? {
        let key = bundleID as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard !missingBundleIDs.contains(bundleID) else { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            missingBundleIDs.insert(bundleID)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        images.setObject(icon, forKey: key)
        return icon
    }
}
