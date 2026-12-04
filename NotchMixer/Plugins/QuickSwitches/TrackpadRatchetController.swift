import AppKit
import Combine
import Foundation

enum TrackpadHapticPattern: Equatable, Sendable {
    case generic, alignment, levelChange
    var nsPattern: NSHapticFeedbackManager.FeedbackPattern {
        switch self { case .generic: .generic; case .alignment: .alignment; case .levelChange: .levelChange }
    }
}

enum TrackpadRatchetProfile: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case fine, standard, heavy

    private struct Spec {
        let title, badgeLabel: String
        let stepPoints, minTickInterval: Double
        let primaryPattern: TrackpadHapticPattern
        let accentPattern: TrackpadHapticPattern?
        let accentEvery: Int
    }

    private var spec: Spec {
        switch self {
        case .fine: Spec(title: "密齿微棘", badgeLabel: "密齿", stepPoints: 14, minTickInterval: 0.022, primaryPattern: .generic, accentPattern: .alignment, accentEvery: 6)
        case .standard: Spec(title: "标准棘轮", badgeLabel: "标准", stepPoints: 22, minTickInterval: 0.030, primaryPattern: .alignment, accentPattern: .levelChange, accentEvery: 4)
        case .heavy: Spec(title: "重型机械", badgeLabel: "重型", stepPoints: 36, minTickInterval: 0.044, primaryPattern: .levelChange, accentPattern: nil, accentEvery: 0)
        }
    }

    var id: String { rawValue }
    var title: String { spec.title }
    var badgeLabel: String { spec.badgeLabel }
    var stepPoints: Double { spec.stepPoints }
    var minTickInterval: TimeInterval { spec.minTickInterval }
    var primaryPattern: TrackpadHapticPattern { spec.primaryPattern }
    var accentPattern: TrackpadHapticPattern? { spec.accentPattern }
    var accentEvery: Int { spec.accentEvery }
}

enum TrackpadRatchetScope: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case global, appOnly
    var id: String { rawValue }
    var title: String { self == .global ? "全局触控板" : "仅本应用面板" }
    var shortTitle: String { self == .global ? "全局" : "仅面板" }
}

struct TrackpadScrollSample: Equatable, Sendable {
    let deltaX, deltaY: Double
    let hasPreciseDeltas, isTouchPhaseBegan, isTouchPhaseActive, isTouchPhaseEnded, isMomentumActive, isMomentumEnded, isLocalToApp: Bool
    let timestamp: TimeInterval

    init(
        deltaX: Double, deltaY: Double, hasPreciseDeltas: Bool, isTouchPhaseBegan: Bool = false,
        isTouchPhaseActive: Bool = true, isTouchPhaseEnded: Bool = false, isMomentumActive: Bool = false,
        isMomentumEnded: Bool = false, timestamp: TimeInterval, isLocalToApp: Bool
    ) {
        self.deltaX = deltaX; self.deltaY = deltaY; self.hasPreciseDeltas = hasPreciseDeltas
        self.isTouchPhaseBegan = isTouchPhaseBegan; self.isTouchPhaseActive = isTouchPhaseActive
        self.isTouchPhaseEnded = isTouchPhaseEnded; self.isMomentumActive = isMomentumActive
        self.isMomentumEnded = isMomentumEnded; self.timestamp = timestamp; self.isLocalToApp = isLocalToApp
    }

    init(event: NSEvent, isLocalToApp: Bool) {
        let p = event.phase, m = event.momentumPhase
        self.init(
            deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY, hasPreciseDeltas: event.hasPreciseScrollingDeltas,
            isTouchPhaseBegan: p.contains(.began),
            isTouchPhaseActive: p.contains(.began) || p.contains(.changed) || p.contains(.stationary),
            isTouchPhaseEnded: p.contains(.ended) || p.contains(.cancelled),
            isMomentumActive: m.contains(.began) || m.contains(.changed) || m.contains(.stationary),
            isMomentumEnded: m.contains(.ended) || m.contains(.cancelled),
            timestamp: event.timestamp, isLocalToApp: isLocalToApp
        )
    }
}

enum TrackpadScrollAxis: Equatable, Sendable { case vertical, horizontal }

struct TrackpadRatchetEngine: Sendable {
    private(set) var accumulatedDistance: Double = 0
    private(set) var lastAxis: TrackpadScrollAxis?
    private(set) var lastDirectionSign = 0
    private(set) var toothIndex = 0
    private(set) var lastTickTimestamp: TimeInterval = -1
    private(set) var lastEventTimestamp: TimeInterval = -1

    mutating func reset() {
        accumulatedDistance = 0; lastAxis = nil; lastDirectionSign = 0
        toothIndex = 0; lastTickTimestamp = -1; lastEventTimestamp = -1
    }

    mutating func process(_ sample: TrackpadScrollSample, profile: TrackpadRatchetProfile, includeMomentumGlide: Bool) -> TrackpadHapticPattern? {
        guard sample.hasPreciseDeltas else { return nil }
        if sample.isTouchPhaseBegan { accumulatedDistance = 0; lastDirectionSign = 0; toothIndex = 0 }
        if sample.isMomentumEnded || (sample.isTouchPhaseEnded && !sample.isMomentumActive) { accumulatedDistance = 0; return nil }
        if lastEventTimestamp >= 0, sample.timestamp - lastEventTimestamp > 0.25 { accumulatedDistance = 0; lastDirectionSign = 0; toothIndex = 0 }
        lastEventTimestamp = sample.timestamp

        let isMomentum = sample.isMomentumActive && !sample.isTouchPhaseActive
        if isMomentum && !includeMomentumGlide { return nil }

        let axis: TrackpadScrollAxis = abs(sample.deltaY) >= abs(sample.deltaX) ? .vertical : .horizontal
        let signedDelta = axis == .vertical ? sample.deltaY : sample.deltaX
        guard abs(signedDelta) >= 0.05 else { return nil }

        let sign = signedDelta >= 0 ? 1 : -1
        if lastAxis != axis || lastDirectionSign != sign { accumulatedDistance = 0; lastAxis = axis; lastDirectionSign = sign }

        let step = isMomentum ? profile.stepPoints * 1.35 : profile.stepPoints
        let minInterval = isMomentum ? profile.minTickInterval * 1.25 : profile.minTickInterval
        accumulatedDistance += abs(signedDelta)
        guard accumulatedDistance >= step else { return nil }
        accumulatedDistance -= floor(accumulatedDistance / step) * step
        if lastTickTimestamp >= 0, (sample.timestamp - lastTickTimestamp) < minInterval { return nil }

        lastTickTimestamp = sample.timestamp
        toothIndex += 1
        if !isMomentum, profile.accentEvery > 0, let accent = profile.accentPattern, toothIndex % profile.accentEvery == 0 {
            return accent
        }
        return profile.primaryPattern
    }
}

@MainActor protocol TrackpadHapticPerforming: AnyObject { func perform(_ pattern: TrackpadHapticPattern) }

@MainActor final class AppKitTrackpadHapticPerformer: TrackpadHapticPerforming {
    init() {}
    func perform(_ pattern: TrackpadHapticPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern.nsPattern, performanceTime: .now)
    }
}

@MainActor protocol TrackpadScrollEventMonitoring: AnyObject {
    var isMonitoring: Bool { get }
    func start(scope: TrackpadRatchetScope, onEvent: @escaping @MainActor @Sendable (TrackpadScrollSample) -> Void)
    func stop()
}

private struct UncheckedMonitorToken: @unchecked Sendable { let rawValue: Any }

private final class ScrollMonitorTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [UncheckedMonitorToken] = []

    var hasActiveMonitors: Bool { lock.withLock { !tokens.isEmpty } }

    func replace(_ newTokens: [Any]) {
        let old = takeWrapped()
        lock.withLock { tokens = newTokens.map(UncheckedMonitorToken.init(rawValue:)) }
        Self.remove(old)
    }

    func takeAll() -> [Any] { takeWrapped().map(\.rawValue) }

    private func takeWrapped() -> [UncheckedMonitorToken] {
        lock.withLock { defer { tokens.removeAll() }; return tokens }
    }

    deinit { Self.remove(takeWrapped()) }

    private static func remove(_ items: [UncheckedMonitorToken]) {
        guard !items.isEmpty else { return }
        if Thread.isMainThread { items.forEach { NSEvent.removeMonitor($0.rawValue) } }
        else { DispatchQueue.main.async { items.forEach { NSEvent.removeMonitor($0.rawValue) } } }
    }
}

@MainActor
final class AppKitTrackpadScrollMonitor: TrackpadScrollEventMonitoring {
    private let tokenBox = ScrollMonitorTokenBox()
    var isMonitoring: Bool { tokenBox.hasActiveMonitors }

    func start(scope: TrackpadRatchetScope, onEvent: @escaping @MainActor @Sendable (TrackpadScrollSample) -> Void) {
        stop()
        let dispatch: @Sendable (NSEvent, Bool) -> Void = { event, local in
            let s = TrackpadScrollSample(event: event, isLocalToApp: local)
            if Thread.isMainThread { MainActor.assumeIsolated { onEvent(s) } }
            else { Task { @MainActor in onEvent(s) } }
        }
        var active: [Any] = []
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel], handler: { dispatch($0, true); return $0 }) { active.append(local) }
        if scope == .global, let global = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel], handler: { dispatch($0, false) }) { active.append(global) }
        tokenBox.replace(active)
    }

    func stop() { tokenBox.takeAll().forEach(NSEvent.removeMonitor) }
}

@MainActor
final class TrackpadRatchetController: ObservableObject {
    @Published private(set) var isEnabled: Bool
    @Published private(set) var profile: TrackpadRatchetProfile
    @Published private(set) var scope: TrackpadRatchetScope
    @Published private(set) var includeMomentumGlide: Bool
    @Published private(set) var isHostActive = false

    private let hapticPerformer: any TrackpadHapticPerforming
    private let monitor: any TrackpadScrollEventMonitoring
    private var engine = TrackpadRatchetEngine()
    private var isLocalInteractionSuspended = false
    private var activeMonitorScope: TrackpadRatchetScope?
    private var demoTask: Task<Void, Never>?

    init(
        enabled: Bool = true, profile: TrackpadRatchetProfile = .standard, scope: TrackpadRatchetScope = .global,
        includeMomentumGlide: Bool = true, hapticPerformer: (any TrackpadHapticPerforming)? = nil, monitor: (any TrackpadScrollEventMonitoring)? = nil
    ) {
        self.isEnabled = enabled; self.profile = profile; self.scope = scope; self.includeMomentumGlide = includeMomentumGlide
        self.hapticPerformer = hapticPerformer ?? AppKitTrackpadHapticPerformer()
        self.monitor = monitor ?? AppKitTrackpadScrollMonitor()
    }

    var isActivelyMonitoring: Bool { monitor.isMonitoring }

    func applyConfiguration(enabled: Bool, profile: TrackpadRatchetProfile, scope: TrackpadRatchetScope, includeMomentumGlide: Bool) {
        self.isEnabled = enabled; self.profile = profile; self.scope = scope; self.includeMomentumGlide = includeMomentumGlide
        engine.reset(); reconcileMonitoring(forceRestart: true)
    }

    func setHostActive(_ active: Bool) {
        guard isHostActive != active else { reconcileMonitoring(forceRestart: false); return }
        isHostActive = active
        if !active { demoTask?.cancel(); demoTask = nil; engine.reset() }
        reconcileMonitoring(forceRestart: false)
    }

    func setEnabled(_ enabled: Bool, playFeedback: Bool = false) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled; engine.reset(); reconcileMonitoring(forceRestart: false)
        if enabled && playFeedback { playSampleDetent() }
    }

    func setProfile(_ profile: TrackpadRatchetProfile, playFeedback: Bool = false) {
        self.profile = profile; engine.reset()
        if playFeedback { playSampleDetent() }
    }

    func setScope(_ scope: TrackpadRatchetScope) {
        guard self.scope != scope else { return }
        self.scope = scope; engine.reset(); reconcileMonitoring(forceRestart: true)
    }

    func setIncludeMomentumGlide(_ include: Bool) {
        guard includeMomentumGlide != include else { return }
        includeMomentumGlide = include; engine.reset()
    }

    func setLocalInteractionSuspended(_ suspended: Bool) {
        isLocalInteractionSuspended = suspended
        if suspended { engine.reset() }
    }

    func handleScrollSample(_ sample: TrackpadScrollSample) {
        guard isHostActive, isEnabled, !(sample.isLocalToApp && isLocalInteractionSuspended) else { return }
        if let pattern = engine.process(sample, profile: profile, includeMomentumGlide: includeMomentumGlide) {
            hapticPerformer.perform(pattern)
        }
    }

    func playSampleDetent() { hapticPerformer.perform(profile.primaryPattern) }

    func playDemoBurst() {
        demoTask?.cancel()
        let p = profile, delay = Duration.milliseconds(Int((max(p.minTickInterval * 2.2, 0.055) * 1000).rounded()))
        let patterns = [p.primaryPattern, p.primaryPattern, p.primaryPattern, p.accentPattern ?? p.primaryPattern]
        demoTask = Task { @MainActor [weak self] in
            for (i, pat) in patterns.enumerated() {
                guard !Task.isCancelled else { return }
                self?.hapticPerformer.perform(pat)
                if i + 1 < patterns.count { try? await Task.sleep(for: delay) }
            }
        }
    }

    func stop() {
        demoTask?.cancel(); demoTask = nil; isHostActive = false; activeMonitorScope = nil
        monitor.stop(); engine.reset()
    }

    private func reconcileMonitoring(forceRestart: Bool) {
        guard isHostActive && isEnabled else {
            if monitor.isMonitoring { monitor.stop() }
            activeMonitorScope = nil; return
        }
        if forceRestart || !monitor.isMonitoring || activeMonitorScope != scope {
            activeMonitorScope = scope
            monitor.start(scope: scope) { [weak self] in self?.handleScrollSample($0) }
        }
    }
}
