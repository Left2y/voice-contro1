import Foundation

protocol SystemTelemetrySampling: Sendable {
    func sampleAll(sortMode: ProcessSortMode, enableThermalProbe: Bool) async -> SystemMonitorSnapshot
    func quit(app: AggregatedAppUsage, force: Bool) async -> Result<Int, ProcessTerminationError>
}

extension SystemTelemetrySampling {
    func sampleCompact(mode: SystemCompactMetricMode, previous: SystemMonitorSnapshot) async -> SystemMonitorSnapshot {
        await sampleAll(sortMode: .cpu, enableThermalProbe: false)
    }
}

private struct SendableUserDefaultsBox: @unchecked Sendable {
    let value: UserDefaults
}

actor LiveSystemTelemetrySampler: SystemTelemetrySampling {
    private let cpuSampler = MachCPUSampler()
    private let networkSampler: MachNetworkSampler
    private let powerSampler = MachPowerSampler()
    private let processSampler = AggregatedProcessSampler()
    private let thermalProbe = ThermalSensorProbe()

    init(defaults: UserDefaults = .standard) { self.networkSampler = MachNetworkSampler(defaults: defaults) }
    fileprivate init(defaultsBox: SendableUserDefaultsBox) { self.networkSampler = MachNetworkSampler(defaults: defaultsBox.value) }

    func sampleAll(sortMode: ProcessSortMode, enableThermalProbe: Bool) async -> SystemMonitorSnapshot {
        let cpu = cpuSampler.sample()
        let memory = MachMemorySampler.sample()
        let network = networkSampler.sample()
        let power = powerSampler.sample()
        let peripherals = PeripheralBatterySampler.sample()
        let processes = processSampler.sample(sortMode: sortMode)
        let thermal = await thermalProbe.probe(enabled: enableThermalProbe)
        return SystemMonitorSnapshot(
            timestamp: Date(), cpu: cpu, memory: memory, network: network,
            power: power.withBatteryTemperature(thermal.batteryCelsius),
            peripherals: peripherals, processes: processes, thermal: thermal
        )
    }

    func sampleCompact(mode: SystemCompactMetricMode, previous: SystemMonitorSnapshot) async -> SystemMonitorSnapshot {
        let memory = MachMemorySampler.sample()
        let cpu = cpuSampler.sample()
        let network = mode == .networkSpeed ? networkSampler.sample() : previous.network
        let power = (mode == .powerWatts || previous.timestamp == .distantPast) ? powerSampler.sample() : previous.power
        return SystemMonitorSnapshot(
            timestamp: Date(), cpu: cpu, memory: memory, network: network, power: power,
            peripherals: previous.peripherals, processes: previous.processes, thermal: previous.thermal
        )
    }

    func quit(app: AggregatedAppUsage, force: Bool) async -> Result<Int, ProcessTerminationError> {
        processSampler.quit(app: app, force: force)
    }
}

@MainActor
final class SystemMonitorStore: ObservableObject {
    static let timerRunLoopMode: RunLoop.Mode = .default
    static let supportedRefreshIntervals: [TimeInterval] = [1, 2, 3]
    static let highEnergyAppCPUThreshold: Double = 18.0

    private enum Keys {
        static let refreshInterval = "SystemMonitor.RefreshInterval"
        static let sortMode = "SystemMonitor.ProcessSortMode"
        static let compactMetricMode = "SystemMonitor.CompactMetricMode"
        static let compactMemoryChartStyle = "SystemMonitor.CompactMemoryChartStyle"
        static let showCPUCores = "SystemMonitor.ShowCPUCores"
        static let showMemory = "SystemMonitor.ShowMemory"
        static let showNetwork = "SystemMonitor.ShowNetwork"
        static let showPower = "SystemMonitor.ShowPower"
        static let showPeripherals = "SystemMonitor.ShowPeripherals"
        static let showProcesses = "SystemMonitor.ShowProcesses"
        static let enableThermalProbe = "SystemMonitor.EnableThermalProbe"
    }

    @Published private(set) var snapshot: SystemMonitorSnapshot = .empty
    @Published private(set) var isSampling = false
    @Published var lastActionMessage: String?
    @Published var isShowingPowerDetail = false

    var highEnergyApps: [AggregatedAppUsage] {
        snapshot.processes.apps
            .filter { $0.cpuPercent >= Self.highEnergyAppCPUThreshold }
            .sorted { $0.cpuPercent != $1.cpuPercent ? $0.cpuPercent > $1.cpuPercent : $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    @Published var refreshIntervalSeconds: TimeInterval {
        didSet {
            let clamped = Self.normalizedRefreshInterval(refreshIntervalSeconds)
            if clamped != refreshIntervalSeconds { refreshIntervalSeconds = clamped; return }
            defaults.set(clamped, forKey: Keys.refreshInterval)
            reconcileTimer(forceRestart: true)
        }
    }

    @Published var sortMode: ProcessSortMode {
        didSet { defaults.set(sortMode.rawValue, forKey: Keys.sortMode); if isActiveForSampling { refreshNow() } }
    }
    @Published var compactMetricMode: SystemCompactMetricMode {
        didSet { defaults.set(compactMetricMode.rawValue, forKey: Keys.compactMetricMode) }
    }
    @Published var compactMemoryChartStyle: SystemCompactMemoryChartStyle {
        didSet { defaults.set(compactMemoryChartStyle.rawValue, forKey: Keys.compactMemoryChartStyle) }
    }
    @Published var showCPUCores: Bool { didSet { defaults.set(showCPUCores, forKey: Keys.showCPUCores) } }
    @Published var showMemory: Bool { didSet { defaults.set(showMemory, forKey: Keys.showMemory) } }
    @Published var showNetwork: Bool { didSet { defaults.set(showNetwork, forKey: Keys.showNetwork) } }
    @Published var showPower: Bool { didSet { defaults.set(showPower, forKey: Keys.showPower) } }
    @Published var showPeripherals: Bool { didSet { defaults.set(showPeripherals, forKey: Keys.showPeripherals) } }
    @Published var showProcesses: Bool { didSet { defaults.set(showProcesses, forKey: Keys.showProcesses) } }
    @Published var enableThermalProbe: Bool {
        didSet { defaults.set(enableThermalProbe, forKey: Keys.enableThermalProbe); if isActiveForSampling { refreshNow() } }
    }

    private(set) var isEnabled = true
    private(set) var isVisible = false
    private(set) var isSelectedTab = false
    private(set) var isCompactWidgetVisible = false
    private(set) var isSuspended = false

    private let sampler: any SystemTelemetrySampling
    private let defaults: UserDefaults
    private let transitionSettleDelay: Duration
    private var timer: Timer?
    private var refreshTask, deferredRefreshTask: Task<Void, Never>?
    private var refreshRevision: UInt64 = 0

    init(sampler: (any SystemTelemetrySampling)? = nil, defaults: UserDefaults = .standard, transitionSettleDelay: Duration? = nil) {
        self.defaults = defaults
        let isTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.transitionSettleDelay = transitionSettleDelay ?? ((sampler == nil && !isTest) ? .milliseconds(260) : .zero)
        self.sampler = sampler ?? LiveSystemTelemetrySampler(defaultsBox: SendableUserDefaultsBox(value: defaults))
        self.refreshIntervalSeconds = Self.normalizedRefreshInterval(defaults.object(forKey: Keys.refreshInterval) as? Double ?? 2.0)
        self.sortMode = defaults.string(forKey: Keys.sortMode).flatMap(ProcessSortMode.init) ?? .cpu
        self.compactMetricMode = defaults.string(forKey: Keys.compactMetricMode).flatMap(SystemCompactMetricMode.init) ?? .memoryRemaining
        self.compactMemoryChartStyle = defaults.string(forKey: Keys.compactMemoryChartStyle).flatMap(SystemCompactMemoryChartStyle.init) ?? .pie
        self.showCPUCores = defaults.object(forKey: Keys.showCPUCores) as? Bool ?? true
        self.showMemory = defaults.object(forKey: Keys.showMemory) as? Bool ?? true
        self.showNetwork = defaults.object(forKey: Keys.showNetwork) as? Bool ?? true
        self.showPower = defaults.object(forKey: Keys.showPower) as? Bool ?? true
        self.showPeripherals = defaults.object(forKey: Keys.showPeripherals) as? Bool ?? true
        self.showProcesses = defaults.object(forKey: Keys.showProcesses) as? Bool ?? true
        self.enableThermalProbe = defaults.object(forKey: Keys.enableThermalProbe) as? Bool ?? true
    }

    var isTimerRunning: Bool { timer?.isValid == true }
    var isActiveForSampling: Bool { isEnabled && !isSuspended && ((isVisible && isSelectedTab) || isCompactWidgetVisible) }
    private var needsFullPanelSampling: Bool { isVisible && isSelectedTab }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if !enabled { isShowingPowerDetail = false }
        reconcileTimer(triggerImmediateRefresh: enabled)
    }

    func setActive(isVisible: Bool, isSelectedTab: Bool) {
        guard self.isVisible != isVisible || self.isSelectedTab != isSelectedTab else { return }
        let wasFull = needsFullPanelSampling
        let wasActive = isActiveForSampling
        self.isVisible = isVisible
        self.isSelectedTab = isSelectedTab
        let shouldTrigger = (!wasActive && isActiveForSampling) || (!wasFull && needsFullPanelSampling)
        reconcileTimer(triggerImmediateRefresh: shouldTrigger, settleBeforeRefresh: isVisible && isSelectedTab)
    }

    func setCompactWidgetVisible(_ visible: Bool) {
        guard isCompactWidgetVisible != visible else { return }
        let wasActive = isActiveForSampling
        isCompactWidgetVisible = visible
        reconcileTimer(triggerImmediateRefresh: !wasActive && isActiveForSampling)
    }

    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        let wasActive = isActiveForSampling
        isSuspended = suspended
        reconcileTimer(triggerImmediateRefresh: !wasActive && isActiveForSampling, settleBeforeRefresh: false)
    }

    func stop() {
        isVisible = false; isSelectedTab = false; isCompactWidgetVisible = false; isShowingPowerDetail = false
        stopTimerAndCancelPending()
    }

    func refreshNow() {
        deferredRefreshTask?.cancel(); deferredRefreshTask = nil
        guard isActiveForSampling, refreshTask == nil else { return }
        refreshRevision &+= 1
        let revision = refreshRevision
        let full = needsFullPanelSampling
        let sort = sortMode
        let thermal = enableThermalProbe
        let mode = compactMetricMode
        let previous = snapshot
        isSampling = true

        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = full
                ? await self.sampler.sampleAll(sortMode: sort, enableThermalProbe: thermal)
                : await self.sampler.sampleCompact(mode: mode, previous: previous)
            guard !Task.isCancelled, self.refreshRevision == revision, self.isActiveForSampling else {
                if self.refreshRevision == revision { self.refreshTask = nil; self.isSampling = false }
                return
            }
            self.refreshTask = nil
            self.isSampling = false
            self.snapshot = result
            if full, !result.processes.apps.isEmpty {
                PluginAppIconCache.shared.prewarmAsync(bundleIDs: result.processes.apps.compactMap(\.bundleID))
            }
        }
    }

    func quit(app: AggregatedAppUsage) { performTermination(app: app, force: false) }
    func forceQuit(app: AggregatedAppUsage) { performTermination(app: app, force: true) }

    private func performTermination(app: AggregatedAppUsage, force: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch await self.sampler.quit(app: app, force: force) {
            case .success:
                self.lastActionMessage = force ? "已强制退出 \(app.displayName)" : "已请求退出 \(app.displayName)"
                if self.isActiveForSampling { self.refreshNow() }
            case .failure(let error):
                self.lastActionMessage = switch error {
                case .protectedProcess: "受保护系统进程不可退出"
                case .foreignUserProcess: "仅允许退出当前用户的应用进程"
                case .noTargetProcesses: "未找到可退出的进程"
                case .signalFailed(let code): "退出失败（errno \(code)）"
                }
            }
        }
    }

    private func reconcileTimer(forceRestart: Bool = false, triggerImmediateRefresh: Bool = false, settleBeforeRefresh: Bool = false) {
        guard isActiveForSampling else { stopTimerAndCancelPending(); return }
        if forceRestart { timer?.invalidate(); timer = nil }
        if timer == nil {
            let t = Timer(timeInterval: refreshIntervalSeconds, repeats: true) { [weak self] t in
                guard self != nil else { t.invalidate(); return }
                Task { @MainActor [weak self] in self?.refreshNow() }
            }
            t.tolerance = min(refreshIntervalSeconds * 0.15, 0.25)
            RunLoop.main.add(t, forMode: Self.timerRunLoopMode)
            timer = t
        }
        if triggerImmediateRefresh {
            if settleBeforeRefresh, transitionSettleDelay > .zero {
                deferredRefreshTask?.cancel()
                let delay = transitionSettleDelay
                deferredRefreshTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled, let self, self.isActiveForSampling else { return }
                    self.deferredRefreshTask = nil
                    self.refreshNow()
                }
            } else {
                refreshNow()
            }
        }
    }

    private func stopTimerAndCancelPending() {
        timer?.invalidate(); timer = nil
        deferredRefreshTask?.cancel(); deferredRefreshTask = nil
        refreshRevision &+= 1; refreshTask?.cancel(); refreshTask = nil
        isSampling = false
    }

    static func normalizedRefreshInterval(_ value: TimeInterval) -> TimeInterval {
        value <= 1.5 ? 1 : (value <= 2.5 ? 2 : 3)
    }
}
