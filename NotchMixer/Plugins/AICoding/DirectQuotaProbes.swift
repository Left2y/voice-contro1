import Foundation
import os

struct DirectProviderQuotaPayload: Equatable, Sendable {
    let provider: AIProviderKind; let displayName, planName, statusMessage, balanceDisplayText: String?
    let status: AIQuotaWindow.Status; let windows: [AIQuotaWindow]; let balanceUSD: Double?
    let source: AIDataSource; let updatedAt: Date?

    init(
        provider: AIProviderKind, displayName: String? = nil, planName: String? = nil, status: AIQuotaWindow.Status,
        statusMessage: String? = nil, windows: [AIQuotaWindow] = [], balanceUSD: Double? = nil,
        balanceDisplayText: String? = nil, source: AIDataSource, updatedAt: Date? = nil
    ) {
        self.provider = provider; self.displayName = displayName; self.planName = planName; self.status = status
        self.statusMessage = statusMessage; self.windows = windows; self.balanceUSD = balanceUSD
        self.balanceDisplayText = balanceDisplayText; self.source = source; self.updatedAt = updatedAt
    }
}

struct DirectQuotaProbeOptions: Equatable, Sendable {
    let enableDirectProbes, enableCloudAPIs, enableLocalMagpieCacheFallback, forceRefresh: Bool
    init(enableDirectProbes: Bool = true, enableCloudAPIs: Bool = true, enableLocalMagpieCacheFallback: Bool = true, forceRefresh: Bool = false) {
        self.enableDirectProbes = enableDirectProbes; self.enableCloudAPIs = enableCloudAPIs
        self.enableLocalMagpieCacheFallback = enableLocalMagpieCacheFallback; self.forceRefresh = forceRefresh
    }
}

protocol DirectQuotaProviding: Sendable { func fetchQuotas(options: DirectQuotaProbeOptions, now: Date) async -> [DirectProviderQuotaPayload] }
struct EmptyDirectQuotaProvider: DirectQuotaProviding, Sendable { func fetchQuotas(options: DirectQuotaProbeOptions, now: Date) async -> [DirectProviderQuotaPayload] { [] } }
protocol ProcessCommandRunning: Sendable { func run(executable: String, arguments: [String], timeout: TimeInterval) async -> String? }

struct FoundationProcessCommandRunner: ProcessCommandRunning, Sendable {
    func run(executable: String, arguments: [String], timeout: TimeInterval = 1.5) async -> String? {
        guard FileManager.default.isExecutableFile(atPath: executable),
              let result = try? await SubprocessCommandRunner().run(executablePath: executable, arguments: arguments, timeout: max(timeout, 0.2)),
              result.exitCode == 0 || !result.stdout.isEmpty else { return nil }
        return result.stdout
    }
}

private final class LoopbackTrustDelegate: NSObject, URLSessionDelegate, Sendable {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if ["127.0.0.1", "::1", "localhost"].contains(challenge.protectionSpace.host.lowercased()),
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust { completionHandler(.useCredential, URLCredential(trust: trust)); return }
        completionHandler(.performDefaultHandling, nil)
    }
}

struct LoopbackHTTPSessionTransport: HTTPTransport, Sendable {
    static let shared = LoopbackHTTPSessionTransport(timeout: 1.5)
    private let session: URLSession
    init(timeout: TimeInterval = 1.5) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout; cfg.timeoutIntervalForResource = timeout
        cfg.waitsForConnectivity = false; cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg, delegate: LoopbackTrustDelegate(), delegateQueue: nil)
    }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) { try await session.data(for: request) }
}

struct DirectQuotaPaths: Sendable {
    let t3CachesDirectory, cockpitQuotaDirectory, magpieQuotasCacheURL, codexAuthURL, claudeCredentialsURL, geminiOAuthCredsURL, cursorStateDBURL, copilotHostsURL, copilotAppsURL: URL
    static var defaultUserPaths: DirectQuotaPaths {
        let h = FileManager.default.homeDirectoryForCurrentUser
        return DirectQuotaPaths(
            t3CachesDirectory: h.appendingPathComponent(".t3/caches", isDirectory: true),
            cockpitQuotaDirectory: h.appendingPathComponent(".antigravity_cockpit/cache/quota/authorized", isDirectory: true),
            magpieQuotasCacheURL: h.appendingPathComponent(".config/magpie/quotas.json"), codexAuthURL: h.appendingPathComponent(".codex/auth.json"),
            claudeCredentialsURL: h.appendingPathComponent(".claude/.credentials.json"), geminiOAuthCredsURL: h.appendingPathComponent(".gemini/oauth_creds.json"),
            cursorStateDBURL: h.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb"),
            copilotHostsURL: h.appendingPathComponent(".config/github-copilot/hosts.json"), copilotAppsURL: h.appendingPathComponent(".config/github-copilot/apps.json")
        )
    }
}

actor DirectQuotaProbeCache {
    struct Entry: Sendable { let payload: DirectProviderQuotaPayload?; let fetchedAt: Date; let ttl: TimeInterval; let backoffStartedAt, backoffUntil: Date? }
    struct AntigravityEndpoint: Equatable, Sendable { let scheme: String; let port: Int; let csrfToken: String?; let discoveredAt: Date }
    enum Decision: Equatable, Sendable { case hit(DirectProviderQuotaPayload?), miss, backedOff(DirectProviderQuotaPayload?) }

    private var entries: [String: Entry] = [:], cachedAntigravityEndpoint: AntigravityEndpoint?

    func decision(for key: String, now: Date, forceRefresh: Bool) -> Decision {
        guard let e = entries[key] else { return .miss }
        if let until = e.backoffUntil, now < until, (!forceRefresh || now.timeIntervalSince(e.backoffStartedAt ?? e.fetchedAt) < 60) { return .backedOff(e.payload) }
        return (!forceRefresh && now.timeIntervalSince(e.fetchedAt) < e.ttl) ? .hit(e.payload) : .miss
    }
    func storeSuccess(key: String, payload: DirectProviderQuotaPayload?, ttl: TimeInterval, now: Date) { entries[key] = Entry(payload: payload, fetchedAt: now, ttl: max(ttl, 0), backoffStartedAt: nil, backoffUntil: nil) }
    func storeUnavailable(key: String, ttl: TimeInterval = 60, now: Date) { entries[key] = Entry(payload: entries[key]?.payload, fetchedAt: now, ttl: max(ttl, 0), backoffStartedAt: nil, backoffUntil: nil) }
    func storeBackoff(key: String, fallbackPayload: DirectProviderQuotaPayload?, backoffSeconds: TimeInterval, now: Date) { entries[key] = Entry(payload: entries[key]?.payload ?? fallbackPayload, fetchedAt: now, ttl: backoffSeconds, backoffStartedAt: now, backoffUntil: now.addingTimeInterval(max(backoffSeconds, 1))) }
    func antigravityEndpoint(now: Date, forceRefresh: Bool) -> AntigravityEndpoint? { guard !forceRefresh, let ep = cachedAntigravityEndpoint, now.timeIntervalSince(ep.discoveredAt) < 300 else { return nil }; return ep }
    func setAntigravityEndpoint(_ endpoint: AntigravityEndpoint?) { cachedAntigravityEndpoint = endpoint }
}

private enum RemoteProbeOutcome: Sendable { case success(DirectProviderQuotaPayload), backoff, unavailable }

private enum QuotaHTTP {
    static func execute(urlString: String, method: String = "GET", headers: [String: String], body: Data? = nil, transport: any HTTPTransport, parse: (Data) -> DirectProviderQuotaPayload?) async -> RemoteProbeOutcome {
        guard let url = URL(string: urlString) else { return .unavailable }
        var req = URLRequest(url: url); req.httpMethod = method; req.timeoutInterval = 4.0; req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Accept"); for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, resp) = try await transport.data(for: req)
            if let http = resp as? HTTPURLResponse {
                if [401, 403, 429].contains(http.statusCode) { return .backoff }
                guard (200...299).contains(http.statusCode) else { return .unavailable }
            }
            return parse(data).map(RemoteProbeOutcome.success) ?? .unavailable
        } catch { return .unavailable }
    }
}

struct DirectQuotaAggregator: DirectQuotaProviding, Sendable {
    private let paths: DirectQuotaPaths; private let remoteTransport, loopbackTransport: any HTTPTransport
    private let commandRunner: any ProcessCommandRunning; private let cache: DirectQuotaProbeCache

    init(
        paths: DirectQuotaPaths = .defaultUserPaths, transport: any HTTPTransport = URLSessionHTTPTransport.shared,
        loopbackTransport: any HTTPTransport = LoopbackHTTPSessionTransport.shared,
        commandRunner: any ProcessCommandRunning = FoundationProcessCommandRunner(), cache: DirectQuotaProbeCache = DirectQuotaProbeCache()
    ) {
        self.paths = paths; self.remoteTransport = transport; self.loopbackTransport = loopbackTransport
        self.commandRunner = commandRunner; self.cache = cache
    }

    func fetchQuotas(options: DirectQuotaProbeOptions = DirectQuotaProbeOptions(), now: Date = Date()) async -> [DirectProviderQuotaPayload] {
        guard options.enableDirectProbes else { return [] }
        var collected: [DirectProviderQuotaPayload] = []
        await withTaskGroup(of: [DirectProviderQuotaPayload].self) { group in
            group.addTask { await self.probeAntigravity(now: now, forceRefresh: options.forceRefresh).map { [$0] } ?? [] }
            let specs: [(String, String?, AIProviderKind, @Sendable () async -> RemoteProbeOutcome?)] = [
                ("codex-wham", "codex.json", .codex, { guard let a = CodexQuotaProbe.readAuth(at: self.paths.codexAuthURL) else { return nil }; return await CodexQuotaProbe.fetchWhamUsage(auth: a, transport: self.remoteTransport, now: now) }),
                ("claude-oauth", "claudeAgent.json", .claude, { guard let t = ClaudeQuotaProbe.readOAuthAccessToken(at: self.paths.claudeCredentialsURL, now: now) else { return nil }; return await ClaudeQuotaProbe.fetchOAuthUsage(accessToken: t, transport: self.remoteTransport, now: now) }),
                ("gemini-cloudcode", nil, .gemini, { guard let t = GeminiQuotaProbe.readValidAccessToken(at: self.paths.geminiOAuthCredsURL, now: now) else { return nil }; return await GeminiQuotaProbe.fetchUserQuota(accessToken: t, transport: self.remoteTransport, now: now) }),
                ("cursor-usage", "cursor.json", .cursor, { guard let t = CursorQuotaProbe.readAccessToken(at: self.paths.cursorStateDBURL) else { return nil }; return await CursorQuotaProbe.fetchCurrentPeriodUsage(accessToken: t, transport: self.remoteTransport, now: now) }),
                ("copilot-user", nil, .copilot, { guard let t = CopilotQuotaProbe.readOAuthToken(hostsURL: self.paths.copilotHostsURL, appsURL: self.paths.copilotAppsURL) else { return nil }; return await CopilotQuotaProbe.fetchInternalUser(oauthToken: t, transport: self.remoteTransport, now: now) })
            ]
            for s in specs { group.addTask { await self.probeCloudOrCache(cacheKey: s.0, t3FileName: s.1, provider: s.2, options: options, now: now, remoteFetch: s.3).map { [$0] } ?? [] } }
            group.addTask { self.readAdditionalT3Caches(now: now) }
            if options.enableLocalMagpieCacheFallback { group.addTask { self.readLocalMagpieQuotasCache(now: now) } }
            for await batch in group { collected.append(contentsOf: batch) }
        }
        return Self.mergePayloads(collected)
    }

    private func probeCloudOrCache(cacheKey: String, t3FileName: String?, provider: AIProviderKind, options: DirectQuotaProbeOptions, now: Date, remoteFetch: @Sendable () async -> RemoteProbeOutcome?) async -> DirectProviderQuotaPayload? {
        if options.enableCloudAPIs {
            switch await cache.decision(for: cacheKey, now: now, forceRefresh: options.forceRefresh) {
            case let .hit(cached), let .backedOff(cached): if let cached { return cached }
            case .miss:
                if let outcome = await remoteFetch() {
                    switch outcome {
                    case let .success(p): await cache.storeSuccess(key: cacheKey, payload: p, ttl: 120, now: now); return p
                    case .backoff: await cache.storeBackoff(key: cacheKey, fallbackPayload: nil, backoffSeconds: 300, now: now)
                    case .unavailable:
                        await cache.storeUnavailable(key: cacheKey, ttl: 60, now: now)
                        if case let .hit(preserved) = await cache.decision(for: cacheKey, now: now, forceRefresh: false), let preserved { return preserved }
                    }
                }
            }
        }
        if let t3FileName, let data = try? Data(contentsOf: paths.t3CachesDirectory.appendingPathComponent(t3FileName)),
           let parsed = AntigravityQuotaProbe.parseT3ProviderCache(data: data, provider: provider, now: now), !parsed.windows.isEmpty { return parsed }
        return nil
    }

    private func probeAntigravity(now: Date, forceRefresh: Bool) async -> DirectProviderQuotaPayload? {
        let live: DirectProviderQuotaPayload?
        switch await cache.decision(for: "antigravity-rpc", now: now, forceRefresh: forceRefresh) {
        case let .hit(cached), let .backedOff(cached): live = cached
        case .miss:
            var probed: DirectProviderQuotaPayload?
            if let fast = await cache.antigravityEndpoint(now: now, forceRefresh: forceRefresh) {
                probed = await AntigravityQuotaProbe.queryEndpointOnScheme(scheme: fast.scheme, port: fast.port, csrfToken: fast.csrfToken, transport: loopbackTransport, now: now)
                if probed == nil { await cache.setAntigravityEndpoint(nil) }
            }
            if probed == nil {
                let d = await AntigravityQuotaProbe.probeLiveLoopbackWithEndpoint(commandRunner: commandRunner, transport: loopbackTransport, now: now)
                probed = d.payload; if let ep = d.endpoint { await cache.setAntigravityEndpoint(.init(scheme: ep.scheme, port: ep.port, csrfToken: ep.csrfToken, discoveredAt: now)) }
            }
            await cache.storeSuccess(key: "antigravity-rpc", payload: probed, ttl: probed != nil ? 20 : 15, now: now); live = probed
        }

        var candidates = [live].compactMap { $0 }.filter { !$0.windows.isEmpty }
        if let data = try? Data(contentsOf: paths.t3CachesDirectory.appendingPathComponent("antigravity.json")),
           let p = AntigravityQuotaProbe.parseT3ProviderCache(data: data, provider: .antigravity, now: now), !p.windows.isEmpty { candidates.append(p) }
        if let c = AntigravityQuotaProbe.readNewestCockpitCache(in: paths.cockpitQuotaDirectory, now: now), !c.windows.isEmpty { candidates.append(c) }
        guard let best = AntigravityQuotaProbe.selectFreshestSnapshot(from: candidates) else { return nil }
        guard best.planName == nil, let livePlan = live?.planName else { return best }
        return DirectProviderQuotaPayload(provider: best.provider, displayName: best.displayName, planName: livePlan, status: best.status, statusMessage: best.statusMessage, windows: best.windows, balanceUSD: best.balanceUSD, balanceDisplayText: best.balanceDisplayText, source: best.source, updatedAt: best.updatedAt)
    }

    private func readAdditionalT3Caches(now: Date) -> [DirectProviderQuotaPayload] {
        guard let items = try? FileManager.default.contentsOfDirectory(at: paths.t3CachesDirectory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        let handled: Set<String> = ["antigravity.json", "claudeagent.json", "codex.json", "cursor.json"]
        return items.compactMap { url -> DirectProviderQuotaPayload? in
            guard url.pathExtension.lowercased() == "json", !handled.contains(url.lastPathComponent.lowercased()),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: url),
                  let p = AntigravityQuotaProbe.parseT3ProviderCache(data: data, provider: AIProviderKind.normalized(from: url.deletingPathExtension().lastPathComponent), now: now),
                  !p.windows.isEmpty else { return nil }
            return p
        }
    }

    private func readLocalMagpieQuotasCache(now: Date) -> [DirectProviderQuotaPayload] {
        guard let data = try? Data(contentsOf: paths.magpieQuotasCacheURL), let parsed = try? MagpieGatewayClient.parseLocalQuotasCache(data: data, now: now) else { return [] }
        return parsed.compactMap {
            guard !$0.windows.isEmpty || $0.balanceDisplayText != nil || $0.balanceUSD != nil else { return nil }
            return DirectProviderQuotaPayload(provider: $0.provider, displayName: $0.displayName, planName: $0.planName, status: $0.status, statusMessage: $0.statusMessage, windows: $0.windows, balanceUSD: $0.balanceUSD, balanceDisplayText: $0.balanceDisplayText, source: .localCache, updatedAt: $0.updatedAt)
        }
    }

    private static func mergePayloads(_ items: [DirectProviderQuotaPayload]) -> [DirectProviderQuotaPayload] {
        var best: [AIProviderKind: DirectProviderQuotaPayload] = [:], order: [AIProviderKind] = []
        for item in items {
            if let cur = best[item.provider] { if shouldPrefer(item, over: cur) { best[item.provider] = item } }
            else { order.append(item.provider); best[item.provider] = item }
        }
        return order.compactMap { best[$0] }
    }

    private static func shouldPrefer(_ cand: DirectProviderQuotaPayload, over cur: DirectProviderQuotaPayload) -> Bool {
        let cc = cand.status == .connected && (!cand.windows.isEmpty || cand.balanceDisplayText != nil)
        let uc = cur.status == .connected && (!cur.windows.isEmpty || cur.balanceDisplayText != nil)
        if cc != uc { return cc }
        if (cand.source == .direct) != (cur.source == .direct) { return cand.source == .direct }
        return cand.windows.isEmpty != cur.windows.isEmpty ? !cand.windows.isEmpty : (cand.updatedAt ?? .distantPast) > (cur.updatedAt ?? .distantPast)
    }
}

enum AntigravityQuotaProbe {
    struct ProcessCandidate: Equatable, Sendable { let pid: String; let csrfToken: String?; let priority: Int }

    static func probeLiveLoopback(commandRunner: any ProcessCommandRunning, transport: any HTTPTransport, now: Date = Date()) async -> DirectProviderQuotaPayload? {
        await probeLiveLoopbackWithEndpoint(commandRunner: commandRunner, transport: transport, now: now).payload
    }

    fileprivate static func probeLiveLoopbackWithEndpoint(commandRunner: any ProcessCommandRunning, transport: any HTTPTransport, now: Date) async -> (payload: DirectProviderQuotaPayload?, endpoint: (scheme: String, port: Int, csrfToken: String?)?) {
        guard let ps = await commandRunner.run(executable: "/bin/ps", arguments: ["-axo", "pid=,args="], timeout: 1.5) else { return (nil, nil) }
        let cands = parseProcessCandidates(from: ps)
        guard !cands.isEmpty, let lsof = await commandRunner.run(executable: "/usr/sbin/lsof", arguments: ["-nP", "-a", "-iTCP", "-sTCP:LISTEN", "-Fn", "-p", cands.map(\.pid).joined(separator: ",")], timeout: 1.5) else { return (nil, nil) }
        let portsByPID = parseLsofPorts(from: lsof)
        var endpoints: [(Int, String?)] = [], seen = Set<Int>()
        for c in cands { for p in portsByPID[c.pid] ?? [] where seen.insert(p).inserted { endpoints.append((p, c.csrfToken)) } }

        var results: [(payload: DirectProviderQuotaPayload, scheme: String, port: Int, csrfToken: String?)] = []
        await withTaskGroup(of: (DirectProviderQuotaPayload, String, Int, String?)?.self) { group in
            for ep in endpoints.prefix(8) {
                group.addTask {
                    for scheme in ["https", "http"] {
                        if let p = await queryEndpointOnScheme(scheme: scheme, port: ep.0, csrfToken: ep.1, transport: transport, now: now), !p.windows.isEmpty { return (p, scheme, ep.0, ep.1) }
                    }
                    return nil
                }
            }
            for await item in group { if let item { results.append(item) } }
        }
        guard let best = selectFreshestSnapshot(from: results.map(\.payload)) else { return (nil, nil) }
        let matched = results.first { $0.payload == best }
        return (best, matched.map { ($0.scheme, $0.port, $0.csrfToken) })
    }

    fileprivate static func queryEndpointOnScheme(scheme: String, port: Int, csrfToken: String?, transport: any HTTPTransport, now: Date) async -> DirectProviderQuotaPayload? {
        let body = Data("{\"metadata\":{\"ideName\":\"antigravity\",\"extensionName\":\"antigravity\",\"locale\":\"en\"}}".utf8)
        let base = "\(scheme)://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService"
        if let u = URL(string: "\(base)/RetrieveUserQuotaSummary"), let d = await postConnectJSON(url: u, body: body, csrfToken: csrfToken, transport: transport),
           let s = parseRetrieveUserQuotaSummary(data: d, now: now), !s.windows.isEmpty {
            var plan = s.planName
            if plan == nil, let su = URL(string: "\(base)/GetUserStatus"), let sd = await postConnectJSON(url: su, body: body, csrfToken: csrfToken, transport: transport) { plan = parseGetUserStatus(data: sd, now: now)?.planName }
            return DirectProviderQuotaPayload(provider: .antigravity, displayName: "Antigravity", planName: plan, status: .connected, windows: s.windows, source: .direct, updatedAt: now)
        }
        if let u = URL(string: "\(base)/GetUserStatus"), let d = await postConnectJSON(url: u, body: body, csrfToken: csrfToken, transport: transport),
           let s = parseGetUserStatus(data: d, now: now), !s.windows.isEmpty { return s }
        return nil
    }

    private static func postConnectJSON(url: URL, body: Data, csrfToken: String?, transport: any HTTPTransport) async -> Data? {
        var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 1.2; req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.setValue("application/json", forHTTPHeaderField: "Accept"); req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        if let csrfToken, !csrfToken.isEmpty { req.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token") }
        guard let (data, resp) = try? await transport.data(for: req), let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty else { return nil }
        return data
    }

    static func parseProcessCandidates(from psOutput: String) -> [ProcessCandidate] {
        let excluded = ["mcp-server", "mcp_server", "helper (renderer)", "helper (gpu)", "helper (plugin)", "crashpad", "language_server_probe"]
        var out: [ProcessCandidate] = []
        for line in psOutput.split(whereSeparator: \.isNewline) {
            let parts = line.trimmingCharacters(in: .whitespaces).split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2, Int(parts[0]) != nil else { continue }
            let args = String(parts[1]), lower = args.lowercased()
            guard !excluded.contains(where: lower.contains) else { continue }
            let isLS = lower.contains("language_server") && (lower.contains("antigravity") || lower.contains("csrf_token") || lower.contains("extension_server_port"))
            let isAgy = lower.contains("/antigravity") || lower.hasPrefix("agy") || lower.contains("/agy")
            guard isLS || isAgy else { continue }
            out.append(ProcessCandidate(pid: String(parts[0]), csrfToken: extractCSRFFlag(from: args), priority: isLS ? 0 : (lower.contains("antigravity acp") ? 1 : 2)))
        }
        return out.sorted { $0.priority != $1.priority ? $0.priority < $1.priority : (Int($0.pid) ?? 0) > (Int($1.pid) ?? 0) }
    }

    static func selectFreshestSnapshot(from payloads: [DirectProviderQuotaPayload]) -> DirectProviderQuotaPayload? {
        let nonEmpty = payloads.filter { !$0.windows.isEmpty }
        guard !nonEmpty.isEmpty else { return payloads.first }
        func rank(_ p: DirectProviderQuotaPayload) -> (Int64, Double, Int, Int, Date) {
            let active = p.windows.compactMap { ($0.effectiveUsedFraction ?? 0) > 0.0001 ? $0.resetsAt : nil }
            let maxTS = (active.isEmpty ? p.windows.compactMap(\.resetsAt) : active).map(\.timeIntervalSince1970).max() ?? 0
            let bucket = (maxTS.isFinite && maxTS > 0 && maxTS < 1e15) ? Int64(floor(maxTS / 300.0)) : 0
            return (bucket, p.windows.reduce(0.0) { $0 + ($1.effectiveUsedFraction ?? 0) }, p.source == .direct ? 1 : 0, p.windows.count, p.updatedAt ?? .distantPast)
        }
        return nonEmpty.max { l, r in
            let (a, b) = (rank(l), rank(r))
            if a.0 != b.0 { return a.0 < b.0 }; if abs(a.1 - b.1) > 0.0001 { return a.1 < b.1 }
            if a.2 != b.2 { return a.2 < b.2 }; return a.3 != b.3 ? a.3 < b.3 : a.4 < b.4
        }
    }

    static func parseLsofPorts(from lsofOutput: String) -> [String: [Int]] {
        var map: [String: [Int]] = [:], currentPID: String?
        func appendPort(_ ep: String, pid: String) {
            let lower = ep.lowercased()
            guard ["127.0.0.1:", "[::1]:", "localhost:", "*:"].contains(where: lower.hasPrefix),
                  let c = ep.lastIndex(of: ":"), let port = Int(ep[ep.index(after: c)...]), (1...65_535).contains(port) else { return }
            var arr = map[pid] ?? []; if !arr.contains(port) { arr.append(port); map[pid] = arr }
        }
        for raw in lsofOutput.split(whereSeparator: \.isNewline) {
            let line = String(raw).trimmingCharacters(in: .whitespaces); guard !line.isEmpty else { continue }
            if line.hasPrefix("p"), let pid = Int(line.dropFirst()) { currentPID = String(pid); continue }
            if line.hasPrefix("n"), let currentPID { appendPort(String(line.dropFirst()), pid: currentPID); continue }
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if tokens.count >= 9, Int(tokens[1]) != nil { for t in tokens where t.contains(":") { appendPort(t, pid: tokens[1]) } }
        }
        return map
    }

    private static func extractCSRFFlag(from args: String) -> String? {
        let tokens = args.split(whereSeparator: \.isWhitespace).map(String.init)
        for (i, t) in tokens.enumerated() {
            if t.hasPrefix("--csrf_token=") || t.hasPrefix("--csrf-token=") { return t.split(separator: "=", maxSplits: 1).last.flatMap { $0.isEmpty ? nil : String($0) } }
            if (t == "--csrf_token" || t == "--csrf-token"), i + 1 < tokens.count { return tokens[i + 1].isEmpty ? nil : tokens[i + 1] }
        }
        return nil
    }

    static func parseRetrieveUserQuotaSummary(data: Data, now: Date = Date()) -> DirectProviderQuotaPayload? {
        guard let root = AIJSON.object(from: data), let groups = ((root["response"] as? [String: Any]) ?? root)["groups"] as? [[String: Any]] else { return nil }
        var windows: [AIQuotaWindow] = []
        for g in groups {
            let gn = (g["displayName"] as? String) ?? ""
            for b in (g["buckets"] as? [[String: Any]] ?? []) {
                guard let rem = AIJSON.double(b["remainingFraction"]) else { continue }
                let used = min(max(1.0 - rem, 0), 1), bid = (b["bucketId"] as? String) ?? "", wt = (b["window"] as? String) ?? ""
                let label = formatSummaryBucketLabel(bucketID: bid, groupName: gn, windowTag: wt, fallback: (b["displayName"] as? String) ?? "Quota")
                windows.append(AIQuotaWindow(id: bid.isEmpty ? label : bid, label: label, usedFraction: used, resetsAt: used > 0.0001 ? AIJSON.date(b["resetTime"]) : nil, status: .connected, detailMessage: b["description"] as? String))
            }
        }
        return windows.isEmpty ? nil : DirectProviderQuotaPayload(provider: .antigravity, displayName: "Antigravity", status: .connected, windows: windows.sorted { windowSortKey($0) < windowSortKey($1) }, source: .direct, updatedAt: now)
    }

    static func parseGetUserStatus(data: Data, now: Date = Date()) -> DirectProviderQuotaPayload? {
        guard let root = AIJSON.object(from: data) else { return nil }
        let us = (root["userStatus"] as? [String: Any]) ?? root
        let rawPlan = ((us["userTier"] as? [String: Any])?["name"] as? String) ?? (((us["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any])?["planName"] as? String)
        let windows = groupModelQuotaConfigs(((us["cascadeModelConfigData"] as? [String: Any])?["clientModelConfigs"] as? [[String: Any]]) ?? [])
        guard !windows.isEmpty else { return nil }
        let t = rawPlan?.trimmingCharacters(in: .whitespacesAndNewlines)
        let plan: String? = if let t, !t.isEmpty {
            t.caseInsensitiveCompare("Google AI Ultra") == .orderedSame ? "AI Ultra" : (t.caseInsensitiveCompare("Google AI Pro") == .orderedSame ? "AI Pro" : t)
        } else { nil }
        return DirectProviderQuotaPayload(provider: .antigravity, displayName: "Antigravity", planName: plan, status: .connected, windows: windows, source: .direct, updatedAt: now)
    }

    static func parseT3ProviderCache(data: Data, provider: AIProviderKind, now: Date = Date()) -> DirectProviderQuotaPayload? {
        guard let root = AIJSON.object(from: data), let ul = root["usageLimits"] as? [String: Any], let raw = ul["windows"] as? [[String: Any]], !raw.isEmpty else { return nil }
        let checkedAt = AIJSON.date(ul["checkedAt"]) ?? AIJSON.date(root["checkedAt"]) ?? now
        let windows: [AIQuotaWindow] = raw.compactMap { r in
            guard let pct = AIJSON.double(r["usedPercent"]) else { return nil }
            let id = (r["id"] as? String) ?? ""
            let label = ((r["label"] as? String) ?? id).replacingOccurrences(of: "Claude & GPT (shared)", with: "Claude/GPT")
                .replacingOccurrences(of: " · 5-hour", with: " 5h").replacingOccurrences(of: " · Weekly", with: " 7d")
                .replacingOccurrences(of: "5-hour", with: "5h").replacingOccurrences(of: "Weekly", with: "7d").trimmingCharacters(in: .whitespacesAndNewlines)
            return AIQuotaWindow(id: id.isEmpty ? label : id, label: label, usedFraction: pct / 100.0, resetsAt: AIJSON.date(r["resetsAt"]), status: .connected)
        }
        return windows.isEmpty ? nil : DirectProviderQuotaPayload(provider: provider, displayName: provider.displayName, status: .connected, windows: windows.sorted { windowSortKey($0) < windowSortKey($1) }, source: .localCache, updatedAt: checkedAt)
    }

    static func readNewestCockpitCache(in directory: URL, now: Date = Date()) -> DirectProviderQuotaPayload? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return nil }
        let sorted = files.filter { $0.pathExtension.lowercased() == "json" }.sorted {
            ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        for url in sorted { if let d = try? Data(contentsOf: url), let p = parseCockpitCache(data: d, now: now), !p.windows.isEmpty { return p } }
        return nil
    }

    static func parseCockpitCache(data: Data, now: Date = Date()) -> DirectProviderQuotaPayload? {
        guard let root = AIJSON.object(from: data), (root["isForbidden"] as? Bool) != true else { return nil }
        let updatedAt = AIJSON.date(root["updatedAt"]) ?? now, rawModels: [[String: Any]]
        if let list = root["models"] as? [[String: Any]] { rawModels = list }
        else if let dict = root["models"] as? [String: [String: Any]] { rawModels = dict.map { k, v in var m = v; m["displayName"] = m["displayName"] ?? k; return m } }
        else { return nil }
        let windows = groupModelQuotaConfigs(rawModels.compactMap { item in
            guard let rem = AIJSON.double(item["remainingFraction"]) ?? AIJSON.double(item["remainingPercentage"]).map({ $0 / 100.0 }) else { return nil }
            var info: [String: Any] = ["remainingFraction": rem]; if let rt = item["resetTime"] { info["resetTime"] = rt }
            return ["label": (item["displayName"] as? String) ?? (item["id"] as? String) ?? "Model", "quotaInfo": info]
        })
        return windows.isEmpty ? nil : DirectProviderQuotaPayload(provider: .antigravity, displayName: "Antigravity", status: .connected, windows: windows, source: .localCache, updatedAt: updatedAt)
    }

    private static func groupModelQuotaConfigs(_ configs: [[String: Any]]) -> [AIQuotaWindow] {
        var buckets: [String: (id: String, label: String, order: Int, minRem: Double, resetAt: Date?)] = [:]
        for cfg in configs {
            guard let info = cfg["quotaInfo"] as? [String: Any], let rem = AIJSON.double(info["remainingFraction"]) else { continue }
            let clamped = min(max(rem, 0), 1), lower = ((cfg["label"] as? String) ?? (cfg["modelId"] as? String) ?? "").lowercased()
            let spec: (String, String, Int)
            if lower.contains("claude") || lower.contains("opus") || lower.contains("sonnet") || lower.contains("gpt") { spec = ("3p-shared", "Claude / GPT", 0) }
            else if lower.contains("flash") { spec = ("gemini-flash", "Gemini Flash", 2) }
            else if lower.contains("gemini") || lower.contains("orchestrator") { spec = ("gemini-pro", "Gemini Pro", 1) } else { continue }
            let reset = AIJSON.date(info["resetTime"])
            if var cur = buckets[spec.0] {
                if clamped < cur.minRem { cur.minRem = clamped; cur.resetAt = reset ?? cur.resetAt } else if cur.resetAt == nil { cur.resetAt = reset }
                buckets[spec.0] = cur
            } else { buckets[spec.0] = (spec.0, spec.1, spec.2, clamped, reset) }
        }
        return buckets.values.sorted { $0.order < $1.order }.map { AIQuotaWindow(id: $0.id, label: $0.label, usedFraction: 1.0 - $0.minRem, resetsAt: $0.resetAt, status: .connected) }
    }

    private static func formatSummaryBucketLabel(bucketID: String, groupName: String, windowTag: String, fallback: String) -> String {
        let lid = bucketID.lowercased(), lg = groupName.lowercased(), lw = windowTag.lowercased()
        let fam = (lid.contains("3p") || lg.contains("claude") || lg.contains("gpt")) ? "Claude/GPT" : ((lid.contains("gemini") || lg.contains("gemini")) ? "Gemini" : (groupName.isEmpty ? fallback : groupName))
        if lw == "5h" || lid.hasSuffix("-5h") { return "\(fam) 5h" }
        if lw == "weekly" || lid.hasSuffix("-weekly") { return "\(fam) 7d" }
        return "\(fam) \(windowTag)".trimmingCharacters(in: .whitespaces)
    }

    private static func windowSortKey(_ w: AIQuotaWindow) -> (Int, String) {
        let l = w.label.lowercased(), id = w.id.lowercased()
        return ((l.contains("5h") || id.contains("5h")) ? 0 : ((l.contains("7d") || l.contains("weekly") || id.contains("weekly")) ? 1 : 2), w.label)
    }
}

enum CodexQuotaProbe {
    struct AuthCredentials: Sendable { let accessToken: String; let accountID: String? }
    static func readAuth(at url: URL) -> AuthCredentials? {
        guard let d = try? Data(contentsOf: url), let r = AIJSON.object(from: d), let tok = r["tokens"] as? [String: Any],
              let a = tok["access_token"] as? String, !a.isEmpty else { return nil }
        return AuthCredentials(accessToken: a, accountID: tok["account_id"] as? String)
    }
    fileprivate static func fetchWhamUsage(auth: AuthCredentials, transport: any HTTPTransport, now: Date) async -> RemoteProbeOutcome {
        var h = ["Authorization": "Bearer \(auth.accessToken)"]; if let id = auth.accountID, !id.isEmpty { h["ChatGPT-Account-Id"] = id }
        return await QuotaHTTP.execute(urlString: "https://chatgpt.com/backend-api/wham/usage", headers: h, transport: transport) { parseWhamUsage(data: $0, now: now) }
    }
    static func parseWhamUsage(data: Data, now: Date = Date()) -> DirectProviderQuotaPayload? {
        guard let root = AIJSON.object(from: data) else { return nil }
        var windows: [AIQuotaWindow] = []
        if let rl = root["rate_limit"] as? [String: Any] {
            if let p = rl["primary_window"] as? [String: Any], let w = parseRateLimitWindow(p, idPrefix: "primary") { windows.append(w) }
            if let s = rl["secondary_window"] as? [String: Any], let w = parseRateLimitWindow(s, idPrefix: "secondary") { windows.append(w) }
        }
        for (idx, item) in (root["additional_rate_limits"] as? [[String: Any]] ?? []).enumerated() {
            if let p = (item["rate_limit"] as? [String: Any])?["primary_window"] as? [String: Any],
               let w = parseRateLimitWindow(p, idPrefix: "extra-\(idx)", namePrefix: (item["limit_name"] as? String) ?? "Extra") { windows.append(w) }
        }
        var balUSD: Double?, balDisp: String?
        if let cr = root["credits"] as? [String: Any], (cr["has_credits"] as? Bool) == true, let dbl = AIJSON.double(cr["balance"]) {
            balUSD = dbl; balDisp = String(format: "$%.2f", locale: Locale(identifier: "en_US_POSIX"), dbl)
        }
        return (windows.isEmpty && balDisp == nil) ? nil : DirectProviderQuotaPayload(provider: .codex, displayName: "Codex", planName: root["plan_type"] as? String, status: .connected, windows: windows, balanceUSD: balUSD, balanceDisplayText: balDisp, source: .direct, updatedAt: now)
    }
    static func parseRolloutRateLimits(_ rateLimits: [String: Any], timestamp: Date) -> DirectProviderQuotaPayload? {
        let windows = [("primary", "rollout-primary"), ("secondary", "rollout-secondary")].compactMap { k, p in (rateLimits[k] as? [String: Any]).flatMap { parseRateLimitWindow($0, idPrefix: p) } }
        return windows.isEmpty ? nil : DirectProviderQuotaPayload(provider: .codex, displayName: "Codex", planName: rateLimits["plan_type"] as? String, status: .connected, windows: windows, source: .localCache, updatedAt: timestamp)
    }
    private static func parseRateLimitWindow(_ dict: [String: Any], idPrefix: String, namePrefix: String? = nil) -> AIQuotaWindow? {
        guard let used = AIJSON.double(dict["used_percent"]) else { return nil }
        let secs = AIJSON.double(dict["limit_window_seconds"]) ?? AIJSON.double(dict["window_minutes"]).map { $0 * 60 }
        let wl = secs.flatMap { s -> String? in
            guard s.isFinite, s > 0 else { return nil }
            let m = Int(min((s / 60).rounded(), Double(365 * 1_440 * 10)))
            return m >= 1_440 ? "\(m / 1_440)d" : (m >= 60 ? "\(m / 60)h" : "\(max(m, 1))m")
        } ?? "Quota"
        return AIQuotaWindow(id: "\(idPrefix)-\(wl)", label: namePrefix.map { "\($0) · \(wl)" } ?? wl, usedFraction: used / 100.0, resetsAt: AIJSON.date(dict["reset_at"] ?? dict["resets_at"]), status: .connected)
    }
}

enum ClaudeQuotaProbe {
    static func readOAuthAccessToken(at url: URL, now: Date = Date()) -> String? {
        guard let d = try? Data(contentsOf: url), let r = AIJSON.object(from: d), let oauth = r["claudeAiOauth"] as? [String: Any],
              let t = oauth["accessToken"] as? String, !t.isEmpty else { return nil }
        if let exp = AIJSON.date(oauth["expiresAt"]), exp.timeIntervalSince(now) < -60 { return nil }
        return t
    }
    fileprivate static func fetchOAuthUsage(accessToken: String, transport: any HTTPTransport, now: Date) async -> RemoteProbeOutcome {
        await QuotaHTTP.execute(urlString: "https://api.anthropic.com/api/oauth/usage", headers: ["Authorization": "Bearer \(accessToken)", "anthropic-beta": "oauth-2025-04-20", "User-Agent": "claude-code/1.0"], transport: transport) { parseOAuthUsage(data: $0, now: now) }
    }
    static func parseOAuthUsage(data: Data, now: Date = Date()) -> DirectProviderQuotaPayload? {
        guard let root = AIJSON.object(from: data) else { return nil }
        var windows: [AIQuotaWindow] = [("five_hour", "5h"), ("seven_day", "7d"), ("seven_day_sonnet", "7d Sonnet"), ("seven_day_opus", "7d Opus")].compactMap { k, l in
            guard let b = root[k] as? [String: Any], let u = AIJSON.double(b["utilization"]) else { return nil }
            return AIQuotaWindow(id: k, label: l, usedFraction: u / 100.0, resetsAt: AIJSON.date(b["resets_at"]), status: .connected)
        }
        if let ex = root["extra_usage"] as? [String: Any], (ex["is_enabled"] as? Bool) == true, let u = AIJSON.double(ex["utilization"]) {
            windows.append(AIQuotaWindow(id: "extra_usage", label: "Extra", usedFraction: u / 100.0, status: .connected))
        }
        return windows.isEmpty ? nil : DirectProviderQuotaPayload(provider: .claude, displayName: "Claude Code", status: .connected, windows: windows, source: .direct, updatedAt: now)
    }
}

enum GeminiQuotaProbe {
    static func readValidAccessToken(at url: URL, now: Date = Date()) -> String? {
        guard let d = try? Data(contentsOf: url), let r = AIJSON.object(from: d), let t = r["access_token"] as? String, !t.isEmpty else { return nil }
        if let exp = AIJSON.date(r["expiry_date"]), exp.timeIntervalSince(now) < -60 { return nil }
        return t
    }
    fileprivate static func fetchUserQuota(accessToken: String, transport: any HTTPTransport, now: Date) async -> RemoteProbeOutcome {
        await QuotaHTTP.execute(urlString: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota", method: "POST", headers: ["Authorization": "Bearer \(accessToken)", "Content-Type": "application/json"], body: Data("{}".utf8), transport: transport) { parseRetrieveUserQuota(data: $0, now: now) }
    }
    static func parseRetrieveUserQuota(data: Data, now: Date = Date()) -> DirectProviderQuotaPayload? {
        guard let root = AIJSON.object(from: data), let buckets = root["buckets"] as? [[String: Any]] else { return nil }
        var grouped: [String: (id: String, label: String, order: Int, rem: Double, reset: Date?)] = [:]
        for b in buckets {
            guard let rem = AIJSON.double(b["remainingFraction"]) else { continue }
            let clamped = min(max(rem, 0), 1), isFlash = ((b["modelId"] as? String) ?? "gemini").lowercased().contains("flash")
            let spec = isFlash ? ("gemini-cli-flash", "Flash", 1) : ("gemini-cli-pro", "Pro", 0), reset = AIJSON.date(b["resetTime"])
            if var cur = grouped[spec.0] { if clamped < cur.rem { cur.rem = clamped; cur.reset = reset ?? cur.reset }; grouped[spec.0] = cur } else { grouped[spec.0] = (spec.0, spec.1, spec.2, clamped, reset) }
        }
        let windows = grouped.values.sorted { $0.order < $1.order }.map { AIQuotaWindow(id: $0.id, label: $0.label, usedFraction: 1.0 - $0.rem, resetsAt: $0.reset, status: .connected) }
        return windows.isEmpty ? nil : DirectProviderQuotaPayload(provider: .gemini, displayName: "Gemini", status: .connected, windows: windows, source: .direct, updatedAt: now)
    }
}

enum CursorQuotaProbe {
    static func readAccessToken(at dbURL: URL) -> String? {
        SQLiteReadOnlyReader.withDatabase(at: dbURL) { db in
            guard SQLiteReadOnlyReader.tableExists(db, named: "ItemTable") else { return nil }
            let rows = try SQLiteReadOnlyReader.queryRows(db: db, sql: "SELECT value FROM ItemTable WHERE key = 'cursorAuth/accessToken' LIMIT 1", rowMapper: { SQLiteReadOnlyReader.stringColumn($0, index: 0) })
            guard let raw = rows.first?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            return raw.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        } ?? nil
    }
    fileprivate static func fetchCurrentPeriodUsage(accessToken: String, transport: any HTTPTransport, now: Date) async -> RemoteProbeOutcome {
        await QuotaHTTP.execute(urlString: "https://api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage", method: "POST", headers: ["Authorization": "Bearer \(accessToken)", "Content-Type": "application/json", "Connect-Protocol-Version": "1"], body: Data("{}".utf8), transport: transport) { parseCurrentPeriodUsage(data: $0, now: now) }
    }
    static func parseCurrentPeriodUsage(data: Data, now: Date = Date()) -> DirectProviderQuotaPayload? {
        guard let root = AIJSON.object(from: data), let pu = (root["planUsage"] as? [String: Any]) ?? ((root["individualUsage"] as? [String: Any])?["plan"] as? [String: Any]) else { return nil }
        let reset = AIJSON.date(root["billingCycleEnd"]); var windows: [AIQuotaWindow] = []
        if let pct = AIJSON.double(pu["totalPercentUsed"]) { windows.append(AIQuotaWindow(id: "cursor-plan-total", label: "Plan", usedFraction: pct / 100.0, resetsAt: reset, status: .connected)) }
        else if let u = AIJSON.double(pu["totalSpend"] ?? pu["used"]), let l = AIJSON.double(pu["limit"]), l > 0 { windows.append(AIQuotaWindow(id: "cursor-plan-spend", label: "Plan", usedFraction: u / l, resetsAt: reset, status: .connected)) }
        if let auto = AIJSON.double(pu["autoPercentUsed"]) { windows.append(AIQuotaWindow(id: "cursor-auto", label: "Auto", usedFraction: auto / 100.0, resetsAt: reset, status: .connected)) }
        if let api = AIJSON.double(pu["apiPercentUsed"]) { windows.append(AIQuotaWindow(id: "cursor-api", label: "API", usedFraction: api / 100.0, resetsAt: reset, status: .connected)) }
        return windows.isEmpty ? nil : DirectProviderQuotaPayload(provider: .cursor, displayName: "Cursor", planName: root["membershipType"] as? String, status: .connected, windows: windows, source: .direct, updatedAt: now)
    }
}

enum CopilotQuotaProbe {
    static func readOAuthToken(hostsURL: URL, appsURL: URL) -> String? {
        for url in [hostsURL, appsURL] {
            guard let d = try? Data(contentsOf: url), let r = AIJSON.object(from: d) else { continue }
            for case let e as [String: Any] in r.values { if let t = e["oauth_token"] as? String, !t.isEmpty { return t } }
        }
        return nil
    }
    fileprivate static func fetchInternalUser(oauthToken: String, transport: any HTTPTransport, now: Date) async -> RemoteProbeOutcome {
        await QuotaHTTP.execute(urlString: "https://api.github.com/copilot_internal/user", headers: ["Authorization": "token \(oauthToken)"], transport: transport) { parseInternalUser(data: $0, now: now) }
    }
    static func parseInternalUser(data: Data, now: Date = Date()) -> DirectProviderQuotaPayload? {
        guard let root = AIJSON.object(from: data) else { return nil }
        let nested = (root["copilot_internal/user"] as? [String: Any]) ?? root
        guard let snaps = nested["quota_snapshots"] as? [String: Any] else { return nil }
        let defReset = AIJSON.date(nested["quota_reset_date"] ?? nested["quota_reset_date_utc"])
        let windows: [AIQuotaWindow] = [("premium_interactions", "Premium"), ("chat", "Chat"), ("completions", "Completions")].compactMap { k, l in
            guard let s = snaps[k] as? [String: Any], (s["unlimited"] as? Bool) != true else { return nil }
            let used = AIJSON.double(s["percent_remaining"]).map { 1.0 - $0 / 100.0 }
                ?? { guard let rem = AIJSON.double(s["remaining"]), let ent = AIJSON.double(s["entitlement"]), ent > 0 else { return nil }; return 1.0 - rem / ent }()
            guard let used else { return nil }
            return AIQuotaWindow(id: k, label: l, usedFraction: used, resetsAt: AIJSON.date(s["resetDate"] ?? s["reset_date"]) ?? defReset, status: .connected)
        }
        return windows.isEmpty ? nil : DirectProviderQuotaPayload(provider: .copilot, displayName: "GitHub Copilot", planName: nested["copilot_plan"] as? String, status: .connected, windows: windows, source: .direct, updatedAt: now)
    }
}
