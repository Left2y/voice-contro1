import Foundation

/// Centralized cooperative scheduler for plugin background polling.
@MainActor
final class PluginScheduler {
    static let timerRunLoopMode: RunLoop.Mode = .default

    private struct TaskEntry {
        let id: String
        let pluginID: String
        let interval: TimeInterval
        let timeout: TimeInterval
        let requiresSelectedTab: Bool
        let action: @MainActor @Sendable () async -> Void
        var timer: Timer?
        var activeRunID: UUID?
        var runningTask: Task<Void, Never>?
        var inFlightTask: Task<Void, Never>?
    }

    private var entries: [String: TaskEntry] = [:]
    private(set) var isPanelVisible = false
    private(set) var isCompactVisible = false
    private(set) var isSuspended = false
    private(set) var selectedPluginID: String?
    private(set) var compactPluginIDs: Set<String> = []
    private(set) var completedExecutionCount: UInt64 = 0
    private(set) var timedOutExecutionCount: UInt64 = 0

    init() {}

    var isHidden: Bool { !isPanelVisible && !isCompactVisible }
    var registeredTaskCount: Int { entries.count }
    var activeTimerCount: Int { entries.values.count(where: { $0.timer?.isValid == true }) }
    func isTaskRunning(id: String) -> Bool { entries[id]?.runningTask != nil }

    @discardableResult
    func registerTask(
        id: String,
        pluginID: String,
        interval: TimeInterval,
        timeout: TimeInterval = 5.0,
        requiresSelectedTab: Bool = true,
        action: @escaping @MainActor @Sendable () async -> Void
    ) -> String {
        unregisterTask(id: id)
        entries[id] = TaskEntry(
            id: id,
            pluginID: pluginID,
            interval: max(interval, 0.05),
            timeout: max(timeout, 0.02),
            requiresSelectedTab: requiresSelectedTab,
            action: action
        )
        reconcileTimers()
        return id
    }

    func unregisterTask(id: String) {
        guard var entry = entries.removeValue(forKey: id) else { return }
        stopExecution(of: &entry)
    }

    func unregisterTasks(forPluginID pluginID: String) {
        for id in entries.values.filter({ $0.pluginID == pluginID }).map(\.id) {
            unregisterTask(id: id)
        }
    }

    func unregisterAll() {
        for id in Array(entries.keys) { unregisterTask(id: id) }
    }

    func setVisible(_ visible: Bool) {
        updateVisibility(
            isPanelVisible: visible,
            isCompactVisible: visible ? isCompactVisible : false,
            selectedPluginID: selectedPluginID,
            compactPluginIDs: compactPluginIDs
        )
    }

    func updateVisibility(
        isPanelVisible: Bool,
        isCompactVisible: Bool,
        selectedPluginID: String?,
        compactPluginIDs: Set<String>
    ) {
        guard self.isPanelVisible != isPanelVisible
            || self.isCompactVisible != isCompactVisible
            || self.selectedPluginID != selectedPluginID
            || self.compactPluginIDs != compactPluginIDs else { return }
        self.isPanelVisible = isPanelVisible
        self.isCompactVisible = isCompactVisible
        self.selectedPluginID = selectedPluginID
        self.compactPluginIDs = compactPluginIDs
        reconcileTimers()
    }

    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        reconcileTimers()
    }

    @discardableResult
    func tickEligibleTasksNow() -> Int {
        guard !isHidden, !isSuspended else { return 0 }
        return entries.keys.reduce(into: 0) { started, id in
            if triggerTask(id: id) { started += 1 }
        }
    }

    private func reconcileTimers() {
        for id in Array(entries.keys) {
            guard var entry = entries[id] else { continue }
            if isTaskEligible(entry) {
                if entry.timer?.isValid != true {
                    let timer = Timer(timeInterval: entry.interval, repeats: true) { [weak self] t in
                        guard self != nil else { t.invalidate(); return }
                        MainActor.assumeIsolated { _ = self?.triggerTask(id: id) }
                    }
                    timer.tolerance = min(entry.interval * 0.1, 0.2)
                    RunLoop.main.add(timer, forMode: Self.timerRunLoopMode)
                    entry.timer = timer
                    entries[id] = entry
                }
            } else {
                stopExecution(of: &entry)
                entries[id] = entry
            }
        }
    }

    private func isTaskEligible(_ entry: TaskEntry) -> Bool {
        guard !isHidden, !isSuspended else { return false }
        let selectedMatch = isPanelVisible && selectedPluginID == entry.pluginID
        if entry.requiresSelectedTab { return selectedMatch }
        return selectedMatch || (isCompactVisible && compactPluginIDs.contains(entry.pluginID))
    }

    @discardableResult
    private func triggerTask(id: String) -> Bool {
        guard var entry = entries[id],
              isTaskEligible(entry),
              entry.runningTask == nil,
              entry.inFlightTask == nil else {
            return false
        }

        let runID = UUID()
        let timeoutMs = Int64(ceil(entry.timeout * 1_000))
        let action = entry.action
        entry.activeRunID = runID

        let workTask = Task { @MainActor [weak self] in
            await action()
            self?.completeTaskRun(id: id, runID: runID, finishedInTime: true)
        }
        entry.inFlightTask = workTask
        entry.runningTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(timeoutMs))
            } catch {
                return
            }
            self?.completeTaskRun(id: id, runID: runID, finishedInTime: false)
        }
        entries[id] = entry
        return true
    }

    private func completeTaskRun(id: String, runID: UUID, finishedInTime: Bool) {
        guard var entry = entries[id], entry.activeRunID == runID else { return }
        if finishedInTime {
            entry.runningTask?.cancel()
            entry.runningTask = nil
            entry.inFlightTask = nil
            entry.activeRunID = nil
            entries[id] = entry
            completedExecutionCount &+= 1
        } else {
            entry.inFlightTask?.cancel()
            entry.inFlightTask = nil
            entry.runningTask = nil
            entry.activeRunID = nil
            entries[id] = entry
            timedOutExecutionCount &+= 1
            Diagnostics.engine.warning("Plugin scheduled task timed out: \(id, privacy: .public)")
        }
    }

    private func stopExecution(of entry: inout TaskEntry) {
        entry.timer?.invalidate()
        entry.timer = nil
        entry.inFlightTask?.cancel()
        entry.inFlightTask = nil
        entry.runningTask?.cancel()
        entry.runningTask = nil
        entry.activeRunID = nil
    }
}
