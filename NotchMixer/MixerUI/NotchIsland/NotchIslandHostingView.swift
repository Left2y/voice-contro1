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
        let interactiveRect = NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.maxY - size.height,
            width: size.width,
            height: size.height
        )
        return interactiveRect.contains(point) ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
