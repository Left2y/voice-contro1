import AppKit
import SwiftUI

final class NotchIslandHostingView: NSHostingView<NotchIslandView> {
    private let presentation: NotchIslandPresentation

    init(rootView: NotchIslandView, presentation: NotchIslandPresentation) {
        self.presentation = presentation
        super.init(rootView: rootView)
    }

    @MainActor required dynamic init(rootView: NotchIslandView) {
        fatalError("Use init(rootView:presentation:)")
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let size = presentation.visibleSize
        let y = isFlipped ? bounds.minY : bounds.maxY - size.height
        let activeRect = NSRect(
            x: bounds.midX - size.width / 2,
            y: y,
            width: size.width,
            height: size.height
        )
        let localPoint = CGPoint(
            x: point.x - activeRect.minX,
            y: isFlipped ? point.y - activeRect.minY : activeRect.maxY - point.y
        )
        return NotchIslandHitRegion.contains(localPoint, size: size) ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
