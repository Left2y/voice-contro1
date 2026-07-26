import AppKit
import SwiftUI

final class NotchIslandHostingView: NSHostingView<NotchIslandView> {
    @MainActor required dynamic init(rootView: NotchIslandView) {
        super.init(rootView: rootView)
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let size = bounds.size
        let localPoint = CGPoint(
            x: point.x - bounds.minX,
            y: isFlipped ? point.y - bounds.minY : bounds.maxY - point.y
        )
        return NotchIslandHitRegion.contains(localPoint, size: size) ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
