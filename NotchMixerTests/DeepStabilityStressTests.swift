import AppKit
import XCTest
@testable import NotchMixer

@MainActor
final class DeepStabilityStressTests: XCTestCase {
    func testFullBuiltInPluginsRapid120HzNotchAndMenuBarTransitionsNeverLoopOrCrash() throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            throw XCTSkip("No NSScreen available")
        }

        let suiteName = "DeepStabilityStressTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults,
            registersDefaultPlugins: false
        )
        for plugin in NotchMixerAppDelegate.makeBuiltInPlugins(for: model, userDefaults: defaults) {
            model.pluginRegistry.register(plugin)
        }
        defer { model.pluginRegistry.disableAllForTermination() }

        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let expectedCenter = screen.frame.midX
        let notchController = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { _ in expectedCenter },
            reduceMotionProvider: { false }
        )
        let menuBarController = MenuBarPanelController(
            model: model,
            reduceMotionProvider: { false }
        )
        notchController.onWillExpand = { [weak menuBarController] in
            menuBarController?.hide()
        }
        menuBarController.onWillShow = { [weak notchController] in
            notchController?.collapse()
        }
        defer {
            menuBarController.invalidate()
            notchController.invalidate()
        }

        notchController.show()
        func assertWindowBoundsSafe() {
            for win in [
                notchController.window,
                notchController.chromeWindow,
                menuBarController.panel,
                menuBarController.chromeWindow
            ] {
                XCTAssertGreaterThanOrEqual(win.frame.width, 1)
                XCTAssertLessThanOrEqual(win.frame.width, 800)
                XCTAssertGreaterThanOrEqual(win.frame.height, 1)
                XCTAssertLessThanOrEqual(win.frame.height, 800)
            }
        }
        assertWindowBoundsSafe()

        let tabIDs = model.pluginRegistry.tabPlugins.map(\.id)
        XCTAssertGreaterThanOrEqual(tabIDs.count, 5)

        for cycle in 0..<3 {
            notchController.presentation.hoverChanged(true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            assertWindowBoundsSafe()
            notchController.presentation.hoverChanged(false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            assertWindowBoundsSafe()
            notchController.presentation.hoverChanged(true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            assertWindowBoundsSafe()
            notchController.presentation.expand()

            for (idx, tabID) in tabIDs.enumerated() {
                model.pluginRegistry.selectTab(tabID)
                if (idx + cycle) % 2 == 1 {
                    model.pluginRegistry.isShowingSettings = true
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                assertWindowBoundsSafe()
                if model.pluginRegistry.isShowingSettings {
                    model.pluginRegistry.isShowingSettings = false
                }
            }
            model.pluginRegistry.isShowingSettings = true
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            assertWindowBoundsSafe()
            model.pluginRegistry.isShowingSettings = false
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            assertWindowBoundsSafe()

            notchController.presentation.collapse()
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            assertWindowBoundsSafe()

            menuBarController.show()
            assertWindowBoundsSafe()
            for (idx, tabID) in tabIDs.enumerated() {
                model.pluginRegistry.selectTab(tabID)
                if (idx + cycle) % 2 == 0 {
                    model.pluginRegistry.isShowingSettings.toggle()
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                assertWindowBoundsSafe()
            }
            model.pluginRegistry.isShowingSettings = false
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            assertWindowBoundsSafe()
            menuBarController.hide()
            assertWindowBoundsSafe()
        }

        notchController.presentation.expand()
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        assertWindowBoundsSafe()
        notchController.presentation.collapse()
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        assertWindowBoundsSafe()

        XCTAssertEqual(notchController.transitionCoordinator.phase, .stable(.compact))
        XCTAssertEqual(model.visualRefreshCoordinator.suspensionCount(for: .surfaceTransition), 0)
        XCTAssertEqual(notchController.chromeWindow.frame.midX, expectedCenter, accuracy: 0.001)
        XCTAssertEqual(
            notchController.window.frame,
            NotchIslandWindowPlacement.contentFrame(inside: notchController.chromeWindow.frame)
        )
    }

    func testInteractiveWindowRejectsUnmanagedResizeMutations() throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            throw XCTSkip("No NSScreen available")
        }

        let suiteName = "DeepStabilityFrameLock.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults,
            registersDefaultPlugins: false
        )
        for plugin in NotchMixerAppDelegate.makeBuiltInPlugins(for: model, userDefaults: defaults) {
            model.pluginRegistry.register(plugin)
        }
        defer { model.pluginRegistry.disableAllForTermination() }

        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let notchController = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { $0.frame.midX },
            reduceMotionProvider: { true }
        )
        let menuBarController = MenuBarPanelController(
            model: model,
            reduceMotionProvider: { true }
        )
        defer {
            menuBarController.invalidate()
            notchController.invalidate()
        }

        notchController.show()
        menuBarController.show()

        let managedWindows: [MixerManagedFrameWindow] = [
            notchController.window,
            notchController.chromeWindow,
            menuBarController.panel,
            menuBarController.chromeWindow
        ]
        for managedWindow in managedWindows {
            let expectedFrame = managedWindow.frame
            let beforeCount = managedWindow.rejectedUnmanagedFrameMutationCount

            managedWindow.setFrame(CGRect(x: 689, y: -10572, width: 3662, height: 11741), display: true)
            managedWindow.setFrame(CGRect(x: 689, y: -10572, width: 3662, height: 11741), display: true, animate: true)
            managedWindow.setContentSize(CGSize(width: 4000, height: 12000))
            managedWindow.setFrameOrigin(CGPoint(x: 12, y: 12))
            managedWindow.setFrameTopLeftPoint(CGPoint(x: 12, y: 12))

            XCTAssertEqual(managedWindow.frame, expectedFrame)
            XCTAssertGreaterThanOrEqual(managedWindow.rejectedUnmanagedFrameMutationCount - beforeCount, 5)
        }

        let notchHost = try XCTUnwrap(notchController.window.contentView as? any MixerSurfaceHostingInspectable)
        let menuHost = try XCTUnwrap(menuBarController.panel.contentView as? any MixerSurfaceHostingInspectable)
        for hostView in [notchHost as NSView, menuHost as NSView] {
            XCTAssertEqual(
                hostView.intrinsicContentSize,
                NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
            )
        }
        XCTAssertEqual(notchHost.sizingOptions, [])
        XCTAssertEqual(notchHost.safeAreaRegions, [])
        XCTAssertEqual(notchHost.sceneBridgingOptions, [])
        XCTAssertEqual(menuHost.sizingOptions, [])
        XCTAssertEqual(menuHost.safeAreaRegions, [])
        XCTAssertEqual(menuHost.sceneBridgingOptions, [])
    }

    func testLocalAgentSessionParserSurvivesHostileAndDuplicateFilesystemData() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeepStabilityHostile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fm = FileManager.default
        let claudeProj = root.appendingPathComponent("claude/projects/proj", isDirectory: true)
        let codexDir = root.appendingPathComponent("codex/sessions/2026/09", isDirectory: true)
        let cursorMain = root.appendingPathComponent("cursor/projects/demo/agent-transcripts/shared-id", isDirectory: true)
        let cursorSub = root.appendingPathComponent("cursor/projects/demo/agent-transcripts/parent/subagents", isDirectory: true)
        let geminiChats = root.appendingPathComponent("gemini/tmp/host/chats", isDirectory: true)
        let agyDir = root.appendingPathComponent("antigravity", isDirectory: true)
        let openCodeDir = root.appendingPathComponent("opencode", isDirectory: true)
        let cursorAppSupport = root.appendingPathComponent("cursor-app-support/User/globalStorage", isDirectory: true)
        for dir in [claudeProj, codexDir, cursorMain, cursorSub, geminiChats, agyDir, openCodeDir, cursorAppSupport] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Duplicate Cursor transcripts (.jsonl, subagents/.jsonl, .json)
        let dupPayload = #"{"type":"assistant","timestamp":"2026-09-16T10:00:00Z","model":"claude-sonnet-4","usage":{"input_tokens":120,"output_tokens":30}}"# + "\n"
        try Data(dupPayload.utf8).write(to: cursorMain.appendingPathComponent("shared-id.jsonl"))
        try Data(dupPayload.utf8).write(to: cursorSub.appendingPathComponent("shared-id.jsonl"))
        try Data(#"{"session_id":"shared-id","state":"running","usage":{"input_tokens":5,"output_tokens":2}}"#.utf8)
            .write(to: cursorMain.appendingPathComponent("shared-id.json"))

        // Duplicate Claude & Codex session files with extreme/negative numbers
        let claudeDup = #"{"type":"assistant","sessionId":"claude-dup","timestamp":1e30,"message":{"id":"m1","model":"claude-sonnet-4","usage":{"input_tokens":999999999999999,"output_tokens":-10}}}"# + "\n"
        try Data(claudeDup.utf8).write(to: claudeProj.appendingPathComponent("dup-a.jsonl"))
        try Data(claudeDup.utf8).write(to: claudeProj.appendingPathComponent("dup-b.jsonl"))

        let codexDup = #"{"type":"session_meta","timestamp":-1e30,"payload":{"id":"codex-dup","cwd":"/tmp/demo"}}"# + "\n"
        try Data(codexDup.utf8).write(to: codexDir.appendingPathComponent("rollout-a.jsonl"))
        try Data(codexDup.utf8).write(to: codexDir.appendingPathComponent("rollout-b.jsonl"))

        // Binary garbage, invalid UTF-8, truncated JSON without trailing newline, 0-byte files, corrupt SQLite, broken symlink
        try Data([0xFF, 0xFE, 0x00, 0x80, 0x0A]).write(to: cursorSub.appendingPathComponent("bad-utf8.jsonl"))
        try Data(#"{"type":"assistant","timestamp":"2026-09-16T10:00:00Z""#.utf8)
            .write(to: claudeProj.appendingPathComponent("truncated.jsonl"))
        try Data().write(to: geminiChats.appendingPathComponent("session-empty.json"))
        try Data("not a valid sqlite database\0".utf8).write(to: openCodeDir.appendingPathComponent("opencode.db"))
        try Data("corrupt vscdb".utf8).write(to: cursorAppSupport.appendingPathComponent("state.vscdb"))
        try Data("corrupt summary".utf8).write(to: agyDir.appendingPathComponent("conversation_summaries.db"))
        try? fm.createSymbolicLink(
            at: cursorSub.appendingPathComponent("broken-link.jsonl"),
            withDestinationURL: root.appendingPathComponent("does-not-exist.jsonl")
        )

        let dirs = LocalAgentDirectoryConfig(
            claudeBaseURL: root.appendingPathComponent("claude", isDirectory: true),
            codexBaseURL: root.appendingPathComponent("codex", isDirectory: true),
            cursorBaseURL: root.appendingPathComponent("cursor", isDirectory: true),
            antigravityBaseURL: agyDir,
            antigravityCLIBaseURL: root.appendingPathComponent("agy-cli", isDirectory: true),
            t3ProvidersBaseURL: root.appendingPathComponent("t3", isDirectory: true),
            opencodeDataBaseURL: openCodeDir,
            cursorAppSupportBaseURL: root.appendingPathComponent("cursor-app-support", isDirectory: true),
            geminiBaseURL: root.appendingPathComponent("gemini", isDirectory: true)
        )

        let now = Date(timeIntervalSince1970: 1_789_552_800)
        let result = LocalAgentSessionParser.scanSync(directories: dirs, now: now)

        let ids = result.sessions.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(ids.contains("cursor:shared-id"))
        for session in result.sessions {
            _ = AIQuotaWindow.formatCountdown(to: session.updatedAt, relativeTo: now)
        }
    }

    func testQuotaPlacementAndRegistrySurviveExtremeAndCorruptInputs() throws {
        let now = Date(timeIntervalSince1970: 1_789_552_800)
        _ = AIQuotaWindow.formatCountdown(to: .distantFuture, relativeTo: now)
        _ = AIQuotaWindow.formatCountdown(to: .distantPast, relativeTo: now)
        _ = AIQuotaWindow.formatCountdown(to: Date(timeIntervalSince1970: 1e20), relativeTo: now)
        _ = AIQuotaWindow.formatCountdown(to: Date(timeIntervalSince1970: -1e20), relativeTo: now)

        let extremeWhamJSON = Data(#"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":1e10,"limit_window_seconds":1e30,"reset_at":1e25}}}"#.utf8)
        let wham = CodexQuotaProbe.parseWhamUsage(data: extremeWhamJSON, now: now)
        XCTAssertNotNil(wham)
        _ = AntigravityQuotaProbe.selectFreshestSnapshot(from: wham.map { [$0] } ?? [])
        XCTAssertNil(CodexQuotaProbe.parseWhamUsage(data: Data([0xFF, 0x00, 0x7B]), now: now))

        for (cx, top, size) in [
            (CGFloat.nan, CGFloat.infinity, CGSize(width: CGFloat.infinity, height: -CGFloat.infinity)),
            (-CGFloat.infinity, CGFloat.nan, CGSize(width: -120, height: 0)),
            (500, 900, CGSize(width: 99_999, height: CGFloat.nan))
        ] {
            let chrome = NotchIslandWindowPlacement.frame(notchCenterX: cx, screenTop: top, windowSize: size)
            let content = NotchIslandWindowPlacement.contentFrame(inside: chrome)
            XCTAssertTrue(chrome.origin.x.isFinite && chrome.origin.y.isFinite)
            XCTAssertTrue(chrome.size.width.isFinite && chrome.size.height.isFinite)
            XCTAssertTrue(chrome.size.width >= 1 && chrome.size.height >= 1)
            XCTAssertTrue(content.origin.x.isFinite && content.origin.y.isFinite)
            XCTAssertTrue(content.size.width.isFinite && content.size.height.isFinite)
            XCTAssertTrue(content.size.width >= 0 && content.size.height >= 0)
        }

        let suiteName = "DeepStabilityRegistry.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(["audio-mixer", "audio-mixer", "ai-coding"], forKey: "notchmixer.plugins.order.v1")
        let registry = PluginRegistry(userDefaults: defaults)
        registry.register(StubOrderPlugin(id: "audio-mixer", order: 0))
        registry.register(StubOrderPlugin(id: "ai-coding", order: 1))
        XCTAssertEqual(registry.orderedPlugins.map(\.id), ["audio-mixer", "ai-coding"])

        let catalog = TokenPricingCatalog(customOverrides: [
            "Claude-Sonnet-4": ModelPricing(modelKey: "Claude-Sonnet-4", displayName: "A", inputPerMillionUSD: 3, outputPerMillionUSD: 15),
            " claude-sonnet-4 ": ModelPricing(modelKey: " claude-sonnet-4 ", displayName: "B", inputPerMillionUSD: 4, outputPerMillionUSD: 16)
        ])
        XCTAssertNotNil(catalog.pricing(for: "claude-sonnet-4"))
    }

    func testChromeSilhouetteRapidResizeReentrancy() {
        let notchChrome = NotchIslandChromeNSView()
        let menuChrome = MenuBarPanelChromeNSView()

        for step in 0..<80 {
            let size: CGSize = switch step % 4 {
            case 0: .zero
            case 1: CGSize(width: 220 + CGFloat(step), height: 32 + CGFloat(step * 4))
            case 2: CGSize(width: 220 + CGFloat(step - 1), height: 32 + CGFloat((step - 1) * 4))
            default: CGSize(width: 604 - CGFloat(step * 3), height: 480 - CGFloat(step * 3))
            }
            notchChrome.frame = CGRect(origin: .zero, size: size)
            notchChrome.layout()
            notchChrome.syncForCurrentBounds()

            menuChrome.frame = CGRect(origin: .zero, size: size)
            menuChrome.layout()
            menuChrome.syncForCurrentBounds()

            if size.width > 0, size.height > 0 {
                XCTAssertEqual(notchChrome.renderedPathBounds.width, size.width, accuracy: 0.01)
                XCTAssertEqual(notchChrome.renderedPathBounds.height, size.height, accuracy: 0.01)
                XCTAssertEqual(menuChrome.renderedPathBounds.width, size.width, accuracy: 0.01)
                XCTAssertEqual(menuChrome.renderedPathBounds.height, size.height, accuracy: 0.01)
            }
        }
    }
}

@MainActor
private final class StubOrderPlugin: IslandPlugin {
    let id: String
    let metadata: PluginMetadata

    init(id: String, order: Int) {
        self.id = id
        self.metadata = PluginMetadata(
            name: id,
            symbolName: "slider.horizontal.3",
            summary: id,
            defaultEnabled: true,
            defaultOrder: order
        )
    }

    func onEnable(context _: PluginContext) {}
    func onDisable() {}
}
