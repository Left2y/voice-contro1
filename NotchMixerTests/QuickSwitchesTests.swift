import AppKit
import SwiftUI
import XCTest
@testable import NotchMixer

@MainActor
final class QuickSwitchesTests: XCTestCase {
    // MARK: - KeepAwakeController

    func testKeepAwakeManualAndAgentReferenceCountingAndCleanRelease() {
        let backend = MockPowerAssertionBackend()
        let controller = KeepAwakeController(backend: backend)

        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(controller.activeHoldSourcesCount, 0)
        XCTAssertTrue(backend.activeAssertionIDs.isEmpty)

        // Manual hold activates assertion.
        controller.startManual(duration: .indefinite)
        XCTAssertTrue(controller.isManualActive)
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(controller.activeHoldSourcesCount, 1)
        XCTAssertEqual(backend.activeAssertionIDs.count, 1)

        // Adding AI agent hold preserves wakefulness without leaking duplicate assertions.
        controller.setAgentAutoHold(true)
        XCTAssertTrue(controller.agentAutoHold)
        XCTAssertEqual(controller.activeHoldSourcesCount, 2)
        XCTAssertEqual(backend.activeAssertionIDs.count, 1)

        // Stopping manual hold keeps assertion alive while AI agent hold remains true.
        controller.stopManual()
        XCTAssertFalse(controller.isManualActive)
        XCTAssertTrue(controller.agentAutoHold)
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(controller.activeHoldSourcesCount, 1)
        XCTAssertEqual(backend.activeAssertionIDs.count, 1)
        XCTAssertEqual(backend.releasedAssertionIDs.count, 0)

        // Releasing AI agent hold cleanly releases the underlying assertion.
        controller.setAgentAutoHold(false)
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(controller.activeHoldSourcesCount, 0)
        XCTAssertTrue(backend.activeAssertionIDs.isEmpty)
        XCTAssertEqual(backend.releasedAssertionIDs.count, 1)

        // Reverse order: AI first -> manual added -> AI stops -> manual keeps assertion -> manual stops.
        controller.setAgentAutoHold(true)
        controller.startManual(duration: .minutes30)
        XCTAssertEqual(backend.activeAssertionIDs.count, 1)
        controller.setAgentAutoHold(false)
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(backend.activeAssertionIDs.count, 1)
        controller.stopManual()
        XCTAssertFalse(controller.isActive)
        XCTAssertTrue(backend.activeAssertionIDs.isEmpty)
        XCTAssertEqual(backend.releasedAssertionIDs.count, 2)
    }

    func testKeepAwakeManualTimerExpiresAndRespectsAgentHold() async {
        let backend = MockPowerAssertionBackend()
        let sleepGate = ControlledSleepGate()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

        let controller = KeepAwakeController(
            backend: backend,
            nowProvider: { fixedNow },
            sleepHandler: { duration in
                try await sleepGate.wait(for: duration)
            }
        )

        var observedTransitions: [(Bool, String?)] = []
        controller.onStateChanged = { active, reason in
            observedTransitions.append((active, reason))
        }

        controller.startManual(duration: .minutes30)
        XCTAssertTrue(controller.isManualActive)
        XCTAssertEqual(controller.manualExpiresAt, fixedNow.addingTimeInterval(1_800))
        XCTAssertEqual(controller.remainingLabel(at: fixedNow), "30:00")
        XCTAssertEqual(backend.activeAssertionIDs.count, 1)

        await sleepGate.waitUntilRegistered(count: 1)
        XCTAssertEqual(sleepGate.recordedDurations, [.seconds(1_800)])
        sleepGate.resumeNext()
        await Task.yield()
        await Task.yield()

        XCTAssertFalse(controller.isManualActive)
        XCTAssertNil(controller.manualExpiresAt)
        XCTAssertFalse(controller.isActive)
        XCTAssertTrue(backend.activeAssertionIDs.isEmpty)
        XCTAssertEqual(observedTransitions.last?.0, false)

        // Now verify expiration leaves assertion held if AI agent hold is active.
        controller.setAgentAutoHold(true)
        controller.startManual(duration: .hour1)
        await sleepGate.waitUntilRegistered(count: 2)
        XCTAssertEqual(sleepGate.recordedDurations.last, .seconds(3_600))
        sleepGate.resumeNext()
        await Task.yield()
        await Task.yield()

        XCTAssertFalse(controller.isManualActive)
        XCTAssertTrue(controller.agentAutoHold)
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(backend.activeAssertionIDs.count, 1)

        controller.setAgentAutoHold(false)
        XCTAssertTrue(backend.activeAssertionIDs.isEmpty)
    }

    func testKeepAwakeAssertionTypeSwitchAndDeinitRelease() {
        let backend = MockPowerAssertionBackend()
        do {
            let controller = KeepAwakeController(
                backend: backend,
                assertionType: .preventDisplaySleep
            )
            controller.startManual(duration: .indefinite)
            XCTAssertEqual(backend.createdAssertions.last?.type, .preventDisplaySleep)
            XCTAssertEqual(backend.activeAssertionIDs.count, 1)

            controller.setAssertionType(.preventSystemSleep)
            XCTAssertEqual(backend.createdAssertions.last?.type, .preventSystemSleep)
            XCTAssertEqual(backend.activeAssertionIDs.count, 1)
            XCTAssertEqual(backend.releasedAssertionIDs.count, 1)
        }

        // Controller deallocation must release any remaining assertion cleanly.
        XCTAssertTrue(backend.activeAssertionIDs.isEmpty)
        XCTAssertEqual(backend.releasedAssertionIDs.count, 2)
    }

    func testKeepAwakeBackendFailureRollsBackActiveFlags() {
        let backend = MockPowerAssertionBackend()
        backend.shouldFailCreate = true
        let controller = KeepAwakeController(backend: backend)

        controller.startManual(duration: .minutes30)

        XCTAssertFalse(controller.isManualActive)
        XCTAssertFalse(controller.isActive)
        XCTAssertNil(controller.manualExpiresAt)
        XCTAssertNotNil(controller.lastError)
        XCTAssertTrue(backend.activeAssertionIDs.isEmpty)
    }

    // MARK: - MicrophoneMuteController

    func testMicrophoneMuteHardwareStateRoundTrip() async {
        let backend = MockMicrophoneMuteBackend(
            device: InputDeviceDescriptor(
                id: 42,
                uid: "mic-usb-1",
                name: "Studio Mic",
                supportsHardwareMute: true,
                supportsScalarVolume: true
            ),
            initialMute: false,
            initialScalarVolume: 0.8
        )
        let controller = MicrophoneMuteController(backend: backend)
        var muteEvents: [Bool] = []
        controller.onMuteStateChanged = { muteEvents.append($0) }

        controller.start()
        XCTAssertTrue(controller.isAvailable)
        XCTAssertFalse(controller.isMuted)
        XCTAssertFalse(controller.usesVolumeFallback)
        XCTAssertEqual(controller.deviceName, "Studio Mic")
        XCTAssertTrue(backend.isObserving)

        controller.toggleMute()
        XCTAssertTrue(controller.isMuted)
        XCTAssertTrue(backend.currentMute)
        XCTAssertEqual(backend.writeMuteHistory, [true])

        controller.toggleMute()
        XCTAssertFalse(controller.isMuted)
        XCTAssertFalse(backend.currentMute)
        XCTAssertEqual(backend.writeMuteHistory, [true, false])
        XCTAssertEqual(muteEvents, [true, false])

        // Simulate external mute change via HAL listener callback.
        backend.currentMute = true
        backend.triggerChange()
        for _ in 0..<50 where !controller.isMuted {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(controller.isMuted)

        controller.stop()
        XCTAssertFalse(backend.isObserving)
    }

    func testMicrophoneMuteScalarVolumeFallbackRestoresOriginalGain() {
        let backend = MockMicrophoneMuteBackend(
            device: InputDeviceDescriptor(
                id: 77,
                uid: "mic-fallback-1",
                name: "Line In",
                supportsHardwareMute: false,
                supportsScalarVolume: true
            ),
            initialMute: false,
            initialScalarVolume: 0.72
        )
        let controller = MicrophoneMuteController(backend: backend)

        controller.refresh()
        XCTAssertTrue(controller.isAvailable)
        XCTAssertTrue(controller.usesVolumeFallback)
        XCTAssertFalse(controller.isMuted)

        controller.toggleMute()
        XCTAssertTrue(controller.isMuted)
        XCTAssertEqual(backend.currentScalarVolume, 0.0, accuracy: 0.001)

        controller.toggleMute()
        XCTAssertFalse(controller.isMuted)
        XCTAssertEqual(backend.currentScalarVolume, 0.72, accuracy: 0.001)
    }

    func testMicrophoneMuteScalarFallbackDefaultsToFullVolumeWhenInitiallyZero() {
        let backend = MockMicrophoneMuteBackend(
            device: InputDeviceDescriptor(
                id: 78,
                uid: "mic-fallback-zero",
                name: "Zero Mic",
                supportsHardwareMute: false,
                supportsScalarVolume: true
            ),
            initialMute: false,
            initialScalarVolume: 0.0
        )
        let controller = MicrophoneMuteController(backend: backend)

        controller.refresh()
        XCTAssertTrue(controller.isMuted)

        controller.toggleMute()
        XCTAssertFalse(controller.isMuted)
        XCTAssertEqual(backend.currentScalarVolume, 1.0, accuracy: 0.001)
    }

    func testMicrophoneMuteMissingDeviceFailsGracefully() {
        let backend = MockMicrophoneMuteBackend(device: nil)
        let controller = MicrophoneMuteController(backend: backend)

        controller.refresh()
        XCTAssertFalse(controller.isAvailable)
        XCTAssertFalse(controller.isMuted)

        controller.toggleMute()
        XCTAssertFalse(controller.isAvailable)
        XCTAssertNotNil(controller.lastError)
    }

    // MARK: - Shortcuts & SystemToggleService

    func testShortcutListParsingHandlesBlankLinesDuplicatesAndUnicode() {
        let raw = """

          Morning Focus  \r
        Build & Deploy
        Morning Focus

          夜间清理模式
        \t
        """

        let parsed = ShortcutListParser.parse(raw)

        XCTAssertEqual(parsed, ["Morning Focus", "Build & Deploy", "夜间清理模式"])
    }

    func testSystemToggleServiceShortcutsListAndRunPass10SecondTimeout() async throws {
        let runner = MockCommandRunner()
        runner.nextOutput = CommandOutput(
            exitCode: 0,
            stdout: "Focus\nCoffee Break\n",
            stderr: ""
        )
        let service = SystemToggleService(
            commandRunner: runner,
            preferences: MockSystemPreferencesBackend()
        )

        let shortcuts = try await service.listShortcuts()
        XCTAssertEqual(shortcuts, ["Focus", "Coffee Break"])
        XCTAssertEqual(runner.invocations.last?.executablePath, "/usr/bin/shortcuts")
        XCTAssertEqual(runner.invocations.last?.arguments, ["list"])
        XCTAssertEqual(runner.invocations.last?.timeout, 10)

        runner.nextOutput = CommandOutput(exitCode: 0, stdout: "", stderr: "")
        try await service.runShortcut(named: "  Coffee Break ")
        XCTAssertEqual(runner.invocations.last?.executablePath, "/usr/bin/shortcuts")
        XCTAssertEqual(runner.invocations.last?.arguments, ["run", "Coffee Break"])
        XCTAssertEqual(runner.invocations.last?.timeout, 10)
    }

    func testSubprocessCommandRunnerTimeoutTerminatesSlowProcess() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/bin/sleep") else {
            throw XCTSkip("/bin/sleep is unavailable")
        }
        let runner = SubprocessCommandRunner()

        do {
            _ = try await runner.run(
                executablePath: "/bin/sleep",
                arguments: ["5"],
                timeout: 0.12
            )
            XCTFail("Expected CommandExecutionError.timedOut")
        } catch let error as CommandExecutionError {
            guard case .timedOut = error else {
                XCTFail("Unexpected CommandExecutionError: \(error)")
                return
            }
        }
    }

    func testSystemToggleServiceDesktopHiddenFilesDarkModeAndLowPower() async throws {
        let runner = MockCommandRunner()
        let prefs = MockSystemPreferencesBackend()
        prefs.finderRunning = true
        prefs.darkMode = false
        prefs.lowPower = true

        let service = SystemToggleService(commandRunner: runner, preferences: prefs)

        XCTAssertTrue(service.isDesktopIconsVisible())
        try await service.setDesktopIconsVisible(false)
        XCTAssertFalse(service.isDesktopIconsVisible())
        XCTAssertEqual(runner.invocations.last?.executablePath, "/usr/bin/killall")
        XCTAssertEqual(runner.invocations.last?.arguments, ["Finder"])

        XCTAssertFalse(service.isFinderHiddenFilesVisible())
        try await service.setFinderHiddenFilesVisible(true)
        XCTAssertTrue(service.isFinderHiddenFilesVisible())

        XCTAssertTrue(service.isLowPowerModeEnabled())
        prefs.openResults = [false, true]
        XCTAssertTrue(service.openBatterySettings())
        XCTAssertEqual(prefs.openedURLs.count, 2)

        runner.nextOutput = CommandOutput(
            exitCode: 1,
            stdout: "",
            stderr: "execution error: Not authorized to send Apple events to System Events. (-1743)"
        )
        do {
            try await service.setDarkModeEnabled(true)
            XCTFail("Expected appearanceAuthorizationRequired")
        } catch let error as SystemToggleError {
            XCTAssertEqual(error, .appearanceAuthorizationRequired)
        }
    }

    func testSystemDefaultsBoolParserVariants() {
        XCTAssertEqual(SystemDefaultsBoolParser.parse(true), true)
        XCTAssertEqual(SystemDefaultsBoolParser.parse(false), false)
        XCTAssertEqual(SystemDefaultsBoolParser.parse(NSNumber(value: 1)), true)
        XCTAssertEqual(SystemDefaultsBoolParser.parse("YES"), true)
        XCTAssertEqual(SystemDefaultsBoolParser.parse("0"), false)
        XCTAssertEqual(SystemDefaultsBoolParser.parse("False"), false)
        XCTAssertNil(SystemDefaultsBoolParser.parse("maybe"))
        XCTAssertNil(SystemDefaultsBoolParser.parse(nil))
    }

    // MARK: - ScreenCleanOverlayController

    func testScreenCleanOverlayCountdownAutoDismissesAtZero() {
        let presenter = MockScreenCleanPresenter()
        let controller = ScreenCleanOverlayController(
            durationSeconds: 30,
            presenter: presenter,
            sleepHandler: { _ in
                try await Task.sleep(for: .seconds(60))
            }
        )

        controller.start()
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(controller.remainingSeconds, 30)
        XCTAssertEqual(presenter.presentCount, 1)
        XCTAssertTrue(controller.isCountdownRunning)

        for expected in stride(from: 29, through: 1, by: -1) {
            controller.tick()
            XCTAssertTrue(controller.isActive)
            XCTAssertEqual(controller.remainingSeconds, expected)
            XCTAssertEqual(controller.state.remainingSeconds, expected)
        }

        controller.tick()
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(controller.remainingSeconds, 0)
        XCTAssertEqual(presenter.dismissCount, 1)
        XCTAssertFalse(controller.isCountdownRunning)
    }

    // MARK: - QuickSwitchesStore Persistence & AI KeepAwake Wiring

    func testSwitchVisibilityAndPinnedShortcutsPersistInUserDefaults() throws {
        let suiteName = "QuickSwitchesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefStore = UserDefaultsQuickSwitchesPreferencesStore(defaults: defaults, key: "prefs")
        let store1 = QuickSwitchesStore(
            keepAwake: KeepAwakeController(backend: MockPowerAssertionBackend()),
            microphoneMute: MicrophoneMuteController(backend: MockMicrophoneMuteBackend()),
            systemToggles: SystemToggleService(
                commandRunner: MockCommandRunner(),
                preferences: MockSystemPreferencesBackend()
            ),
            screenClean: ScreenCleanOverlayController(presenter: MockScreenCleanPresenter()),
            preferencesStore: prefStore
        )

        XCTAssertEqual(store1.visibleSwitches, QuickSwitchID.allCases)
        store1.setSwitch(.desktopIcons, visible: false)
        store1.setSwitch(.hiddenFiles, visible: false)
        store1.setAutoKeepAwakeOnAI(false)
        store1.selectKeepAwakeDuration(.minutes30)
        store1.pinShortcut("Focus")
        store1.pinShortcut("Deploy")
        store1.pinShortcut("Clean")
        store1.pinShortcut("Fourth Ignored")
        store1.movePinnedShortcut("Clean", offset: -1)
        store1.onDisable()

        let store2 = QuickSwitchesStore(
            keepAwake: KeepAwakeController(backend: MockPowerAssertionBackend()),
            microphoneMute: MicrophoneMuteController(backend: MockMicrophoneMuteBackend()),
            systemToggles: SystemToggleService(
                commandRunner: MockCommandRunner(),
                preferences: MockSystemPreferencesBackend()
            ),
            screenClean: ScreenCleanOverlayController(presenter: MockScreenCleanPresenter()),
            preferencesStore: prefStore
        )

        XCTAssertFalse(store2.isSwitchVisible(.desktopIcons))
        XCTAssertFalse(store2.isSwitchVisible(.hiddenFiles))
        XCTAssertEqual(store2.visibleSwitches.count, QuickSwitchID.allCases.count - 2)
        XCTAssertFalse(store2.autoKeepAwakeOnAI)
        XCTAssertEqual(store2.keepAwake.manualDuration, .minutes30)
        XCTAssertEqual(store2.pinnedShortcuts, ["Focus", "Clean", "Deploy"])

        store2.resetVisibleSwitchesToDefault()
        XCTAssertEqual(store2.visibleSwitches, QuickSwitchID.allCases)
        store2.onDisable()
    }

    func testCorruptedPreferencesFailSafeToDefaults() throws {
        let suiteName = "QuickSwitchesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data("not-valid-json".utf8), forKey: "prefs")
        let prefStore = UserDefaultsQuickSwitchesPreferencesStore(defaults: defaults, key: "prefs")

        XCTAssertEqual(prefStore.load(), .default)
    }

    func testAISessionCountDrivesKeepAwakeAndZeroTimersWhenDisabled() throws {
        let suiteName = "QuickSwitchesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let assertionBackend = MockPowerAssertionBackend()
        let store = QuickSwitchesStore(
            keepAwake: KeepAwakeController(backend: assertionBackend),
            microphoneMute: MicrophoneMuteController(backend: MockMicrophoneMuteBackend()),
            systemToggles: SystemToggleService(
                commandRunner: MockCommandRunner(),
                preferences: MockSystemPreferencesBackend()
            ),
            screenClean: ScreenCleanOverlayController(presenter: MockScreenCleanPresenter()),
            preferencesStore: UserDefaultsQuickSwitchesPreferencesStore(defaults: defaults, key: "prefs")
        )

        XCTAssertEqual(QuickSwitchesStore.timerRunLoopMode, .default)
        XCTAssertNotEqual(QuickSwitchesStore.timerRunLoopMode, .common)

        store.onEnable()
        store.onAIActiveSessionCountChanged(2)
        XCTAssertTrue(store.keepAwake.agentAutoHold)
        XCTAssertTrue(store.keepAwake.isActive)
        XCTAssertEqual(assertionBackend.activeAssertionIDs.count, 1)

        // Toggling AI Keep Awake off releases agent hold immediately even with active sessions.
        store.setAutoKeepAwakeOnAI(false)
        XCTAssertFalse(store.keepAwake.agentAutoHold)
        XCTAssertFalse(store.keepAwake.isActive)
        XCTAssertTrue(assertionBackend.activeAssertionIDs.isEmpty)

        // Re-enabling while sessions remain active re-acquires hold.
        store.setAutoKeepAwakeOnAI(true)
        XCTAssertTrue(store.keepAwake.agentAutoHold)
        XCTAssertEqual(assertionBackend.activeAssertionIDs.count, 1)

        // Timed manual hold runs countdown timer only while visible, selected, and unsuspended.
        store.selectKeepAwakeDuration(.minutes30)
        store.setSurfaceVisibility(isVisible: true, isSelectedTab: true)
        XCTAssertTrue(store.isCountdownDisplayTimerRunning)

        store.setInteractionSuspended(true)
        XCTAssertFalse(store.isCountdownDisplayTimerRunning)

        store.setInteractionSuspended(false)
        XCTAssertTrue(store.isCountdownDisplayTimerRunning)

        store.setSurfaceVisibility(isVisible: false, isSelectedTab: true)
        XCTAssertFalse(store.isCountdownDisplayTimerRunning)

        store.onAIActiveSessionCountChanged(0)
        XCTAssertFalse(store.keepAwake.agentAutoHold)
        XCTAssertTrue(store.keepAwake.isManualActive)

        store.onDisable()
        XCTAssertFalse(store.isCountdownDisplayTimerRunning)
        XCTAssertFalse(store.keepAwake.isActive)
        XCTAssertTrue(assertionBackend.activeAssertionIDs.isEmpty)
    }

    func testTabAndSettingsViewsLayoutAt468Width() throws {
        let suiteName = "QuickSwitchesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = QuickSwitchesStore(
            keepAwake: KeepAwakeController(backend: MockPowerAssertionBackend()),
            microphoneMute: MicrophoneMuteController(backend: MockMicrophoneMuteBackend()),
            systemToggles: SystemToggleService(
                commandRunner: MockCommandRunner(),
                preferences: MockSystemPreferencesBackend()
            ),
            screenClean: ScreenCleanOverlayController(presenter: MockScreenCleanPresenter()),
            preferencesStore: UserDefaultsQuickSwitchesPreferencesStore(defaults: defaults, key: "prefs")
        )
        store.pinShortcut("Morning Routine")

        let tabHost = NSHostingView(
            rootView: QuickSwitchesTabView(store: store)
                .environment(\.colorScheme, .dark)
        )
        tabHost.frame = NSRect(x: 0, y: 0, width: QuickSwitchesStore.preferredPanelWidth, height: store.preferredPanelHeight())
        tabHost.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(tabHost.fittingSize.height, 0)

        let settingsHost = NSHostingView(
            rootView: QuickSwitchesSettingsView(store: store)
                .environment(\.colorScheme, .dark)
        )
        settingsHost.frame = NSRect(x: 0, y: 0, width: QuickSwitchesStore.preferredPanelWidth, height: 420)
        settingsHost.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(settingsHost.fittingSize.height, 0)

        store.onDisable()
    }

    // MARK: - Trackpad EDC Ratchet

    func testTrackpadRatchetEngineDetentCadenceDirectionReversalCooldownAndMouseFiltering() {
        var engine = TrackpadRatchetEngine()
        var t: TimeInterval = 100.0
        func nextSample(
            dx: Double = 0,
            dy: Double = 0,
            precise: Bool = true,
            began: Bool = false,
            touchActive: Bool = true,
            ended: Bool = false,
            momentumActive: Bool = false,
            momentumEnded: Bool = false,
            dt: TimeInterval = 0.05
        ) -> TrackpadScrollSample {
            t += dt
            return TrackpadScrollSample(
                deltaX: dx,
                deltaY: dy,
                hasPreciseDeltas: precise,
                isTouchPhaseBegan: began,
                isTouchPhaseActive: touchActive,
                isTouchPhaseEnded: ended,
                isMomentumActive: momentumActive,
                isMomentumEnded: momentumEnded,
                timestamp: t,
                isLocalToApp: false
            )
        }

        // Standard: step=22, primary=.alignment, every 4th tooth=.levelChange.
        XCTAssertNil(engine.process(nextSample(dy: 10, began: true), profile: .standard, includeMomentumGlide: true))
        XCTAssertNil(engine.process(nextSample(dy: 10), profile: .standard, includeMomentumGlide: true))
        XCTAssertEqual(
            engine.process(nextSample(dy: 4), profile: .standard, includeMomentumGlide: true),
            .alignment
        ) // total=24 -> tooth 1, remainder=2
        XCTAssertEqual(
            engine.process(nextSample(dy: 20), profile: .standard, includeMomentumGlide: true),
            .alignment
        ) // total=22 -> tooth 2
        XCTAssertEqual(
            engine.process(nextSample(dy: 22), profile: .standard, includeMomentumGlide: true),
            .alignment
        ) // tooth 3
        XCTAssertEqual(
            engine.process(nextSample(dy: 22), profile: .standard, includeMomentumGlide: true),
            .levelChange
        ) // tooth 4 accent

        // Rapid flick below minTickInterval (0.030s) is gated cleanly by cooldown.
        XCTAssertNil(
            engine.process(nextSample(dy: 25, dt: 0.010), profile: .standard, includeMomentumGlide: true)
        )

        // Non-precise mouse wheel deltas are ignored completely.
        XCTAssertNil(
            engine.process(nextSample(dy: 40, precise: false), profile: .standard, includeMomentumGlide: true)
        )

        // Direction reversal resets prior directional accumulation (does not sum 15 + 8).
        XCTAssertNil(engine.process(nextSample(dy: 15), profile: .standard, includeMomentumGlide: true))
        XCTAssertNil(engine.process(nextSample(dy: -8), profile: .standard, includeMomentumGlide: true))
        XCTAssertEqual(
            engine.process(nextSample(dy: -15), profile: .standard, includeMomentumGlide: true),
            .alignment
        )

        // Horizontal scroll works with .fine profile (step=14, .generic -> 6th .alignment).
        engine.reset()
        for tooth in 1...6 {
            let expected: TrackpadHapticPattern = (tooth == 6) ? .alignment : .generic
            XCTAssertEqual(
                engine.process(nextSample(dx: -14), profile: .fine, includeMomentumGlide: true),
                expected
            )
        }

        // Heavy mechanical profile triggers .levelChange per 36pt tooth.
        engine.reset()
        XCTAssertNil(engine.process(nextSample(dy: 30), profile: .heavy, includeMomentumGlide: true))
        XCTAssertEqual(
            engine.process(nextSample(dy: 8), profile: .heavy, includeMomentumGlide: true),
            .levelChange
        )

        // Momentum glide honors includeMomentumGlide flag and stretched step (22 * 1.35 = 29.7).
        engine.reset()
        XCTAssertNil(
            engine.process(
                nextSample(dy: 35, touchActive: false, momentumActive: true),
                profile: .standard,
                includeMomentumGlide: false
            )
        )
        XCTAssertNil(
            engine.process(
                nextSample(dy: 23, touchActive: false, momentumActive: true),
                profile: .standard,
                includeMomentumGlide: true
            )
        )
        XCTAssertEqual(
            engine.process(
                nextSample(dy: 8, touchActive: false, momentumActive: true),
                profile: .standard,
                includeMomentumGlide: true
            ),
            .alignment
        )
    }

    func testTrackpadRatchetControllerLifecycleScopeAndLocalSuspension() {
        let performer = MockTrackpadHapticPerformer()
        let monitor = MockTrackpadScrollMonitor()
        let controller = TrackpadRatchetController(
            enabled: true,
            profile: .standard,
            scope: .global,
            includeMomentumGlide: true,
            hapticPerformer: performer,
            monitor: monitor
        )

        // Inactive host keeps zero monitors installed.
        XCTAssertFalse(monitor.isMonitoring)
        XCTAssertTrue(monitor.startScopes.isEmpty)

        // Host becomes active -> installs global monitor.
        controller.setHostActive(true)
        XCTAssertTrue(monitor.isMonitoring)
        XCTAssertEqual(monitor.startScopes, [.global])

        monitor.emit(
            TrackpadScrollSample(
                deltaX: 0,
                deltaY: 24,
                hasPreciseDeltas: true,
                timestamp: 1.0,
                isLocalToApp: false
            )
        )
        XCTAssertEqual(performer.performedPatterns, [.alignment])

        // Local suspension suppresses ticks inside our own panel (e.g., slider drag) while global ticks still work.
        controller.setLocalInteractionSuspended(true)
        monitor.emit(
            TrackpadScrollSample(
                deltaX: 0,
                deltaY: 24,
                hasPreciseDeltas: true,
                timestamp: 1.1,
                isLocalToApp: true
            )
        )
        XCTAssertEqual(performer.performedPatterns.count, 1)

        monitor.emit(
            TrackpadScrollSample(
                deltaX: 0,
                deltaY: 24,
                hasPreciseDeltas: true,
                timestamp: 1.2,
                isLocalToApp: false
            )
        )
        XCTAssertEqual(performer.performedPatterns.count, 2)

        controller.setLocalInteractionSuspended(false)
        monitor.emit(
            TrackpadScrollSample(
                deltaX: 0,
                deltaY: 24,
                hasPreciseDeltas: true,
                timestamp: 1.3,
                isLocalToApp: true
            )
        )
        XCTAssertEqual(performer.performedPatterns.count, 3)

        // Switching scope restarts the monitor cleanly with the new scope.
        controller.setScope(.appOnly)
        XCTAssertTrue(monitor.isMonitoring)
        XCTAssertEqual(monitor.startScopes, [.global, .appOnly])

        // Disabling removes monitors cleanly; re-enabling with feedback restores monitoring and performs detent.
        controller.setEnabled(false)
        XCTAssertFalse(monitor.isMonitoring)
        controller.setEnabled(true, playFeedback: true)
        XCTAssertTrue(monitor.isMonitoring)
        XCTAssertEqual(performer.performedPatterns.count, 4)

        controller.stop()
        XCTAssertFalse(monitor.isMonitoring)
        XCTAssertFalse(controller.isHostActive)
    }

    func testQuickSwitchesPreferencesMigratesLegacyV1AndPersistsTrackpadRatchetSettings() throws {
        let suiteName = "QuickSwitchesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyV1JSON = """
        {
          "visibleSwitches": ["keepAwake", "darkMode", "screenClean"],
          "pinnedShortcuts": ["Focus"],
          "autoKeepAwakeOnAI": false,
          "keepAwakeDuration": "minutes30",
          "keepAwakeAssertionType": "preventSystemSleep"
        }
        """
        defaults.set(Data(legacyV1JSON.utf8), forKey: "prefs")
        let prefStore = UserDefaultsQuickSwitchesPreferencesStore(defaults: defaults, key: "prefs")
        let migrated = prefStore.load()

        XCTAssertEqual(migrated.preferencesVersion, QuickSwitchesPreferences.currentSchemaVersion)
        XCTAssertEqual(migrated.visibleSwitches, [.keepAwake, .darkMode, .screenClean, .trackpadRatchet])
        XCTAssertTrue(migrated.trackpadRatchetEnabled)
        XCTAssertEqual(migrated.trackpadRatchetProfile, .standard)
        XCTAssertEqual(migrated.trackpadRatchetScope, .global)
        XCTAssertTrue(migrated.trackpadRatchetMomentumGlide)

        let store1 = QuickSwitchesStore(
            keepAwake: KeepAwakeController(backend: MockPowerAssertionBackend()),
            microphoneMute: MicrophoneMuteController(backend: MockMicrophoneMuteBackend()),
            systemToggles: SystemToggleService(
                commandRunner: MockCommandRunner(),
                preferences: MockSystemPreferencesBackend()
            ),
            screenClean: ScreenCleanOverlayController(presenter: MockScreenCleanPresenter()),
            trackpadRatchet: TrackpadRatchetController(
                hapticPerformer: MockTrackpadHapticPerformer(),
                monitor: MockTrackpadScrollMonitor()
            ),
            preferencesStore: prefStore
        )
        store1.setSwitch(.trackpadRatchet, visible: false)
        store1.selectTrackpadRatchetProfile(.heavy)
        store1.selectTrackpadRatchetScope(.appOnly)
        store1.setTrackpadRatchetMomentumGlide(false)
        store1.setTrackpadRatchetEnabled(false)
        store1.onDisable()

        let store2 = QuickSwitchesStore(
            keepAwake: KeepAwakeController(backend: MockPowerAssertionBackend()),
            microphoneMute: MicrophoneMuteController(backend: MockMicrophoneMuteBackend()),
            systemToggles: SystemToggleService(
                commandRunner: MockCommandRunner(),
                preferences: MockSystemPreferencesBackend()
            ),
            screenClean: ScreenCleanOverlayController(presenter: MockScreenCleanPresenter()),
            trackpadRatchet: TrackpadRatchetController(
                hapticPerformer: MockTrackpadHapticPerformer(),
                monitor: MockTrackpadScrollMonitor()
            ),
            preferencesStore: prefStore
        )
        XCTAssertFalse(store2.isSwitchVisible(.trackpadRatchet))
        XCTAssertFalse(store2.trackpadRatchet.isEnabled)
        XCTAssertEqual(store2.trackpadRatchet.profile, .heavy)
        XCTAssertEqual(store2.trackpadRatchet.scope, .appOnly)
        XCTAssertFalse(store2.trackpadRatchet.includeMomentumGlide)
        store2.onDisable()
    }

    func testSubprocessCommandRunnerTaskCancellationAbortsImmediately() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/bin/sleep") else {
            throw XCTSkip("/bin/sleep is unavailable")
        }
        let runner = SubprocessCommandRunner()
        let started = ContinuousClock.now
        let task = Task {
            try await runner.run(executablePath: "/bin/sleep", arguments: ["5"], timeout: 5)
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError after task.cancel()")
        } catch is CancellationError {
            XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
        }
    }

    func testMicrophoneMuteControllerPersistsPreMuteVolumeAcrossReinit() throws {
        let suiteName = "QuickSwitchesTests.MicPersist.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let desc = InputDeviceDescriptor(
            id: 88,
            uid: "mic-persist-88",
            name: "Persist USB Mic",
            supportsHardwareMute: false,
            supportsScalarVolume: true
        )
        let backend1 = MockMicrophoneMuteBackend(device: desc, initialMute: false, initialScalarVolume: 0.72)
        let c1 = MicrophoneMuteController(backend: backend1, defaults: defaults)
        c1.refresh()
        XCTAssertFalse(c1.isMuted)

        c1.toggleMute()
        XCTAssertTrue(c1.isMuted)
        XCTAssertEqual(backend1.currentScalarVolume, 0.0, accuracy: 0.001)

        // Simulate app relaunch while device volume is still at 0.
        let backend2 = MockMicrophoneMuteBackend(device: desc, initialMute: false, initialScalarVolume: 0.0)
        let c2 = MicrophoneMuteController(backend: backend2, defaults: defaults)
        c2.refresh()
        XCTAssertTrue(c2.isMuted)

        c2.toggleMute()
        XCTAssertFalse(c2.isMuted)
        XCTAssertEqual(backend2.currentScalarVolume, 0.72, accuracy: 0.001)
    }

    func testLiveSystemToggleServiceRefreshesOffMainActorAndDefersTabSettle() async throws {
        let suiteName = "QuickSwitchesTests.OffMain.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let spyPrefs = SpyOffMainSystemPreferencesBackend()
        spyPrefs.setDarkMode(true)
        let store = QuickSwitchesStore(
            keepAwake: KeepAwakeController(backend: MockPowerAssertionBackend()),
            microphoneMute: MicrophoneMuteController(backend: MockMicrophoneMuteBackend(), defaults: defaults),
            systemToggles: SystemToggleService(commandRunner: MockCommandRunner(), preferences: spyPrefs),
            screenClean: ScreenCleanOverlayController(presenter: MockScreenCleanPresenter()),
            trackpadRatchet: TrackpadRatchetController(hapticPerformer: MockTrackpadHapticPerformer(), monitor: MockTrackpadScrollMonitor()),
            preferencesStore: UserDefaultsQuickSwitchesPreferencesStore(defaults: defaults, key: "prefs"),
            transitionSettleDelay: .milliseconds(80)
        )
        defer { store.onDisable() }

        store.onEnable()
        XCTAssertEqual(spyPrefs.mainThreadReads, 0)
        XCTAssertEqual(spyPrefs.totalReads, 0, "onEnable with live backends must not synchronously block @MainActor")

        for _ in 0..<40 where spyPrefs.totalReads < 4 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThanOrEqual(spyPrefs.totalReads, 4)
        XCTAssertEqual(spyPrefs.mainThreadReads, 0)
        XCTAssertTrue(store.isDarkModeEnabled)

        // Fresh tab switch reuses recent observer-backed state without blocking @MainActor.
        let readsBeforeSwitch = spyPrefs.totalReads
        store.setSurfaceVisibility(isVisible: true, isSelectedTab: true)
        XCTAssertEqual(spyPrefs.totalReads, readsBeforeSwitch)

        spyPrefs.setDarkMode(false)
        store.scheduleSystemStatesRefresh(afterSettle: false, includeMicrophone: true)
        for _ in 0..<40 where store.isDarkModeEnabled {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(store.isDarkModeEnabled)
        XCTAssertEqual(spyPrefs.mainThreadReads, 0)
    }
}

private final class SpyOffMainSystemPreferencesBackend: SystemPreferencesBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    private var mainReads = 0
    private var darkMode = false
    private var lowPower = false

    var totalReads: Int { lock.withLock { total } }
    var mainThreadReads: Int { lock.withLock { mainReads } }

    func setDarkMode(_ value: Bool) {
        lock.withLock { darkMode = value }
    }

    private func recordRead() {
        let isMain = Thread.isMainThread
        lock.withLock {
            total += 1
            if isMain { mainReads += 1 }
        }
    }

    func readBool(domain _: String, key _: String, defaultValue: Bool) -> Bool {
        recordRead()
        return defaultValue
    }

    func writeBool(domain _: String, key _: String, value _: Bool) {}

    func isDarkModeEnabled() -> Bool {
        recordRead()
        return lock.withLock { darkMode }
    }

    func isLowPowerModeEnabled() -> Bool {
        recordRead()
        return lock.withLock { lowPower }
    }

    @MainActor func isFinderRunning() -> Bool { false }
    @MainActor func openURL(_ url: URL) -> Bool { false }
}

// MARK: - Test Doubles

private final class MockPowerAssertionBackend: PowerAssertionBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var nextID: UInt32 = 100
    var shouldFailCreate = false
    private(set) var createdAssertions: [(id: UInt32, type: KeepAwakeAssertionType, reason: String)] = []
    private(set) var releasedAssertionIDs: [UInt32] = []
    private(set) var activeAssertionIDs: Set<UInt32> = []

    func createAssertion(type: KeepAwakeAssertionType, reason: String) throws -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        if shouldFailCreate {
            throw KeepAwakeError.assertionCreationFailed(status: -536_870_212)
        }
        nextID += 1
        let id = nextID
        createdAssertions.append((id, type, reason))
        activeAssertionIDs.insert(id)
        return id
    }

    func releaseAssertion(id: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        releasedAssertionIDs.append(id)
        activeAssertionIDs.remove(id)
    }
}

private final class ControlledSleepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, any Error>] = []
    private(set) var recordedDurations: [Duration] = []

    func wait(for duration: Duration) async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            recordedDurations.append(duration)
            continuations.append(continuation)
            lock.unlock()
        }
    }

    @MainActor
    func waitUntilRegistered(count: Int) async {
        for _ in 0..<50 {
            let current: Int = lock.withLock { recordedDurations.count }
            if current >= count { return }
            await Task.yield()
        }
    }

    func resumeNext() {
        let continuation: CheckedContinuation<Void, any Error>? = lock.withLock {
            guard !continuations.isEmpty else { return nil }
            return continuations.removeFirst()
        }
        continuation?.resume()
    }
}

private final class MockMicrophoneMuteBackend: MicrophoneMuteBackend, @unchecked Sendable {
    private let lock = NSLock()
    var device: InputDeviceDescriptor?
    var currentMute: Bool
    var currentScalarVolume: Float
    var writeMuteHistory: [Bool] = []
    private var changeHandler: (@Sendable () -> Void)?
    private(set) var isObserving = false

    init(
        device: InputDeviceDescriptor? = nil,
        initialMute: Bool = false,
        initialScalarVolume: Float = 1.0
    ) {
        self.device = device
        self.currentMute = initialMute
        self.currentScalarVolume = initialScalarVolume
    }

    func defaultInputDevice() -> InputDeviceDescriptor? {
        lock.withLock { device }
    }

    func readMute(deviceID _: UInt32) throws -> Bool {
        lock.withLock { currentMute }
    }

    func writeMute(_ muted: Bool, deviceID _: UInt32) throws {
        lock.withLock {
            currentMute = muted
            writeMuteHistory.append(muted)
        }
    }

    func readScalarVolume(deviceID _: UInt32) throws -> Float {
        lock.withLock { currentScalarVolume }
    }

    func writeScalarVolume(_ volume: Float, deviceID _: UInt32) throws {
        lock.withLock {
            currentScalarVolume = volume
        }
    }

    func startObserving(onChange: @escaping @Sendable () -> Void) {
        lock.withLock {
            isObserving = true
            changeHandler = onChange
        }
    }

    func stopObserving() {
        lock.withLock {
            isObserving = false
            changeHandler = nil
        }
    }

    func triggerChange() {
        let handler = lock.withLock { changeHandler }
        handler?()
    }
}

private final class MockCommandRunner: CommandRunning, @unchecked Sendable {
    struct Invocation: Equatable, Sendable {
        let executablePath: String
        let arguments: [String]
        let timeout: TimeInterval
    }

    private let lock = NSLock()
    var nextOutput = CommandOutput(exitCode: 0, stdout: "", stderr: "")
    var nextError: (any Error)?
    private(set) var invocations: [Invocation] = []

    func run(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval
    ) async throws -> CommandOutput {
        let (error, output): ((any Error)?, CommandOutput) = lock.withLock {
            invocations.append(
                Invocation(executablePath: executablePath, arguments: arguments, timeout: timeout)
            )
            return (nextError, nextOutput)
        }
        if let error {
            throw error
        }
        return output
    }
}

private final class MockSystemPreferencesBackend: SystemPreferencesBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var boolValues: [String: Bool] = [:]
    var darkMode = false
    var lowPower = false
    var finderRunning = false
    var openResults: [Bool] = [true]
    private(set) var openedURLs: [URL] = []

    func readBool(domain: String, key: String, defaultValue: Bool) -> Bool {
        lock.withLock {
            boolValues["\(domain).\(key)"] ?? defaultValue
        }
    }

    func writeBool(domain: String, key: String, value: Bool) {
        lock.withLock {
            boolValues["\(domain).\(key)"] = value
        }
    }

    func isDarkModeEnabled() -> Bool {
        lock.withLock { darkMode }
    }

    func isLowPowerModeEnabled() -> Bool {
        lock.withLock { lowPower }
    }

    @MainActor
    func isFinderRunning() -> Bool {
        lock.withLock { finderRunning }
    }

    @MainActor
    func openURL(_ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        openedURLs.append(url)
        return openResults.isEmpty ? true : openResults.removeFirst()
    }
}

@MainActor
private final class MockScreenCleanPresenter: ScreenCleanOverlayPresenting {
    private(set) var presentCount = 0
    private(set) var dismissCount = 0
    private(set) var lastState: ScreenCleanOverlayState?

    func presentOverlays(
        state: ScreenCleanOverlayState,
        onDismissRequested _: @escaping @MainActor @Sendable () -> Void
    ) {
        presentCount += 1
        lastState = state
    }

    func dismissOverlays() {
        dismissCount += 1
    }
}

@MainActor
private final class MockTrackpadHapticPerformer: TrackpadHapticPerforming {
    private(set) var performedPatterns: [TrackpadHapticPattern] = []

    func perform(_ pattern: TrackpadHapticPattern) {
        performedPatterns.append(pattern)
    }
}

@MainActor
private final class MockTrackpadScrollMonitor: TrackpadScrollEventMonitoring {
    private(set) var isMonitoring = false
    private(set) var startScopes: [TrackpadRatchetScope] = []
    private var handler: (@MainActor @Sendable (TrackpadScrollSample) -> Void)?

    func start(
        scope: TrackpadRatchetScope,
        onEvent: @escaping @MainActor @Sendable (TrackpadScrollSample) -> Void
    ) {
        isMonitoring = true
        startScopes.append(scope)
        handler = onEvent
    }

    func stop() {
        isMonitoring = false
        handler = nil
    }

    func emit(_ sample: TrackpadScrollSample) {
        handler?(sample)
    }
}
