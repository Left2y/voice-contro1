import Darwin
import Foundation
import os

struct LocalAgentDirectoryConfig: Equatable, Sendable {
    let claudeBaseURL, codexBaseURL, cursorBaseURL, antigravityBaseURL: URL
    let antigravityCLIBaseURL, t3ProvidersBaseURL, opencodeDataBaseURL, cursorAppSupportBaseURL, geminiBaseURL: URL?

    init(
        claudeBaseURL: URL, codexBaseURL: URL, cursorBaseURL: URL, antigravityBaseURL: URL,
        antigravityCLIBaseURL: URL? = nil, t3ProvidersBaseURL: URL? = nil,
        opencodeDataBaseURL: URL? = nil, cursorAppSupportBaseURL: URL? = nil, geminiBaseURL: URL? = nil
    ) {
        self.claudeBaseURL = claudeBaseURL; self.codexBaseURL = codexBaseURL; self.cursorBaseURL = cursorBaseURL
        self.antigravityBaseURL = antigravityBaseURL; self.antigravityCLIBaseURL = antigravityCLIBaseURL
        self.t3ProvidersBaseURL = t3ProvidersBaseURL; self.opencodeDataBaseURL = opencodeDataBaseURL
        self.cursorAppSupportBaseURL = cursorAppSupportBaseURL; self.geminiBaseURL = geminiBaseURL
    }

    static var defaultUserConfig: LocalAgentDirectoryConfig {
        let h = FileManager.default.homeDirectoryForCurrentUser, g = h.appendingPathComponent(".gemini", isDirectory: true)
        return LocalAgentDirectoryConfig(
            claudeBaseURL: h.appendingPathComponent(".claude", isDirectory: true), codexBaseURL: h.appendingPathComponent(".codex", isDirectory: true),
            cursorBaseURL: h.appendingPathComponent(".cursor", isDirectory: true), antigravityBaseURL: g.appendingPathComponent("antigravity", isDirectory: true),
            antigravityCLIBaseURL: g.appendingPathComponent("antigravity-cli", isDirectory: true), t3ProvidersBaseURL: h.appendingPathComponent(".t3/userdata/providers", isDirectory: true),
            opencodeDataBaseURL: h.appendingPathComponent(".local/share/opencode", isDirectory: true), cursorAppSupportBaseURL: h.appendingPathComponent("Library/Application Support/Cursor", isDirectory: true), geminiBaseURL: g
        )
    }
}

struct LocalAgentScanResult: Equatable, Sendable {
    let sessions: [AISessionSummary]
    let providerTokens, todayProviderTokens: [AIProviderKind: AITokenBreakdown]
    let providerCostsUSD, todayProviderCostsUSD: [AIProviderKind: Double]
    let providerQuotas: [AIProviderKind: DirectProviderQuotaPayload]
    let scannedAt: Date

    init(
        sessions: [AISessionSummary], providerTokens: [AIProviderKind: AITokenBreakdown], providerCostsUSD: [AIProviderKind: Double],
        todayProviderTokens: [AIProviderKind: AITokenBreakdown] = [:], todayProviderCostsUSD: [AIProviderKind: Double] = [:],
        providerQuotas: [AIProviderKind: DirectProviderQuotaPayload] = [:], scannedAt: Date
    ) {
        self.sessions = sessions; self.providerTokens = providerTokens; self.providerCostsUSD = providerCostsUSD
        self.todayProviderTokens = todayProviderTokens; self.todayProviderCostsUSD = todayProviderCostsUSD
        self.providerQuotas = providerQuotas; self.scannedAt = scannedAt
    }

    static let empty = LocalAgentScanResult(sessions: [], providerTokens: [:], providerCostsUSD: [:], scannedAt: .distantPast)
}

protocol LocalAgentSessionParsing: Sendable { func scan(now: Date) async -> LocalAgentScanResult }
private protocol LineCountTracking { var parsedLineCount: Int { get } }

private enum IncrementalJSONLCache {
    private struct FileStatKey: Hashable, Sendable { let dev: Int32; let ino: UInt64 }
    private struct AnyState: @unchecked Sendable { let value: Any }
    private struct Entry: Sendable {
        let kind, path: String; let fileSize: Int64; let mtimeSec, mtimeNsec: Int; let committedOffset: Int64
        let committedState: AnyState; let fullState: AnyState?; var tick: UInt64
    }
    private struct Storage { var entries: [FileStatKey: Entry] = [:]; var tick: UInt64 = 0 }
    private static let lock = OSAllocatedUnfairLock(initialState: Storage()), maxEntries = 512

    static func parse<State>(url: URL, kind: String, initial: () -> State, applyLine: (inout State, [String: Any], Int) -> Void) -> (state: State, modDate: Date)? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK); guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        guard let st: Darwin.stat = withUnsafeTemporaryAllocation(of: Darwin.stat.self, capacity: 1, { b in b.baseAddress.flatMap { Darwin.fstat(fd, $0) == 0 ? b[0] : nil } }),
              (st.st_mode & S_IFMT) == S_IFREG else { return nil }

        let key = FileStatKey(dev: st.st_dev, ino: st.st_ino), size = Int64(st.st_size)
        let mtSec = st.st_mtimespec.tv_sec, mtNsec = st.st_mtimespec.tv_nsec
        let modDate = Date(timeIntervalSince1970: Double(mtSec) + Double(mtNsec) / 1_000_000_000)

        let existing = lock.withLock { s -> Entry? in
            guard var e = s.entries[key], e.kind == kind, e.path == url.path else { return nil }
            s.tick &+= 1; e.tick = s.tick; s.entries[key] = e; return e
        }
        if let existing, existing.fileSize == size, existing.mtimeSec == mtSec, existing.mtimeNsec == mtNsec,
           let cached = (existing.fullState ?? existing.committedState).value as? State { return (cached, modDate) }

        let startOffset: Int64
        let canResume: Bool
        var committed: State
        if let existing, size >= existing.committedOffset, let prevState = existing.committedState.value as? State {
            canResume = true
            startOffset = existing.committedOffset
            committed = prevState
        } else {
            canResume = false
            startOffset = 0
            committed = initial()
        }
        guard size > startOffset else { return size == 0 ? nil : (committed, modDate) }

        let toRead = Int(min(size - startOffset, 32 * 1024 * 1024))
        var buf = Data(count: toRead), totalRead = 0
        buf.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            while totalRead < toRead {
                let n = Darwin.pread(fd, base.advanced(by: totalRead), toRead - totalRead, off_t(startOffset) + off_t(totalRead))
                if n <= 0 { break }; totalRead += n
            }
        }
        guard totalRead > 0 else { return (committed, modDate) }
        if totalRead < buf.count { buf.count = totalRead }

        var newCommittedOffset = startOffset, tailStart = 0, idx = 0
        var lineIdx = (canResume ? (committed as? LineCountTracking)?.parsedLineCount : nil) ?? 0
        while let nl = buf[idx...].firstIndex(of: 0x0A) {
            let slice = Data(buf[idx..<nl])
            if let dict = AIJSON.object(fromLineData: slice) { applyLine(&committed, dict, lineIdx); lineIdx += 1 }
            else if slice.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }) { lineIdx += 1 }
            newCommittedOffset = startOffset + Int64(nl + 1); idx = nl + 1; tailStart = idx
        }

        var fullBox: AnyState?, returned = committed
        if tailStart < buf.count {
            let tail = Data(buf[tailStart...])
            if tail.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }) {
                var transient = committed
                if let dict = AIJSON.object(fromLineData: tail) { applyLine(&transient, dict, lineIdx) }
                returned = transient; fullBox = AnyState(value: transient)
            }
        }

        let finalOffset = newCommittedOffset, committedBox = AnyState(value: committed), finalFullBox = fullBox, filePath = url.path
        lock.withLock { s in
            s.tick &+= 1
            s.entries[key] = Entry(kind: kind, path: filePath, fileSize: size, mtimeSec: mtSec, mtimeNsec: mtNsec, committedOffset: finalOffset, committedState: committedBox, fullState: finalFullBox, tick: s.tick)
            if s.entries.count > maxEntries {
                for (vk, _) in s.entries.sorted(by: { $0.value.tick < $1.value.tick }).prefix(s.entries.count - maxEntries + 64) { s.entries.removeValue(forKey: vk) }
            }
        }
        return (returned, modDate)
    }
}

struct LocalAgentSessionParser: LocalAgentSessionParsing, Sendable {
    static let defaultStaleInterval: TimeInterval = 600, defaultMaxFilesPerProvider = 40
    private static let skippedDirs: Set<String> = ["extensions", "cachedextensionvsixs", "cache", "code cache", "browser_recordings", "worktrees", "node_modules", "bin", "lib"]

    private let directories: LocalAgentDirectoryConfig; private let pricingCatalog: TokenPricingCatalog
    private let staleInterval: TimeInterval; private let maxFilesPerProvider: Int; private let calendar: Calendar

    init(
        directories: LocalAgentDirectoryConfig = .defaultUserConfig, pricingCatalog: TokenPricingCatalog = TokenPricingCatalog(),
        staleInterval: TimeInterval = defaultStaleInterval, maxFilesPerProvider: Int = defaultMaxFilesPerProvider, calendar: Calendar = .autoupdatingCurrent
    ) {
        self.directories = directories; self.pricingCatalog = pricingCatalog; self.staleInterval = staleInterval
        self.maxFilesPerProvider = max(maxFilesPerProvider, 1); self.calendar = calendar
    }

    func scan(now: Date = Date()) async -> LocalAgentScanResult {
        let (d, p, s, m, c) = (directories, pricingCatalog, staleInterval, maxFilesPerProvider, calendar)
        return await Task.detached(priority: .utility) { Self.scanSync(directories: d, pricingCatalog: p, staleInterval: s, maxFilesPerProvider: m, calendar: c, now: now) }.value
    }

    static func scanSync(
        directories: LocalAgentDirectoryConfig, pricingCatalog: TokenPricingCatalog = TokenPricingCatalog(),
        staleInterval: TimeInterval = defaultStaleInterval, maxFilesPerProvider: Int = defaultMaxFilesPerProvider,
        calendar: Calendar = .autoupdatingCurrent, now: Date = Date()
    ) -> LocalAgentScanResult {
        var sessions = scanClaudeProjects(baseURL: directories.claudeBaseURL, pricingCatalog: pricingCatalog, staleInterval: staleInterval, maxFiles: maxFilesPerProvider, calendar: calendar, now: now)
        var providerQuotas: [AIProviderKind: DirectProviderQuotaPayload] = [:]
        let codex = scanCodexSessions(baseURL: directories.codexBaseURL, pricingCatalog: pricingCatalog, staleInterval: staleInterval, maxFiles: maxFilesPerProvider, calendar: calendar, now: now)
        sessions.append(contentsOf: codex.sessions); if let q = codex.quota { providerQuotas[.codex] = q }
        sessions.append(contentsOf: scanCursorSessions(cursorBaseURL: directories.cursorBaseURL, cursorAppSupportBaseURL: directories.cursorAppSupportBaseURL, pricingCatalog: pricingCatalog, staleInterval: staleInterval, maxFiles: maxFilesPerProvider, calendar: calendar, now: now))
        sessions.append(contentsOf: scanAntigravityAllSources(directories: directories, pricingCatalog: pricingCatalog, staleInterval: staleInterval, maxFiles: maxFilesPerProvider, calendar: calendar, now: now))
        if let oc = directories.opencodeDataBaseURL { sessions.append(contentsOf: scanOpenCodeSessions(baseURL: oc, pricingCatalog: pricingCatalog, staleInterval: staleInterval, calendar: calendar, now: now)) }
        if let gem = directories.geminiBaseURL { sessions.append(contentsOf: scanGeminiCLISessions(baseURL: gem, pricingCatalog: pricingCatalog, staleInterval: staleInterval, maxFiles: maxFilesPerProvider, calendar: calendar, now: now)) }

        let uniqueSessions = Array(Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: preferredSession).values)
        var pTok: [AIProviderKind: AITokenBreakdown] = [:], pCost: [AIProviderKind: Double] = [:], tTok: [AIProviderKind: AITokenBreakdown] = [:], tCost: [AIProviderKind: Double] = [:]
        for s in uniqueSessions {
            if s.tokens != .zero { pTok[s.provider] = (pTok[s.provider] ?? .zero) + s.tokens }
            if let c = s.estimatedCostUSD { pCost[s.provider] = (pCost[s.provider] ?? 0) + c }
            if let tt = s.todayTokens, tt != .zero { tTok[s.provider] = (tTok[s.provider] ?? .zero) + tt }
            if let tc = s.todayEstimatedCostUSD { tCost[s.provider] = (tCost[s.provider] ?? 0) + tc }
        }
        let sorted = uniqueSessions.sorted { $0.state.sortPriority != $1.state.sortPriority ? $0.state.sortPriority < $1.state.sortPriority : ($0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id) }
        return LocalAgentScanResult(sessions: sorted, providerTokens: pTok, providerCostsUSD: pCost, todayProviderTokens: tTok, todayProviderCostsUSD: tCost, providerQuotas: providerQuotas, scannedAt: now)
    }

    private static func preferredSession(_ lhs: AISessionSummary, _ rhs: AISessionSummary) -> AISessionSummary {
        let lhsHasTokens = lhs.tokens != .zero
        let rhsHasTokens = rhs.tokens != .zero
        if lhsHasTokens != rhsHasTokens { return lhsHasTokens ? lhs : rhs }
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt ? lhs : rhs }
        if lhs.tokens.totalTokens != rhs.tokens.totalTokens { return lhs.tokens.totalTokens > rhs.tokens.totalTokens ? lhs : rhs }
        let lhsScore = (lhs.projectPath?.isEmpty == false ? 2 : 0) + (lhs.modelID?.isEmpty == false ? 1 : 0) + (lhs.estimatedCostUSD != nil ? 1 : 0)
        let rhsScore = (rhs.projectPath?.isEmpty == false ? 2 : 0) + (rhs.modelID?.isEmpty == false ? 1 : 0) + (rhs.estimatedCostUSD != nil ? 1 : 0)
        return lhsScore >= rhsScore ? lhs : rhs
    }

    private struct TokenEvent { let model: String?; let tokens: AITokenBreakdown; let timestamp: Date? }

    private static func aggregateTurnStats(_ events: [TokenEvent], fallbackModel: String?, fallbackDate: Date, lastTurn: AITokenBreakdown?, explicitContextWindow: Int? = nil, pricing: TokenPricingCatalog, calendar: Calendar, now: Date) -> (total: AITokenBreakdown, cost: Double?, today: AITokenBreakdown, todayCost: Double?, ctxFill: Double?) {
        var total = AITokenBreakdown.zero, totalCost = 0.0, hasP = false, today = AITokenBreakdown.zero, todayCost = 0.0, hasTP = false
        for ev in events {
            total = total + ev.tokens
            let isToday = calendar.isDate(ev.timestamp ?? fallbackDate, inSameDayAs: now)
            if isToday { today = today + ev.tokens }
            if ev.tokens != .zero, let c = pricing.estimatedCostUSD(for: ev.tokens, model: ev.model ?? fallbackModel) {
                totalCost += c; hasP = true; if isToday { todayCost += c; hasTP = true }
            }
        }
        return (total, hasP ? totalCost : nil, today, hasTP ? todayCost : nil, contextFill(lastTurn: lastTurn, model: events.last?.model ?? fallbackModel, explicitWindow: explicitContextWindow, pricing: pricing))
    }

    private static func contextFill(lastTurn: AITokenBreakdown?, model: String?, explicitWindow: Int? = nil, pricing: TokenPricingCatalog) -> Double? {
        guard let lastTurn, lastTurn.totalTokens > 0, let w = explicitWindow ?? pricing.contextWindowTokens(for: model), w > 0 else { return nil }
        return min(max(Double(lastTurn.totalTokens) / Double(w), 0), 1)
    }

    private static func resolveState(_ updatedAt: Date, base: AISessionSummary.State, staleInterval: TimeInterval, now: Date) -> AISessionSummary.State {
        now.timeIntervalSince(updatedAt) > staleInterval ? .stale : base
    }

    private static func projectFallbackTitle(_ title: String?, projectPath: String?, fallback: String) -> String {
        if let title, !title.isEmpty { return title }
        if let projectPath, !projectPath.isEmpty { return URL(fileURLWithPath: projectPath).lastPathComponent }
        return fallback
    }

    private static func isSynthetic(_ d: [String: Any], model: String?, messageID: String? = nil, rawType: String? = nil, source: String? = nil, extraFlag: Bool = false) -> Bool {
        TokenPricingCatalog.isSyntheticEntry(model: model, messageID: messageID, rawType: rawType ?? (d["type"] as? String), source: source ?? (d["source"] as? String), isSyntheticFlag: extraFlag || (AIJSON.bool(in: d, keys: ["is_synthetic", "isSynthetic"]) ?? false))
    }

    // MARK: - Claude Code

    private struct ClaudeState: LineCountTracking {
        var sessionID = "", projectPath: String?, gitBranch: String?, title: String?, terminalBundleID: String?, latestTimestamp: Date?, latestState: AISessionSummary.State = .running, sawNonSynthetic = false
        var turnOrder: [String] = [], turnsByKey: [String: TokenEvent] = [:], lastUsageKey: String?, parsedLineCount = 0
    }
    private struct ClaudeLiveMeta { let sessionID: String; let isAlive: Bool; let status, cwd, name: String?; let updatedAt: Date? }

    private static func scanClaudeProjects(baseURL: URL, pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, maxFiles: Int, calendar: Calendar, now: Date) -> [AISessionSummary] {
        let liveByID = loadClaudeLiveSessions(baseURL: baseURL)
        var byID: [String: AISessionSummary] = [:]
        for url in collectFilesByExtension(in: baseURL.appendingPathComponent("projects", isDirectory: true), extensions: ["jsonl"], maxFilesPerExtension: maxFiles)["jsonl"] ?? [] {
            if let p = parseClaudeSessionFile(url: url, liveByID: liveByID, pricingCatalog: pricingCatalog, staleInterval: staleInterval, calendar: calendar, now: now) {
                byID[p.id] = byID[p.id].map { preferredSession($0, p) } ?? p
            }
        }
        for (rawID, live) in liveByID where live.isAlive && byID["claude:\(rawID)"] == nil {
            let state: AISessionSummary.State = (live.status?.lowercased()).flatMap { $0 == "idle" ? nil : parseExplicitState($0) } ?? .completed
            byID["claude:\(rawID)"] = AISessionSummary(id: "claude:\(rawID)", provider: .claude, title: projectFallbackTitle(live.name, projectPath: live.cwd, fallback: rawID), projectPath: live.cwd, state: state, updatedAt: live.updatedAt ?? now)
        }
        return Array(byID.values)
    }

    private static func loadClaudeLiveSessions(baseURL: URL) -> [String: ClaudeLiveMeta] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: baseURL.appendingPathComponent("sessions", isDirectory: true), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [:] }
        var map: [String: ClaudeLiveMeta] = [:]
        for url in files where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url), let dict = AIJSON.object(from: data), let sid = AIJSON.string(dict["sessionId"]), let pid = AIJSON.int(dict["pid"]) else { continue }
            let alive = pid > 0 && Darwin.kill(Int32(pid), 0) == 0
            let meta = ClaudeLiveMeta(sessionID: sid, isAlive: alive, status: dict["status"] as? String, cwd: dict["cwd"] as? String, name: dict["name"] as? String, updatedAt: parseTimestamp(in: dict))
            if let ex = map[sid] { if (!ex.isAlive && alive) || ((meta.updatedAt ?? .distantPast) > (ex.updatedAt ?? .distantPast)) { map[sid] = meta } } else { map[sid] = meta }
        }
        return map
    }

    private static func parseClaudeSessionFile(url: URL, liveByID: [String: ClaudeLiveMeta], pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, calendar: Calendar, now: Date) -> AISessionSummary? {
        let stem = url.deletingPathExtension().lastPathComponent
        guard let res = IncrementalJSONLCache.parse(url: url, kind: "claude", initial: { var s = ClaudeState(); s.sessionID = stem; return s }, applyLine: { st, dict, idx in
            st.parsedLineCount = idx + 1
            let rawType = dict["type"] as? String, subtype = dict["subtype"] as? String, msg = dict["message"] as? [String: Any]
            let msgID = (msg?["id"] as? String) ?? (dict["requestId"] as? String), model = (msg?["model"] as? String) ?? (dict["model"] as? String)
            guard !isSynthetic(dict, model: model, messageID: msgID, rawType: rawType, source: (dict["source"] as? String) ?? (dict["origin"] as? String), extraFlag: (msg?["isSynthetic"] as? Bool) ?? false) else { return }
            st.sawNonSynthetic = true
            if let sid = AIJSON.string(in: dict, keys: ["sessionId", "session_id"]) { st.sessionID = sid }
            if let cwd = AIJSON.string(dict["cwd"]) { st.projectPath = cwd }
            if let br = AIJSON.string(in: dict, keys: ["gitBranch", "git_branch"]) { st.gitBranch = br }
            if let t = AIJSON.string(in: dict, keys: ["slug", "summary", "title"]) { st.title = t }
            if let bid = AIJSON.string(in: dict, keys: ["terminalBundleID", "terminal_bundle_id"]) { st.terminalBundleID = bid }
            else if st.terminalBundleID == nil, let host = AIJSON.string(in: dict, keys: ["terminal", "originator"]) { st.terminalBundleID = inferTerminalBundleID(from: host) }
            let d = parseTimestamp(in: dict); if let d { st.latestTimestamp = max(st.latestTimestamp ?? d, d) }
            if st.title == nil, rawType == "user" { st.title = extractUserTitleSnippet(from: msg ?? dict) }

            if (dict["isCompacting"] as? Bool) == true || subtype == "compact_boundary" || subtype == "compacting" || rawType == "compacting" { st.latestState = .compacting }
            else if rawType == "permission_request" || subtype == "waiting_approval" || (dict["waitingApproval"] as? Bool) == true { st.latestState = .waitingApproval }
            else if rawType == "assistant" { let stop = (msg?["stop_reason"] as? String) ?? (dict["stop_reason"] as? String); st.latestState = stop == "tool_use" ? .waitingApproval : (stop == "end_turn" ? .completed : .running) }
            else if rawType == "user" || rawType == "progress" { st.latestState = .running }
            else if rawType == "session_end" || rawType == "summary" { st.latestState = .completed }
            if let exp = dict["state"] as? String { st.latestState = parseExplicitState(exp) }

            if let usage = (msg?["usage"] as? [String: Any]) ?? (dict["usage"] as? [String: Any]) {
                let key = msgID ?? "line-\(idx)", ev = TokenEvent(model: model, tokens: AIJSON.standardTokens(from: usage), timestamp: d)
                if let prev = st.turnsByKey[key] { if ev.tokens.totalTokens >= prev.tokens.totalTokens { st.turnsByKey[key] = ev } }
                else { st.turnOrder.append(key); st.turnsByKey[key] = ev }
                st.lastUsageKey = key
            }
        }) else { return nil }

        let st = res.state; guard st.sawNonSynthetic else { return nil }
        var projectPath = st.projectPath, title = st.title; let updatedAt = st.latestTimestamp ?? res.modDate
        var state = resolveState(updatedAt, base: st.latestState, staleInterval: staleInterval, now: now)
        if let live = liveByID[st.sessionID], live.isAlive {
            projectPath = projectPath ?? live.cwd; title = title ?? AIJSON.string(live.name)
            if state == .stale { state = (live.status?.lowercased()).flatMap { $0 == "idle" ? nil : parseExplicitState($0) } ?? .completed }
        }
        let last = st.lastUsageKey.flatMap { st.turnsByKey[$0] }
        let stats = aggregateTurnStats(st.turnOrder.compactMap { st.turnsByKey[$0] }, fallbackModel: last?.model, fallbackDate: updatedAt, lastTurn: last?.tokens, pricing: pricingCatalog, calendar: calendar, now: now)
        return AISessionSummary(id: "claude:\(st.sessionID)", provider: .claude, title: projectFallbackTitle(title, projectPath: projectPath, fallback: st.sessionID), projectPath: projectPath, gitBranch: st.gitBranch, state: state, contextFillFraction: stats.ctxFill, tokens: stats.total, estimatedCostUSD: stats.cost, todayTokens: stats.today, todayEstimatedCostUSD: stats.todayCost, updatedAt: updatedAt, terminalBundleID: st.terminalBundleID, modelID: last?.model)
    }

    // MARK: - Codex

    private struct CodexIndexEntry { let id: String; let title, projectPath: String?; let updatedAt: Date? }
    private struct CodexRolloutState {
        struct Event { let model: String?; let tokens: AITokenBreakdown; let timestamp: Date?; let isCumulative: Bool }
        var rawID = "", projectPath: String?, gitBranch: String?, model: String?, title: String?, terminalBundleID: String?, latestTimestamp: Date?
        var latestState: AISessionSummary.State = .running, sawNonSynthetic = false
        var previousCumulative, cumulativeTokens, lastTurnTokens: AITokenBreakdown?, deltaTokens = AITokenBreakdown.zero
        var explicitContextWindow: Int?, latestRolloutQuota: DirectProviderQuotaPayload?, events: [Event] = []
    }

    private static func scanCodexSessions(baseURL: URL, pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, maxFiles: Int, calendar: Calendar, now: Date) -> (sessions: [AISessionSummary], quota: DirectProviderQuotaPayload?) {
        let index = IncrementalJSONLCache.parse(url: baseURL.appendingPathComponent("session_index.jsonl"), kind: "codex-index", initial: { [:] as [String: CodexIndexEntry] }) { map, dict, _ in
            guard !isSynthetic(dict, model: dict["model"] as? String), let id = AIJSON.string(in: dict, keys: ["id", "session_id"]) else { return }
            map[id] = CodexIndexEntry(id: id, title: AIJSON.string(in: dict, keys: ["thread_name", "title", "name"]), projectPath: AIJSON.string(in: dict, keys: ["cwd", "project_path"]), updatedAt: parseTimestamp(in: dict))
        }?.state ?? [:]

        var byID: [String: AISessionSummary] = [:], newestQuota: DirectProviderQuotaPayload?
        for url in collectFilesByExtension(in: baseURL.appendingPathComponent("sessions", isDirectory: true), extensions: ["jsonl"], maxFilesPerExtension: maxFiles)["jsonl"] ?? [] {
            if let p = parseCodexRolloutFile(url: url, index: index, pricingCatalog: pricingCatalog, staleInterval: staleInterval, calendar: calendar, now: now) {
                byID[p.rawID] = byID[p.rawID].map { preferredSession($0, p.session) } ?? p.session
                if let q = p.quota, (q.updatedAt ?? .distantPast) > (newestQuota?.updatedAt ?? .distantPast) { newestQuota = q }
            }
        }
        for th in loadCodexSQLiteThreads(baseURL: baseURL, now: now) {
            let bundle = th.source.flatMap(inferTerminalBundleID)
            if let ex = byID[th.id] {
                let raw = ex.id.replacingOccurrences(of: "codex:", with: "")
                byID[th.id] = AISessionSummary(id: ex.id, provider: .codex, title: ex.title == raw ? (th.title ?? ex.title) : ex.title, projectPath: ex.projectPath ?? th.cwd, gitBranch: ex.gitBranch ?? th.gitBranch, state: ex.state, contextFillFraction: ex.contextFillFraction, tokens: ex.tokens, estimatedCostUSD: ex.estimatedCostUSD, todayTokens: ex.todayTokens, todayEstimatedCostUSD: ex.todayEstimatedCostUSD, updatedAt: max(ex.updatedAt, th.updatedAt), terminalBundleID: ex.terminalBundleID ?? bundle, modelID: ex.modelID, source: ex.source)
            } else {
                let tok = th.tokensUsed > 0 ? AITokenBreakdown(inputTokens: th.tokensUsed) : .zero
                byID[th.id] = AISessionSummary(id: "codex:\(th.id)", provider: .codex, title: projectFallbackTitle(th.title ?? index[th.id]?.title, projectPath: th.cwd, fallback: th.id), projectPath: th.cwd, gitBranch: th.gitBranch, state: resolveState(th.updatedAt, base: .completed, staleInterval: staleInterval, now: now), tokens: tok, todayTokens: calendar.isDate(th.updatedAt, inSameDayAs: now) ? tok : .zero, updatedAt: th.updatedAt, terminalBundleID: bundle)
            }
        }
        for (rawID, e) in index where byID[rawID] == nil {
            let u = e.updatedAt ?? now
            byID[rawID] = AISessionSummary(id: "codex:\(rawID)", provider: .codex, title: projectFallbackTitle(e.title, projectPath: e.projectPath, fallback: rawID), projectPath: e.projectPath, state: resolveState(u, base: .completed, staleInterval: staleInterval, now: now), updatedAt: u)
        }
        return (Array(byID.values), newestQuota)
    }

    private static func loadCodexSQLiteThreads(baseURL: URL, now: Date) -> [(id: String, title: String?, cwd: String?, gitBranch: String?, updatedAt: Date, tokensUsed: Int, source: String?)] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [] }
        let dbURL = entries.filter { let n = $0.lastPathComponent.lowercased(); return n.hasPrefix("state") && n.hasSuffix(".sqlite") }.sorted { a, b in
            let l = Int(String(a.deletingPathExtension().lastPathComponent.reversed().prefix(while: \.isNumber).reversed())) ?? -1
            let r = Int(String(b.deletingPathExtension().lastPathComponent.reversed().prefix(while: \.isNumber).reversed())) ?? -1
            return l != r ? l > r : (fileModDate(a) ?? .distantPast) > (fileModDate(b) ?? .distantPast)
        }.first
        guard let dbURL else { return [] }
        return SQLiteReadOnlyReader.withDatabase(at: dbURL) { db in
            guard SQLiteReadOnlyReader.tableExists(db, named: "threads") else { return [] }
            return try SQLiteReadOnlyReader.queryRows(db: db, sql: "SELECT id, title, cwd, git_branch, updated_at, tokens_used, source FROM threads WHERE archived = 0 ORDER BY updated_at DESC LIMIT 30") { s in
                guard let id = SQLiteReadOnlyReader.stringColumn(s, index: 0), !id.isEmpty else { return nil }
                return (id, SQLiteReadOnlyReader.stringColumn(s, index: 1).flatMap { let t = $0.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : String(t.prefix(80)) },
                        SQLiteReadOnlyReader.stringColumn(s, index: 2), SQLiteReadOnlyReader.stringColumn(s, index: 3),
                        SQLiteReadOnlyReader.int64Column(s, index: 4).flatMap { AICodingDateParser.dateFromUnix(Double($0)) } ?? now,
                        Int(max(SQLiteReadOnlyReader.int64Column(s, index: 5) ?? 0, 0)), SQLiteReadOnlyReader.stringColumn(s, index: 6))
            }
        } ?? []
    }

    private static func parseCodexRolloutFile(url: URL, index: [String: CodexIndexEntry], pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, calendar: Calendar, now: Date) -> (rawID: String, session: AISessionSummary, quota: DirectProviderQuotaPayload?)? {
        let stem = url.deletingPathExtension().lastPathComponent
        guard let res = IncrementalJSONLCache.parse(url: url, kind: "codex-rollout", initial: { var s = CodexRolloutState(); s.rawID = stem; return s }, applyLine: { st, dict, _ in
            let top = dict["type"] as? String, payload = dict["payload"] as? [String: Any], pType = payload?["type"] as? String
            let lm = (payload?["model"] as? String) ?? (dict["model"] as? String)
            guard !isSynthetic(dict, model: lm, rawType: pType ?? top, extraFlag: (payload?["is_synthetic"] as? Bool) ?? false) else { return }
            st.sawNonSynthetic = true; if let lm, !lm.isEmpty { st.model = lm }
            let d = parseTimestamp(in: dict); if let d { st.latestTimestamp = max(st.latestTimestamp ?? d, d) }

            if top == "session_meta", let payload {
                if let id = AIJSON.string(payload["id"]) { st.rawID = id }
                if let cwd = AIJSON.string(payload["cwd"]) { st.projectPath = cwd }
                if let br = AIJSON.string((payload["git"] as? [String: Any])?["branch"]) { st.gitBranch = br }
                if st.terminalBundleID == nil, let orig = payload["originator"] as? String { st.terminalBundleID = inferTerminalBundleID(from: orig) }
            } else if top == "turn_context", let payload {
                if let cwd = AIJSON.string(payload["cwd"]) { st.projectPath = cwd }
                if let pm = AIJSON.string(payload["model"]) { st.model = pm }
            } else if top == "event_msg", let payload {
                switch pType {
                case "token_count":
                    if let info = payload["info"] as? [String: Any] {
                        if let w = AIJSON.int(info["model_context_window"]), w > 0 { st.explicitContextWindow = w }
                        if let total = info["total_token_usage"] as? [String: Any] {
                            let cur = parseCodexTokenUsage(total)
                            let delta = st.previousCumulative.flatMap { prev -> AITokenBreakdown? in
                                guard cur.totalTokens >= prev.totalTokens else { return nil }
                                return AITokenBreakdown(inputTokens: max(cur.inputTokens - prev.inputTokens, 0), outputTokens: max(cur.outputTokens - prev.outputTokens, 0), cacheReadTokens: max(cur.cacheReadTokens - prev.cacheReadTokens, 0), cacheWriteTokens: max(cur.cacheWriteTokens - prev.cacheWriteTokens, 0), reasoningTokens: max(cur.reasoningTokens - prev.reasoningTokens, 0))
                            } ?? cur
                            st.previousCumulative = cur; st.cumulativeTokens = cur
                            if delta != .zero { st.events.append(.init(model: st.model, tokens: delta, timestamp: d, isCumulative: true)) }
                        }
                        if let last = info["last_token_usage"] as? [String: Any] { st.lastTurnTokens = parseCodexTokenUsage(last) }
                    }
                    if let rl = payload["rate_limits"] as? [String: Any], let q = CodexQuotaProbe.parseRolloutRateLimits(rl, timestamp: d ?? now) { st.latestRolloutQuota = q }
                case "exec_approval_request", "apply_patch_approval_request", "waiting_approval": st.latestState = .waitingApproval
                case "context_compacted", "compacting": st.latestState = .compacting
                case "task_complete", "turn_aborted": st.latestState = .completed
                case "task_started", "user_message", "agent_message", "agent_reasoning": st.latestState = .running
                default: break
                }
            } else {
                if let id = AIJSON.string(in: dict, keys: ["id", "session_id"]) { st.rawID = id }
                if let cwd = AIJSON.string(in: dict, keys: ["cwd", "project_path"]) { st.projectPath = cwd }
                if let br = AIJSON.string(in: dict, keys: ["git_branch", "gitBranch"]) { st.gitBranch = br }
                if let t = AIJSON.string(in: dict, keys: ["thread_name", "title"]) { st.title = t }
                if let exp = dict["state"] as? String { st.latestState = parseExplicitState(exp) }
                if let usage = dict["usage"] as? [String: Any] {
                    let turn = parseCodexTokenUsage(usage); st.deltaTokens = st.deltaTokens + turn; st.lastTurnTokens = turn
                    st.events.append(.init(model: st.model, tokens: turn, timestamp: d, isCumulative: false))
                }
            }
            if st.title == nil, pType == "user_message", let msg = AIJSON.string((payload?["message"]) ?? dict["title"]) { st.title = String(msg.prefix(64)) }
        }) else { return nil }

        let st = res.state; guard st.sawNonSynthetic else { return nil }
        let idx = index[st.rawID], proj = st.projectPath ?? idx?.projectPath
        let updatedAt = max(st.latestTimestamp ?? res.modDate, idx?.updatedAt ?? .distantPast)
        let totalTok = st.cumulativeTokens ?? st.deltaTokens, useCum = st.cumulativeTokens != nil
        let stats = aggregateTurnStats(st.events.filter { $0.isCumulative == useCum }.map { TokenEvent(model: $0.model, tokens: $0.tokens, timestamp: $0.timestamp) }, fallbackModel: st.model, fallbackDate: res.modDate, lastTurn: st.lastTurnTokens, explicitContextWindow: st.explicitContextWindow, pricing: pricingCatalog, calendar: calendar, now: now)
        let totalCost = (totalTok != .zero && st.model != nil) ? pricingCatalog.estimatedCostUSD(for: totalTok, model: st.model) : nil
        let todayCost: Double? = stats.today == .zero ? nil : (stats.todayCost ?? pricingCatalog.estimatedCostUSD(for: stats.today, model: st.model))
        var finalQ = st.latestRolloutQuota
        if let q = finalQ, st.latestTimestamp == nil {
            finalQ = DirectProviderQuotaPayload(provider: q.provider, displayName: q.displayName, planName: q.planName, status: q.status, statusMessage: q.statusMessage, windows: q.windows, balanceUSD: q.balanceUSD, balanceDisplayText: q.balanceDisplayText, source: q.source, updatedAt: res.modDate)
        }
        return (st.rawID, AISessionSummary(id: "codex:\(st.rawID)", provider: .codex, title: projectFallbackTitle(st.title ?? idx?.title, projectPath: proj, fallback: st.rawID), projectPath: proj, gitBranch: st.gitBranch, state: resolveState(updatedAt, base: st.latestState, staleInterval: staleInterval, now: now), contextFillFraction: stats.ctxFill, tokens: totalTok, estimatedCostUSD: totalCost, todayTokens: stats.today, todayEstimatedCostUSD: todayCost, updatedAt: updatedAt, terminalBundleID: st.terminalBundleID, modelID: st.model), finalQ)
    }

    private static func parseCodexTokenUsage(_ d: [String: Any]) -> AITokenBreakdown {
        let rawIn = AIJSON.int(in: d, keys: ["input_tokens", "inputTokens"]) ?? 0, cached = AIJSON.int(in: d, keys: ["cached_input_tokens", "cache_read_tokens", "cacheReadTokens"]) ?? 0
        let rawOut = AIJSON.int(in: d, keys: ["output_tokens", "outputTokens"]) ?? 0, reason = AIJSON.int(in: d, keys: ["reasoning_output_tokens", "reasoning_tokens", "reasoningTokens"]) ?? 0
        return AITokenBreakdown(inputTokens: max(rawIn - cached, 0), outputTokens: rawOut >= reason ? rawOut - reason : rawOut, cacheReadTokens: cached, cacheWriteTokens: AIJSON.int(in: d, keys: ["cache_write_tokens", "cacheWriteTokens"]) ?? 0, reasoningTokens: reason)
    }

    // MARK: - Antigravity

    private struct AgyState: LineCountTracking { var stepOrder: [String] = [], stepsByKey: [String: TokenEvent] = [:], latestTimestamp: Date?, lastStepKey: String?, parsedLineCount = 0 }

    private static func scanAntigravityAllSources(directories: LocalAgentDirectoryConfig, pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, maxFiles: Int, calendar: Calendar, now: Date) -> [AISessionSummary] {
        var byID: [String: AISessionSummary] = [:]
        func merge(_ list: [AISessionSummary]) {
            for s in list {
                if let ex = byID[s.id] { if (s.tokens != .zero && ex.tokens == .zero) || (s.tokens == ex.tokens && s.updatedAt > ex.updatedAt) { byID[s.id] = s } }
                else { byID[s.id] = s }
            }
        }
        merge(scanAntigravityRoot(baseURL: directories.antigravityBaseURL, defaultBundleID: TerminalAppTarget.antigravity.primaryBundleID, pricingCatalog: pricingCatalog, staleInterval: staleInterval, calendar: calendar, now: now))
        if let cli = directories.antigravityCLIBaseURL { merge(scanAntigravityRoot(baseURL: cli, defaultBundleID: nil, pricingCatalog: pricingCatalog, staleInterval: staleInterval, calendar: calendar, now: now)) }
        if let t3Root = directories.t3ProvidersBaseURL?.appendingPathComponent("antigravity", isDirectory: true),
           let dirs = try? FileManager.default.contentsOfDirectory(at: t3Root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for d in dirs {
                let acp = d.appendingPathComponent("antigravity-acp", isDirectory: true)
                if FileManager.default.fileExists(atPath: acp.path) { merge(scanAntigravityRoot(baseURL: acp, defaultBundleID: TerminalAppTarget.t3Code.primaryBundleID, pricingCatalog: pricingCatalog, staleInterval: staleInterval, calendar: calendar, now: now)) }
            }
        }
        merge(scanGenericAgentLogs(baseURL: directories.antigravityBaseURL, provider: .antigravity, defaultBundleID: nil, pricingCatalog: pricingCatalog, staleInterval: staleInterval, maxFiles: maxFiles, calendar: calendar, now: now))
        return Array(byID.values)
    }

    private static func scanAntigravityRoot(baseURL: URL, defaultBundleID: String?, pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, calendar: Calendar, now: Date) -> [AISessionSummary] {
        let brainURL = baseURL.appendingPathComponent("brain", isDirectory: true)
        let locks = Set(((try? FileManager.default.contentsOfDirectory(at: baseURL.appendingPathComponent("presence", isDirectory: true), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []).filter { $0.pathExtension.lowercased() == "lock" }.map { $0.deletingPathExtension().lastPathComponent })
        struct Row { let id, title, preview, uris, status, agent: String; let steps: Int; let mod: Date?; let active, killed: Bool }
        let rows: [Row] = SQLiteReadOnlyReader.withDatabase(at: baseURL.appendingPathComponent("conversation_summaries.db")) { db in
            guard SQLiteReadOnlyReader.tableExists(db, named: "conversation_summaries") else { return [] }
            return try SQLiteReadOnlyReader.queryRows(db: db, sql: "SELECT conversation_id, title, preview, step_count, last_modified_time, workspace_uris, status, agent_name, not_fully_idle, killed FROM conversation_summaries ORDER BY last_modified_time DESC LIMIT 25") { s in
                guard let id = SQLiteReadOnlyReader.stringColumn(s, index: 0), !id.isEmpty else { return nil }
                return Row(id: id, title: SQLiteReadOnlyReader.stringColumn(s, index: 1) ?? "", preview: SQLiteReadOnlyReader.stringColumn(s, index: 2) ?? "", uris: SQLiteReadOnlyReader.stringColumn(s, index: 5) ?? "", status: SQLiteReadOnlyReader.stringColumn(s, index: 6) ?? "", agent: SQLiteReadOnlyReader.stringColumn(s, index: 7) ?? "", steps: Int(SQLiteReadOnlyReader.int64Column(s, index: 3) ?? 0), mod: AICodingDateParser.parse(SQLiteReadOnlyReader.stringColumn(s, index: 4)), active: (SQLiteReadOnlyReader.int64Column(s, index: 8) ?? 0) != 0, killed: (SQLiteReadOnlyReader.int64Column(s, index: 9) ?? 0) != 0)
            }
        } ?? []

        var byID: [String: AISessionSummary] = [:]
        for row in rows {
            let proj = (row.uris.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] })?.compactMap { $0.hasPrefix("/") ? $0 : URL(string: $0).flatMap { $0.isFileURL ? $0.path : nil } }.first
            let cleanT = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if (proj?.contains("t3-antigravity-setup-") == true && cleanT.isEmpty) || (row.killed && cleanT.isEmpty && row.steps == 0) { continue }
            let tx = brainURL.appendingPathComponent(row.id, isDirectory: true).appendingPathComponent(".system_generated/logs/transcript.jsonl")
            let m = parseAntigravityTranscript(at: tx, pricingCatalog: pricingCatalog, fallbackDate: row.mod, calendar: calendar, now: now)
            let updatedRaw = max(row.mod ?? .distantPast, m?.latestTimestamp ?? .distantPast), updatedAt = updatedRaw == .distantPast ? now : updatedRaw
            let upper = row.status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let baseState: AISessionSummary.State = (upper.contains("WAITING") || upper.contains("APPROVAL")) ? .waitingApproval : ((upper.contains("RUNNING") || upper.contains("ACTIVE") || row.active || locks.contains(row.id)) ? .running : .completed)
            let agent = row.agent.trimmingCharacters(in: .whitespacesAndNewlines), preview = row.preview.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = !cleanT.isEmpty ? String(cleanT.prefix(64)) : (proj.flatMap { $0.isEmpty ? nil : (agent.isEmpty ? URL(fileURLWithPath: $0).lastPathComponent : "\(URL(fileURLWithPath: $0).lastPathComponent) (\(agent))") } ?? (!preview.isEmpty ? String(preview.prefix(64)) : (!agent.isEmpty ? agent : String(row.id.prefix(12)))))
            byID[row.id] = AISessionSummary(id: "antigravity:\(row.id)", provider: .antigravity, title: title, projectPath: proj, state: resolveState(updatedAt, base: baseState, staleInterval: staleInterval, now: now), contextFillFraction: m?.ctxFill, tokens: m?.tokens ?? .zero, estimatedCostUSD: m?.cost, todayTokens: m?.todayTokens, todayEstimatedCostUSD: m?.todayCost, updatedAt: updatedAt, terminalBundleID: defaultBundleID, modelID: m?.lastModel)
        }
        for dir in ((try? FileManager.default.contentsOfDirectory(at: brainURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []).prefix(20) where byID[dir.lastPathComponent] == nil {
            let cid = dir.lastPathComponent, tx = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            guard let m = parseAntigravityTranscript(at: tx, pricingCatalog: pricingCatalog, fallbackDate: nil, calendar: calendar, now: now) else { continue }
            let updatedAt = m.latestTimestamp ?? fileModDate(tx) ?? now
            byID[cid] = AISessionSummary(id: "antigravity:\(cid)", provider: .antigravity, title: "AGY \(cid.prefix(8))", state: resolveState(updatedAt, base: locks.contains(cid) ? .running : .completed, staleInterval: staleInterval, now: now), contextFillFraction: m.ctxFill, tokens: m.tokens, estimatedCostUSD: m.cost, todayTokens: m.todayTokens, todayEstimatedCostUSD: m.todayCost, updatedAt: updatedAt, terminalBundleID: defaultBundleID, modelID: m.lastModel)
        }
        return Array(byID.values)
    }

    private static func parseAntigravityTranscript(at url: URL, pricingCatalog: TokenPricingCatalog, fallbackDate: Date?, calendar: Calendar, now: Date) -> (tokens: AITokenBreakdown, cost: Double?, todayTokens: AITokenBreakdown, todayCost: Double?, ctxFill: Double?, lastModel: String?, latestTimestamp: Date?)? {
        guard let res = IncrementalJSONLCache.parse(url: url, kind: "agy-tx", initial: { AgyState() }, applyLine: { st, dict, idx in
            st.parsedLineCount = idx + 1; let model = (dict["model"] as? String) ?? (dict["model_id"] as? String)
            guard !isSynthetic(dict, model: model) else { return }
            let d = parseTimestamp(in: dict); if let d { st.latestTimestamp = max(st.latestTimestamp ?? d, d) }
            let tok = AITokenBreakdown(inputTokens: AIJSON.int(in: dict, keys: ["input_tokens", "inputTokens"]) ?? 0, outputTokens: AIJSON.int(in: dict, keys: ["output_tokens", "outputTokens"]) ?? 0, cacheReadTokens: AIJSON.int(in: dict, keys: ["cache_read_tokens", "cacheReadTokens"]) ?? 0, cacheWriteTokens: AIJSON.int(in: dict, keys: ["cache_write_tokens", "cacheWriteTokens"]) ?? 0, reasoningTokens: AIJSON.int(in: dict, keys: ["reasoning_tokens", "reasoningTokens"]) ?? 0)
            guard tok != .zero || model != nil else { return }
            let key = AIJSON.int(dict["step_index"]).map { "step-\($0)" } ?? "line-\(idx)", ev = TokenEvent(model: model, tokens: tok, timestamp: d)
            if let prev = st.stepsByKey[key] { if ev.tokens.totalTokens >= prev.tokens.totalTokens { st.stepsByKey[key] = ev } } else { st.stepOrder.append(key); st.stepsByKey[key] = ev }
            if tok != .zero { st.lastStepKey = key }
        }) else { return nil }
        let st = res.state; guard !st.stepOrder.isEmpty else { return nil }
        let last = st.lastStepKey.flatMap { st.stepsByKey[$0] }
        let stats = aggregateTurnStats(st.stepOrder.compactMap { st.stepsByKey[$0] }, fallbackModel: last?.model, fallbackDate: st.latestTimestamp ?? fallbackDate ?? res.modDate, lastTurn: last?.tokens, pricing: pricingCatalog, calendar: calendar, now: now)
        return (stats.total, stats.cost, stats.today, stats.todayCost, stats.ctxFill, last?.model, st.latestTimestamp)
    }

    // MARK: - OpenCode / Gemini CLI / Cursor / Generic

    private static func scanOpenCodeSessions(baseURL: URL, pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, calendar: Calendar, now: Date) -> [AISessionSummary] {
        typealias Tuple = (id: String, dir: String?, title: String?, updatedAt: Date, messages: [String])
        let fetched: [Tuple]? = SQLiteReadOnlyReader.withDatabase(at: baseURL.appendingPathComponent("opencode.db")) { db in
            guard SQLiteReadOnlyReader.tableExists(db, named: "session"), SQLiteReadOnlyReader.tableExists(db, named: "message") else { return [] }
            let rows = try SQLiteReadOnlyReader.queryRows(db: db, sql: "SELECT id, directory, title, time_updated FROM session ORDER BY time_updated DESC LIMIT 25") { s -> (String, String?, String?, Date)? in
                guard let id = SQLiteReadOnlyReader.stringColumn(s, index: 0), !id.isEmpty else { return nil }
                return (id, SQLiteReadOnlyReader.stringColumn(s, index: 1), SQLiteReadOnlyReader.stringColumn(s, index: 2), SQLiteReadOnlyReader.int64Column(s, index: 3).flatMap { AICodingDateParser.dateFromUnix(Double($0)) } ?? now)
            }
            guard !rows.isEmpty else { return [] }
            let msgRows = try SQLiteReadOnlyReader.queryRows(db: db, sql: "SELECT session_id, data FROM message WHERE session_id IN (\(rows.map { _ in "?" }.joined(separator: ","))) ORDER BY time_created ASC", bind: { stmt in
                for (i, r) in rows.enumerated() { SQLiteReadOnlyReader.bindText(stmt, index: Int32(i + 1), value: r.0) }
            }, rowMapper: { s -> (String, String)? in
                guard let sid = SQLiteReadOnlyReader.stringColumn(s, index: 0), let data = SQLiteReadOnlyReader.stringColumn(s, index: 1) else { return nil }
                return (sid, data)
            })
            let grouped = Dictionary(grouping: msgRows, by: \.0).mapValues { $0.map(\.1) }
            return rows.map { ($0.0, $0.1, $0.2, $0.3, grouped[$0.0] ?? []) }
        }
        return (fetched ?? []).map { row in
            var tot = AITokenBreakdown.zero, cost = 0.0, hasC = false, tod = AITokenBreakdown.zero, tCost = 0.0, hasTC = false, lastModel: String?, lastTurn: AITokenBreakdown?, lastFinish: String?
            for raw in row.messages {
                guard let d = AIJSON.object(fromLine: raw), (d["role"] as? String) == "assistant" else { continue }
                if let m = AIJSON.string(d["modelID"]) { lastModel = m }; if let f = d["finish"] as? String { lastFinish = f }
                let td = d["time"] as? [String: Any]
                let msgDate = parseTimestamp(in: d) ?? td.flatMap { AIJSON.double($0["completed"]).flatMap(AICodingDateParser.dateFromUnix) ?? AIJSON.double($0["created"]).flatMap(AICodingDateParser.dateFromUnix) } ?? row.updatedAt
                let isToday = calendar.isDate(msgDate, inSameDayAs: now)
                if let tok = d["tokens"] as? [String: Any] {
                    let cache = tok["cache"] as? [String: Any]
                    let turn = AITokenBreakdown(inputTokens: AIJSON.int(tok["input"]) ?? 0, outputTokens: AIJSON.int(tok["output"]) ?? 0, cacheReadTokens: AIJSON.int(cache?["read"]) ?? 0, cacheWriteTokens: AIJSON.int(cache?["write"]) ?? 0, reasoningTokens: AIJSON.int(tok["reasoning"]) ?? 0)
                    tot = tot + turn; lastTurn = turn; if isToday { tod = tod + turn }
                    if let c = AIJSON.double(d["cost"]).flatMap({ $0 > 0 ? $0 : nil }) ?? pricingCatalog.estimatedCostUSD(for: turn, model: lastModel) {
                        cost += c; hasC = true; if isToday { tCost += c; hasTC = true }
                    }
                }
            }
            return AISessionSummary(id: "opencode:\(row.id)", provider: .opencode, title: projectFallbackTitle(row.title, projectPath: row.dir, fallback: row.id), projectPath: row.dir, state: resolveState(row.updatedAt, base: lastFinish == "tool-calls" ? .running : .completed, staleInterval: staleInterval, now: now), contextFillFraction: contextFill(lastTurn: lastTurn, model: lastModel, pricing: pricingCatalog), tokens: tot, estimatedCostUSD: hasC ? cost : nil, todayTokens: tod, todayEstimatedCostUSD: hasTC ? tCost : nil, updatedAt: row.updatedAt, modelID: lastModel)
        }
    }

    private static func scanGeminiCLISessions(baseURL: URL, pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, maxFiles: Int, calendar: Calendar, now: Date) -> [AISessionSummary] {
        let files = collectFilesByExtension(in: baseURL.appendingPathComponent("tmp", isDirectory: true), extensions: ["json"], maxFilesPerExtension: maxFiles)["json"] ?? []
        let parsed: [AISessionSummary] = files.filter { $0.lastPathComponent.hasPrefix("session-") && $0.deletingLastPathComponent().lastPathComponent == "chats" }.compactMap { url in
            guard let data = try? Data(contentsOf: url), let dict = AIJSON.object(from: data), let msgs = dict["messages"] as? [[String: Any]], !msgs.isEmpty else { return nil }
            let sid = (dict["sessionId"] as? String) ?? url.deletingPathExtension().lastPathComponent
            let updatedAt = AICodingDateParser.parse(dict["lastUpdated"] as? String) ?? AICodingDateParser.parse(dict["startTime"] as? String) ?? fileModDate(url) ?? now
            var events: [TokenEvent] = [], lastModel: String?, lastTurn: AITokenBreakdown?, snippet: String?
            for m in msgs {
                if snippet == nil, (m["type"] as? String)?.lowercased() == "user", let c = AIJSON.string(m["content"]) { snippet = String(c.prefix(64)) }
                if let lm = AIJSON.string(m["model"]) { lastModel = lm }
                if let tok = m["tokens"] as? [String: Any] {
                    let cached = AIJSON.int(tok["cached"]) ?? 0
                    let turn = AITokenBreakdown(inputTokens: max((AIJSON.int(tok["input"]) ?? 0) - cached, 0), outputTokens: AIJSON.int(tok["output"]) ?? 0, cacheReadTokens: cached, reasoningTokens: AIJSON.int(tok["thoughts"]) ?? 0)
                    lastTurn = turn; events.append(TokenEvent(model: lastModel, tokens: turn, timestamp: parseTimestamp(in: m) ?? updatedAt))
                }
            }
            let stats = aggregateTurnStats(events, fallbackModel: lastModel, fallbackDate: updatedAt, lastTurn: lastTurn, pricing: pricingCatalog, calendar: calendar, now: now)
            return AISessionSummary(id: "gemini:\(sid)", provider: .gemini, title: snippet ?? "Gemini CLI \(sid.prefix(8))", state: resolveState(updatedAt, base: .completed, staleInterval: staleInterval, now: now), contextFillFraction: stats.ctxFill, tokens: stats.total, estimatedCostUSD: stats.cost, todayTokens: stats.today, todayEstimatedCostUSD: stats.todayCost, updatedAt: updatedAt, modelID: lastModel)
        }
        return Array(Dictionary(parsed.map { ($0.id, $0) }, uniquingKeysWith: preferredSession).values)
    }

    private static func scanCursorSessions(cursorBaseURL: URL, cursorAppSupportBaseURL: URL?, pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, maxFiles: Int, calendar: Calendar, now: Date) -> [AISessionSummary] {
        var byID = Dictionary(
            scanGenericAgentLogs(baseURL: cursorBaseURL, provider: .cursor, defaultBundleID: TerminalAppTarget.cursor.primaryBundleID, pricingCatalog: pricingCatalog, staleInterval: staleInterval, maxFiles: maxFiles, calendar: calendar, now: now).map { ($0.id, $0) },
            uniquingKeysWith: preferredSession
        )
        if let appSupport = cursorAppSupportBaseURL {
            let composers: [AISessionSummary]? = SQLiteReadOnlyReader.withDatabase(at: appSupport.appendingPathComponent("User/globalStorage/state.vscdb")) { db in
                guard SQLiteReadOnlyReader.tableExists(db, named: "cursorDiskKV") else { return [] }
                let rows = try SQLiteReadOnlyReader.queryRows(db: db, sql: "SELECT key, value FROM cursorDiskKV WHERE key >= 'composerData:' AND key < 'composerData;' LIMIT 60") { s -> AISessionSummary? in
                    guard let k = SQLiteReadOnlyReader.stringColumn(s, index: 0), let raw = SQLiteReadOnlyReader.stringColumn(s, index: 1), let d = AIJSON.object(fromLine: raw) else { return nil }
                    let cid = String(k.dropFirst("composerData:".count)); guard !cid.isEmpty else { return nil }
                    let u = parseTimestamp(in: d) ?? AIJSON.date(d["lastUpdatedAt"]) ?? AIJSON.date(d["createdAt"]) ?? now
                    let sr = (d["status"] as? String)?.lowercased(), tok = ((d["usage"] as? [String: Any]) ?? (d["tokens"] as? [String: Any])).map(AIJSON.standardTokens) ?? .zero
                    let model = (d["model"] as? String) ?? ((d["modelConfig"] as? [String: Any])?["modelName"] as? String)
                    let cost = pricingCatalog.estimatedCostUSD(for: tok, model: model), isToday = calendar.isDate(u, inSameDayAs: now)
                    return AISessionSummary(id: "cursor:\(cid)", provider: .cursor, title: String((AIJSON.string(in: d, keys: ["name", "subtitle"]) ?? "Cursor \(cid.prefix(8))").prefix(64)), state: resolveState(u, base: (sr == "generating" || sr == "running") ? .running : .completed, staleInterval: staleInterval, now: now), tokens: tok, estimatedCostUSD: cost, todayTokens: isToday ? tok : .zero, todayEstimatedCostUSD: isToday ? cost : nil, updatedAt: u, terminalBundleID: TerminalAppTarget.cursor.primaryBundleID, modelID: model)
                }
                return Array(rows.sorted { $0.updatedAt > $1.updatedAt }.prefix(20))
            }
            for s in composers ?? [] where byID[s.id] == nil { byID[s.id] = s }
        }
        return Array(byID.values)
    }

    private struct GenericJSONLState {
        var sessionID = "", title, projectPath, gitBranch, model, terminalBundleID: String?, latestTimestamp: Date?
        var state: AISessionSummary.State = .running, sawNonSynthetic = false, lastTurn: AITokenBreakdown?, events: [TokenEvent] = []
    }

    private static func scanGenericAgentLogs(baseURL: URL, provider: AIProviderKind, defaultBundleID: String?, pricingCatalog: TokenPricingCatalog, staleInterval: TimeInterval, maxFiles: Int, calendar: Calendar, now: Date) -> [AISessionSummary] {
        let grouped = collectFilesByExtension(in: baseURL, extensions: ["jsonl", "json"], maxFilesPerExtension: maxFiles)
        var out: [AISessionSummary] = []

        for url in grouped["jsonl"] ?? [] {
            let stem = url.deletingPathExtension().lastPathComponent
            guard let res = IncrementalJSONLCache.parse(url: url, kind: "generic-\(provider.rawValue)", initial: { var s = GenericJSONLState(); s.sessionID = stem; s.terminalBundleID = defaultBundleID; return s }, applyLine: { st, dict, _ in
                let lm = (dict["model"] as? String) ?? (dict["model_id"] as? String)
                guard !isSynthetic(dict, model: lm) else { return }
                st.sawNonSynthetic = true
                if let id = AIJSON.string(in: dict, keys: ["session_id", "id"]) { st.sessionID = id }
                if let t = AIJSON.string(in: dict, keys: ["title", "name"]) { st.title = t }
                if let cwd = AIJSON.string(in: dict, keys: ["project_path", "cwd"]) { st.projectPath = cwd }
                if let br = AIJSON.string(in: dict, keys: ["git_branch", "gitBranch"]) { st.gitBranch = br }
                if let lm, !lm.isEmpty { st.model = lm }
                if let bid = AIJSON.string(in: dict, keys: ["terminal_bundle_id", "terminalBundleID"]) { st.terminalBundleID = bid }
                let d = parseTimestamp(in: dict); if let d { st.latestTimestamp = max(st.latestTimestamp ?? d, d) }
                if let rs = AIJSON.string(in: dict, keys: ["state", "status"]) { st.state = parseExplicitState(rs) }
                if let usage = (dict["usage"] as? [String: Any]) ?? (dict["tokens"] as? [String: Any]) {
                    let t = AIJSON.standardTokens(from: usage); st.lastTurn = t; st.events.append(TokenEvent(model: st.model, tokens: t, timestamp: d))
                }
            }) else { continue }
            let st = res.state; guard st.sawNonSynthetic else { continue }
            let updatedAt = st.latestTimestamp ?? res.modDate
            let stats = aggregateTurnStats(st.events, fallbackModel: st.model, fallbackDate: res.modDate, lastTurn: st.lastTurn, pricing: pricingCatalog, calendar: calendar, now: now)
            out.append(AISessionSummary(id: "\(provider.rawValue):\(st.sessionID)", provider: provider, title: projectFallbackTitle(st.title, projectPath: st.projectPath, fallback: st.sessionID), projectPath: st.projectPath, gitBranch: st.gitBranch, state: resolveState(updatedAt, base: st.state, staleInterval: staleInterval, now: now), contextFillFraction: stats.ctxFill, tokens: stats.total, estimatedCostUSD: stats.cost, todayTokens: stats.today, todayEstimatedCostUSD: stats.todayCost, updatedAt: updatedAt, terminalBundleID: st.terminalBundleID, modelID: st.model))
        }

        for url in grouped["json"] ?? [] {
            guard let data = try? Data(contentsOf: url), let dict = AIJSON.object(from: data),
                  dict["tokens"] != nil || dict["usage"] != nil || dict["session_id"] != nil || dict["sessionId"] != nil || dict["state"] != nil else { continue }
            let model = (dict["model"] as? String) ?? (dict["model_id"] as? String)
            guard !isSynthetic(dict, model: model) else { continue }
            let sid = AIJSON.string(in: dict, keys: ["session_id", "sessionId", "id"]) ?? url.deletingPathExtension().lastPathComponent
            let u = parseTimestamp(in: dict) ?? fileModDate(url) ?? now
            let tok = ((dict["usage"] as? [String: Any]) ?? (dict["tokens"] as? [String: Any])).map(AIJSON.standardTokens) ?? .zero
            let cost = AIJSON.double(in: dict, keys: ["estimated_cost_usd", "estimatedCostUSD"]) ?? pricingCatalog.estimatedCostUSD(for: tok, model: model)
            let isToday = calendar.isDate(u, inSameDayAs: now)
            let fill = AIJSON.double(dict["context_fill_fraction"]) ?? contextFill(lastTurn: tok, model: model, pricing: pricingCatalog)
            out.append(AISessionSummary(id: "\(provider.rawValue):\(sid)", provider: provider, title: AIJSON.string(in: dict, keys: ["title", "name"]) ?? sid, projectPath: AIJSON.string(in: dict, keys: ["project_path", "projectPath", "cwd"]), gitBranch: AIJSON.string(in: dict, keys: ["git_branch", "gitBranch"]), state: resolveState(u, base: parseExplicitState(AIJSON.string(in: dict, keys: ["state", "status"])), staleInterval: staleInterval, now: now), contextFillFraction: fill, tokens: tok, estimatedCostUSD: cost, todayTokens: isToday ? tok : .zero, todayEstimatedCostUSD: isToday ? cost : nil, updatedAt: u, terminalBundleID: AIJSON.string(in: dict, keys: ["terminal_bundle_id", "terminalBundleID"]) ?? defaultBundleID, modelID: model))
        }
        return Array(Dictionary(out.map { ($0.id, $0) }, uniquingKeysWith: preferredSession).values)
    }

    private static func collectFilesByExtension(in directory: URL, extensions: Set<String>, maxFilesPerExtension: Int) -> [String: [URL]] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path),
              let en = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [:] }
        var buckets: [String: [(URL, Date)]] = [:]
        for case let url as URL in en {
            let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey])
            if v?.isDirectory == true { if skippedDirs.contains(url.lastPathComponent.lowercased()) { en.skipDescendants() }; continue }
            let ext = url.pathExtension.lowercased()
            if extensions.contains(ext), v?.isRegularFile == true { buckets[ext, default: []].append((url, v?.contentModificationDate ?? .distantPast)) }
        }
        return buckets.mapValues { Array($0.sorted { $0.1 > $1.1 }.prefix(maxFilesPerExtension).map(\.0)) }
    }

    private static func parseTimestamp(in d: [String: Any]) -> Date? { AIJSON.date(in: d, keys: ["timestamp", "updated_at", "updatedAt", "lastUpdatedAt", "created_at", "createdAt", "time"]) }
    private static func fileModDate(_ url: URL) -> Date? { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }

    private static func parseExplicitState(_ raw: String?) -> AISessionSummary.State {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "waiting_approval", "waitingapproval", "waiting", "approval": .waitingApproval
        case "compacting", "compact": .compacting; case "completed", "done", "finished", "idle": .completed
        case "stale", "expired": .stale; default: .running
        }
    }

    private static func extractUserTitleSnippet(from message: [String: Any]) -> String? {
        if let text = AIJSON.string(message["content"]) { return String(text.prefix(64)) }
        if let blocks = message["content"] as? [[String: Any]] {
            for b in blocks where (b["type"] as? String) == "text" { if let t = AIJSON.string(b["text"]) { return String(t.prefix(64)) } }
        }
        return nil
    }

    private static func inferTerminalBundleID(from rawHost: String) -> String? {
        let lower = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rules: [(String, TerminalAppTarget)] = [("antigravity", .antigravity), ("ghostty", .ghostty), ("iterm", .iTerm2), ("warp", .warp), ("cursor", .cursor), ("vscode", .vsCode), ("visual studio code", .vsCode), ("t3", .t3Code), ("terminal", .terminal)]
        return rules.first { lower.contains($0.0) }?.1.primaryBundleID
    }
}
