import Foundation

protocol HTTPTransport: Sendable { func data(for request: URLRequest) async throws -> (Data, URLResponse) }

struct URLSessionHTTPTransport: HTTPTransport {
    static let shared = URLSessionHTTPTransport(timeout: MagpieGatewayClient.defaultTimeout)
    private let session: URLSession

    init(timeout: TimeInterval = 2.5) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout; cfg.timeoutIntervalForResource = timeout
        cfg.waitsForConnectivity = false; cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) { try await session.data(for: request) }
}

struct MagpieProviderQuotaPayload: Equatable, Sendable {
    let provider: AIProviderKind
    let displayName, planName, statusMessage, balanceDisplayText: String?
    let status: AIQuotaWindow.Status
    let windows: [AIQuotaWindow]
    let balanceUSD: Double?
    let updatedAt: Date?

    init(
        provider: AIProviderKind, displayName: String?, planName: String? = nil, status: AIQuotaWindow.Status,
        statusMessage: String?, windows: [AIQuotaWindow], balanceUSD: Double?, balanceDisplayText: String? = nil, updatedAt: Date?
    ) {
        self.provider = provider; self.displayName = displayName; self.planName = planName; self.status = status
        self.statusMessage = statusMessage; self.windows = windows; self.balanceUSD = balanceUSD
        self.balanceDisplayText = balanceDisplayText; self.updatedAt = updatedAt
    }
}

struct MagpieProviderUsagePayload: Equatable, Sendable {
    let provider: AIProviderKind
    let tokens: AITokenBreakdown
    let estimatedCostUSD, todayEstimatedCostUSD: Double?
    let sessions: [AISessionSummary]

    init(provider: AIProviderKind, tokens: AITokenBreakdown, estimatedCostUSD: Double?, todayEstimatedCostUSD: Double? = nil, sessions: [AISessionSummary]) {
        self.provider = provider; self.tokens = tokens; self.estimatedCostUSD = estimatedCostUSD
        self.todayEstimatedCostUSD = todayEstimatedCostUSD; self.sessions = sessions
    }
}

struct MagpieGatewaySnapshot: Equatable, Sendable {
    let quotas: [MagpieProviderQuotaPayload]
    let usage: [MagpieProviderUsagePayload]
    let sessions: [AISessionSummary]
    let fetchedAt: Date
}

enum MagpieFetchResult: Equatable, Sendable { case connected(MagpieGatewaySnapshot), disconnected(reason: String), error(reason: String) }
protocol MagpieGatewayClientProtocol: Sendable { func fetchSnapshot(baseURL: URL, now: Date) async -> MagpieFetchResult }

struct MagpieGatewayClient: MagpieGatewayClientProtocol, Sendable {
    static let defaultBaseURL = URL(string: "http://127.0.0.1:3425")!
    static let defaultTimeout: TimeInterval = 2.5

    enum MagpieClientError: Error, Equatable { case disconnected(String), httpError(Int), invalidPayload(String) }
    private enum EndpointOutcome<T: Sendable>: Sendable { case success(T), disconnected(String), error(String) }

    private let transport: any HTTPTransport
    private let timeout: TimeInterval
    private let pricingCatalog: TokenPricingCatalog
    private let staleInterval: TimeInterval

    init(
        transport: any HTTPTransport = URLSessionHTTPTransport.shared, timeout: TimeInterval = defaultTimeout,
        pricingCatalog: TokenPricingCatalog = TokenPricingCatalog(), staleInterval: TimeInterval = 600
    ) {
        self.transport = transport; self.timeout = timeout; self.pricingCatalog = pricingCatalog; self.staleInterval = staleInterval
    }

    func fetchSnapshot(baseURL: URL = defaultBaseURL, now: Date = Date()) async -> MagpieFetchResult {
        guard let scheme = baseURL.scheme?.lowercased(), scheme == "http" || scheme == "https", baseURL.host != nil else {
            return .disconnected(reason: "网关地址无效")
        }
        async let qOut = fetchEndpoint(url: endpointURL(baseURL, "/v1/magpie/quotas")) { try Self.parseQuotas(data: $0, now: now) }
        async let uOut = fetchEndpoint(url: endpointURL(baseURL, "/v1/magpie/usage")) { try Self.parseUsage(data: $0, pricingCatalog: pricingCatalog, staleInterval: staleInterval, now: now) }
        switch await (qOut, uOut) {
        case let (.success(q), .success(u)): return .connected(MagpieGatewaySnapshot(quotas: q, usage: u.providers, sessions: u.sessions, fetchedAt: now))
        case let (.success(q), _): return .connected(MagpieGatewaySnapshot(quotas: q, usage: [], sessions: [], fetchedAt: now))
        case let (_, .success(u)): return .connected(MagpieGatewaySnapshot(quotas: [], usage: u.providers, sessions: u.sessions, fetchedAt: now))
        case let (.disconnected(r), .disconnected): return .disconnected(reason: r)
        case let (.error(r), _), let (_, .error(r)): return .error(reason: r)
        }
    }

    func fetchQuotas(baseURL: URL = defaultBaseURL, now: Date = Date()) async throws -> [MagpieProviderQuotaPayload] {
        try Self.parseQuotas(data: try await performGET(url: endpointURL(baseURL, "/v1/magpie/quotas")), now: now)
    }

    func fetchUsage(baseURL: URL = defaultBaseURL, now: Date = Date()) async throws -> (providers: [MagpieProviderUsagePayload], sessions: [AISessionSummary]) {
        try Self.parseUsage(data: try await performGET(url: endpointURL(baseURL, "/v1/magpie/usage")), pricingCatalog: pricingCatalog, staleInterval: staleInterval, now: now)
    }

    private func endpointURL(_ baseURL: URL, _ path: String) -> URL {
        baseURL.appendingPathComponent(path.hasPrefix("/") ? String(path.dropFirst()) : path)
    }

    private func fetchEndpoint<T: Sendable>(url: URL, parse: (Data) throws -> T) async -> EndpointOutcome<T> {
        do { return .success(try parse(try await performGET(url: url))) }
        catch let e as MagpieClientError {
            switch e { case let .disconnected(r): return .disconnected(r); case let .httpError(c): return .error("HTTP \(c)"); case let .invalidPayload(d): return .error(d) }
        } catch { return Self.isDisconnectedError(error) ? .disconnected(error.localizedDescription) : .error(error.localizedDescription) }
    }

    private func performGET(url: URL) async throws -> Data {
        var req = URLRequest(url: url); req.httpMethod = "GET"; req.timeoutInterval = timeout; req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await transport.data(for: req) }
        catch { if Self.isDisconnectedError(error) { throw MagpieClientError.disconnected(error.localizedDescription) }; throw error }
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) { throw MagpieClientError.httpError(http.statusCode) }
        return data
    }

    private static func isDisconnectedError(_ error: Error) -> Bool {
        if let u = error as? URLError, [.cannotConnectToHost, .timedOut, .networkConnectionLost, .cannotFindHost, .notConnectedToInternet, .dnsLookupFailed].contains(u.code) { return true }
        let n = error as NSError
        return n.domain == NSPOSIXErrorDomain && (n.code == Int(ECONNREFUSED) || n.code == Int(ETIMEDOUT))
    }

    static func parseQuotas(data: Data, now: Date = Date()) throws -> [MagpieProviderQuotaPayload] {
        guard !data.isEmpty else { return [] }
        let entries: [[String: Any]]
        if let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] { entries = arr }
        else if let root = AIJSON.object(from: data) {
            entries = (root["data"] as? [[String: Any]]) ?? (root["providers"] as? [[String: Any]]) ?? (root["quotas"] as? [[String: Any]]) ?? (root["provider"] != nil ? [root] : [])
        } else { throw MagpieClientError.invalidPayload("Quotas 响应格式无效") }
        return groupQuotaEntries(entries, defaultStatusMessage: nil)
    }

    static func parseLocalQuotasCache(data: Data, now: Date = Date()) throws -> [MagpieProviderQuotaPayload] {
        guard !data.isEmpty, let root = AIJSON.object(from: data) else { return [] }
        if root["data"] != nil || root["providers"] != nil || root["quotas"] != nil { return try parseQuotas(data: data, now: now) }
        var grouped: [(String, [String: Any])] = []
        for k in root.keys.sorted() {
            guard let rec = root[k] as? [String: Any] else { continue }
            var e = (rec["quota"] as? [String: Any]) ?? rec
            if e["readAt"] == nil, e["updatedAt"] == nil, let at = rec["at"] { e["readAt"] = at }
            if e["account"] == nil, e["provider"] == nil { e["provider"] = k }
            grouped.append((k, e))
        }
        return groupQuotaEntries(grouped.map(\.1), accountKeys: grouped.map(\.0), defaultStatusMessage: nil)
    }

    private static func groupQuotaEntries(_ entries: [[String: Any]], accountKeyHint: [String]? = nil, accountKeys: [String]? = nil, defaultStatusMessage: String?) -> [MagpieProviderQuotaPayload] {
        let resolvedKeys = accountKeys ?? accountKeyHint
        struct Pending {
            var provider: AIProviderKind; var displayName, planName, statusMessage, balanceDisplayText: String?
            var status: AIQuotaWindow.Status; var balanceUSD: Double?; var updatedAt: Date?
            var accountTags: Set<String>; var perAccountWindows: [(account: String?, windows: [AIQuotaWindow])]
        }
        var order: [AIProviderKind] = [], grouped: [AIProviderKind: Pending] = [:]

        for (i, entry) in entries.enumerated() {
            let provider = resolveProvider(in: entry); guard isKnownProvider(provider) else { continue }
            let tag = extractAccountTag(from: entry) ?? resolvedKeys.flatMap { i < $0.count ? extractAccountTag(from: ["provider": $0[i]]) : nil }
            let disp = AIJSON.string(in: entry, keys: ["displayName", "display_name", "name"]), plan = AIJSON.string(in: entry, keys: ["plan", "planName", "plan_name", "tier"])
            let rawW = (entry["windows"] as? [[String: Any]]) ?? (entry["quotas"] as? [[String: Any]]) ?? []
            var status = parseStatus(AIJSON.string(in: entry, keys: ["status", "connectionStatus", "connection_status"]) ?? "connected")
            let kind = AIJSON.string(in: entry, keys: ["kind"])?.lowercased(), (balUSD, balText) = parseBalance(in: entry)
            let updatedAt = AIJSON.date(in: entry, keys: ["updatedAt", "updated_at", "readAt", "read_at", "at", "timestamp"])
            let parsedW = rawW.enumerated().compactMap { parseWindow($1, index: $0, defaultStatus: status) }
            if status == .error && parsedW.isEmpty && balUSD == nil && balText == nil && kind != "balance" { continue }
            let msg = AIJSON.string(in: entry, keys: ["statusMessage", "status_message", "message", "error"]) ?? defaultStatusMessage
            if kind == "balance", status == .connected, balUSD == nil && balText == nil { status = .disconnected }

            if var ex = grouped[provider] {
                ex.planName = ex.planName ?? plan; ex.balanceUSD = ex.balanceUSD ?? balUSD; ex.balanceDisplayText = ex.balanceDisplayText ?? balText
                ex.updatedAt = max(ex.updatedAt ?? .distantPast, updatedAt ?? .distantPast); if ex.updatedAt == .distantPast { ex.updatedAt = nil }
                if status == .connected { ex.status = .connected; ex.statusMessage = nil }
                if let tag { ex.accountTags.insert(tag) }
                ex.perAccountWindows.append((tag, parsedW)); grouped[provider] = ex
            } else {
                order.append(provider)
                grouped[provider] = Pending(provider: provider, displayName: disp, planName: plan, statusMessage: msg, balanceDisplayText: balText, status: status, balanceUSD: balUSD, updatedAt: updatedAt, accountTags: tag.map { [$0] } ?? [], perAccountWindows: [(tag, parsedW)])
            }
        }

        return order.compactMap { provider -> MagpieProviderQuotaPayload? in
            guard let item = grouped[provider] else { return nil }
            let multi = item.accountTags.count > 1 || item.perAccountWindows.count > 1
            var merged: [AIQuotaWindow] = []
            for (idx, pair) in item.perAccountWindows.enumerated() {
                for w in pair.windows {
                    if multi, let t = pair.account, !t.isEmpty {
                        let short = t.split(separator: "@").first.map(String.init) ?? t
                        merged.append(AIQuotaWindow(id: "\(t)-\(idx)-\(w.id)", label: "\(w.label) · \(short)", usedFraction: w.usedFraction, resetsAt: w.resetsAt, status: w.status, detailMessage: w.detailMessage))
                    } else { merged.append(w) }
                }
            }
            return MagpieProviderQuotaPayload(provider: item.provider, displayName: item.displayName, planName: item.planName, status: item.status, statusMessage: item.statusMessage, windows: merged, balanceUSD: item.balanceUSD, balanceDisplayText: item.balanceDisplayText, updatedAt: item.updatedAt)
        }
    }

    static func parseUsage(data: Data, pricingCatalog: TokenPricingCatalog = TokenPricingCatalog(), staleInterval: TimeInterval = 600, now: Date = Date()) throws -> (providers: [MagpieProviderUsagePayload], sessions: [AISessionSummary]) {
        guard !data.isEmpty else { return ([], []) }
        guard let root = AIJSON.object(from: data) else { throw MagpieClientError.invalidPayload("Usage 响应格式无效") }
        let rawProviders = (root["accounts"] as? [[String: Any]]) ?? (root["providers"] as? [[String: Any]]) ?? (root["data"] as? [[String: Any]]) ?? []
        var parsedSessions: [AISessionSummary] = [], groupedSessions: [AIProviderKind: [AISessionSummary]] = [:]
        for item in (root["sessions"] as? [[String: Any]] ?? []) {
            guard let s = parseSession(item, pricingCatalog: pricingCatalog, staleInterval: staleInterval, now: now) else { continue }
            parsedSessions.append(s); groupedSessions[s.provider, default: []].append(s)
        }

        struct UsageAgg { var tokens = AITokenBreakdown.zero; var totalCost = 0.0; var hasCost = false; var todayCost = 0.0; var hasTodayCost = false; var sessions: [AISessionSummary] = [] }
        var order: [AIProviderKind] = [], byP: [AIProviderKind: UsageAgg] = [:]

        for entry in rawProviders {
            let model = AIJSON.string(in: entry, keys: ["model", "modelID", "model_id"])
            guard !isSynthetic(entry, model: model) else { continue }
            let provider = resolveProvider(in: entry); guard isKnownProvider(provider) else { continue }
            let tokens = AIJSON.standardTokens(from: (entry["tokens"] as? [String: Any]) ?? entry)
            let cost = AIJSON.double(in: entry, keys: ["estimatedCostUSD", "estimated_cost_usd", "costUSD", "cost_usd", "cost"]) ?? pricingCatalog.estimatedCostUSD(for: tokens, model: model)
            let todayCost = AIJSON.double(in: entry, keys: ["todayEstimatedCostUSD", "today_estimated_cost_usd", "todayCostUSD", "today_cost"])
            let localSess = (entry["sessions"] as? [[String: Any]] ?? []).compactMap { parseSession($0, defaultProvider: provider, pricingCatalog: pricingCatalog, staleInterval: staleInterval, now: now) }
            parsedSessions.append(contentsOf: localSess)

            var agg = byP[provider] ?? UsageAgg()
            if byP[provider] == nil { order.append(provider) }
            agg.tokens = agg.tokens + tokens
            if let cost, cost >= 0 { agg.totalCost += cost; agg.hasCost = true }
            if let todayCost, todayCost >= 0 { agg.todayCost += todayCost; agg.hasTodayCost = true }
            agg.sessions.append(contentsOf: localSess); byP[provider] = agg
        }
        for (p, list) in groupedSessions where byP[p] == nil { order.append(p); byP[p] = UsageAgg(sessions: list) }

        let providers = order.compactMap { p -> MagpieProviderUsagePayload? in
            guard let agg = byP[p] else { return nil }
            return MagpieProviderUsagePayload(provider: p, tokens: agg.tokens, estimatedCostUSD: agg.hasCost ? agg.totalCost : nil, todayEstimatedCostUSD: agg.hasTodayCost ? agg.todayCost : nil, sessions: agg.sessions + (groupedSessions[p] ?? []))
        }
        return (providers, parsedSessions)
    }

    private static func isSynthetic(_ d: [String: Any], model: String?) -> Bool {
        TokenPricingCatalog.isSyntheticEntry(model: model, messageID: AIJSON.string(in: d, keys: ["message_id", "messageId", "id"]), rawType: AIJSON.string(in: d, keys: ["type", "kind"]), source: AIJSON.string(in: d, keys: ["source"]), isSyntheticFlag: AIJSON.bool(in: d, keys: ["is_synthetic", "isSynthetic"]) ?? false)
    }

    private static func resolveProvider(in entry: [String: Any]) -> AIProviderKind {
        AIProviderKind.normalized(from: AIJSON.string(in: entry, keys: ["provider", "account", "agent", "vendor", "id", "name"]) ?? "")
    }

    private static func isKnownProvider(_ provider: AIProviderKind) -> Bool {
        !provider.rawValue.isEmpty && !provider.rawValue.contains("<synthetic>") && provider.rawValue != "unknown"
    }

    private static func extractAccountTag(from entry: [String: Any]) -> String? {
        for key in ["provider", "account", "id"] {
            guard let raw = AIJSON.string(entry[key]), let slash = raw.firstIndex(of: "/") else { continue }
            let suffix = String(raw[raw.index(after: slash)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !suffix.isEmpty { return suffix }
        }
        return AIJSON.string(in: entry, keys: ["email", "accountName", "account_name"])
    }

    private static func parseBalance(in entry: [String: Any]) -> (Double?, String?) {
        if let num = AIJSON.double(in: entry, keys: ["accountBalanceUSD", "account_balance_usd", "balanceUSD", "balance_usd"]) { return (num, nil) }
        if let str = AIJSON.string(in: entry, keys: ["balance", "balanceText", "balance_text", "remainingBalance"]) {
            let num = str.hasPrefix("$") ? Double(str.trimmingCharacters(in: CharacterSet(charactersIn: "$¥€£ "))) : nil
            return (num.flatMap { $0.isFinite ? $0 : nil }, str)
        }
        if let rawBal = AIJSON.double(entry["balance"]) { return (rawBal, nil) }
        return (nil, nil)
    }

    private static func parseWindow(_ dict: [String: Any], index: Int, defaultStatus: AIQuotaWindow.Status) -> AIQuotaWindow? {
        if AIJSON.bool(dict["text"]) == true { return nil }
        if let disp = AIJSON.string(dict["display"])?.lowercased(), disp == "unknown" || disp == "n/a" { return nil }
        let label = AIJSON.string(in: dict, keys: ["label", "name", "window", "id"]) ?? "Window \(index + 1)"
        let id = AIJSON.string(in: dict, keys: ["id", "windowId", "window_id", "name"]) ?? label
        let status = AIJSON.string(in: dict, keys: ["status", "connectionStatus"]).map(parseStatus) ?? defaultStatus
        let usedFraction: Double? = {
            if let f = AIJSON.double(in: dict, keys: ["usedFraction", "used_fraction"]) { return f }
            if let p = AIJSON.double(in: dict, keys: ["usedPercent", "used_percent", "usedPercentage", "used"]) { return p > 1.0 ? p / 100.0 : p }
            if let rf = AIJSON.double(in: dict, keys: ["remainingFraction", "remaining_fraction"]) { return 1.0 - rf }
            if let rp = AIJSON.double(in: dict, keys: ["remainingPercent", "remaining_percent", "remaining"]) { return 1.0 - (rp > 1.0 ? rp / 100.0 : rp) }
            return nil
        }()
        return AIQuotaWindow(id: id, label: label, usedFraction: usedFraction, resetsAt: AIJSON.date(in: dict, keys: ["resetsAt", "resets_at", "resetTime", "reset_time", "resetAt"]), status: status, detailMessage: AIJSON.string(in: dict, keys: ["detailMessage", "detail_message", "message"]))
    }

    private static func parseSession(_ dict: [String: Any], defaultProvider: AIProviderKind? = nil, pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, now: Date) -> AISessionSummary? {
        let model = AIJSON.string(in: dict, keys: ["model", "modelID", "model_id"])
        guard !isSynthetic(dict, model: model),
              let updatedAt = AIJSON.date(in: dict, keys: ["updatedAt", "updated_at", "timestamp", "createdAt", "created_at"]),
              let rawState = AIJSON.string(in: dict, keys: ["state", "status"]) else { return nil }
        let provider = defaultProvider ?? resolveProvider(in: dict); guard isKnownProvider(provider) else { return nil }
        let rawID = AIJSON.string(in: dict, keys: ["id", "session_id", "sessionId"]) ?? UUID().uuidString
        var state = parseSessionState(rawState); if now.timeIntervalSince(updatedAt) > staleInterval { state = .stale }
        let tokens = AIJSON.standardTokens(from: (dict["tokens"] as? [String: Any]) ?? (dict["usage"] as? [String: Any]) ?? dict)
        let cost = AIJSON.double(in: dict, keys: ["estimatedCostUSD", "estimated_cost_usd", "cost"]) ?? pricingCatalog.estimatedCostUSD(for: tokens, model: model)
        var fill = AIJSON.double(in: dict, keys: ["contextFillFraction", "context_fill_fraction"])
        if fill == nil, let win = pricingCatalog.contextWindowTokens(for: model), win > 0, tokens.totalTokens > 0 { fill = min(max(Double(tokens.totalTokens) / Double(win), 0), 1) }
        return AISessionSummary(id: "\(provider.rawValue):\(rawID)", provider: provider, title: AIJSON.string(in: dict, keys: ["title", "name", "summary"]) ?? rawID, projectPath: AIJSON.string(in: dict, keys: ["projectPath", "project_path", "cwd"]), gitBranch: AIJSON.string(in: dict, keys: ["gitBranch", "git_branch", "branch"]), state: state, contextFillFraction: fill, tokens: tokens, estimatedCostUSD: cost, todayEstimatedCostUSD: AIJSON.double(in: dict, keys: ["todayEstimatedCostUSD", "today_estimated_cost_usd"]), updatedAt: updatedAt, terminalBundleID: AIJSON.string(in: dict, keys: ["terminalBundleID", "terminal_bundle_id"]), modelID: model, source: .magpie)
    }

    private static func parseStatus(_ raw: String) -> AIQuotaWindow.Status {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "connected", "ok", "active", "online": .connected; case "error", "failed", "rate_limited": .error; default: .disconnected
        }
    }

    private static func parseSessionState(_ raw: String?) -> AISessionSummary.State {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "waiting_approval", "waitingapproval", "waiting": .waitingApproval; case "compacting": .compacting
        case "completed", "done", "idle", "finished": .completed; case "stale", "expired", "timeout": .stale; default: .running
        }
    }
}
