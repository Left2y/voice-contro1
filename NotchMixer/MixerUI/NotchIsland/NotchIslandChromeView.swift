import AppKit
import SwiftUI

/// A purely visual island silhouette that always fills its chrome window.
///
/// The chrome window permanently ignores mouse events. Native controls live in
/// a separate opaque window placed wholly inside this shape, so this view never
/// participates in slider or menu hit testing. The AppKit window frames are
/// the only geometry animation; redrawing from the current bounds keeps every
/// rendered frame centred on the physical notch.
@MainActor
class NotchIslandChromeNSView: NSView {
    private var previousBounds = CGRect.null
    private var renderedPath = CGPath(rect: .zero, transform: nil)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        guard bounds != previousBounds else { return }
        previousBounds = bounds
        let localBounds = CGRect(origin: .zero, size: bounds.size)
        renderedPath = NotchIslandShape()
            .path(in: localBounds)
            .cgPath
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let localBounds = CGRect(origin: .zero, size: bounds.size)
        renderedPath = NotchIslandShape()
            .path(in: localBounds)
            .cgPath

        // Clear the complete backing store before drawing the silhouette. The
        // window itself ignores input, but real transparency is still required
        // so its outer rectangle never obscures the application underneath.
        context.saveGState()
        context.setBlendMode(.copy)
        context.setFillColor(NSColor.clear.cgColor)
        context.fill(localBounds)
        context.restoreGState()

        context.addPath(renderedPath)
        context.setFillColor(NSColor.black.cgColor)
        context.fillPath()
    }

    var renderedPathBounds: CGRect {
        renderedPath.boundingBoxOfPath
    }
}
