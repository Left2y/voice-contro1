import Foundation
import SQLite3
import XCTest
@testable import NotchMixer

final class AICodingPluginTests: XCTestCase {
    // MARK: - 1. 5-Dim Token Math & Cache Hit Rate

    func testFiveDimTokenBreakdownMathAndCacheHitRate() {
        let tokens = AITokenBreakdown(
            inputTokens: 1_000,
            outputTokens: 250,
            cacheReadTokens: 8_000,
            cacheWriteTokens: 1_000,
            reasoningTokens: 150
        )

        XCTAssertEqual(tokens.totalPromptTokens, 10_000)
        XCTAssertEqual(tokens.totalOutputTokens, 400)
        XCTAssertEqual(tokens.totalTokens, 10_400)
        XCTAssertEqual(tokens.cacheHitRate, 0.80, accuracy: 0.000_1)

        let combined = tokens + AITokenBreakdown(
            inputTokens: 500,
            outputTokens: 50,
            cacheReadTokens: 500,
            cacheWriteTokens: 0,
            reasoningTokens: 50
        )
        XCTAssertEqual(combined.inputTokens, 1_500)
        XCTAssertEqual(combined.outputTokens, 300)
        XCTAssertEqual(combined.cacheReadTokens, 8_500)
        XCTAssertEqual(combined.cacheWriteTokens, 1_000)
        XCTAssertEqual(combined.reasoningTokens, 200)
        XCTAssertEqual(combined.totalTokens, 11_500)
    }

    func testZeroPromptTokensProducesZeroCacheHitRateAndNegativeValuesClamp() {
        let empty = AITokenBreakdown()
        XCTAssertEqual(empty.cacheHitRate, 0)
        XCTAssertEqual(empty.totalTokens, 0)

        let negative = AITokenBreakdown(
            inputTokens: -10,
            outputTokens: -5,
            cacheReadTokens: -20,
            cacheWriteTokens: -1,
            reasoningTokens: -3
        )
        XCTAssertEqual(negative, .zero)
    }

    // MARK: - 2. Pricing Catalog, <synthetic> Filtering & Currency Formatting

    @MainActor
    func testPricingCatalogSyntheticFilteringAndBuiltInModels() {
        let catalog = TokenPricingCatalog()

        XCTAssertTrue(TokenPricingCatalog.isSyntheticModel("<synthetic>"))
        XCTAssertTrue(TokenPricingCatalog.isSyntheticModel("anthropic/<synthetic>"))
        XCTAssertTrue(TokenPricingCatalog.isSyntheticEntry(model: nil, isSyntheticFlag: true))
        XCTAssertTrue(TokenPricingCatalog.isSyntheticEntry(rawType: "synthetic"))

        let tokens = AITokenBreakdown(
            inputTokens: 1_000_000,
            outputTokens: 1_000_000,
            cacheReadTokens: 1_000_000,
            cacheWriteTokens: 1_000_000,
            reasoningTokens: 500_000
        )

        XCTAssertNil(catalog.pricing(for: "<synthetic>"))
        XCTAssertNil(catalog.estimatedCostUSD(for: tokens, model: "<synthetic>"))
        XCTAssertEqual(catalog.billableTokens(tokens, model: "<synthetic>"), .zero)

        // Claude Sonnet 4.5: $3/M input, $15/M output, 0.1x cache read ($0.30), 1.25x cache write ($3.75)
        // Output + reasoning = 1.5M * $15 = $22.50 -> Total = 3 + 0.30 + 3.75 + 22.50 = $29.55
        let sonnetCost = catalog.estimatedCostUSD(
            for: tokens,
            model: "claude-sonnet-4-5-20250929"
        )
        XCTAssertNotNil(sonnetCost)
        XCTAssertEqual(sonnetCost ?? -1, 29.55, accuracy: 0.001)

        // Ensure family coverage across GPT-5, o3, Gemini, DeepSeek, Kimi
        XCTAssertNotNil(catalog.pricing(for: "gpt-5.3-codex"))
        XCTAssertNotNil(catalog.pricing(for: "o3"))
        XCTAssertNotNil(catalog.pricing(for: "gemini-2.5-pro"))
        XCTAssertNotNil(catalog.pricing(for: "deepseek-reasoner"))
        XCTAssertNotNil(catalog.pricing(for: "kimi-k2"))
    }

    @MainActor
    func testCustomPricingOverrideStoreAndCurrencyFormatting() throws {
        let suiteName = "AICodingPluginTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = UserDefaultsModelPricingOverrideStore(defaults: defaults)
        let custom = ModelPricing(
            modelKey: "claude-sonnet-4-5",
            displayName: "Custom Sonnet",
            contextWindowTokens: 200_000,
            inputPerMillionUSD: 10.0,
            outputPerMillionUSD: 20.0,
            cacheReadMultiplier: 0.2,
            cacheWriteMultiplier: 1.0
        )
        store.save([
            "claude-sonnet-4-5": custom,
            "<synthetic>": custom
        ])

        let loaded = store.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertNil(loaded["<synthetic>"])

        let catalog = TokenPricingCatalog(customOverrides: loaded, usdToCNYRate: 7.2)
        let tokens = AITokenBreakdown(inputTokens: 1_000_000, outputTokens: 500_000)
        let costUSD = catalog.estimatedCostUSD(for: tokens, model: "claude-sonnet-4-5")
        XCTAssertEqual(costUSD ?? -1, 20.0, accuracy: 0.001)

        XCTAssertEqual(catalog.formatCost(usd: costUSD, currency: .usd), "$20.00")
        XCTAssertEqual(catalog.formatCost(usd: costUSD, currency: .cny), "¥144.00")
        XCTAssertEqual(catalog.formatCost(usd: nil, currency: .usd), "—")
        XCTAssertEqual(catalog.formatCost(usd: nil, currency: .cny), "—")
    }

    // MARK: - 3. Magpie JSON Parsing & Graceful Fallback on Connection Refused

    func testMagpieGatewayParsesQuotasAndUsageFilteringSyntheticEntries() async throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let resetsAt = now.addingTimeInterval(2 * 3_600 + 15 * 60)
        let resetISO = Date.ISO8601FormatStyle(includingFractionalSeconds: false).format(resetsAt)

        let quotasJSON = """
        {
          "providers": [
            {
              "provider": "claude",
              "status": "connected",
              "balance_usd": 42.5,
              "windows": [
                { "label": "5h", "used_fraction": 0.38, "resets_at": "\(resetISO)", "status": "connected" },
                { "label": "7d", "used_percent": 64.0, "resets_at": "\(resetISO)", "status": "connected" }
              ]
            }
          ]
        }
        """

        let usageJSON = """
        {
          "providers": [
            {
              "provider": "claude",
              "model": "claude-sonnet-4-5",
              "tokens": {
                "input_tokens": 5000,
                "output_tokens": 1200,
                "cache_read_tokens": 45000,
                "cache_write_tokens": 2000,
                "reasoning_tokens": 300
              },
              "estimated_cost_usd": 0.48
            },
            {
              "provider": "claude",
              "model": "<synthetic>",
              "tokens": {
                "input_tokens": 999999,
                "output_tokens": 999999
              },
              "estimated_cost_usd": 999.0
            }
          ],
          "sessions": [
            {
              "id": "s1",
              "provider": "claude",
              "title": "Refactor Mixer",
              "project_path": "/Users/dev/notch-mixer",
              "git_branch": "main",
              "state": "waiting_approval",
              "context_fill_fraction": 0.44,
              "tokens": { "input_tokens": 2000, "output_tokens": 500 },
              "estimated_cost_usd": 0.12,
              "updated_at": \(now.timeIntervalSince1970 - 30)
            },
            {
              "id": "s-synthetic",
              "provider": "claude",
              "title": "Carryover",
              "model": "<synthetic>",
              "tokens": { "input_tokens": 500000, "output_tokens": 10000 },
              "estimated_cost_usd": 50.0,
              "updated_at": \(now.timeIntervalSince1970)
            }
          ]
        }
        """

        let transport = MockHTTPTransport { request in
            let url = try XCTUnwrap(request.url)
            let body: String
            if url.path.hasSuffix("/v1/magpie/quotas") {
                body = quotasJSON
            } else {
                body = usageJSON
            }
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )
            )
            return (Data(body.utf8), response)
        }

        let client = MagpieGatewayClient(transport: transport)
        let result = await client.fetchSnapshot(
            baseURL: MagpieGatewayClient.defaultBaseURL,
            now: now
        )

        guard case let .connected(snapshot) = result else {
            XCTFail("Expected .connected, got \(result)")
            return
        }

        XCTAssertEqual(snapshot.quotas.count, 1)
        XCTAssertEqual(snapshot.quotas[0].provider, .claude)
        XCTAssertEqual(snapshot.quotas[0].balanceUSD, 42.5)
        XCTAssertEqual(snapshot.quotas[0].windows.count, 2)
        XCTAssertEqual(snapshot.quotas[0].windows[0].effectiveUsedFraction ?? -1, 0.38, accuracy: 0.001)
        XCTAssertEqual(snapshot.quotas[0].windows[1].effectiveUsedFraction ?? -1, 0.64, accuracy: 0.001)

        XCTAssertEqual(snapshot.usage.count, 1, "Synthetic provider usage must be filtered out")
        XCTAssertEqual(snapshot.usage[0].estimatedCostUSD ?? -1, 0.48, accuracy: 0.001)
        XCTAssertEqual(snapshot.sessions.count, 1, "Synthetic session carryover must be filtered out")
        XCTAssertEqual(snapshot.sessions[0].state, .waitingApproval)
        XCTAssertEqual(snapshot.sessions[0].source, .magpie)
    }

    @MainActor
    func testMagpieConnectionRefusedFallsBackToLocalParserWithZeroFakeQuotas() async throws {
        let suiteName = "AICodingPluginTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let transport = MockHTTPTransport { _ in
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNREFUSED))
        }
        let client = MagpieGatewayClient(transport: transport)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let localSession = AISessionSummary(
            id: "claude:local-1",
            provider: .claude,
            title: "Local Session",
            projectPath: "/tmp/proj",
            gitBranch: "feat/ai",
            state: .running,
            contextFillFraction: 0.25,
            tokens: AITokenBreakdown(inputTokens: 1_000, outputTokens: 200, cacheReadTokens: 3_000),
            estimatedCostUSD: 0.09,
            updatedAt: now.addingTimeInterval(-15),
            terminalBundleID: TerminalAppTarget.ghostty.primaryBundleID
        )
        let localParser = MockLocalAgentParser(
            result: LocalAgentScanResult(
                sessions: [localSession],
                providerTokens: [.claude: localSession.tokens],
                providerCostsUSD: [.claude: 0.09],
                scannedAt: now
            )
        )

        let store = AICodingStore(
            defaults: defaults,
            magpieClient: client,
            localParser: localParser,
            directQuotaProvider: EmptyDirectQuotaProvider(),
            nowProvider: { now }
        )

        await store.refreshNow()

        XCTAssertEqual(store.magpieStatus, .disconnected)
        XCTAssertEqual(store.sessions, [localSession])
        XCTAssertEqual(store.activeSessionCount, 1)
        XCTAssertFalse(store.hasWaitingApproval)
        XCTAssertTrue(store.compactQuotaRings.isEmpty, "Disconnected Magpie must NOT invent fake quota rings")

        let claudeSnapshot = try XCTUnwrap(store.snapshots.first(where: { $0.provider == .claude }))
        XCTAssertEqual(claudeSnapshot.connectionStatus, .disconnected)
        XCTAssertTrue(claudeSnapshot.quotas.isEmpty)
        XCTAssertEqual(claudeSnapshot.source, .localLogs)
        XCTAssertEqual(claudeSnapshot.estimatedCostUSD ?? -1, 0.09, accuracy: 0.001)
    }

    // MARK: - 4. Claude & Codex JSONL Fixture Parsing in Temp Dirs

    func testClaudeJSONLParsesFiveDimTokensDeduplicatesStreamingAndSkipsSynthetic() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let ts1 = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .format(now.addingTimeInterval(-120))
        let ts2 = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .format(now.addingTimeInterval(-60))
        let ts3 = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .format(now.addingTimeInterval(-20))

        let projectDir = tempRoot
            .appendingPathComponent(".claude/projects/Users-dev-app", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let jsonl = """
        {"type":"user","timestamp":"\(ts1)","sessionId":"abc-123","cwd":"/Users/dev/app","gitBranch":"feature/ai","message":{"role":"user","content":"Implement AICoding plugin"}}
        {"type":"assistant","timestamp":"\(ts2)","sessionId":"abc-123","message":{"id":"msg_1","role":"assistant","model":"claude-sonnet-4-5-20250929","stop_reason":null,"usage":{"input_tokens":500,"output_tokens":40,"cache_read_input_tokens":4000,"cache_creation_input_tokens":500}}}
        {"type":"assistant","timestamp":"\(ts2)","sessionId":"abc-123","message":{"id":"msg_1","role":"assistant","model":"claude-sonnet-4-5-20250929","stop_reason":"tool_use","usage":{"input_tokens":500,"output_tokens":200,"cache_read_input_tokens":4000,"cache_creation_input_tokens":500,"reasoning_tokens":100}}}
        {"type":"assistant","timestamp":"\(ts3)","sessionId":"abc-123","message":{"id":"msg_synth","role":"assistant","model":"<synthetic>","usage":{"input_tokens":900000,"output_tokens":50000}}}
        """

        let fileURL = projectDir.appendingPathComponent("abc-123.jsonl")
        try jsonl.write(to: fileURL, atomically: true, encoding: .utf8)

        let dirs = LocalAgentDirectoryConfig(
            claudeBaseURL: tempRoot.appendingPathComponent(".claude"),
            codexBaseURL: tempRoot.appendingPathComponent(".codex"),
            cursorBaseURL: tempRoot.appendingPathComponent(".cursor"),
            antigravityBaseURL: tempRoot.appendingPathComponent(".antigravity")
        )
        let result = LocalAgentSessionParser.scanSync(directories: dirs, now: now)

        XCTAssertEqual(result.sessions.count, 1)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.id, "claude:abc-123")
        XCTAssertEqual(session.provider, .claude)
        XCTAssertEqual(session.title, "Implement AICoding plugin")
        XCTAssertEqual(session.projectPath, "/Users/dev/app")
        XCTAssertEqual(session.gitBranch, "feature/ai")
        XCTAssertEqual(session.state, .waitingApproval)

        // Streaming duplicate msg_1 keeps final 200 output tokens, and <synthetic> is excluded.
        XCTAssertEqual(session.tokens.inputTokens, 500)
        XCTAssertEqual(session.tokens.outputTokens, 200)
        XCTAssertEqual(session.tokens.cacheReadTokens, 4_000)
        XCTAssertEqual(session.tokens.cacheWriteTokens, 500)
        XCTAssertEqual(session.tokens.reasoningTokens, 100)
        XCTAssertEqual(session.tokens.cacheHitRate, 0.80, accuracy: 0.000_1)

        // Context fill = 5300 / 200_000 = 0.0265
        XCTAssertEqual(session.contextFillFraction ?? -1, 0.0265, accuracy: 0.000_1)
        XCTAssertNotNil(session.estimatedCostUSD)
    }

    func testCodexRolloutAndSessionIndexParsingInTempDir() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let ts = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .format(now.addingTimeInterval(-45))

        let codexBase = tempRoot.appendingPathComponent(".codex", isDirectory: true)
        let rolloutDir = codexBase.appendingPathComponent("sessions/2026/11/21", isDirectory: true)
        try FileManager.default.createDirectory(at: rolloutDir, withIntermediateDirectories: true)

        let indexLine = """
        {"id":"codex-99","thread_name":"Fix Audio Tap","cwd":"/Users/dev/notch-mixer","updated_at":"\(ts)"}
        """
        try indexLine.write(
            to: codexBase.appendingPathComponent("session_index.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let rolloutJSONL = """
        {"timestamp":"\(ts)","type":"session_meta","payload":{"id":"codex-99","cwd":"/Users/dev/notch-mixer","git":{"branch":"codex-branch"},"originator":"ghostty"}}
        {"timestamp":"\(ts)","type":"turn_context","payload":{"cwd":"/Users/dev/notch-mixer","model":"gpt-5.3-codex"}}
        {"timestamp":"\(ts)","type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":400000,"total_token_usage":{"input_tokens":10000,"cached_input_tokens":6000,"output_tokens":1000,"reasoning_output_tokens":400},"last_token_usage":{"input_tokens":5000,"cached_input_tokens":3000,"output_tokens":500,"reasoning_output_tokens":200}}}}
        {"timestamp":"\(ts)","type":"event_msg","payload":{"type":"task_started"}}
        {"timestamp":"\(ts)","type":"event_msg","model":"<synthetic>","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":888888,"output_tokens":888888}}}}
        """
        try rolloutJSONL.write(
            to: rolloutDir.appendingPathComponent("rollout-codex-99.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let dirs = LocalAgentDirectoryConfig(
            claudeBaseURL: tempRoot.appendingPathComponent(".claude"),
            codexBaseURL: codexBase,
            cursorBaseURL: tempRoot.appendingPathComponent(".cursor"),
            antigravityBaseURL: tempRoot.appendingPathComponent(".antigravity")
        )
        let result = LocalAgentSessionParser.scanSync(directories: dirs, now: now)

        XCTAssertEqual(result.sessions.count, 1)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.id, "codex:codex-99")
        XCTAssertEqual(session.provider, .codex)
        XCTAssertEqual(session.title, "Fix Audio Tap")
        XCTAssertEqual(session.gitBranch, "codex-branch")
        XCTAssertEqual(session.state, .running)
        XCTAssertEqual(session.terminalBundleID, TerminalAppTarget.ghostty.primaryBundleID)

        // OpenAI input_tokens (10000) includes cached (6000) -> 4000 uncached + 6000 cacheRead
        // output_tokens (1000) includes reasoning (400) -> 600 visible output + 400 reasoning
        XCTAssertEqual(session.tokens.inputTokens, 4_000)
        XCTAssertEqual(session.tokens.cacheReadTokens, 6_000)
        XCTAssertEqual(session.tokens.outputTokens, 600)
        XCTAssertEqual(session.tokens.reasoningTokens, 400)
        XCTAssertEqual(session.tokens.cacheHitRate, 0.60, accuracy: 0.000_1)
        // Last turn total = 5000 + 500 = 5500 / 400_000 = 0.01375
        XCTAssertEqual(session.contextFillFraction ?? -1, 0.013_75, accuracy: 0.000_1)
        XCTAssertNotNil(session.estimatedCostUSD)
    }

    // MARK: - 5. Stale Session Timeout (>10min)

    func testStaleSessionTimeoutMarksSessionsOlderThanTenMinutesAsStale() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let staleTS = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .format(now.addingTimeInterval(-601))
        let activeTS = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .format(now.addingTimeInterval(-590))

        let projDir = tempRoot.appendingPathComponent(".claude/projects/p1", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)

        let staleJSONL = """
        {"type":"user","timestamp":"\(staleTS)","sessionId":"stale-1","message":{"role":"user","content":"Old task"}}
        """
        let activeJSONL = """
        {"type":"user","timestamp":"\(activeTS)","sessionId":"active-1","message":{"role":"user","content":"Recent task"}}
        """
        try staleJSONL.write(to: projDir.appendingPathComponent("stale-1.jsonl"), atomically: true, encoding: .utf8)
        try activeJSONL.write(to: projDir.appendingPathComponent("active-1.jsonl"), atomically: true, encoding: .utf8)

        let dirs = LocalAgentDirectoryConfig(
            claudeBaseURL: tempRoot.appendingPathComponent(".claude"),
            codexBaseURL: tempRoot.appendingPathComponent(".codex"),
            cursorBaseURL: tempRoot.appendingPathComponent(".cursor"),
            antigravityBaseURL: tempRoot.appendingPathComponent(".antigravity")
        )
        let result = LocalAgentSessionParser.scanSync(directories: dirs, now: now)

        let byID = Dictionary(uniqueKeysWithValues: result.sessions.map { ($0.id, $0) })
        XCTAssertEqual(byID["claude:stale-1"]?.state, .stale)
        XCTAssertEqual(byID["claude:active-1"]?.state, .running)
    }

    // MARK: - 6. Quota Countdown Formatting

    func testQuotaCountdownFormattingAcrossDurationsAndDisconnectedStatus() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        XCTAssertNil(AIQuotaWindow.formatCountdown(to: nil, relativeTo: now))
        XCTAssertEqual(AIQuotaWindow.formatCountdown(to: now, relativeTo: now), "已重置")
        XCTAssertEqual(
            AIQuotaWindow.formatCountdown(to: now.addingTimeInterval(35), relativeTo: now),
            "<1m"
        )
        XCTAssertEqual(
            AIQuotaWindow.formatCountdown(to: now.addingTimeInterval(45 * 60), relativeTo: now),
            "45m"
        )
        XCTAssertEqual(
            AIQuotaWindow.formatCountdown(to: now.addingTimeInterval(2 * 3_600 + 15 * 60), relativeTo: now),
            "2h 15m"
        )
        XCTAssertEqual(
            AIQuotaWindow.formatCountdown(to: now.addingTimeInterval(3 * 86_400 + 4 * 3_600), relativeTo: now),
            "3d 4h"
        )

        let disconnected = AIQuotaWindow(
            label: "5h",
            usedFraction: nil,
            resetsAt: now.addingTimeInterval(3_600),
            status: .disconnected
        )
        XCTAssertNil(disconnected.effectiveUsedFraction)
        XCTAssertNil(disconnected.resetCountdownText(relativeTo: now))
        XCTAssertEqual(disconnected.usedPercentageText, "未连接")
    }

    // MARK: - 7. Zero-Timer Teardown, Visibility & Suspension Gating + Callbacks

    @MainActor
    func testZeroTimerTeardownOnStopHiddenAndSuspendedStates() async throws {
        let suiteName = "AICodingPluginTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let waitingSession = AISessionSummary(
            id: "claude:wait-1",
            provider: .claude,
            title: "Approval Needed",
            state: .waitingApproval,
            updatedAt: now
        )

        let store = AICodingStore(
            defaults: defaults,
            magpieClient: MockMagpieClient(result: .disconnected(reason: "offline")),
            localParser: MockLocalAgentParser(
                result: LocalAgentScanResult(
                    sessions: [waitingSession],
                    providerTokens: [:],
                    providerCostsUSD: [:],
                    scannedAt: now
                )
            ),
            directQuotaProvider: EmptyDirectQuotaProvider(),
            refreshInterval: 5.0,
            nowProvider: { now }
        )

        var activeCounts: [Int] = []
        var waitingStates: [Bool] = []
        store.onActiveSessionCountChanged = { activeCounts.append($0) }
        store.onWaitingApprovalChanged = { waitingStates.append($0) }

        // Starts with zero timers.
        XCTAssertFalse(store.isTimerRunning)

        // Calling start() while hidden must NOT install a polling timer.
        store.start()
        XCTAssertFalse(store.isTimerRunning)

        // Becoming visible installs the RunLoop.Mode.default timer and runs refresh.
        store.setVisible(true)
        XCTAssertTrue(store.isTimerRunning)

        // Suspending during slider/menu/transition stops timer immediately.
        store.setSuspended(true)
        XCTAssertFalse(store.isTimerRunning)

        store.setSuspended(false)
        XCTAssertTrue(store.isTimerRunning)

        // Hiding stops timer immediately.
        store.setVisible(false)
        XCTAssertFalse(store.isTimerRunning)

        // Visible + stop() tears down timer cleanly.
        store.setVisible(true)
        XCTAssertTrue(store.isTimerRunning)
        await store.refreshNow()
        XCTAssertEqual(activeCounts, [1])
        XCTAssertEqual(waitingStates, [true])

        store.stop()
        XCTAssertFalse(store.isTimerRunning)
        XCTAssertFalse(store.isStarted)
    }

    // MARK: - 8. Terminal Jump Activation (No Accessibility)

    @MainActor
    func testTerminalWindowActivatorMatchesTargetsWithoutAccessibility() {
        let ghosttyApp = RunningTerminalApp(
            bundleIdentifier: "com.mitchellh.ghostty",
            localizedName: "Ghostty",
            processIdentifier: 4_242,
            bundleURL: nil
        )
        let t3CodeApp = RunningTerminalApp(
            bundleIdentifier: "com.t3.code",
            localizedName: "T3 Code",
            processIdentifier: 5_151,
            bundleURL: nil
        )
        let workspace = MockWorkspaceAdapter(apps: [ghosttyApp, t3CodeApp])
        let activator = TerminalWindowActivator(workspace: workspace)

        let session = AISessionSummary(
            id: "codex:1",
            provider: .codex,
            title: "Build",
            state: .running,
            updatedAt: Date(),
            terminalBundleID: "com.mitchellh.ghostty"
        )
        let result = activator.activate(session: session)
        XCTAssertEqual(result, .activated(bundleID: "com.mitchellh.ghostty", appName: "Ghostty"))
        XCTAssertEqual(workspace.activatedPIDs, [4_242])

        let t3Result = activator.activate(target: .t3Code)
        XCTAssertEqual(t3Result, .activated(bundleID: "com.t3.code", appName: "T3 Code"))
        XCTAssertEqual(workspace.activatedPIDs, [4_242, 5_151])
    }

    // MARK: - 9. Cursor / Antigravity Local Logs & Event Bus Preferences

    func testCursorAndAntigravityLogsParseCleanlyAndSkipSynthetic() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let ts = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .format(now.addingTimeInterval(-30))

        let cursorDir = tempRoot.appendingPathComponent(".cursor/sessions", isDirectory: true)
        let agyDir = tempRoot.appendingPathComponent(".antigravity/sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agyDir, withIntermediateDirectories: true)

        let cursorJSON = """
        {"session_id":"cur-1","title":"Cursor Refactor","project_path":"/tmp/web","model":"claude-sonnet-4-5","state":"running","updated_at":"\(ts)","usage":{"input_tokens":2000,"output_tokens":400,"cache_read_tokens":6000}}
        """
        try cursorJSON.write(
            to: cursorDir.appendingPathComponent("cur-1.json"),
            atomically: true,
            encoding: .utf8
        )

        let agyJSONL = """
        {"session_id":"agy-1","title":"AGY Plan","model":"gemini-2.5-pro","state":"running","timestamp":"\(ts)","usage":{"input_tokens":3000,"output_tokens":500}}
        {"session_id":"agy-1","model":"<synthetic>","timestamp":"\(ts)","usage":{"input_tokens":500000,"output_tokens":500000}}
        """
        try agyJSONL.write(
            to: agyDir.appendingPathComponent("agy-1.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let dirs = LocalAgentDirectoryConfig(
            claudeBaseURL: tempRoot.appendingPathComponent(".claude"),
            codexBaseURL: tempRoot.appendingPathComponent(".codex"),
            cursorBaseURL: tempRoot.appendingPathComponent(".cursor"),
            antigravityBaseURL: tempRoot.appendingPathComponent(".antigravity")
        )
        let result = LocalAgentSessionParser.scanSync(directories: dirs, now: now)

        let byID = Dictionary(uniqueKeysWithValues: result.sessions.map { ($0.id, $0) })
        XCTAssertEqual(byID["cursor:cur-1"]?.provider, .cursor)
        XCTAssertEqual(byID["cursor:cur-1"]?.tokens.cacheReadTokens, 6_000)
        XCTAssertEqual(byID["antigravity:agy-1"]?.provider, .antigravity)
        XCTAssertEqual(byID["antigravity:agy-1"]?.tokens.inputTokens, 3_000)
        XCTAssertEqual(byID["antigravity:agy-1"]?.tokens.outputTokens, 500)
    }

    @MainActor
    func testKeepAwakeAndAudioDuckCallbacksEmitOnPreferencesAndStateChange() async throws {
        let suiteName = "AICodingPluginTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let session = AISessionSummary(
            id: "claude:w1",
            provider: .claude,
            title: "Need Approval",
            state: .waitingApproval,
            updatedAt: now
        )

        let store = AICodingStore(
            defaults: defaults,
            magpieClient: MockMagpieClient(result: .disconnected(reason: "offline")),
            localParser: MockLocalAgentParser(
                result: LocalAgentScanResult(
                    sessions: [session],
                    providerTokens: [:],
                    providerCostsUSD: [:],
                    scannedAt: now
                )
            ),
            directQuotaProvider: EmptyDirectQuotaProvider(),
            nowProvider: { now }
        )
        store.autoKeepAwakeOnActiveAI = true
        store.audioDuckOnWaitingApproval = true

        var keepAwakeEvents: [Bool] = []
        var duckDurations: [TimeInterval] = []
        store.onKeepAwakePreferenceChanged = { active, _ in
            keepAwakeEvents.append(active)
        }
        store.onAudioDuckRequested = { duration in
            duckDurations.append(duration)
        }

        store.start()
        await store.refreshNow()

        XCTAssertEqual(keepAwakeEvents, [true])
        XCTAssertEqual(duckDurations, [4.0])

        store.stop()
        XCTAssertEqual(keepAwakeEvents, [true, false])
    }

    // MARK: - 10. Antigravity Direct RPC & Local Cache Quotas (No Magpie)

    func testAntigravityLocalRPCDiscoveryAndParsers() async throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let psOutput = """
        1234 /Applications/Antigravity.app/Contents/Frameworks/Helper (Renderer).app/Contents/MacOS/Helper
        4567 /Users/dev/.antigravity/language_server_macos_arm --app_data_dir antigravity --csrf_token secret-csrf-42
        9000 /Users/dev/.antigravity/language_server_macos_arm --app_data_dir antigravity --csrf_token secret-csrf-99
        62623 /Users/dev/.t3/tools/antigravity acp --app-data-dir antigravity-acp
        80073 /Users/dev/.t3/tools/antigravity acp --app-data-dir antigravity-acp
        """
        let candidates = AntigravityQuotaProbe.parseProcessCandidates(from: psOutput)
        XCTAssertEqual(candidates.count, 4)
        XCTAssertEqual(candidates.map(\.pid), ["9000", "4567", "80073", "62623"])
        XCTAssertEqual(candidates[0].csrfToken, "secret-csrf-99")
        XCTAssertEqual(candidates[1].csrfToken, "secret-csrf-42")
        XCTAssertNil(candidates[2].csrfToken)

        let lsofOutput = """
        p9000
        f11
        n127.0.0.1:55992
        p4567
        f12
        n127.0.0.1:55991
        p80073
        f13
        n127.0.0.1:55894
        p62623
        f14
        n127.0.0.1:51913
        """
        let ports = AntigravityQuotaProbe.parseLsofPorts(from: lsofOutput)
        XCTAssertEqual(ports["4567"], [55_991])
        XCTAssertEqual(ports["80073"], [55_894])

        let summaryJSON = """
        {
          "response": {
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  { "bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.7867, "resetTime": "2026-11-22T11:15:05Z" },
                  { "bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.7172, "resetTime": "2026-11-28T09:51:05Z" }
                ]
              },
              {
                "displayName": "Claude and GPT models",
                "buckets": [
                  { "bucketId": "3p-5h", "window": "5h", "remainingFraction": 1.0, "resetTime": "2026-11-22T11:49:53Z" },
                  { "bucketId": "3p-weekly", "window": "weekly", "remainingFraction": 0.98, "resetTime": "2026-11-27T10:45:37Z" }
                ]
              }
            ]
          }
        }
        """
        let staleSummaryJSON = """
        {
          "response": {
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  { "bucketId": "gemini-5h", "window": "5h", "remainingFraction": 1.0, "resetTime": "2026-11-22T11:15:05Z" },
                  { "bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.78, "resetTime": "2026-11-28T09:51:05Z" }
                ]
              }
            ]
          }
        }
        """
        let statusJSON = """
        {
          "userStatus": {
            "planStatus": { "planInfo": { "planName": "Pro" } },
            "userTier": { "name": "Google AI Ultra" },
            "cascadeModelConfigData": {
              "clientModelConfigs": [
                { "label": "Gemini 4 Neon (High)", "quotaInfo": { "remainingFraction": 0.80, "resetTime": "2026-11-22T11:15:05Z" } },
                { "label": "Gemini 3.8 Flash", "quotaInfo": { "remainingFraction": 0.95, "resetTime": "2026-11-22T11:15:05Z" } },
                { "label": "Claude Opus 5.5", "quotaInfo": { "remainingFraction": 0.60, "resetTime": "2026-11-27T10:45:37Z" } }
              ]
            }
          }
        }
        """

        let commandRunner = MockProcessCommandRunner { executable, _ in
            if executable == "/bin/ps" { return psOutput }
            if executable == "/usr/sbin/lsof" { return lsofOutput }
            return nil
        }

        let transport = MockHTTPTransport { request in
            let url = try XCTUnwrap(request.url)
            if url.port == 55_991 {
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Codeium-Csrf-Token"), "secret-csrf-42")
            } else if url.port == 55_992 {
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Codeium-Csrf-Token"), "secret-csrf-99")
            }

            let body: String
            if url.path.hasSuffix("RetrieveUserQuotaSummary") {
                // Stale idle port 51913 / 55992 returns older 0% / 22% used; active port 55894 returns 21.33% / 28.28% used.
                body = (url.port == 55_894) ? summaryJSON : staleSummaryJSON
            } else {
                body = statusJSON
            }
            let response = try XCTUnwrap(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(body.utf8), response)
        }

        let livePayload = await AntigravityQuotaProbe.probeLiveLoopback(
            commandRunner: commandRunner,
            transport: transport,
            now: now
        )
        let unwrapped = try XCTUnwrap(livePayload)
        XCTAssertEqual(unwrapped.provider, .antigravity)
        XCTAssertEqual(unwrapped.source, .direct)
        XCTAssertEqual(unwrapped.planName, "AI Ultra")
        XCTAssertEqual(unwrapped.windows.count, 4)

        let byID = Dictionary(uniqueKeysWithValues: unwrapped.windows.map { ($0.id, $0) })
        XCTAssertEqual(byID["gemini-5h"]?.effectiveUsedFraction ?? -1, 0.2133, accuracy: 0.001)
        XCTAssertEqual(byID["gemini-5h"]?.remainingPercentageText, "79%")
        XCTAssertNotNil(byID["gemini-5h"]?.resetsAt)
        XCTAssertEqual(byID["gemini-weekly"]?.effectiveUsedFraction ?? -1, 0.2828, accuracy: 0.001)
        XCTAssertEqual(byID["gemini-weekly"]?.remainingPercentageText, "72%")
        XCTAssertEqual(byID["3p-5h"]?.effectiveUsedFraction ?? -1, 0.0, accuracy: 0.001)
        XCTAssertEqual(byID["3p-5h"]?.remainingPercentageText, "100%")
        XCTAssertNil(byID["3p-5h"]?.resetsAt, "Unused 100%-remaining window must omit rolling countdown")

        // Verify GetUserStatus standalone parser also groups families cleanly and compacts planName.
        let statusOnly = try XCTUnwrap(
            AntigravityQuotaProbe.parseGetUserStatus(data: Data(statusJSON.utf8), now: now)
        )
        XCTAssertEqual(statusOnly.planName, "AI Ultra")
        XCTAssertEqual(statusOnly.windows.count, 3)
        let statusByID = Dictionary(uniqueKeysWithValues: statusOnly.windows.map { ($0.id, $0) })
        XCTAssertEqual(statusByID["3p-shared"]?.effectiveUsedFraction ?? -1, 0.40, accuracy: 0.001)
        XCTAssertEqual(statusByID["gemini-pro"]?.effectiveUsedFraction ?? -1, 0.20, accuracy: 0.001)
        XCTAssertEqual(statusByID["gemini-flash"]?.effectiveUsedFraction ?? -1, 0.05, accuracy: 0.001)
    }

    func testAntigravityFreshnessSelectorPrefersNewerResetCycleAndRemainingPercentageText() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldReset = now.addingTimeInterval(3_600)
        let newerReset = now.addingTimeInterval(7 * 86_400 + 3_600)

        let olderHeavyCycle = DirectProviderQuotaPayload(
            provider: .antigravity,
            status: .connected,
            windows: [
                AIQuotaWindow(id: "gemini-weekly", label: "Gemini 7d", usedFraction: 0.80, resetsAt: oldReset, status: .connected)
            ],
            source: .direct,
            updatedAt: now
        )
        let newerResetCycle = DirectProviderQuotaPayload(
            provider: .antigravity,
            status: .connected,
            windows: [
                AIQuotaWindow(id: "gemini-weekly", label: "Gemini 7d", usedFraction: 0.05, resetsAt: newerReset, status: .connected)
            ],
            source: .direct,
            updatedAt: now
        )

        let chosen = AntigravityQuotaProbe.selectFreshestSnapshot(from: [olderHeavyCycle, newerResetCycle])
        XCTAssertEqual(chosen?.windows.first?.resetsAt, newerReset)
        XCTAssertEqual(chosen?.windows.first?.remainingPercentageText, "95%")
        XCTAssertEqual(chosen?.windows.first?.usedPercentageText, "5%")
    }

    func testAntigravityT3AndCockpitCachesSelectFreshestWithoutMagpie() async throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let t3CachesDir = tempRoot.appendingPathComponent("t3-caches", isDirectory: true)
        let cockpitDir = tempRoot.appendingPathComponent("cockpit", isDirectory: true)
        try FileManager.default.createDirectory(at: t3CachesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cockpitDir, withIntermediateDirectories: true)

        let t3CacheJSON = """
        {
          "checkedAt": "2026-11-22T06:35:57.384Z",
          "usageLimits": {
            "checkedAt": "2026-11-22T06:35:57.384Z",
            "windows": [
              { "id": "3p-5h", "label": "Claude & GPT (shared) · 5-hour", "usedPercent": 12.5, "resetsAt": "2026-11-22T11:49:53.000Z" },
              { "id": "gemini-5h", "label": "Gemini · 5-hour", "usedPercent": 7.7, "resetsAt": "2026-11-22T11:15:05.000Z" }
            ]
          }
        }
        """
        try t3CacheJSON.write(
            to: t3CachesDir.appendingPathComponent("antigravity.json"),
            atomically: true,
            encoding: .utf8
        )

        let olderCockpitJSON = """
        {
          "updatedAt": "2026-10-01T00:00:00Z",
          "isForbidden": false,
          "models": [
            { "displayName": "Gemini 3 Pro", "remainingFraction": 0.5 },
            { "displayName": "Claude Sonnet 4.5", "remainingFraction": 0.9 }
          ]
        }
        """
        try olderCockpitJSON.write(
            to: cockpitDir.appendingPathComponent("acct1.json"),
            atomically: true,
            encoding: .utf8
        )

        let paths = DirectQuotaPaths(
            t3CachesDirectory: t3CachesDir,
            cockpitQuotaDirectory: cockpitDir,
            magpieQuotasCacheURL: tempRoot.appendingPathComponent("missing-quotas.json"),
            codexAuthURL: tempRoot.appendingPathComponent("missing-codex.json"),
            claudeCredentialsURL: tempRoot.appendingPathComponent("missing-claude.json"),
            geminiOAuthCredsURL: tempRoot.appendingPathComponent("missing-gemini.json"),
            cursorStateDBURL: tempRoot.appendingPathComponent("missing-cursor.vscdb"),
            copilotHostsURL: tempRoot.appendingPathComponent("missing-hosts.json"),
            copilotAppsURL: tempRoot.appendingPathComponent("missing-apps.json")
        )
        let aggregator = DirectQuotaAggregator(
            paths: paths,
            transport: MockHTTPTransport { _ in throw URLError(.cannotConnectToHost) },
            loopbackTransport: MockHTTPTransport { _ in throw URLError(.cannotConnectToHost) },
            commandRunner: MockProcessCommandRunner { _, _ in nil }
        )

        let quotas = await aggregator.fetchQuotas(
            options: DirectQuotaProbeOptions(enableDirectProbes: true, enableCloudAPIs: false),
            now: now
        )
        let agy = try XCTUnwrap(quotas.first(where: { $0.provider == .antigravity }))
        XCTAssertEqual(agy.source, .localCache)
        XCTAssertEqual(agy.windows.count, 2)
        XCTAssertEqual(agy.windows[0].label, "Claude/GPT 5h")
        XCTAssertEqual(agy.windows[0].effectiveUsedFraction ?? -1, 0.125, accuracy: 0.001)
    }

    // MARK: - 11. Multi-Provider Direct Cloud Quota Parsers & Rate-Limit Cache

    func testDirectMultiProviderQuotaParsersCoverCodexClaudeGeminiCursorCopilot() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        // Codex wham/usage
        let codexJSON = """
        {
          "plan_type": "prolite",
          "rate_limit": {
            "primary_window": { "used_percent": 32, "limit_window_seconds": 604800, "reset_at": 1795588690 }
          },
          "credits": { "has_credits": true, "balance": 12.5 }
        }
        """
        let codex = try XCTUnwrap(CodexQuotaProbe.parseWhamUsage(data: Data(codexJSON.utf8), now: now))
        XCTAssertEqual(codex.provider, .codex)
        XCTAssertEqual(codex.planName, "prolite")
        XCTAssertEqual(codex.windows.first?.label, "7d")
        XCTAssertEqual(codex.windows.first?.effectiveUsedFraction ?? -1, 0.32, accuracy: 0.001)
        XCTAssertEqual(codex.balanceDisplayText, "$12.50")

        // Claude /api/oauth/usage
        let claudeJSON = """
        {
          "five_hour": { "utilization": 37.0, "resets_at": "2026-11-22T12:00:00Z" },
          "seven_day": { "utilization": 26.0, "resets_at": "2026-11-28T12:00:00Z" },
          "seven_day_sonnet": { "utilization": 14.0, "resets_at": "2026-11-28T12:00:00Z" }
        }
        """
        let claude = try XCTUnwrap(ClaudeQuotaProbe.parseOAuthUsage(data: Data(claudeJSON.utf8), now: now))
        XCTAssertEqual(claude.provider, .claude)
        XCTAssertEqual(claude.windows.count, 3)
        XCTAssertEqual(claude.windows[0].label, "5h")
        XCTAssertEqual(claude.windows[0].effectiveUsedFraction ?? -1, 0.37, accuracy: 0.001)

        // Gemini retrieveUserQuota
        let geminiJSON = """
        {
          "buckets": [
            { "modelId": "gemini-2.5-pro", "remainingFraction": 0.42, "resetTime": "2026-11-23T14:30:00Z" },
            { "modelId": "gemini-2.5-flash", "remainingFraction": 0.85, "resetTime": "2026-11-23T12:00:00Z" }
          ]
        }
        """
        let gemini = try XCTUnwrap(GeminiQuotaProbe.parseRetrieveUserQuota(data: Data(geminiJSON.utf8), now: now))
        XCTAssertEqual(gemini.provider, .gemini)
        XCTAssertEqual(gemini.windows.count, 2)
        XCTAssertEqual(gemini.windows[0].label, "Pro")
        XCTAssertEqual(gemini.windows[0].effectiveUsedFraction ?? -1, 0.58, accuracy: 0.001)
        XCTAssertEqual(gemini.windows[1].label, "Flash")
        XCTAssertEqual(gemini.windows[1].effectiveUsedFraction ?? -1, 0.15, accuracy: 0.001)

        // Cursor GetCurrentPeriodUsage
        let cursorJSON = """
        {
          "billingCycleEnd": "1789718953000",
          "planUsage": {
            "totalSpend": 1516,
            "limit": 2000,
            "totalPercentUsed": 75.8,
            "autoPercentUsed": 12.0,
            "apiPercentUsed": 45.0
          }
        }
        """
        let cursor = try XCTUnwrap(CursorQuotaProbe.parseCurrentPeriodUsage(data: Data(cursorJSON.utf8), now: now))
        XCTAssertEqual(cursor.provider, .cursor)
        XCTAssertEqual(cursor.windows.count, 3)
        XCTAssertEqual(cursor.windows[0].effectiveUsedFraction ?? -1, 0.758, accuracy: 0.001)

        // GitHub Copilot copilot_internal/user
        let copilotJSON = """
        {
          "copilot_plan": "individual",
          "quota_reset_date": "2026-12-01T00:00:00Z",
          "quota_snapshots": {
            "premium_interactions": { "entitlement": 300, "remaining": 210, "percent_remaining": 70.0, "unlimited": false },
            "chat": { "unlimited": true }
          }
        }
        """
        let copilot = try XCTUnwrap(CopilotQuotaProbe.parseInternalUser(data: Data(copilotJSON.utf8), now: now))
        XCTAssertEqual(copilot.provider, .copilot)
        XCTAssertEqual(copilot.planName, "individual")
        XCTAssertEqual(copilot.windows.count, 1)
        XCTAssertEqual(copilot.windows[0].label, "Premium")
        XCTAssertEqual(copilot.windows[0].effectiveUsedFraction ?? -1, 0.30, accuracy: 0.001)
    }

    func testDirectQuotaProbeCacheRespectsTTLsAnd429Backoff() async throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let authURL = tempRoot.appendingPathComponent("codex-auth.json")
        try "{\"tokens\":{\"access_token\":\"tok-1\",\"account_id\":\"acct-1\"}}"
            .write(to: authURL, atomically: true, encoding: .utf8)

        let paths = DirectQuotaPaths(
            t3CachesDirectory: tempRoot.appendingPathComponent("t3"),
            cockpitQuotaDirectory: tempRoot.appendingPathComponent("cockpit"),
            magpieQuotasCacheURL: tempRoot.appendingPathComponent("quotas.json"),
            codexAuthURL: authURL,
            claudeCredentialsURL: tempRoot.appendingPathComponent("missing-claude"),
            geminiOAuthCredsURL: tempRoot.appendingPathComponent("missing-gemini"),
            cursorStateDBURL: tempRoot.appendingPathComponent("missing-cursor"),
            copilotHostsURL: tempRoot.appendingPathComponent("missing-hosts"),
            copilotAppsURL: tempRoot.appendingPathComponent("missing-apps")
        )

        let counter = CallCounter()
        let transport = MockHTTPTransport { request in
            let count = counter.increment()
            let url = try XCTUnwrap(request.url)
            if count == 1 {
                let body = "{\"plan_type\":\"pro\",\"rate_limit\":{\"primary_window\":{\"used_percent\":18,\"limit_window_seconds\":18000}}}"
                let resp = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), resp)
            }
            let resp = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil))
            return (Data(), resp)
        }

        let aggregator = DirectQuotaAggregator(
            paths: paths,
            transport: transport,
            loopbackTransport: MockHTTPTransport { _ in throw URLError(.cannotConnectToHost) },
            commandRunner: MockProcessCommandRunner { _, _ in nil }
        )

        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let first = await aggregator.fetchQuotas(options: DirectQuotaProbeOptions(), now: t0)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(counter.value, 1)

        // Second call within 120s TTL must hit cache (no extra network call).
        let second = await aggregator.fetchQuotas(options: DirectQuotaProbeOptions(), now: t0.addingTimeInterval(5))
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(counter.value, 1)

        // Force refresh triggers HTTP 429 -> enters 300s backoff.
        _ = await aggregator.fetchQuotas(options: DirectQuotaProbeOptions(forceRefresh: true), now: t0.addingTimeInterval(10))
        XCTAssertEqual(counter.value, 2)

        // Subsequent call during backoff must NOT hammer the API even with forceRefresh within 60s.
        _ = await aggregator.fetchQuotas(options: DirectQuotaProbeOptions(forceRefresh: true), now: t0.addingTimeInterval(20))
        XCTAssertEqual(counter.value, 2)
    }

    // MARK: - 12. Real Magpie HTTP Schema & Local quotas.json Multi-Account Cache

    func testRealMagpieDataListAndAggregateUsageAndLocalQuotasCache() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let realQuotasJSON = """
        {
          "object": "list",
          "data": [
            {
              "provider": "codex/dev@example.com",
              "name": "Codex",
              "kind": "subscription",
              "plan": "prolite",
              "windows": [
                { "name": "7 days", "used": 32, "remaining": 68, "resetsAt": "2026-11-25T14:38:10+08:00" },
                { "name": "Image generation", "used": 0, "remaining": 100, "display": "Unknown", "text": true }
              ],
              "readAt": "2026-11-22T14:36:30+08:00"
            },
            {
              "provider": "opencode-go/plan1",
              "name": "OpenCode Go",
              "kind": "plan",
              "windows": [
                { "name": "5 hours", "used": 0, "remaining": 100 },
                { "name": "7 days", "used": 53, "remaining": 47, "resetsAt": "2026-11-23T00:00:00Z" }
              ],
              "readAt": "2026-11-22T14:36:28+08:00"
            },
            {
              "provider": "deepseek/bal1",
              "name": "DeepSeek",
              "kind": "balance",
              "windows": [],
              "balance": "¥66.47",
              "readAt": "2026-11-22T14:36:28+08:00"
            }
          ]
        }
        """

        let parsedQuotas = try MagpieGatewayClient.parseQuotas(data: Data(realQuotasJSON.utf8), now: now)
        let byProvider = Dictionary(uniqueKeysWithValues: parsedQuotas.map { ($0.provider, $0) })

        let codex = try XCTUnwrap(byProvider[.codex])
        XCTAssertEqual(codex.planName, "prolite")
        XCTAssertEqual(codex.windows.count, 1, "Placeholder 'Image generation / Unknown' row should be skipped")
        XCTAssertEqual(codex.windows[0].effectiveUsedFraction ?? -1, 0.32, accuracy: 0.001)

        let opencode = try XCTUnwrap(byProvider[.opencode])
        XCTAssertEqual(opencode.windows.count, 2)
        XCTAssertEqual(opencode.windows[1].effectiveUsedFraction ?? -1, 0.53, accuracy: 0.001)

        let deepseek = try XCTUnwrap(byProvider[.deepseek])
        XCTAssertEqual(deepseek.status, .connected)
        XCTAssertEqual(deepseek.balanceDisplayText, "¥66.47")

        let realUsageJSON = """
        {
          "period": "30d",
          "since": "2026-10-23T00:00:00Z",
          "accounts": [
            { "id": "a1", "provider": "codex", "input": 50000, "output": 5000, "cache_read": 200000, "cache_write": 0, "reasoning": 1200, "cost": 14.5 },
            { "id": "a2", "provider": "deepseek", "input": 10000, "output": 2000, "cache_read": 5000, "cache_write": 0, "reasoning": 500, "cost": 0.35 }
          ],
          "sessions": [
            { "id": "hist-1", "agent": "codex", "calls": 10, "input": 100, "output": 10 }
          ]
        }
        """
        let parsedUsage = try MagpieGatewayClient.parseUsage(data: Data(realUsageJSON.utf8), now: now)
        XCTAssertEqual(parsedUsage.providers.count, 2)
        XCTAssertTrue(parsedUsage.sessions.isEmpty, "Aggregate gateway rows without timestamp/state must not be fabricated as live running sessions")

        // Local ~/.config/magpie/quotas.json multi-account disambiguation
        let localCacheJSON = """
        {
          "claude/alpha@example.com": {
            "at": "2026-11-22T06:00:00Z",
            "quota": {
              "provider": "claude",
              "plan": "max",
              "windows": [{ "name": "5 hours", "used": 100, "resetsAt": "2026-11-22T10:00:00Z" }]
            }
          },
          "claude/beta@example.com": {
            "at": "2026-11-22T06:00:00Z",
            "quota": {
              "provider": "claude",
              "plan": "pro",
              "windows": [{ "name": "5 hours", "used": 35, "resetsAt": "2026-11-22T10:00:00Z" }]
            }
          }
        }
        """
        let localCache = try MagpieGatewayClient.parseLocalQuotasCache(data: Data(localCacheJSON.utf8), now: now)
        XCTAssertEqual(localCache.count, 1)
        XCTAssertEqual(localCache[0].windows.count, 2)
        XCTAssertTrue(localCache[0].windows[0].label.contains("alpha"))
        XCTAssertTrue(localCache[0].windows[1].label.contains("beta"))
    }

    // MARK: - 13. Multi-Agent Local Session Scanners (SQLite + Transcripts)

    func testMultiAgentSQLiteAndTranscriptScannersWithoutMagpie() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let recentSQLiteTS = "2025-10-09 08:51:00.123456+00:00"
        let recentISO = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .format(now.addingTimeInterval(-30))

        // 1. Antigravity T3 ACP conversation_summaries.db + transcript.jsonl + CLI presence
        let t3AcpDir = tempRoot
            .appendingPathComponent("t3-providers/antigravity/hash1/antigravity-acp", isDirectory: true)
        let agyBrainDir = t3AcpDir.appendingPathComponent("brain/conv-real/.system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: agyBrainDir, withIntermediateDirectories: true)

        try createSQLiteDatabase(
            at: t3AcpDir.appendingPathComponent("conversation_summaries.db"),
            statements: [
                """
                CREATE TABLE conversation_summaries (
                  conversation_id TEXT PRIMARY KEY, title TEXT, preview TEXT, step_count INTEGER,
                  last_modified_time TEXT, workspace_uris TEXT, status TEXT, agent_name TEXT,
                  not_fully_idle INTEGER, killed INTEGER
                );
                """,
                """
                INSERT INTO conversation_summaries VALUES
                ('conv-real', 'Build Antigravity Probe', 'Implement RPC', 12, '\(recentSQLiteTS)', '["file:///Users/dev/notch-mixer"]', 'CASCADE_RUN_STATUS_RUNNING', 'neon', 1, 0),
                ('conv-setup', '', '', 0, '\(recentSQLiteTS)', '["file:///var/folders/xx/T/t3-antigravity-setup-123"]', 'CASCADE_RUN_STATUS_IDLE', '', 0, 1);
                """
            ]
        )
        let transcript = """
        {"step_index":1,"type":"PLANNER_RESPONSE","model":"gemini-pro-orchestrator-neon","input_tokens":10000,"output_tokens":400,"cache_read_tokens":20000,"created_at":"\(recentISO)"}
        {"step_index":1,"type":"PLANNER_RESPONSE","model":"gemini-pro-orchestrator-neon","input_tokens":10000,"output_tokens":500,"cache_read_tokens":20000,"created_at":"\(recentISO)"}
        {"step_index":2,"type":"PLANNER_RESPONSE","model":"<synthetic>","input_tokens":999999,"output_tokens":999999,"created_at":"\(recentISO)"}
        """
        try transcript.write(to: agyBrainDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        // 2. Codex rollout with rate_limits + state_5.sqlite thread
        let codexBase = tempRoot.appendingPathComponent(".codex", isDirectory: true)
        let codexRolloutDir = codexBase.appendingPathComponent("sessions/2026/11/22", isDirectory: true)
        try FileManager.default.createDirectory(at: codexRolloutDir, withIntermediateDirectories: true)
        let codexRollout = """
        {"timestamp":"\(recentISO)","type":"session_meta","payload":{"id":"cdx-1","cwd":"/Users/dev/app"}}
        {"timestamp":"\(recentISO)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":2000,"cached_input_tokens":500,"output_tokens":300,"reasoning_output_tokens":100}},"rate_limits":{"plan_type":"prolite","primary":{"used_percent":12.0,"window_minutes":10080,"resets_at":1795588690}}}}
        """
        try codexRollout.write(to: codexRolloutDir.appendingPathComponent("rollout-cdx-1.jsonl"), atomically: true, encoding: .utf8)

        try createSQLiteDatabase(
            at: codexBase.appendingPathComponent("state_5.sqlite"),
            statements: [
                """
                CREATE TABLE threads (
                  id TEXT PRIMARY KEY, title TEXT, cwd TEXT, git_branch TEXT,
                  updated_at INTEGER, tokens_used INTEGER, source TEXT, archived INTEGER
                );
                """,
                """
                INSERT INTO threads VALUES
                ('cdx-sqlite-only', 'Desktop Thread', '/Users/dev/desktop', 'main', \(Int(now.timeIntervalSince1970 - 60)), 42000, 'vscode', 0);
                """
            ]
        )

        // 3. OpenCode opencode.db
        let opencodeBase = tempRoot.appendingPathComponent("opencode", isDirectory: true)
        try FileManager.default.createDirectory(at: opencodeBase, withIntermediateDirectories: true)
        let updatedMs = Int64((now.timeIntervalSince1970 - 20) * 1000)
        try createSQLiteDatabase(
            at: opencodeBase.appendingPathComponent("opencode.db"),
            statements: [
                "CREATE TABLE session (id TEXT PRIMARY KEY, directory TEXT, title TEXT, time_created INTEGER, time_updated INTEGER);",
                "CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT);",
                "INSERT INTO session VALUES ('oc-1', '/Users/dev/oc', 'Fix OpenCode', \(updatedMs), \(updatedMs));",
                """
                INSERT INTO message VALUES ('m1', 'oc-1', \(updatedMs), '{"role":"assistant","modelID":"qwen3.5-plus","cost":0.05,"tokens":{"input":5000,"output":500,"reasoning":100,"cache":{"read":1000,"write":0}},"finish":"stop"}');
                """
            ]
        )

        // 4. Cursor state.vscdb (token + composerData)
        let cursorGlobalStorage = tempRoot.appendingPathComponent("cursor-as/User/globalStorage", isDirectory: true)
        try FileManager.default.createDirectory(at: cursorGlobalStorage, withIntermediateDirectories: true)
        let cursorDB = cursorGlobalStorage.appendingPathComponent("state.vscdb")
        try createSQLiteDatabase(
            at: cursorDB,
            statements: [
                "CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT);",
                "CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value TEXT);",
                "INSERT INTO ItemTable VALUES ('cursorAuth/accessToken', 'cur-tok-123');",
                """
                INSERT INTO cursorDiskKV VALUES ('composerData:comp-1', '{"name":"Cursor Agent Tab","status":"running","lastUpdatedAt":\(updatedMs)}');
                """
            ]
        )

        // 5. Gemini CLI chat session JSON
        let geminiBase = tempRoot.appendingPathComponent(".gemini", isDirectory: true)
        let geminiChats = geminiBase.appendingPathComponent("tmp/projhash/chats", isDirectory: true)
        try FileManager.default.createDirectory(at: geminiChats, withIntermediateDirectories: true)
        let geminiSessionJSON = """
        {
          "sessionId": "gem-cli-1",
          "lastUpdated": "\(recentISO)",
          "messages": [
            { "type": "user", "content": "Explain Core Audio tap" },
            { "type": "gemini", "model": "gemini-2.5-pro", "tokens": { "input": 4000, "output": 300, "cached": 1000, "thoughts": 150 } }
          ]
        }
        """
        try geminiSessionJSON.write(
            to: geminiChats.appendingPathComponent("session-2026-11-22-gem.json"),
            atomically: true,
            encoding: .utf8
        )

        let dirs = LocalAgentDirectoryConfig(
            claudeBaseURL: tempRoot.appendingPathComponent(".claude"),
            codexBaseURL: codexBase,
            cursorBaseURL: tempRoot.appendingPathComponent(".cursor"),
            antigravityBaseURL: tempRoot.appendingPathComponent(".gemini/antigravity"),
            antigravityCLIBaseURL: tempRoot.appendingPathComponent(".gemini/antigravity-cli"),
            t3ProvidersBaseURL: tempRoot.appendingPathComponent("t3-providers"),
            opencodeDataBaseURL: opencodeBase,
            cursorAppSupportBaseURL: tempRoot.appendingPathComponent("cursor-as"),
            geminiBaseURL: geminiBase
        )

        let result = LocalAgentSessionParser.scanSync(directories: dirs, now: now)
        let byID = Dictionary(uniqueKeysWithValues: result.sessions.map { ($0.id, $0) })

        // Antigravity SQLite + transcript (setup row must be skipped)
        XCTAssertNil(byID["antigravity:conv-setup"])
        let agySession = try XCTUnwrap(byID["antigravity:conv-real"])
        XCTAssertEqual(agySession.title, "Build Antigravity Probe")
        XCTAssertEqual(agySession.projectPath, "/Users/dev/notch-mixer")
        XCTAssertEqual(agySession.state, .running)
        XCTAssertEqual(agySession.terminalBundleID, TerminalAppTarget.t3Code.primaryBundleID)
        XCTAssertEqual(agySession.tokens.inputTokens, 10_000)
        XCTAssertEqual(agySession.tokens.outputTokens, 500)
        XCTAssertEqual(agySession.tokens.cacheReadTokens, 20_000)
        XCTAssertNotNil(agySession.estimatedCostUSD)

        // Codex SQLite + rollout rate_limits
        XCTAssertNotNil(byID["codex:cdx-1"])
        XCTAssertNotNil(byID["codex:cdx-sqlite-only"])
        XCTAssertEqual(result.providerQuotas[.codex]?.windows.first?.effectiveUsedFraction ?? -1, 0.12, accuracy: 0.001)

        // OpenCode, Cursor, Gemini CLI
        let oc = try XCTUnwrap(byID["opencode:oc-1"])
        XCTAssertEqual(oc.tokens.inputTokens, 5_000)
        XCTAssertEqual(oc.estimatedCostUSD ?? -1, 0.05, accuracy: 0.001)

        let cur = try XCTUnwrap(byID["cursor:comp-1"])
        XCTAssertEqual(cur.title, "Cursor Agent Tab")
        XCTAssertEqual(cur.state, .running)
        XCTAssertEqual(CursorQuotaProbe.readAccessToken(at: cursorDB), "cur-tok-123")

        let gem = try XCTUnwrap(byID["gemini:gem-cli-1"])
        XCTAssertEqual(gem.title, "Explain Core Audio tap")
        XCTAssertEqual(gem.tokens.inputTokens, 3_000)
        XCTAssertEqual(gem.tokens.cacheReadTokens, 1_000)
        XCTAssertEqual(gem.tokens.reasoningTokens, 150)
    }

    @MainActor
    func testStorePopulatesAntigravityAndMultiProviderQuotasWithoutMagpie() async throws {
        let suiteName = "AICodingPluginTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let directQuotas = [
            DirectProviderQuotaPayload(
                provider: .antigravity,
                displayName: "Antigravity",
                planName: "Pro",
                status: .connected,
                windows: [
                    AIQuotaWindow(id: "gemini-5h", label: "Gemini 5h", usedFraction: 0.17, resetsAt: now.addingTimeInterval(3600), status: .connected),
                    AIQuotaWindow(id: "3p-5h", label: "Claude/GPT 5h", usedFraction: 0.05, resetsAt: now.addingTimeInterval(3600), status: .connected)
                ],
                source: .direct,
                updatedAt: now
            ),
            DirectProviderQuotaPayload(
                provider: .copilot,
                displayName: "GitHub Copilot",
                planName: "individual",
                status: .connected,
                windows: [
                    AIQuotaWindow(id: "premium", label: "Premium", usedFraction: 0.40, status: .connected)
                ],
                source: .direct,
                updatedAt: now
            )
        ]

        let agySession = AISessionSummary(
            id: "antigravity:live-1",
            provider: .antigravity,
            title: "Antigravity Live",
            state: .running,
            tokens: AITokenBreakdown(inputTokens: 2000, outputTokens: 300),
            estimatedCostUSD: 0.08,
            updatedAt: now
        )

        let store = AICodingStore(
            defaults: defaults,
            magpieClient: MockMagpieClient(result: .disconnected(reason: "offline")),
            localParser: MockLocalAgentParser(
                result: LocalAgentScanResult(
                    sessions: [agySession],
                    providerTokens: [.antigravity: agySession.tokens],
                    providerCostsUSD: [.antigravity: 0.08],
                    scannedAt: now
                )
            ),
            directQuotaProvider: MockDirectQuotaProvider(quotas: directQuotas),
            nowProvider: { now }
        )
        store.useMagpieGateway = false

        await store.refreshNow()

        XCTAssertEqual(store.magpieStatus, .disconnected)
        XCTAssertEqual(store.directConnectedProviderCount, 2)
        XCTAssertEqual(store.compactQuotaRings.count, 3)

        let agySnapshot = try XCTUnwrap(store.snapshots.first(where: { $0.provider == .antigravity }))
        XCTAssertEqual(agySnapshot.connectionStatus, .connected)
        XCTAssertEqual(agySnapshot.source, .direct)
        XCTAssertEqual(agySnapshot.planName, "Pro")
        XCTAssertEqual(agySnapshot.quotas.count, 2)

        let copilotSnapshot = try XCTUnwrap(store.snapshots.first(where: { $0.provider == .copilot }))
        XCTAssertEqual(copilotSnapshot.connectionStatus, .connected)
        XCTAssertEqual(copilotSnapshot.source, .direct)
    }

    @MainActor
    func testTerminalActivatorSupportsAntigravityT3AndCodexDesktop() {
        let agyApp = RunningTerminalApp(
            bundleIdentifier: "com.google.antigravity",
            localizedName: "Antigravity",
            processIdentifier: 8_100,
            bundleURL: nil
        )
        let t3App = RunningTerminalApp(
            bundleIdentifier: "com.t3tools.t3code",
            localizedName: "T3 Code (Nightly)",
            processIdentifier: 8_200,
            bundleURL: nil
        )
        let codexApp = RunningTerminalApp(
            bundleIdentifier: "com.openai.codex",
            localizedName: "Codex",
            processIdentifier: 8_300,
            bundleURL: nil
        )
        let workspace = MockWorkspaceAdapter(apps: [agyApp, t3App, codexApp])
        let activator = TerminalWindowActivator(workspace: workspace)

        let agyIDESession = AISessionSummary(
            id: "antigravity:ide",
            provider: .antigravity,
            title: "IDE Task",
            state: .running,
            updatedAt: Date(),
            terminalBundleID: TerminalAppTarget.antigravity.primaryBundleID
        )
        XCTAssertEqual(
            activator.activate(session: agyIDESession),
            .activated(bundleID: "com.google.antigravity", appName: "Antigravity")
        )

        let agyACPSession = AISessionSummary(
            id: "antigravity:acp",
            provider: .antigravity,
            title: "ACP Task",
            state: .running,
            updatedAt: Date(),
            terminalBundleID: TerminalAppTarget.t3Code.primaryBundleID
        )
        XCTAssertEqual(
            activator.activate(session: agyACPSession),
            .activated(bundleID: "com.t3tools.t3code", appName: "T3 Code (Nightly)")
        )

        let codexSession = AISessionSummary(
            id: "codex:desktop",
            provider: .codex,
            title: "Codex Task",
            state: .running,
            updatedAt: Date()
        )
        XCTAssertEqual(
            activator.activate(session: codexSession),
            .activated(bundleID: "com.openai.codex", appName: "Codex")
        )
        XCTAssertEqual(workspace.activatedPIDs, [8_100, 8_200, 8_300])
    }

    // MARK: - 14. Today USD Formatting & Calendar-Day Filtering

    @MainActor
    func testTodayUSDFormattingAndMultiDayLocalSessionFiltering() async throws {
        XCTAssertEqual(TokenPricingCatalog.formatCompactUSD(nil), "$--")
        XCTAssertEqual(TokenPricingCatalog.formatCompactUSD(0), "$0.00")
        XCTAssertEqual(TokenPricingCatalog.formatCompactUSD(0.004), "<$0.01")
        XCTAssertEqual(TokenPricingCatalog.formatCompactUSD(3.42), "$3.42")
        XCTAssertEqual(TokenPricingCatalog.formatCompactUSD(128.44), "$128.4")
        XCTAssertEqual(TokenPricingCatalog.formatCompactUSD(1_250), "$1.2k")

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        let now = Date(timeIntervalSince1970: 1_781_532_000) // 2026-06-15T14:00:00Z
        let formatter = ISO8601DateFormatter()
        let yesterdayDate = try XCTUnwrap(
            utcCalendar.date(byAdding: .hour, value: -18, to: now)
        ) // 2026-06-14T20:00:00Z
        let todayDate = try XCTUnwrap(
            utcCalendar.date(byAdding: .hour, value: -4, to: now)
        ) // 2026-06-15T10:00:00Z

        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let projectDir = tempRoot.appendingPathComponent(".claude/projects/Users-dev-today", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        // claude-sonnet-4-5 pricing: $3/M input, $15/M output
        // Yesterday turn: 1_000_000 input + 200_000 output = $3.00 + $3.00 = $6.00
        // Today turn:     1_000_000 input + 100_000 output = $3.00 + $1.50 = $4.50
        let jsonl = """
        {"type":"user","timestamp":"\(formatter.string(from: yesterdayDate))","sessionId":"multi-day-1","cwd":"/Users/dev/today","message":{"role":"user","content":"Multi-day task"}}
        {"type":"assistant","timestamp":"\(formatter.string(from: yesterdayDate))","sessionId":"multi-day-1","message":{"id":"msg_y","role":"assistant","model":"claude-sonnet-4-5-20250929","stop_reason":"end_turn","usage":{"input_tokens":1000000,"output_tokens":200000}}}
        {"type":"assistant","timestamp":"\(formatter.string(from: todayDate))","sessionId":"multi-day-1","message":{"id":"msg_t","role":"assistant","model":"claude-sonnet-4-5-20250929","stop_reason":"end_turn","usage":{"input_tokens":1000000,"output_tokens":100000}}}
        """
        try jsonl.write(
            to: projectDir.appendingPathComponent("multi-day-1.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let dirs = LocalAgentDirectoryConfig(
            claudeBaseURL: tempRoot.appendingPathComponent(".claude"),
            codexBaseURL: tempRoot.appendingPathComponent(".codex"),
            cursorBaseURL: tempRoot.appendingPathComponent(".cursor"),
            antigravityBaseURL: tempRoot.appendingPathComponent(".antigravity")
        )
        let parser = LocalAgentSessionParser(
            directories: dirs,
            pricingCatalog: TokenPricingCatalog(),
            calendar: utcCalendar
        )
        let scanResult = await parser.scan(now: now)

        XCTAssertEqual(scanResult.providerCostsUSD[.claude] ?? -1, 10.50, accuracy: 0.001)
        XCTAssertEqual(scanResult.todayProviderCostsUSD[.claude] ?? -1, 4.50, accuracy: 0.001)
        XCTAssertEqual(scanResult.todayProviderTokens[.claude]?.inputTokens, 1_000_000)
        XCTAssertEqual(scanResult.todayProviderTokens[.claude]?.outputTokens, 100_000)

        let suiteName = "AICodingPluginTests.TodayCost.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let emptyStore = AICodingStore(
            defaults: defaults,
            magpieClient: MockMagpieClient(result: .disconnected(reason: "offline")),
            localParser: MockLocalAgentParser(result: LocalAgentScanResult(
                sessions: [],
                providerTokens: [:],
                providerCostsUSD: [:],
                todayProviderTokens: [:],
                todayProviderCostsUSD: [:],
                scannedAt: now
            )),
            directQuotaProvider: EmptyDirectQuotaProvider(),
            nowProvider: { now },
            calendar: utcCalendar
        )
        emptyStore.useMagpieGateway = false
        await emptyStore.refreshNow()
        XCTAssertEqual(emptyStore.todayEstimatedCostUSD, 0.0)
        XCTAssertEqual(emptyStore.todayTokens, .zero)

        let populatedStore = AICodingStore(
            defaults: defaults,
            magpieClient: MockMagpieClient(result: .disconnected(reason: "offline")),
            localParser: parser,
            directQuotaProvider: EmptyDirectQuotaProvider(),
            nowProvider: { now },
            calendar: utcCalendar
        )
        populatedStore.useMagpieGateway = false
        populatedStore.currency = .cny
        await populatedStore.refreshNow()
        // Compact/today USD spend always stays in USD regardless of panel CNY setting.
        XCTAssertEqual(populatedStore.todayEstimatedCostUSD ?? -1, 4.50, accuracy: 0.001)
        XCTAssertEqual(TokenPricingCatalog.formatCompactUSD(populatedStore.todayEstimatedCostUSD), "$4.50")
    }

    func testAIJSONDistinguishesBoolFromIntAndRejectsOutOfRangeDouble() {
        XCTAssertNil(AIJSON.int(true as NSNumber))
        XCTAssertNil(AIJSON.int(false as NSNumber))
        XCTAssertNil(AIJSON.double(true as NSNumber))
        XCTAssertEqual(AIJSON.int(1 as NSNumber), 1)
        XCTAssertNil(AIJSON.int(1e20 as NSNumber))
        XCTAssertNil(AIJSON.int(Double.nan as NSNumber))
        let tokens = AIJSON.standardTokens(from: ["input_tokens": 10, "thinking_tokens": 25])
        XCTAssertEqual(tokens.inputTokens, 10)
        XCTAssertEqual(tokens.reasoningTokens, 25)
    }

    func testLocalAgentSessionParserIncrementalAppendPreservesEarlierTurns() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let claudeProj = root.appendingPathComponent("claude/projects/sample", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeProj, withIntermediateDirectories: true)
        let sessionURL = claudeProj.appendingPathComponent("sess-incremental.jsonl")
        let dirs = LocalAgentDirectoryConfig(
            claudeBaseURL: root.appendingPathComponent("claude", isDirectory: true),
            codexBaseURL: root.appendingPathComponent("codex", isDirectory: true),
            cursorBaseURL: root.appendingPathComponent("cursor", isDirectory: true),
            antigravityBaseURL: root.appendingPathComponent("antigravity", isDirectory: true)
        )
        let now = Date(timeIntervalSince1970: 1_770_000_100)
        let line1 = #"{"type":"assistant","sessionId":"sess-incremental","cwd":"/tmp/demo","timestamp":"2026-02-02T10:00:00Z","message":{"id":"msg-1","model":"claude-sonnet-4-5","stop_reason":"tool_use","usage":{"input_tokens":100,"output_tokens":20}}}"# + "\n"
        try Data(line1.utf8).write(to: sessionURL)

        let first = LocalAgentSessionParser.scanSync(directories: dirs, now: now)
        let s1 = try XCTUnwrap(first.sessions.first(where: { $0.id == "claude:sess-incremental" }))
        XCTAssertEqual(s1.tokens.inputTokens, 100)
        XCTAssertEqual(s1.tokens.outputTokens, 20)
        XCTAssertEqual(s1.state, .waitingApproval)

        // Append second line in-place (preserving inode & mtime/size shift) and verify earlier turn accumulates.
        let line2 = #"{"type":"assistant","sessionId":"sess-incremental","timestamp":"2026-02-02T10:01:00Z","message":{"id":"msg-2","model":"claude-sonnet-4-5","stop_reason":"end_turn","usage":{"input_tokens":40,"output_tokens":15}}}"# + "\n"
        let handle = try FileHandle(forWritingTo: sessionURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line2.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 2)], ofItemAtPath: sessionURL.path)

        let second = LocalAgentSessionParser.scanSync(directories: dirs, now: now)
        let s2 = try XCTUnwrap(second.sessions.first(where: { $0.id == "claude:sess-incremental" }))
        XCTAssertEqual(s2.tokens.inputTokens, 140)
        XCTAssertEqual(s2.tokens.outputTokens, 35)
        XCTAssertEqual(s2.state, .completed)
    }

    func testLocalAgentSessionParserDeduplicatesCursorSubagentTranscriptsWithoutCrashing() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let dupID1 = "c467c48b-64f9-4981-b702-5d5152b66688"
        let dupID2 = "89df9c6a-fe47-4736-872b-55e6f05ef6a4"
        let cursorProjects = root.appendingPathComponent("cursor/projects/demo/agent-transcripts", isDirectory: true)
        let mainDir1 = cursorProjects.appendingPathComponent(dupID1, isDirectory: true)
        let subagentsDir = cursorProjects.appendingPathComponent("parent-1/subagents", isDirectory: true)
        let mainDir2 = cursorProjects.appendingPathComponent(dupID2, isDirectory: true)
        try FileManager.default.createDirectory(at: mainDir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subagentsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mainDir2, withIntermediateDirectories: true)

        let mainLine1 = #"{"type":"assistant","timestamp":"2026-09-16T10:05:00Z","project_path":"/Users/dev/demo-project","model":"claude-sonnet-4","usage":{"input_tokens":200,"output_tokens":40}}"# + "\n"
        let subLine1 = #"{"type":"assistant","timestamp":"2026-09-16T10:00:00Z","model":"claude-sonnet-4","usage":{"input_tokens":50,"output_tokens":10}}"# + "\n"
        try Data(mainLine1.utf8).write(to: mainDir1.appendingPathComponent("\(dupID1).jsonl"))
        try Data(subLine1.utf8).write(to: subagentsDir.appendingPathComponent("\(dupID1).jsonl"))

        let mainLine2 = #"{"type":"assistant","timestamp":"2026-09-16T11:05:00Z","title":"Newer main transcript"}"# + "\n"
        let subLine2 = #"{"type":"user","timestamp":"2026-09-16T11:00:00Z","title":"Older subagent transcript"}"# + "\n"
        try Data(mainLine2.utf8).write(to: mainDir2.appendingPathComponent("\(dupID2).jsonl"))
        try Data(subLine2.utf8).write(to: subagentsDir.appendingPathComponent("\(dupID2).jsonl"))

        let dirs = LocalAgentDirectoryConfig(
            claudeBaseURL: root.appendingPathComponent("claude", isDirectory: true),
            codexBaseURL: root.appendingPathComponent("codex", isDirectory: true),
            cursorBaseURL: root.appendingPathComponent("cursor", isDirectory: true),
            antigravityBaseURL: root.appendingPathComponent("antigravity", isDirectory: true)
        )
        let formatter = ISO8601DateFormatter()
        let now = try XCTUnwrap(formatter.date(from: "2026-09-16T11:06:00Z"))
        let result = LocalAgentSessionParser.scanSync(directories: dirs, now: now)

        let matching1 = result.sessions.filter { $0.id == "cursor:\(dupID1)" }
        XCTAssertEqual(matching1.count, 1)
        XCTAssertEqual(matching1.first?.tokens.inputTokens, 200)
        XCTAssertEqual(matching1.first?.tokens.outputTokens, 40)
        XCTAssertEqual(matching1.first?.projectPath, "/Users/dev/demo-project")
        XCTAssertEqual(result.providerTokens[.cursor]?.inputTokens, 200)
        XCTAssertEqual(result.providerTokens[.cursor]?.outputTokens, 40)

        let matching2 = result.sessions.filter { $0.id == "cursor:\(dupID2)" }
        XCTAssertEqual(matching2.count, 1)
        XCTAssertEqual(matching2.first?.title, "Newer main transcript")
    }

    func testTokenPricingCatalogHandlesDuplicateNormalizedOverrideKeysWithoutCrashing() {
        let p1 = ModelPricing(
            modelKey: "Claude-Sonnet-4",
            displayName: "First",
            inputPerMillionUSD: 3.0,
            outputPerMillionUSD: 15.0
        )
        let p2 = ModelPricing(
            modelKey: " claude-sonnet-4 ",
            displayName: "Second",
            inputPerMillionUSD: 4.5,
            outputPerMillionUSD: 18.0
        )
        let catalog = TokenPricingCatalog(customOverrides: [
            "Claude-Sonnet-4": p1,
            " claude-sonnet-4 ": p2
        ])
        let resolved = catalog.pricing(for: "claude-sonnet-4")
        XCTAssertNotNil(resolved)
        XCTAssertTrue([3.0, 4.5].contains(resolved?.inputPerMillionUSD ?? -1))
    }

    @MainActor
    func testAICodingStorePrecomputesProviderCountsAndDefersTabSettle() async throws {
        let suiteName = "AICodingPluginTests.TabSettle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date()
        let sessions = [
            AISessionSummary(id: "claude:s1", provider: .claude, title: "Claude 1", state: .running, updatedAt: now),
            AISessionSummary(id: "claude:s2", provider: .claude, title: "Claude 2", state: .completed, updatedAt: now.addingTimeInterval(-10)),
            AISessionSummary(id: "codex:s3", provider: .codex, title: "Codex 1", state: .running, updatedAt: now.addingTimeInterval(-5))
        ]
        let store = AICodingStore(
            defaults: defaults,
            magpieClient: MockMagpieClient(result: .disconnected(reason: "offline")),
            localParser: MockLocalAgentParser(
                result: LocalAgentScanResult(sessions: sessions, providerTokens: [:], providerCostsUSD: [:], scannedAt: now)
            ),
            directQuotaProvider: MockDirectQuotaProvider(quotas: []),
            transitionSettleDelay: .milliseconds(80),
            nowProvider: { now }
        )
        store.useMagpieGateway = false
        defer { store.stop() }

        store.start()
        store.setSurfaceVisibility(isVisible: true, isSelectedTab: true)
        XCTAssertTrue(store.isTimerRunning)
        XCTAssertTrue(store.snapshots.isEmpty, "Initial tab-switch refresh should defer past transition settle")

        for _ in 0..<40 where store.snapshots.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(store.sessionCountsByProvider[.claude], 2)
        XCTAssertEqual(store.sessionCountsByProvider[.codex], 1)
        XCTAssertEqual(Set(store.sortedSessionProviders), [.claude, .codex])
    }

    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AICodingPluginTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func createSQLiteDatabase(at url: URL, statements: [String]) throws {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard rc == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            XCTFail("Failed to create test SQLite DB at \(url.path): \(rc)")
            return
        }
        defer { sqlite3_close(db) }

        for sql in statements {
            var errMsg: UnsafeMutablePointer<CChar>?
            let execRC = sqlite3_exec(db, sql, nil, nil, &errMsg)
            if execRC != SQLITE_OK {
                let message = errMsg.map { String(cString: $0) } ?? "unknown error"
                if let errMsg { sqlite3_free(errMsg) }
                XCTFail("SQLite exec failed (\(execRC)): \(message)\nSQL: \(sql)")
            }
        }
    }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

private struct MockProcessCommandRunner: ProcessCommandRunning {
    let handler: @Sendable (String, [String]) -> String?

    func run(executable: String, arguments: [String], timeout: TimeInterval) async -> String? {
        handler(executable, arguments)
    }
}

private struct MockDirectQuotaProvider: DirectQuotaProviding {
    let quotas: [DirectProviderQuotaPayload]

    func fetchQuotas(options: DirectQuotaProbeOptions, now: Date) async -> [DirectProviderQuotaPayload] {
        quotas
    }
}

private struct MockHTTPTransport: HTTPTransport {
    let handler: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await handler(request)
    }
}

private struct MockMagpieClient: MagpieGatewayClientProtocol {
    let result: MagpieFetchResult

    func fetchSnapshot(baseURL: URL, now: Date) async -> MagpieFetchResult {
        result
    }
}

private struct MockLocalAgentParser: LocalAgentSessionParsing {
    let result: LocalAgentScanResult

    func scan(now: Date) async -> LocalAgentScanResult {
        result
    }
}

@MainActor
private final class MockWorkspaceAdapter: WorkspaceApplicationActivating {
    var apps: [RunningTerminalApp]
    var activatedPIDs: [pid_t] = []

    init(apps: [RunningTerminalApp]) {
        self.apps = apps
    }

    func runningApplications() -> [RunningTerminalApp] {
        apps
    }

    func activateApplication(processIdentifier: pid_t) -> Bool {
        activatedPIDs.append(processIdentifier)
        return true
    }

    func applicationURL(forBundleIdentifier bundleID: String) -> URL? {
        nil
    }

    func open(projectURL: URL, withApplicationAt appURL: URL) -> Bool {
        false
    }
}
