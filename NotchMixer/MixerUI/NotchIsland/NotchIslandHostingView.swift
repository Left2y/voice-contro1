import AppKit
import SwiftUI

final class NotchIslandHostingView: NSHostingView<NotchIslandView> {
    @MainActor init(
        rootView: NotchIslandView,
        presentation _: NotchIslandPresentation
    ) {
        super.init(rootView: rootView)
        // The AppKit controller is the sole owner of both companion-window
        // frames. Without this, NSHostingView publishes each SwiftUI mode's
        // intrinsic height back into the borderless content window before the
        // chrome transition starts, producing a one-frame black rectangle on
        // hover. Keep SwiftUI constrained to the frame AppKit gives it.
        sizingOptions = []
        // This hosting view fills a separate opaque content window whose frame
        // is positioned wholly inside the AppKit-drawn island silhouette. The
        // native Slider/Menu subtree therefore never depends on transparent
        // per-pixel WindowServer routing.
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.isOpaque = false
    }

    @MainActor required dynamic init(rootView: NotchIslandView) {
        fatalError("Use init(rootView:presentation:)")
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(point) else { return nil }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
