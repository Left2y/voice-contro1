import AppKit
import SwiftUI

final class NotchIslandHostingView: NSHostingView<NotchIslandView> {
    private let presentation: NotchIslandPresentation

    @MainActor init(
        rootView: NotchIslandView,
        presentation: NotchIslandPresentation
    ) {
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
        let surfaceMinY = isFlipped ? bounds.minY : bounds.maxY - size.height
        let interactiveRect = NSRect(
            x: bounds.midX - size.width / 2,
            y: surfaceMinY,
            width: size.width,
            height: size.height
        )
        guard interactiveRect.contains(point) else { return nil }

        let topLeftPoint = CGPoint(
            x: point.x - interactiveRect.minX,
            y: isFlipped
                ? point.y - interactiveRect.minY
                : interactiveRect.maxY - point.y
        )
        guard NotchIslandHitRegion.contains(topLeftPoint, size: size) else {
            return nil
        }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
