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
