import AppKit
import QuartzCore

enum NotchIslandMotionPolicy {
    enum TransitionKind: Sendable {
        case expand, peek, collapse, tabMorph
    }

    static let duration: TimeInterval = 0.24
    static let timingControlPoints: (Float, Float, Float, Float) = (0.16, 1.0, 0.30, 1.0)

    static func controlPoints(for kind: TransitionKind) -> (Float, Float, Float, Float) {
        switch kind {
        case .expand: timingControlPoints
        case .peek: (0.20, 0.96, 0.26, 1.0)
        case .collapse: (0.22, 1.0, 0.32, 1.0)
        case .tabMorph: (0.18, 0.96, 0.26, 1.0)
        }
    }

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
        timingFunction(for: .expand)
    }

    static func timingFunction(for kind: TransitionKind) -> CAMediaTimingFunction {
        let p = controlPoints(for: kind)
        return CAMediaTimingFunction(controlPoints: p.0, p.1, p.2, p.3)
    }

    /// Evaluates the cubic Bezier Y value for normalized progress `t` in `[0, 1]`.
    static func evaluate(progress: Double, kind: TransitionKind) -> CGFloat {
        let clamped = min(max(progress, 0), 1)
        guard clamped > 0 else { return 0 }
        guard clamped < 1 else { return 1 }

        let p = controlPoints(for: kind)
        let x1 = Double(p.0), y1 = Double(p.1), x2 = Double(p.2), y2 = Double(p.3)

        func sampleX(_ s: Double) -> Double {
            let u = 1 - s
            return 3 * u * u * s * x1 + 3 * u * s * s * x2 + s * s * s
        }
        func sampleY(_ s: Double) -> Double {
            let u = 1 - s
            return 3 * u * u * s * y1 + 3 * u * s * s * y2 + s * s * s
        }
        func sampleDX(_ s: Double) -> Double {
            let u = 1 - s
            return 3 * u * u * x1 + 6 * u * s * (x2 - x1) + 3 * s * s * (1 - x2)
        }

        var s = clamped
        for _ in 0..<5 {
            let err = sampleX(s) - clamped
            if abs(err) < 1e-5 { return CGFloat(sampleY(s)) }
            let dx = sampleDX(s)
            if abs(dx) < 1e-6 { break }
            s = min(max(s - err / dx, 0), 1)
        }

        var lo = 0.0, hi = 1.0
        s = clamped
        for _ in 0..<12 {
            let x = sampleX(s)
            if abs(x - clamped) < 1e-5 { break }
            if x < clamped { lo = s } else { hi = s }
            s = (lo + hi) * 0.5
        }
        return CGFloat(min(max(sampleY(s), 0), 1))
    }
}

/// Drives 60–120 Hz synchronized size transitions across paired AppKit windows
/// (`chromeWindow` + `contentWindow`) inside one atomic `CATransaction` per VSync.
@MainActor
final class DualWindowFrameAnimator: NSObject {
    private var displayLink: CADisplayLink?
    private var fallbackTimer: Timer?
    private var startSize = CGSize.zero
    private var targetSize = CGSize.zero
    private var duration: TimeInterval = NotchIslandMotionPolicy.duration
    private var kind: NotchIslandMotionPolicy.TransitionKind = .expand
    private var startedAt: CFTimeInterval?
    private var onStep: ((CGSize) -> Void)?
    private var completion: ((Bool) -> Void)?
    private(set) var isAnimating = false

    func start(
        hostWindow: NSWindow,
        from initialSize: CGSize,
        to destinationSize: CGSize,
        duration: TimeInterval = NotchIslandMotionPolicy.duration,
        kind: NotchIslandMotionPolicy.TransitionKind,
        onStep: @escaping (CGSize) -> Void,
        completion: ((Bool) -> Void)?
    ) {
        cancel(notifyIncomplete: true)

        self.startSize = initialSize
        self.targetSize = destinationSize
        self.duration = max(duration, 0.001)
        self.kind = kind
        self.startedAt = nil
        self.onStep = onStep
        self.completion = completion
        self.isAnimating = true

        onStep(initialSize)

        let link = hostWindow.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.displayLink = link

        let guardTimer = Timer(
            timeInterval: self.duration + 0.12,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.finishIfNeeded()
            }
        }
        RunLoop.main.add(guardTimer, forMode: .common)
        self.fallbackTimer = guardTimer
    }

    func cancel(notifyIncomplete: Bool = true) {
        let pendingCompletion = completion
        let wasActive = isAnimating
        tearDownDrivers()
        if notifyIncomplete, wasActive {
            pendingCompletion?(false)
        }
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        guard let startedAt else {
            // Anchor after the initial frame-0 layout/warmup so heavy setup cannot
            // cause VSync tick #1 to jump straight to 100%.
            self.startedAt = now
            return
        }
        advance(at: now, startedAt: startedAt)
    }

    private func finishIfNeeded() {
        guard isAnimating else { return }
        let anchor = startedAt ?? (CACurrentMediaTime() - duration)
        advance(at: anchor + duration, startedAt: anchor)
    }

    private func advance(at now: CFTimeInterval, startedAt: CFTimeInterval) {
        guard isAnimating else { return }
        let raw = min(max((now - startedAt) / duration, 0), 1)
        if raw >= 1 {
            let finalStep = onStep
            let done = completion
            let finalSize = targetSize
            tearDownDrivers()
            finalStep?(finalSize)
            done?(true)
            return
        }

        let eased = NotchIslandMotionPolicy.evaluate(progress: raw, kind: kind)
        let stepSize = CGSize(
            width: startSize.width + (targetSize.width - startSize.width) * eased,
            height: startSize.height + (targetSize.height - startSize.height) * eased
        )

        onStep?(stepSize)
    }

    private func tearDownDrivers() {
        displayLink?.invalidate()
        displayLink = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        startedAt = nil
        onStep = nil
        completion = nil
        isAnimating = false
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
