import AppKit
import Foundation
import IOKit.pwr_mgt
import os

enum KeepAwakeAssertionType: String, Codable, CaseIterable, Equatable, Sendable {
    case preventDisplaySleep, preventSystemSleep

    var title: String { self == .preventDisplaySleep ? "防止屏幕休眠" : "仅防系统休眠" }
    var shortTitle: String { self == .preventDisplaySleep ? "防息屏" : "防休眠" }
    var systemImageName: String { self == .preventDisplaySleep ? "display" : "bolt.shield" }
    var ioKitAssertionTypeName: String {
        self == .preventDisplaySleep ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
    }
}

enum KeepAwakeDuration: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case minutes30, hour1, indefinite

    var timeInterval: TimeInterval? {
        switch self { case .minutes30: 1_800; case .hour1: 3_600; case .indefinite: nil }
    }
    var label: String {
        switch self { case .minutes30: "30 分钟"; case .hour1: "1 小时"; case .indefinite: "持续常亮" }
    }
    var badgeLabel: String {
        switch self { case .minutes30: "30m"; case .hour1: "1h"; case .indefinite: "常亮" }
    }
}

enum KeepAwakeHoldReason: Equatable, Sendable {
    case inactive, manual(KeepAwakeDuration), aiAgent, manualAndAIAgent(KeepAwakeDuration)

    var summaryText: String? {
        switch self {
        case .inactive: nil
        case let .manual(d): "手动 · \(d.label)"
        case .aiAgent: "AI 任务保持唤醒"
        case let .manualAndAIAgent(d): "手动(\(d.badgeLabel)) + AI"
        }
    }
}

enum KeepAwakeError: LocalizedError, Equatable, Sendable {
    case assertionCreationFailed(status: Int32)
    var errorDescription: String? {
        if case let .assertionCreationFailed(s) = self { return "无法创建电源防休眠断言（IOReturn \(s)）" }
        return nil
    }
}

protocol PowerAssertionBackend: Sendable {
    func createAssertion(type: KeepAwakeAssertionType, reason: String) throws -> UInt32
    func releaseAssertion(id: UInt32)
}

struct IOKitPowerAssertionBackend: PowerAssertionBackend {
    func createAssertion(type: KeepAwakeAssertionType, reason: String) throws -> UInt32 {
        var id = IOPMAssertionID(0)
        let status = IOPMAssertionCreateWithName(type.ioKitAssertionTypeName as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        guard status == kIOReturnSuccess else { throw KeepAwakeError.assertionCreationFailed(status: status) }
        return id
    }
    func releaseAssertion(id: UInt32) { IOPMAssertionRelease(IOPMAssertionID(id)) }
}

private final class WakeObserverBox: @unchecked Sendable {
    var token: NSObjectProtocol?
    deinit {
        if let token { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }
}

@MainActor
final class KeepAwakeController: ObservableObject {
    typealias SleepHandler = @Sendable (Duration) async throws -> Void

    private struct ResourceState: Sendable {
        var assertionID: UInt32?
        var assertionType: KeepAwakeAssertionType?
        var expirationTask: Task<Void, Never>?
        let backend: any PowerAssertionBackend
    }

    @Published private(set) var isManualActive = false
    @Published private(set) var manualDuration: KeepAwakeDuration
    @Published private(set) var manualExpiresAt: Date?
    @Published private(set) var agentAutoHold = false
    @Published private(set) var assertionType: KeepAwakeAssertionType
    @Published private(set) var lastError: String?

    var onStateChanged: ((Bool, String?) -> Void)?

    private let nowProvider: @Sendable () -> Date
    private let sleepHandler: SleepHandler
    private let resourceLock: OSAllocatedUnfairLock<ResourceState>
    private let wakeBox = WakeObserverBox()
    private var manualTimerRevision: UInt64 = 0
    private var lastPublishedActive = false
    private var lastPublishedReason: String?

    init(
        backend: any PowerAssertionBackend = IOKitPowerAssertionBackend(),
        assertionType: KeepAwakeAssertionType = .preventDisplaySleep,
        defaultDuration: KeepAwakeDuration = .indefinite,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        sleepHandler: @escaping SleepHandler = { try await Task.sleep(for: $0) }
    ) {
        self.manualDuration = defaultDuration
        self.assertionType = assertionType
        self.nowProvider = nowProvider
        self.sleepHandler = sleepHandler
        self.resourceLock = OSAllocatedUnfairLock(initialState: ResourceState(assertionID: nil, assertionType: nil, expirationTask: nil, backend: backend))
        wakeBox.token = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.evaluateExpiration() }
        }
    }

    deinit {
        let (id, task, backend) = resourceLock.withLock { s -> (UInt32?, Task<Void, Never>?, any PowerAssertionBackend) in
            defer { s.assertionID = nil; s.assertionType = nil; s.expirationTask = nil }
            return (s.assertionID, s.expirationTask, s.backend)
        }
        task?.cancel()
        if let id { backend.releaseAssertion(id: id) }
    }

    var isActive: Bool { isManualActive || agentAutoHold }
    var activeHoldSourcesCount: Int { (isManualActive ? 1 : 0) + (agentAutoHold ? 1 : 0) }
    var hasLiveAssertion: Bool { resourceLock.withLock { $0.assertionID != nil } }

    var holdReason: KeepAwakeHoldReason {
        switch (isManualActive, agentAutoHold) {
        case (false, false): .inactive
        case (true, false): .manual(manualDuration)
        case (false, true): .aiAgent
        case (true, true): .manualAndAIAgent(manualDuration)
        }
    }

    func applyDefaultConfiguration(assertionType: KeepAwakeAssertionType, defaultDuration: KeepAwakeDuration) {
        guard !isActive else { return }
        self.assertionType = assertionType; self.manualDuration = defaultDuration
    }

    func startManual(duration: KeepAwakeDuration? = nil) {
        let target = duration ?? manualDuration
        let prevActive = isManualActive, prevDuration = manualDuration, prevExpires = manualExpiresAt
        manualDuration = target
        isManualActive = true
        manualExpiresAt = target.timeInterval.map { nowProvider().addingTimeInterval($0) }

        if reconcileAssertion() {
            scheduleManualExpirationIfNeeded()
        } else {
            isManualActive = prevActive; manualDuration = prevDuration; manualExpiresAt = prevExpires
        }
        emitStateIfNeeded()
    }

    func stopManual() {
        cancelManualExpiration()
        guard isManualActive || manualExpiresAt != nil else { return }
        isManualActive = false; manualExpiresAt = nil
        _ = reconcileAssertion()
        emitStateIfNeeded()
    }

    func toggleManual(duration: KeepAwakeDuration? = nil) { isManualActive ? stopManual() : startManual(duration: duration) }

    func setAgentAutoHold(_ enabled: Bool) {
        guard agentAutoHold != enabled else { return }
        let prev = agentAutoHold; agentAutoHold = enabled
        if !reconcileAssertion() { agentAutoHold = prev }
        emitStateIfNeeded()
    }

    func setAssertionType(_ newType: KeepAwakeAssertionType) {
        guard assertionType != newType else { return }
        let prev = assertionType; assertionType = newType
        if isActive, !reconcileAssertion() { assertionType = prev }
        emitStateIfNeeded()
    }

    func setDefaultDuration(_ duration: KeepAwakeDuration) {
        manualDuration = duration
        if isManualActive { startManual(duration: duration) }
    }

    func evaluateExpiration(now: Date? = nil) {
        guard isManualActive, let expiresAt = manualExpiresAt else { return }
        if (now ?? nowProvider()) >= expiresAt { stopManual() }
    }

    func remainingManualTime(at now: Date? = nil) -> TimeInterval? {
        guard isManualActive, let expiresAt = manualExpiresAt else { return nil }
        return max(0, expiresAt.timeIntervalSince(now ?? nowProvider()))
    }

    func remainingLabel(at now: Date? = nil) -> String? {
        guard isManualActive else { return nil }
        guard let remaining = remainingManualTime(at: now) else { return manualDuration.badgeLabel }
        let s = Int(ceil(remaining)), m = s / 60, sec = s % 60
        return m >= 60 ? String(format: "%d:%02d:%02d", m / 60, m % 60, sec) : String(format: "%02d:%02d", m, sec)
    }

    func cleanup() {
        cancelManualExpiration()
        isManualActive = false; manualExpiresAt = nil; agentAutoHold = false; lastError = nil
        _ = reconcileAssertion()
        emitStateIfNeeded()
    }

    private func scheduleManualExpirationIfNeeded() {
        cancelManualExpiration()
        guard isManualActive, let interval = manualDuration.timeInterval else { return }
        manualTimerRevision &+= 1
        let rev = manualTimerRevision, handler = sleepHandler
        let task = Task { @MainActor [weak self] in
            do { try await handler(.seconds(interval)) } catch { return }
            guard let self, !Task.isCancelled, self.manualTimerRevision == rev, self.isManualActive else { return }
            self.stopManual()
        }
        resourceLock.withLock { $0.expirationTask = task }
    }

    private func cancelManualExpiration() {
        manualTimerRevision &+= 1
        let t = resourceLock.withLock { s -> Task<Void, Never>? in defer { s.expirationTask = nil }; return s.expirationTask }
        t?.cancel()
    }

    @discardableResult
    private func reconcileAssertion() -> Bool {
        let desired = assertionType
        if isActive {
            let (curID, curType, backend) = resourceLock.withLock { ($0.assertionID, $0.assertionType, $0.backend) }
            if curID != nil, curType == desired { lastError = nil; return true }
            let reason = "Voice Contro1 QuickSwitches (\(holdReason.summaryText ?? desired.shortTitle))"
            do {
                let newID = try backend.createAssertion(type: desired, reason: reason)
                let oldID = resourceLock.withLock { s -> UInt32? in
                    defer { s.assertionID = newID; s.assertionType = desired }
                    return s.assertionID
                }
                if let oldID, oldID != newID { backend.releaseAssertion(id: oldID) }
                lastError = nil; return true
            } catch {
                lastError = error.localizedDescription; return false
            }
        }
        let (prevID, backend) = resourceLock.withLock { s -> (UInt32?, any PowerAssertionBackend) in
            defer { s.assertionID = nil; s.assertionType = nil }
            return (s.assertionID, s.backend)
        }
        if let prevID { backend.releaseAssertion(id: prevID) }
        lastError = nil; return true
    }

    private func emitStateIfNeeded() {
        let active = isActive, reason = holdReason.summaryText
        guard active != lastPublishedActive || reason != lastPublishedReason else { return }
        lastPublishedActive = active; lastPublishedReason = reason
        onStateChanged?(active, reason)
    }
}
