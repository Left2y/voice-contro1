import AppKit
import QuartzCore

enum NotchIslandMotionPolicy {
    static let duration: TimeInterval = 0.24
    static let timingControlPoints:
        (Float, Float, Float, Float) = (0.22, 0.78, 0.24, 1)

    static func shouldAnimate(
        requested: Bool,
        contentWindowVisible: Bool,
        chromeWindowVisible: Bool,
        reduceMotion: Bool
    ) -> Bool {
        requested
            && contentWindowVisible
            && chromeWindowVisible
            && !reduceMotion
    }

    static var timingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(
            controlPoints: timingControlPoints.0,
            timingControlPoints.1,
            timingControlPoints.2,
            timingControlPoints.3
        )
    }

    /// Evaluates the same cubic curve used by the previous AppKit implicit
    /// animation. A display-linked frame driver needs the curve as a numeric
    /// progress value so both companion windows receive the exact same frame
    /// on every refresh.
    static func easedProgress(_ linearProgress: CGFloat) -> CGFloat {
        let progress = min(max(linearProgress, 0), 1)
        guard progress > 0, progress < 1 else { return progress }

        let x1 = CGFloat(timingControlPoints.0)
        let y1 = CGFloat(timingControlPoints.1)
        let x2 = CGFloat(timingControlPoints.2)
        let y2 = CGFloat(timingControlPoints.3)
        var lower: CGFloat = 0
        var upper: CGFloat = 1
        var parameter = progress

        // Solving x(t) by bisection is deterministic and more than precise
        // enough for a sub-quarter-second window transition.
        for _ in 0..<14 {
            let x = cubicCoordinate(
                parameter,
                firstControl: x1,
                secondControl: x2
            )
            if x < progress {
                lower = parameter
            } else {
                upper = parameter
            }
            parameter = (lower + upper) / 2
        }

        return cubicCoordinate(
            parameter,
            firstControl: y1,
            secondControl: y2
        )
    }

    private static func cubicCoordinate(
        _ parameter: CGFloat,
        firstControl: CGFloat,
        secondControl: CGFloat
    ) -> CGFloat {
        let inverse = 1 - parameter
        return 3 * inverse * inverse * parameter * firstControl
            + 3 * inverse * parameter * parameter * secondControl
            + parameter * parameter * parameter
    }
}

enum NotchIslandMotionGeometry {
    /// Interpolates size while preserving the interpolated top edge and centre.
    /// `NotchIslandWindowPlacement.frame` then applies the same integer/half-
    /// point alignment used by every stable mode, preventing a transition
    /// frame from wandering by half a point.
    static func chromeFrame(
        from start: CGRect,
        to target: CGRect,
        progress: CGFloat
    ) -> CGRect {
        let amount = min(max(progress, 0), 1)
        let center = interpolate(
            start.midX,
            target.midX,
            amount
        )
        let top = interpolate(
            start.maxY,
            target.maxY,
            amount
        )
        let size = CGSize(
            width: interpolate(
                start.width,
                target.width,
                amount
            ),
            height: interpolate(
                start.height,
                target.height,
                amount
            )
        )
        return NotchIslandWindowPlacement.frame(
            notchCenterX: center,
            screenTop: top,
            windowSize: size
        )
    }

    private static func interpolate(
        _ start: CGFloat,
        _ target: CGFloat,
        _ progress: CGFloat
    ) -> CGFloat {
        start + (target - start) * progress
    }
}

/// Drives the visual and input windows from one display-synchronised progress
/// value. `NSWindow.animator()` gives each window its own compositor resize;
/// recordings showed the opaque input window reaching its target height while
/// the shell was still halfway open. Explicit per-refresh frames keep the
/// input rectangle inside the shell for the complete transition and retain
/// AppKit windows as the sole geometry source.
@MainActor
final class NotchIslandFrameAnimator: NSObject {
    typealias Completion = @MainActor @Sendable (Bool) -> Void

    private weak var chromeWindow: NSWindow?
    private weak var contentWindow: NSWindow?
    private var displayLink: CADisplayLink?
    private var startFrame = CGRect.zero
    private var targetFrame = CGRect.zero
    private var startTimestamp: CFTimeInterval = 0
    private var duration: TimeInterval = 0
    private var completion: Completion?

    private(set) var isAnimating = false

    func animate(
        chromeWindow: NSWindow,
        contentWindow: NSWindow,
        to targetFrame: CGRect,
        duration: TimeInterval,
        completion: Completion? = nil
    ) {
        cancel()

        self.chromeWindow = chromeWindow
        self.contentWindow = contentWindow
        startFrame = chromeWindow.frame
        self.targetFrame = targetFrame
        self.duration = max(duration, 0)
        self.completion = completion

        guard startFrame != targetFrame, self.duration > 0 else {
            apply(chromeFrame: targetFrame)
            finish(completed: true)
            return
        }

        startTimestamp = CACurrentMediaTime()
        let displayLink = chromeWindow.displayLink(
            target: self,
            selector: #selector(displayLinkDidFire(_:))
        )
        self.displayLink = displayLink
        isAnimating = true
        displayLink.add(to: .main, forMode: .common)
    }

    func cancel() {
        guard isAnimating || completion != nil else { return }
        finish(completed: false)
    }

    @objc private func displayLinkDidFire(_ displayLink: CADisplayLink) {
        let sampleTime = max(
            displayLink.targetTimestamp,
            CACurrentMediaTime()
        )
        let linearProgress = CGFloat(
            min(max((sampleTime - startTimestamp) / duration, 0), 1)
        )
        let easedProgress = NotchIslandMotionPolicy.easedProgress(
            linearProgress
        )
        let frame = NotchIslandMotionGeometry.chromeFrame(
            from: startFrame,
            to: targetFrame,
            progress: easedProgress
        )
        apply(chromeFrame: frame)

        if linearProgress >= 1 {
            // Apply the exact target after the quantised intermediate frames.
            apply(chromeFrame: targetFrame)
            finish(completed: true)
        }
    }

    private func apply(chromeFrame: CGRect) {
        guard let chromeWindow, let contentWindow else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            chromeWindow.setFrame(chromeFrame, display: true)
            contentWindow.setFrame(
                NotchIslandWindowPlacement.contentFrame(
                    inside: chromeWindow.frame
                ),
                display: true
            )
        }
    }

    private func finish(completed: Bool) {
        displayLink?.invalidate()
        displayLink = nil
        isAnimating = false
        chromeWindow = nil
        contentWindow = nil
        let completion = self.completion
        self.completion = nil
        completion?(completed)
    }
}

enum MixerSurfaceTransitionPhase: Equatable {
    case stable(NotchIslandPresentation.Mode)
    case transitioning(
        from: NotchIslandPresentation.Mode,
        to: NotchIslandPresentation.Mode,
        revision: UInt64
    )

    var targetMode: NotchIslandPresentation.Mode {
        switch self {
        case let .stable(mode):
            mode
        case let .transitioning(_, mode, _):
            mode
        }
    }

    var isTransitioning: Bool {
        if case .transitioning = self {
            return true
        }
        return false
    }
}

/// Serialises visual mode changes without taking ownership of input.
///
/// A stale completion from a quickly interrupted hover animation cannot mark a
/// newer click-to-expand transition as complete. The controller keeps the
/// AppKit frame animation as the only geometry source and uses this object only
/// to gate cosmetic meter publications and performance intervals.
@MainActor
final class MixerSurfaceTransitionCoordinator {
    struct Transition: Equatable {
        let from: NotchIslandPresentation.Mode
        let to: NotchIslandPresentation.Mode
        let revision: UInt64
    }

    private(set) var phase:
        MixerSurfaceTransitionPhase = .stable(.compact)
    private(set) var startedTransitionCount: UInt64 = 0
    private var revision: UInt64 = 0

    @discardableResult
    func begin(
        to targetMode: NotchIslandPresentation.Mode
    ) -> Transition? {
        if case let .stable(currentMode) = phase,
           currentMode == targetMode {
            return nil
        }
        if case let .transitioning(_, currentTarget, _) = phase,
           currentTarget == targetMode {
            return nil
        }

        let sourceMode = phase.targetMode
        revision &+= 1
        startedTransitionCount &+= 1
        let transition = Transition(
            from: sourceMode,
            to: targetMode,
            revision: revision
        )
        phase = .transitioning(
            from: sourceMode,
            to: targetMode,
            revision: revision
        )
        return transition
    }

    @discardableResult
    func complete(
        _ transition: Transition
    ) -> Bool {
        guard case let .transitioning(_, targetMode, activeRevision)
            = phase,
              activeRevision == transition.revision,
              targetMode == transition.to else {
            return false
        }
        phase = .stable(targetMode)
        return true
    }

    func settle(
        at mode: NotchIslandPresentation.Mode
    ) {
        revision &+= 1
        phase = .stable(mode)
    }
}
