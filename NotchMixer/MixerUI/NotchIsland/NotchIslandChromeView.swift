import AppKit
import QuartzCore
import SwiftUI

enum NotchIslandChromeMotion: Equatable {
    case none
    case open
    case close
    case resize

    fileprivate var response: CFTimeInterval {
        switch self {
        case .none:
            0
        case .open:
            0.42
        case .close:
            0.30
        case .resize:
            0.34
        }
    }

    fileprivate var dampingFraction: CGFloat {
        switch self {
        case .none:
            1
        case .open:
            0.82
        case .close:
            0.88
        case .resize:
            0.90
        }
    }
}

/// A compositor-owned island silhouette.
///
/// SwiftUI remains responsible for state and content, but Core Animation
/// interpolates the CGPath on its render server. The main thread therefore
/// performs one path update per state change instead of rebuilding a SwiftUI
/// shape for every ProMotion display tick.
struct NotchIslandChromeView: NSViewRepresentable {
    let surfaceSize: CGSize
    let motion: NotchIslandChromeMotion

    func makeNSView(context: Context) -> NotchIslandChromeNSView {
        let view = NotchIslandChromeNSView()
        view.setSurfaceSize(surfaceSize, motion: .none)
        return view
    }

    func updateNSView(_ nsView: NotchIslandChromeNSView, context: Context) {
        nsView.setSurfaceSize(surfaceSize, motion: motion)
    }
}

@MainActor
final class NotchIslandChromeNSView: NSView {
    private let shapeLayer = CAShapeLayer()
    private var targetSurfaceSize = CGSize.zero
    private var previousBounds = CGRect.null

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.clear.cgColor

        shapeLayer.fillColor = NSColor(
            calibratedWhite: 0,
            alpha: 0.985
        ).cgColor
        shapeLayer.actions = [
            "path": NSNull(),
            "bounds": NSNull(),
            "position": NSNull()
        ]
        layer?.addSublayer(shapeLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        shapeLayer.contentsScale = window?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2
    }

    override func layout() {
        super.layout()
        guard bounds != previousBounds else { return }
        previousBounds = bounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapeLayer.frame = bounds
        shapeLayer.path = path(for: targetSurfaceSize)
        CATransaction.commit()
    }

    func setSurfaceSize(
        _ surfaceSize: CGSize,
        motion: NotchIslandChromeMotion
    ) {
        guard surfaceSize != targetSurfaceSize else { return }
        targetSurfaceSize = surfaceSize
        guard !bounds.isEmpty else { return }

        let destination = path(for: surfaceSize)
        let current = shapeLayer.presentation()?.path ?? shapeLayer.path

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapeLayer.path = destination
        CATransaction.commit()

        guard motion != .none, let current else {
            shapeLayer.removeAnimation(forKey: "islandMorph")
            return
        }

        let angularFrequency = (2 * Double.pi) / motion.response
        let animation = CASpringAnimation(keyPath: "path")
        animation.fromValue = current
        animation.toValue = destination
        animation.mass = 1
        animation.stiffness = angularFrequency * angularFrequency
        animation.damping = 2
            * Double(motion.dampingFraction)
            * angularFrequency
        animation.initialVelocity = 0
        animation.duration = animation.settlingDuration
        animation.isRemovedOnCompletion = true
        shapeLayer.add(animation, forKey: "islandMorph")
    }

    private func path(for surfaceSize: CGSize) -> CGPath {
        let width = min(max(surfaceSize.width, 0), bounds.width)
        let height = min(max(surfaceSize.height, 0), bounds.height)
        let rect = CGRect(
            x: bounds.midX - width / 2,
            y: bounds.minY,
            width: width,
            height: height
        )
        return NotchIslandShape().path(in: rect).cgPath
    }
}
