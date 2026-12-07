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

    /// Angular frequency `omega` (rad/s) for a critically-damped Apple Fluid spring.
    static func springOmega(for kind: TransitionKind, duration: TimeInterval = duration) -> Double {
        let safeDuration = max(duration, 0.05)
        switch kind {
        case .expand, .tabMorph:
            return 8.8 / safeDuration
        case .peek:
            return 9.2 / safeDuration
        case .collapse:
            return 9.6 / safeDuration
        }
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

/// Exact closed-form 1D critically-damped harmonic spring (`zeta = 1`).
enum CriticallyDampedSpring {
    struct State: Equatable, Sendable {
        var value: CGFloat
        var velocity: CGFloat
    }

    static func step(
        current: CGFloat,
        target: CGFloat,
        velocity: CGFloat,
        omega: Double,
        dt: TimeInterval
    ) -> State {
        guard current.isFinite, target.isFinite, velocity.isFinite, omega.isFinite, omega > 0 else {
            return State(value: target.isFinite ? target : 0, velocity: 0)
        }
        let clampedDt = max(dt, 0)
        guard clampedDt > 0 else {
            return State(value: current, velocity: velocity)
        }
        let y0 = Double(current - target)
        let v0 = Double(velocity)
        let c = v0 + omega * y0
        let decay = exp(-omega * clampedDt)
        let nextY = (y0 + c * clampedDt) * decay
        let nextV = (v0 - omega * c * clampedDt) * decay
        return State(
            value: target + CGFloat(nextY),
            velocity: CGFloat(nextV)
        )
    }
}

/// Drives 60–120 Hz synchronized size transitions across paired AppKit windows
/// (`chromeWindow` + `contentWindow`) using a velocity-preserving critically-damped spring.
@MainActor
final class DualWindowFrameAnimator: NSObject {
    private var displayLink: CADisplayLink?
    private var fallbackTimer: Timer?
    private var currentSize = CGSize.zero
    private var targetSize = CGSize.zero
    private(set) var currentVelocity = CGSize.zero
    private var omega: Double = NotchIslandMotionPolicy.springOmega(for: .expand)
    private var maxDuration: TimeInterval = NotchIslandMotionPolicy.duration + 0.08
    private var startedAt: CFTimeInterval = 0
    private var lastStepTimestamp: CFTimeInterval = 0
    private var hasProcessedDisplayTick = false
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
        let previousSize = currentSize
        let previousVelocity = currentVelocity
        let wasAnimating = isAnimating

        cancel(notifyIncomplete: true)

        let safeInitial = CGSize(
            width: initialSize.width.isFinite ? initialSize.width : destinationSize.width,
            height: initialSize.height.isFinite ? initialSize.height : destinationSize.height
        )
        let safeTarget = CGSize(
            width: destinationSize.width.isFinite ? destinationSize.width : safeInitial.width,
            height: destinationSize.height.isFinite ? destinationSize.height : safeInitial.height
        )

        let canPreserveMomentum = wasAnimating
            && hypot(safeInitial.width - previousSize.width, safeInitial.height - previousSize.height) <= 4.0
        let springStartSize = canPreserveMomentum ? previousSize : safeInitial
        let inheritedVelocity = canPreserveMomentum ? previousVelocity : .zero

        let dist = hypot(safeTarget.width - springStartSize.width, safeTarget.height - springStartSize.height)
        let speed = hypot(inheritedVelocity.width, inheritedVelocity.height)
        if dist <= 0.1 && speed <= 6.0 {
            currentSize = safeTarget
            targetSize = safeTarget
            currentVelocity = .zero
            onStep(safeTarget)
            completion?(true)
            return
        }

        let resolvedDuration = max(duration, 0.05)
        self.currentSize = springStartSize
        self.targetSize = safeTarget
        self.currentVelocity = inheritedVelocity
        self.omega = NotchIslandMotionPolicy.springOmega(for: kind, duration: resolvedDuration)
        self.maxDuration = resolvedDuration + 0.08
        let now = CACurrentMediaTime()
        self.startedAt = now
        self.lastStepTimestamp = now
        self.hasProcessedDisplayTick = false
        self.onStep = onStep
        self.completion = completion
        self.isAnimating = true

        if !canPreserveMomentum {
            onStep(springStartSize)
        }

        let link = hostWindow.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.displayLink = link

        let guardTimer = Timer(
            timeInterval: self.maxDuration,
            repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated {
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
        guard isAnimating else { return }
        let now = CACurrentMediaTime()
        let sampleTime = link.targetTimestamp > now ? link.targetTimestamp : now
        let rawDt = sampleTime - lastStepTimestamp
        let dt: TimeInterval
        if !hasProcessedDisplayTick {
            // Advance immediately on VSync #1 while clamping first-step dt so initial
            // SwiftUI subtree creation cannot jump straight to 100%.
            dt = min(max(rawDt, 1.0 / 120.0), 1.0 / 30.0)
            hasProcessedDisplayTick = true
        } else {
            dt = min(max(rawDt, 1.0 / 240.0), 1.0 / 20.0)
        }
        lastStepTimestamp = max(lastStepTimestamp, sampleTime)
        advanceSpring(dt: dt, elapsed: now - startedAt)
    }

    func stepForTesting(dt: TimeInterval) {
        guard isAnimating else { return }
        let clampedDt = min(max(dt, 1.0 / 240.0), 1.0 / 20.0)
        let syntheticElapsed = (lastStepTimestamp - startedAt) + clampedDt
        lastStepTimestamp += clampedDt
        hasProcessedDisplayTick = true
        advanceSpring(dt: clampedDt, elapsed: syntheticElapsed)
    }

    private func finishIfNeeded() {
        guard isAnimating else { return }
        let finalStep = onStep
        let done = completion
        let finalSize = targetSize
        currentSize = finalSize
        tearDownDrivers()
        finalStep?(finalSize)
        done?(true)
    }

    private func advanceSpring(dt: TimeInterval, elapsed: TimeInterval) {
        guard isAnimating else { return }
        let nextW = CriticallyDampedSpring.step(
            current: currentSize.width,
            target: targetSize.width,
            velocity: currentVelocity.width,
            omega: omega,
            dt: dt
        )
        let nextH = CriticallyDampedSpring.step(
            current: currentSize.height,
            target: targetSize.height,
            velocity: currentVelocity.height,
            omega: omega,
            dt: dt
        )
        currentSize = CGSize(width: nextW.value, height: nextH.value)
        currentVelocity = CGSize(width: nextW.velocity, height: nextH.velocity)

        let positionTolerance: CGFloat = 0.25
        let velocityTolerance: CGFloat = 6.0
        let isSettled = abs(targetSize.width - currentSize.width) <= positionTolerance
            && abs(targetSize.height - currentSize.height) <= positionTolerance
            && abs(currentVelocity.width) <= velocityTolerance
            && abs(currentVelocity.height) <= velocityTolerance

        if isSettled || elapsed >= maxDuration {
            let finalStep = onStep
            let done = completion
            let finalSize = targetSize
            currentSize = finalSize
            tearDownDrivers()
            finalStep?(finalSize)
            done?(true)
            return
        }

        onStep?(currentSize)
    }

    private func tearDownDrivers() {
        displayLink?.invalidate()
        displayLink = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        startedAt = 0
        lastStepTimestamp = 0
        hasProcessedDisplayTick = false
        currentVelocity = .zero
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
