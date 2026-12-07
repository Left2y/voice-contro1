import Combine
import Foundation

@MainActor
final class AICodingStore: ObservableObject {
    static let defaultRefreshInterval: TimeInterval = 5.0
    static let defaultMagpieURLString = "http://127.0.0.1:3425"

    private enum Keys {
        static let currency = "aicoding.currency", quotaDisplayMode = "aicoding.quotaDisplayMode"
        static let useMagpieGateway = "aicoding.useMagpieGateway", magpieGatewayURL = "aicoding.magpieGatewayURL"
        static let enableDirectQuotaProbes = "aicoding.enableDirectQuotaProbes", enableDirectCloudAPIs = "aicoding.enableDirectCloudAPIs"
        static let readLocalMagpieCacheFallback = "aicoding.readLocalMagpieCacheFallback", customAPIBalanceEnabled = "aicoding.customAPIBalanceEnabled"
        static let customBalancesUSD = "aicoding.customBalancesUSD", autoKeepAwakeOnActiveAI = "aicoding.autoKeepAwakeOnActiveAI"
        static let audioDuckOnWaitingApproval = "aicoding.audioDuckOnWaitingApproval"
    }

    @Published var currency: AICurrency { didSet { defaults.set(currency.rawValue, forKey: Keys.currency) } }
    @Published var quotaDisplayMode: AIQuotaDisplayMode { didSet { defaults.set(quotaDisplayMode.rawValue, forKey: Keys.quotaDisplayMode) } }
    @Published var useMagpieGateway: Bool { didSet { defaults.set(useMagpieGateway, forKey: Keys.useMagpieGateway); lastMagpieDisconnectedAt = nil; triggerVisibleRefresh() } }
    @Published var magpieGatewayURLString: String { didSet { defaults.set(magpieGatewayURLString, forKey: Keys.magpieGatewayURL); lastMagpieDisconnectedAt = nil } }
    @Published var enableDirectQuotaProbes: Bool { didSet { defaults.set(enableDirectQuotaProbes, forKey: Keys.enableDirectQuotaProbes); triggerVisibleRefresh() } }
    @Published var enableDirectCloudAPIs: Bool { didSet { defaults.set(enableDirectCloudAPIs, forKey: Keys.enableDirectCloudAPIs); triggerVisibleRefresh() } }
    @Published var readLocalMagpieCacheFallback: Bool { didSet { defaults.set(readLocalMagpieCacheFallback, forKey: Keys.readLocalMagpieCacheFallback); triggerVisibleRefresh() } }
    @Published var customAPIBalanceEnabled: Bool { didSet { defaults.set(customAPIBalanceEnabled, forKey: Keys.customAPIBalanceEnabled); triggerVisibleRefresh() } }
    @Published var customBalancesUSD: [String: Double] { didSet { if let data = try? JSONEncoder().encode(customBalancesUSD) { defaults.set(data, forKey: Keys.customBalancesUSD) } } }
    @Published var autoKeepAwakeOnActiveAI: Bool { didSet { defaults.set(autoKeepAwakeOnActiveAI, forKey: Keys.autoKeepAwakeOnActiveAI); emitKeepAwakeStateIfNeeded() } }
    @Published var audioDuckOnWaitingApproval: Bool { didSet { defaults.set(audioDuckOnWaitingApproval, forKey: Keys.audioDuckOnWaitingApproval) } }

    @Published private(set) var snapshots: [AIProviderSnapshot] = []
    @Published private(set) var sessions: [AISessionSummary] = []
    @Published private(set) var sessionCountsByProvider: [AIProviderKind: Int] = [:]
    @Published private(set) var sortedSessionProviders: [AIProviderKind] = []
    @Published private(set) var activeSessionCount: Int = 0
    @Published private(set) var hasWaitingApproval: Bool = false
    @Published private(set) var todayTokens: AITokenBreakdown = .zero
    @Published private(set) var todayEstimatedCostUSD: Double?
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var isRefreshing: Bool = false
    @Published private(set) var magpieStatus: AIQuotaWindow.Status = .disconnected
    @Published private(set) var magpieStatusDetail: String?
    @Published private(set) var directConnectedProviderCount: Int = 0
    @Published private(set) var activeQuotaSourceSummary: String = ""
    @Published private(set) var lastActivationFeedback: String?
    @Published private(set) var pricingCatalog: TokenPricingCatalog

    var onActiveSessionCountChanged: ((Int) -> Void)?
    var onWaitingApprovalChanged: ((Bool) -> Void)?
    var onKeepAwakePreferenceChanged: ((Bool, String?) -> Void)?
    var onAudioDuckRequested: ((TimeInterval) -> Void)?

    @Published private(set) var isStarted = false
    @Published private(set) var isVisible = false
    @Published private(set) var isSuspended = false

    var isTimerRunning: Bool { refreshTimer?.isValid == true }
    var shouldRunTimer: Bool { isStarted && isVisible && !isSuspended }
    var magpieBaseURL: URL? { let t = magpieGatewayURLString.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : URL(string: t) }
    var compactQuotaRings: [AIQuotaWindow] { Array(snapshots.flatMap(\.connectedQuotas).prefix(3)) }
    var totalTokens: AITokenBreakdown { snapshots.reduce(.zero) { $0 + $1.tokens } }
    var totalEstimatedCostUSD: Double? { let c = snapshots.compactMap(\.estimatedCostUSD); return c.isEmpty ? nil : c.reduce(0, +) }

    private let defaults: UserDefaults
    private let pricingOverrideStore: any ModelPricingOverrideStoring
    private let httpTransport: any HTTPTransport
    private let injectedMagpieClient: (any MagpieGatewayClientProtocol)?
    private let injectedLocalParser: (any LocalAgentSessionParsing)?
    private let directQuotaProvider: any DirectQuotaProviding
    private let terminalActivator: TerminalWindowActivator
    private let refreshInterval: TimeInterval
    private let transitionSettleDelay: Duration
    private let nowProvider: @Sendable () -> Date
    private let calendar: Calendar

    private var refreshTimer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration: UInt64 = 0
    private var isSelectedTab = false
    private var lastEmittedKeepAwakeActive = false
    private var lastMagpieDisconnectedAt: Date?
    private var lastMagpieDisconnectedReason: String?

    init(
        defaults: UserDefaults = .standard, pricingOverrideStore: (any ModelPricingOverrideStoring)? = nil,
        httpTransport: any HTTPTransport = URLSessionHTTPTransport.shared, magpieClient: (any MagpieGatewayClientProtocol)? = nil,
        localParser: (any LocalAgentSessionParsing)? = nil, directQuotaProvider: (any DirectQuotaProviding)? = nil,
        terminalActivator: TerminalWindowActivator? = nil, refreshInterval: TimeInterval = AICodingStore.defaultRefreshInterval,
        transitionSettleDelay: Duration? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent
    ) {
        self.defaults = defaults
        let store = pricingOverrideStore ?? UserDefaultsModelPricingOverrideStore(defaults: defaults)
        self.pricingOverrideStore = store; self.httpTransport = httpTransport
        self.injectedMagpieClient = magpieClient; self.injectedLocalParser = localParser
        self.directQuotaProvider = directQuotaProvider ?? DirectQuotaAggregator(transport: httpTransport)
        self.terminalActivator = terminalActivator ?? TerminalWindowActivator()
        self.refreshInterval = max(refreshInterval, 0.5)
        let isTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.transitionSettleDelay = transitionSettleDelay ?? (isTest ? .zero : .milliseconds(260))
        self.nowProvider = nowProvider; self.calendar = calendar

        self.pricingCatalog = TokenPricingCatalog(customOverrides: store.load())
        self.currency = defaults.string(forKey: Keys.currency).flatMap(AICurrency.init(rawValue:)) ?? .usd
        self.quotaDisplayMode = defaults.string(forKey: Keys.quotaDisplayMode).flatMap(AIQuotaDisplayMode.init(rawValue:)) ?? .remaining
        self.useMagpieGateway = defaults.object(forKey: Keys.useMagpieGateway) != nil ? defaults.bool(forKey: Keys.useMagpieGateway) : true
        self.magpieGatewayURLString = defaults.string(forKey: Keys.magpieGatewayURL) ?? Self.defaultMagpieURLString
        self.enableDirectQuotaProbes = defaults.object(forKey: Keys.enableDirectQuotaProbes) != nil ? defaults.bool(forKey: Keys.enableDirectQuotaProbes) : true
        self.enableDirectCloudAPIs = defaults.object(forKey: Keys.enableDirectCloudAPIs) != nil ? defaults.bool(forKey: Keys.enableDirectCloudAPIs) : true
        self.readLocalMagpieCacheFallback = defaults.object(forKey: Keys.readLocalMagpieCacheFallback) != nil ? defaults.bool(forKey: Keys.readLocalMagpieCacheFallback) : true
        self.customAPIBalanceEnabled = defaults.bool(forKey: Keys.customAPIBalanceEnabled)
        self.customBalancesUSD = defaults.data(forKey: Keys.customBalancesUSD).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
        self.autoKeepAwakeOnActiveAI = defaults.bool(forKey: Keys.autoKeepAwakeOnActiveAI)
        self.audioDuckOnWaitingApproval = defaults.bool(forKey: Keys.audioDuckOnWaitingApproval)
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true; updateTimer(); triggerVisibleRefresh()
    }

    func stop() {
        isStarted = false; cancelInFlightRefresh(); stopTimer()
        if lastEmittedKeepAwakeActive { lastEmittedKeepAwakeActive = false; onKeepAwakePreferenceChanged?(false, nil) }
    }

    func setSurfaceVisibility(isVisible: Bool, isSelectedTab: Bool) {
        self.isSelectedTab = isSelectedTab
        setVisible(isVisible, settleBeforeRefresh: isVisible && isSelectedTab)
    }

    func setVisible(_ visible: Bool) {
        setVisible(visible, settleBeforeRefresh: false)
    }

    private func setVisible(_ visible: Bool, settleBeforeRefresh: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        if visible {
            updateTimer()
            if settleBeforeRefresh, !snapshots.isEmpty,
               let last = lastUpdatedAt, nowProvider().timeIntervalSince(last) < min(2.5, refreshInterval * 0.5) {
                return
            }
            triggerVisibleRefresh(afterSettle: settleBeforeRefresh)
        } else {
            cancelInFlightRefresh()
            stopTimer()
        }
    }

    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        if suspended { cancelInFlightRefresh(); stopTimer() }
        else {
            updateTimer()
            if isStarted && isVisible && (lastUpdatedAt.map { nowProvider().timeIntervalSince($0) >= refreshInterval } ?? true) {
                scheduleImmediateRefresh()
            }
        }
    }

    func refreshNow(forceRemote: Bool = false) async {
        refreshTask?.cancel(); refreshTask = nil
        if forceRemote { lastMagpieDisconnectedAt = nil }
        await executeRefresh(forceRemote: forceRemote)
    }

    @discardableResult
    func activateSession(_ session: AISessionSummary) -> TerminalActivationResult {
        let result = terminalActivator.activate(session: session)
        lastActivationFeedback = switch result {
        case let .activated(_, appName): "已切换到 \(appName)"
        case let .openedProject(_, appName): "已在 \(appName) 打开项目"
        case .notRunning: "未找到运行中的终端或编辑器"
        case let .failed(reason): reason
        }
        return result
    }

    func setCustomModelPricing(_ pricing: ModelPricing) {
        let key = TokenPricingCatalog.normalizeModelName(pricing.modelKey)
        guard !key.isEmpty, !TokenPricingCatalog.isSyntheticModel(key) else { return }
        var overrides = pricingCatalog.customOverrides; overrides[key] = pricing
        updatePricingOverrides(overrides); triggerVisibleRefresh()
    }

    func removeCustomModelPricing(forModel key: String) {
        var overrides = pricingCatalog.customOverrides
        overrides.removeValue(forKey: TokenPricingCatalog.normalizeModelName(key))
        updatePricingOverrides(overrides)
    }

    func resetCustomModelPricing() { updatePricingOverrides([:]) }

    func setCustomBalanceUSD(_ balance: Double?, for provider: AIProviderKind) {
        if let balance, balance.isFinite, balance >= 0 { customBalancesUSD[provider.rawValue] = balance }
        else { customBalancesUSD.removeValue(forKey: provider.rawValue) }
    }

    func resetMagpieGatewayURL() { magpieGatewayURLString = Self.defaultMagpieURLString }

    private func updatePricingOverrides(_ overrides: [String: ModelPricing]) {
        pricingOverrideStore.save(overrides)
        pricingCatalog = TokenPricingCatalog(customOverrides: overrides, usdToCNYRate: pricingCatalog.usdToCNYRate)
    }

    private func triggerVisibleRefresh(afterSettle: Bool = false) {
        if isStarted && isVisible && !isSuspended {
            scheduleImmediateRefresh(after: afterSettle ? transitionSettleDelay : .zero)
        }
    }

    private func scheduleImmediateRefresh(after delay: Duration = .zero) {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled, self.isStarted, self.isVisible, !self.isSuspended else { return }
            await self.executeRefresh()
        }
    }

    private func cancelInFlightRefresh() {
        refreshGeneration &+= 1; refreshTask?.cancel(); refreshTask = nil; isRefreshing = false
    }

    private func executeRefresh(forceRemote: Bool = false) async {
        refreshGeneration &+= 1
        let gen = refreshGeneration, now = nowProvider()
        isRefreshing = true
        defer { if refreshGeneration == gen { isRefreshing = false } }

        let catalog = pricingCatalog
        let localParser = injectedLocalParser ?? LocalAgentSessionParser(pricingCatalog: catalog, calendar: calendar)
        let opts = DirectQuotaProbeOptions(enableDirectProbes: enableDirectQuotaProbes, enableCloudAPIs: enableDirectCloudAPIs, enableLocalMagpieCacheFallback: readLocalMagpieCacheFallback, forceRefresh: forceRemote)
        async let localScanTask = localParser.scan(now: now)
        async let directQuotasTask = directQuotaProvider.fetchQuotas(options: opts, now: now)

        let magpieResult: MagpieFetchResult
        if useMagpieGateway, let baseURL = magpieBaseURL {
            if !forceRemote, let dAt = lastMagpieDisconnectedAt, now.timeIntervalSince(dAt) < 30 {
                magpieResult = .disconnected(reason: lastMagpieDisconnectedReason ?? "离线冷却中")
            } else {
                let res = await (injectedMagpieClient ?? MagpieGatewayClient(transport: httpTransport, pricingCatalog: catalog)).fetchSnapshot(baseURL: baseURL, now: now)
                if case let .disconnected(reason) = res { lastMagpieDisconnectedAt = now; lastMagpieDisconnectedReason = reason }
                else { lastMagpieDisconnectedAt = nil; lastMagpieDisconnectedReason = nil }
                magpieResult = res
            }
        } else {
            magpieResult = .disconnected(reason: useMagpieGateway ? "网关地址无效" : "已停用 Magpie 网关")
        }

        let (localResult, directQuotas) = await (localScanTask, directQuotasTask)
        guard !Task.isCancelled, refreshGeneration == gen else { return }

        let nextMagpieStatus: AIQuotaWindow.Status
        let nextMagpieDetail: String?
        switch magpieResult {
        case .connected:
            nextMagpieStatus = .connected; nextMagpieDetail = nil
        case let .disconnected(reason):
            nextMagpieStatus = .disconnected; nextMagpieDetail = reason
        case let .error(reason):
            nextMagpieStatus = .error; nextMagpieDetail = reason
        }

        let cal = calendar, useMagpie = useMagpieGateway, customBalanceEnabled = customAPIBalanceEnabled, customBalances = customBalancesUSD
        let computed = await Task.detached(priority: .utility) {
            Self.computeRefreshSummary(
                magpieResult: magpieResult,
                magpieStatus: nextMagpieStatus,
                magpieDetail: nextMagpieDetail,
                useMagpie: useMagpie,
                customAPIBalanceEnabled: customBalanceEnabled,
                customBalancesUSD: customBalances,
                directQuotas: directQuotas,
                localResult: localResult,
                calendar: cal,
                timestamp: now
            )
        }.value
        guard !Task.isCancelled, refreshGeneration == gen else { return }
        applyComputedRefreshSummary(computed, magpieStatus: nextMagpieStatus, magpieDetail: nextMagpieDetail, timestamp: now)
    }

    private func updateTimer() {
        guard shouldRunTimer else { stopTimer(); return }
        guard refreshTimer == nil else { return }
        let timer = Timer(timeInterval: refreshInterval, repeats: true) { [weak self] t in
            guard self != nil else { t.invalidate(); return }
            Task { @MainActor [weak self] in guard let self, self.shouldRunTimer, !self.isRefreshing else { return }; await self.executeRefresh() }
        }
        timer.tolerance = min(0.5, refreshInterval * 0.15)
        RunLoop.main.add(timer, forMode: .default)
        refreshTimer = timer
    }

    private func stopTimer() { refreshTimer?.invalidate(); refreshTimer = nil }

    private struct ComputedRefreshSummary: Sendable {
        let snapshots: [AIProviderSnapshot]
        let sessions: [AISessionSummary]
        let sessionCountsByProvider: [AIProviderKind: Int]
        let sortedSessionProviders: [AIProviderKind]
        let activeSessionCount: Int
        let hasWaitingApproval: Bool
        let todayTokens: AITokenBreakdown
        let todayEstimatedCostUSD: Double?
        let directConnectedProviderCount: Int
        let activeQuotaSourceSummary: String
    }

    nonisolated private static func computeRefreshSummary(
        magpieResult: MagpieFetchResult,
        magpieStatus: AIQuotaWindow.Status,
        magpieDetail: String?,
        useMagpie: Bool,
        customAPIBalanceEnabled: Bool,
        customBalancesUSD: [String: Double],
        directQuotas: [DirectProviderQuotaPayload],
        localResult: LocalAgentScanResult,
        calendar: Calendar,
        timestamp: Date
    ) -> ComputedRefreshSummary {
        let mergedSessions: [AISessionSummary]
        var magpieQuotas: [AIProviderKind: MagpieProviderQuotaPayload] = [:]
        var magpieUsage: [AIProviderKind: MagpieProviderUsagePayload] = [:]

        switch magpieResult {
        case let .connected(gw):
            gw.quotas.forEach { magpieQuotas[$0.provider] = $0 }; gw.usage.forEach { magpieUsage[$0.provider] = $0 }
            mergedSessions = Self.mergeSessions(gatewaySessions: gw.sessions, localSessions: localResult.sessions)
        case .disconnected, .error:
            mergedSessions = localResult.sessions
        }

        var directByProvider = localResult.providerQuotas
        for item in directQuotas {
            if let cur = directByProvider[item.provider], !Self.shouldPreferDirect(item, over: cur) { continue }
            directByProvider[item.provider] = item
        }

        var candidates = Set(AIProviderKind.trackedDefaultProviders)
        candidates.formUnion(directByProvider.keys); candidates.formUnion(magpieQuotas.keys); candidates.formUnion(magpieUsage.keys)
        candidates.formUnion(mergedSessions.map(\.provider)); candidates.formUnion(localResult.providerTokens.keys)

        let sessionsByProvider = Dictionary(grouping: mergedSessions, by: \.provider)
        let sessionCounts = sessionsByProvider.mapValues(\.count)
        let sortedProviders = sessionCounts.keys.sorted {
            $0.sortPriority != $1.sortPriority ? $0.sortPriority < $1.sortPriority : $0.rawValue < $1.rawValue
        }
        var newSnapshots: [AIProviderSnapshot] = []
        var directCount = 0, magpieCount = 0

        for provider in candidates {
            let pSess = sessionsByProvider[provider] ?? [], mQ = magpieQuotas[provider], dQ = directByProvider[provider], usage = magpieUsage[provider]
            let localTok = localResult.providerTokens[provider] ?? .zero
            let tokens = usage.flatMap { ($0.tokens != .zero || $0.estimatedCostUSD != nil) ? $0.tokens : nil } ?? localTok
            let estCost = usage?.estimatedCostUSD ?? localResult.providerCostsUSD[provider]

            let sessTodayTok = pSess.reduce(.zero) { sum, s in s.todayTokens.map { sum + $0 } ?? (calendar.isDate(s.updatedAt, inSameDayAs: timestamp) ? (sum + s.tokens) : sum) }
            let todayTok = localResult.todayProviderTokens[provider] ?? sessTodayTok
            let sessTodayCosts: [Double] = pSess.compactMap { $0.todayEstimatedCostUSD ?? (($0.todayTokens == nil && calendar.isDate($0.updatedAt, inSameDayAs: timestamp)) ? $0.estimatedCostUSD : nil) }
            let todayCost = usage?.todayEstimatedCostUSD ?? localResult.todayProviderCostsUSD[provider] ?? (sessTodayCosts.isEmpty ? nil : sessTodayCosts.reduce(0, +))

            let resolved = Self.resolveQuota(direct: dQ, magpie: mQ, magpieStatus: magpieStatus, magpieDetail: magpieDetail, useMagpie: useMagpie, hasLocalData: !pSess.isEmpty || tokens != .zero, hasUsage: usage != nil)
            if !AIProviderKind.trackedDefaultProviders.contains(provider) && resolved.status != .connected && resolved.windows.isEmpty && resolved.balanceText == nil && usage == nil && pSess.isEmpty { continue }
            if resolved.status == .connected {
                if resolved.source == .direct || resolved.source == .localCache { directCount += 1 } else if resolved.source == .magpie { magpieCount += 1 }
            }

            newSnapshots.append(AIProviderSnapshot(
                provider: provider, displayName: resolved.displayName ?? provider.displayName, planName: resolved.planName,
                connectionStatus: resolved.status, statusMessage: resolved.message, quotas: resolved.windows,
                tokens: tokens, estimatedCostUSD: estCost, todayTokens: todayTok, todayEstimatedCostUSD: todayCost,
                accountBalanceUSD: customAPIBalanceEnabled ? (customBalancesUSD[provider.rawValue] ?? resolved.balanceUSD) : nil,
                balanceDisplayText: resolved.balanceText, activeSessionCount: pSess.count(where: { $0.state.isActive }),
                hasWaitingApproval: pSess.contains(where: { $0.state == .waitingApproval }), source: resolved.source,
                updatedAt: resolved.updatedAt ?? pSess.map(\.updatedAt).max()
            ))
        }

        newSnapshots.sort {
            let l = $0.connectionStatus == .connected ? 0 : (($0.tokens != .zero || $0.activeSessionCount > 0) ? 1 : 2)
            let r = $1.connectionStatus == .connected ? 0 : (($1.tokens != .zero || $1.activeSessionCount > 0) ? 1 : 2)
            if l != r { return l < r }
            return $0.provider.sortPriority != $1.provider.sortPriority ? $0.provider.sortPriority < $1.provider.sortPriority : $0.provider.rawValue < $1.provider.rawValue
        }

        let newActive = mergedSessions.count(where: { $0.state.isActive }), newWaiting = mergedSessions.contains(where: { $0.state == .waitingApproval })
        let aggToday = newSnapshots.reduce(.zero) { $0 + $1.todayTokens }, knownCosts = newSnapshots.compactMap(\.todayEstimatedCostUSD)
        let summary = if directCount > 0 && magpieStatus == .connected { "直连 + Magpie" }
            else if directCount > 0 { "直连探测 (\(directCount))" }
            else if magpieStatus == .connected { magpieCount > 0 ? "Magpie (\(magpieCount))" : "Magpie 已连接" }
            else if case .error = magpieStatus { "网关异常" }
            else { useMagpie ? "仅本地日志" : "仅本地模式" }

        return ComputedRefreshSummary(
            snapshots: newSnapshots,
            sessions: mergedSessions,
            sessionCountsByProvider: sessionCounts,
            sortedSessionProviders: sortedProviders,
            activeSessionCount: newActive,
            hasWaitingApproval: newWaiting,
            todayTokens: aggToday,
            todayEstimatedCostUSD: !knownCosts.isEmpty ? knownCosts.reduce(0, +) : (aggToday == .zero ? 0.0 : nil),
            directConnectedProviderCount: directCount,
            activeQuotaSourceSummary: summary
        )
    }

    private func applyComputedRefreshSummary(_ computed: ComputedRefreshSummary, magpieStatus nextMagpieStatus: AIQuotaWindow.Status, magpieDetail nextMagpieDetail: String?, timestamp: Date) {
        let prevActive = activeSessionCount, prevWaiting = hasWaitingApproval
        if magpieStatus != nextMagpieStatus { magpieStatus = nextMagpieStatus }
        if magpieStatusDetail != nextMagpieDetail { magpieStatusDetail = nextMagpieDetail }
        if todayTokens != computed.todayTokens { todayTokens = computed.todayTokens }
        if todayEstimatedCostUSD != computed.todayEstimatedCostUSD { todayEstimatedCostUSD = computed.todayEstimatedCostUSD }
        if snapshots != computed.snapshots { snapshots = computed.snapshots }
        if sessions != computed.sessions { sessions = computed.sessions }
        if sessionCountsByProvider != computed.sessionCountsByProvider { sessionCountsByProvider = computed.sessionCountsByProvider }
        if sortedSessionProviders != computed.sortedSessionProviders { sortedSessionProviders = computed.sortedSessionProviders }
        if activeSessionCount != computed.activeSessionCount { activeSessionCount = computed.activeSessionCount }
        if hasWaitingApproval != computed.hasWaitingApproval { hasWaitingApproval = computed.hasWaitingApproval }
        if directConnectedProviderCount != computed.directConnectedProviderCount { directConnectedProviderCount = computed.directConnectedProviderCount }
        if activeQuotaSourceSummary != computed.activeQuotaSourceSummary { activeQuotaSourceSummary = computed.activeQuotaSourceSummary }
        lastUpdatedAt = timestamp

        if computed.activeSessionCount != prevActive { onActiveSessionCountChanged?(computed.activeSessionCount) }
        if computed.hasWaitingApproval != prevWaiting {
            onWaitingApprovalChanged?(computed.hasWaitingApproval)
            if computed.hasWaitingApproval && audioDuckOnWaitingApproval { onAudioDuckRequested?(4.0) }
        }
        emitKeepAwakeStateIfNeeded()
    }

    nonisolated private struct ResolvedQuota {
        let displayName, planName, message, balanceText: String?
        let status: AIQuotaWindow.Status; let windows: [AIQuotaWindow]; let balanceUSD: Double?; let source: AIDataSource; let updatedAt: Date?
    }

    nonisolated private static func resolveQuota(direct: DirectProviderQuotaPayload?, magpie: MagpieProviderQuotaPayload?, magpieStatus: AIQuotaWindow.Status, magpieDetail: String?, useMagpie: Bool, hasLocalData: Bool, hasUsage: Bool) -> ResolvedQuota {
        func mapD(_ d: DirectProviderQuotaPayload) -> ResolvedQuota { ResolvedQuota(displayName: d.displayName, planName: d.planName, message: d.statusMessage, balanceText: d.balanceDisplayText, status: d.status, windows: d.windows, balanceUSD: d.balanceUSD, source: d.source, updatedAt: d.updatedAt) }
        func mapM(_ m: MagpieProviderQuotaPayload) -> ResolvedQuota { ResolvedQuota(displayName: m.displayName, planName: m.planName, message: m.statusMessage, balanceText: m.balanceDisplayText, status: m.status, windows: m.windows, balanceUSD: m.balanceUSD, source: .magpie, updatedAt: m.updatedAt) }
        let dHas = direct.map { $0.status == .connected && (!$0.windows.isEmpty || $0.balanceDisplayText != nil) } ?? false
        let mHas = magpie.map { $0.status == .connected && (!$0.windows.isEmpty || $0.balanceDisplayText != nil) } ?? false
        if dHas, let direct {
            if direct.source == .direct {
                if mHas, let magpie, !magpie.windows.isEmpty, (magpie.updatedAt ?? .distantPast) > (direct.updatedAt ?? .distantPast) { return mapM(magpie) }
                return mapD(direct)
            }
            if mHas, let magpie { return mapM(magpie) }
            return mapD(direct)
        }
        if let magpie { return mapM(magpie) }
        if let direct { return mapD(direct) }
        if hasUsage { return ResolvedQuota(displayName: nil, planName: nil, message: "仅用量统计", balanceText: nil, status: .disconnected, windows: [], balanceUSD: nil, source: .magpie, updatedAt: nil) }
        let msg = magpieStatus == .error ? magpieDetail : (hasLocalData ? "Magpie 未连接 · 本地日志" : (useMagpie ? "未连接" : "未探测到配额"))
        return ResolvedQuota(displayName: nil, planName: nil, message: msg, balanceText: nil, status: magpieStatus == .error ? .error : .disconnected, windows: [], balanceUSD: nil, source: hasLocalData ? .localLogs : .unavailable, updatedAt: nil)
    }

    nonisolated private static func shouldPreferDirect(_ cand: DirectProviderQuotaPayload, over cur: DirectProviderQuotaPayload) -> Bool {
        if (cand.source == .direct) != (cur.source == .direct) { return cand.source == .direct }
        let cc = cand.status == .connected && (!cand.windows.isEmpty || cand.balanceDisplayText != nil)
        let ec = cur.status == .connected && (!cur.windows.isEmpty || cur.balanceDisplayText != nil)
        return cc != ec ? cc : (cand.updatedAt ?? .distantPast) > (cur.updatedAt ?? .distantPast)
    }

    private func emitKeepAwakeStateIfNeeded() {
        let shouldHold = isStarted && autoKeepAwakeOnActiveAI && activeSessionCount > 0
        guard shouldHold != lastEmittedKeepAwakeActive else { return }
        lastEmittedKeepAwakeActive = shouldHold
        onKeepAwakePreferenceChanged?(shouldHold, shouldHold ? "AI 会话运行中 (\(activeSessionCount))" : nil)
    }

    nonisolated private static func mergeSessions(gatewaySessions: [AISessionSummary], localSessions: [AISessionSummary]) -> [AISessionSummary] {
        var seen: Set<String> = []
        return (localSessions + gatewaySessions).filter { s in
            let pfx = "\(s.provider.rawValue):"
            let raw = s.id.hasPrefix(pfx) ? String(s.id.dropFirst(pfx.count)) : s.id
            return seen.insert("\(s.provider.rawValue)|\(raw)").inserted
        }.sorted {
            if $0.state.sortPriority != $1.state.sortPriority { return $0.state.sortPriority < $1.state.sortPriority }
            return $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id
        }
    }
}
