import AppKit
import CoreAudio
import SwiftUI
import XCTest
@testable import NotchMixer

@MainActor
final class PluginCoreTests: XCTestCase {
    func testPluginRegistryEnableDisableZeroTimerTeardownAndPersistence() throws {
        let suiteName = "PluginCoreTests.Registry.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bus = PluginEventBus()
        let scheduler = PluginScheduler()
        let registry = PluginRegistry(
            eventBus: bus,
            scheduler: scheduler,
            userDefaults: defaults,
            keyPrefix: "test.plugins"
        )

        let counter = TestSchedulerCounter()
        let primary = MockIslandPlugin(
            id: "mock.primary",
            name: "Primary",
            symbolName: "waveform",
            defaultEnabled: true,
            defaultOrder: 0,
            preferredWidth: PluginPanelLayoutSpec.compactWidth,
            preferredHeight: 320
        )
        let secondary = MockIslandPlugin(
            id: "mock.secondary",
            name: "Secondary",
            symbolName: "cpu",
            defaultEnabled: true,
            defaultOrder: 1,
            preferredWidth: PluginPanelLayoutSpec.wideWidth,
            preferredHeight: 420,
            onEnableAction: { context in
                context.scheduler.registerTask(
                    id: "mock.secondary.poll",
                    pluginID: "mock.secondary",
                    interval: 0.25,
                    requiresSelectedTab: true
                ) {
                    counter.ticks += 1
                }
            },
            onDisableAction: {
                // Intentionally rely on registry's zero-timer teardown guarantee too.
            }
        )

        registry.register(primary)
        registry.register(secondary)
        registry.setSurface(.notchExpanded, active: true)
        registry.selectTab(secondary.id)

        XCTAssertTrue(registry.isEnabled(secondary.id))
        XCTAssertEqual(secondary.enableCount, 1)
        XCTAssertEqual(scheduler.registeredTaskCount, 1)
        XCTAssertEqual(scheduler.activeTimerCount, 1)
        XCTAssertEqual(registry.selectedTabID, secondary.id)

        registry.setEnabled(false, for: secondary.id)

        XCTAssertFalse(registry.isEnabled(secondary.id))
        XCTAssertEqual(secondary.disableCount, 1)
        XCTAssertEqual(scheduler.registeredTaskCount, 0)
        XCTAssertEqual(scheduler.activeTimerCount, 0)
        XCTAssertEqual(
            registry.selectedTabID,
            primary.id,
            "Disabling the active tab must fall back to an enabled tab"
        )

        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(counter.ticks, 0)

        let reloadedRegistry = PluginRegistry(
            eventBus: PluginEventBus(),
            scheduler: PluginScheduler(),
            userDefaults: defaults,
            keyPrefix: "test.plugins"
        )
        let reloadedSecondary = MockIslandPlugin(
            id: "mock.secondary",
            name: "Secondary",
            symbolName: "cpu",
            defaultEnabled: true,
            defaultOrder: 1
        )
        reloadedRegistry.register(reloadedSecondary)

        XCTAssertFalse(reloadedRegistry.isEnabled(reloadedSecondary.id))
        XCTAssertEqual(reloadedSecondary.enableCount, 0)
    }

    func testPluginRegistryPersistsCustomTabOrderAndCompactSlots() throws {
        let suiteName = "PluginCoreTests.Order.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let firstRegistry = PluginRegistry(
            userDefaults: defaults,
            keyPrefix: "test.order"
        )
        let pluginA = MockIslandPlugin(
            id: "plugin.a",
            name: "Alpha",
            symbolName: "a.circle",
            defaultOrder: 0,
            compactLeading: true
        )
        let pluginB = MockIslandPlugin(
            id: "plugin.b",
            name: "Beta",
            symbolName: "b.circle",
            defaultOrder: 1,
            compactTrailing: true
        )
        let pluginC = MockIslandPlugin(
            id: "plugin.c",
            name: "Gamma",
            symbolName: "g.circle",
            defaultOrder: 2,
            compactTrailing: true
        )

        firstRegistry.register(pluginA)
        firstRegistry.register(pluginB)
        firstRegistry.register(pluginC)
        XCTAssertEqual(firstRegistry.orderedPlugins.map(\.id), ["plugin.a", "plugin.b", "plugin.c"])

        firstRegistry.movePlugin(id: "plugin.c", by: -2)
        firstRegistry.setCompactLeadingPluginID("plugin.a")
        firstRegistry.setCompactTrailingPluginID("plugin.c")
        XCTAssertEqual(firstRegistry.orderedPlugins.map(\.id), ["plugin.c", "plugin.a", "plugin.b"])

        let secondRegistry = PluginRegistry(
            userDefaults: defaults,
            keyPrefix: "test.order"
        )
        secondRegistry.register(MockIslandPlugin(id: "plugin.a", name: "Alpha", symbolName: "a.circle", defaultOrder: 0, compactLeading: true))
        secondRegistry.register(MockIslandPlugin(id: "plugin.b", name: "Beta", symbolName: "b.circle", defaultOrder: 1, compactTrailing: true))
        secondRegistry.register(MockIslandPlugin(id: "plugin.c", name: "Gamma", symbolName: "g.circle", defaultOrder: 2, compactTrailing: true))

        XCTAssertEqual(secondRegistry.orderedPlugins.map(\.id), ["plugin.c", "plugin.a", "plugin.b"])
        XCTAssertEqual(secondRegistry.compactLeadingPlugin?.id, "plugin.a")
        XCTAssertEqual(secondRegistry.compactTrailingPlugin?.id, "plugin.c")

        secondRegistry.setCompactTrailingPluginID(nil)
        XCTAssertNil(secondRegistry.compactTrailingPlugin)
    }

    func testPluginEventBusPubSubAndTokenCancellation() {
        let bus = PluginEventBus()
        var receivedByFirst: [PluginEvent] = []
        var receivedBySecond: [PluginEvent] = []

        let sub1 = bus.subscribe { event in
            receivedByFirst.append(event)
        }
        var sub2: PluginEventSubscription? = bus.subscribe { event in
            receivedBySecond.append(event)
        }

        XCTAssertEqual(bus.activeSubscriberCount, 2)

        let expectedEvents: [PluginEvent] = [
            .aiActiveSessionCountChanged(3),
            .aiWaitingForApprovalChanged(true),
            .audioDuckRequested(duration: 1.25),
            .keepAwakeStateChanged(isActive: true, reason: "AI 运行中"),
            .microphoneMuteChanged(true)
        ]

        for event in expectedEvents {
            bus.publish(event)
        }

        XCTAssertEqual(receivedByFirst, expectedEvents)
        XCTAssertEqual(receivedBySecond, expectedEvents)

        sub1.cancel()
        XCTAssertTrue(sub1.isCancelled)
        XCTAssertEqual(bus.activeSubscriberCount, 1)

        bus.publish(.aiWaitingForApprovalChanged(false))
        XCTAssertEqual(receivedByFirst.count, expectedEvents.count)
        XCTAssertEqual(receivedBySecond.count, expectedEvents.count + 1)

        sub2 = nil
        XCTAssertNil(sub2)
        bus.publish(.microphoneMuteChanged(false))
        XCTAssertEqual(bus.activeSubscriberCount, 0)
        XCTAssertEqual(receivedBySecond.count, expectedEvents.count + 1)
    }

    func testPluginSchedulerIdleSuspensionZeroTickGuaranteeAndTimeoutGuard() async {
        XCTAssertEqual(PluginScheduler.timerRunLoopMode, .default)
        XCTAssertNotEqual(PluginScheduler.timerRunLoopMode, .common)

        let scheduler = PluginScheduler()
        let counter = TestSchedulerCounter()

        scheduler.registerTask(
            id: "fast.task",
            pluginID: "plugin.fast",
            interval: 0.05,
            timeout: 0.5,
            requiresSelectedTab: true
        ) {
            counter.ticks += 1
        }

        XCTAssertTrue(scheduler.isHidden)
        XCTAssertEqual(scheduler.activeTimerCount, 0)
        XCTAssertEqual(scheduler.tickEligibleTasksNow(), 0)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(counter.ticks, 0)

        scheduler.updateVisibility(
            isPanelVisible: true,
            isCompactVisible: false,
            selectedPluginID: "plugin.other",
            compactPluginIDs: []
        )
        XCTAssertEqual(scheduler.activeTimerCount, 0)
        XCTAssertEqual(scheduler.tickEligibleTasksNow(), 0)

        scheduler.updateVisibility(
            isPanelVisible: true,
            isCompactVisible: false,
            selectedPluginID: "plugin.fast",
            compactPluginIDs: []
        )
        XCTAssertEqual(scheduler.activeTimerCount, 1)

        scheduler.setSuspended(true)
        XCTAssertEqual(scheduler.activeTimerCount, 0)
        XCTAssertEqual(scheduler.tickEligibleTasksNow(), 0)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(counter.ticks, 0)

        scheduler.setSuspended(false)
        XCTAssertEqual(scheduler.activeTimerCount, 1)
        XCTAssertEqual(scheduler.tickEligibleTasksNow(), 1)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertGreaterThanOrEqual(counter.ticks, 1)

        scheduler.registerTask(
            id: "slow.task",
            pluginID: "plugin.fast",
            interval: 5.0,
            timeout: 0.04,
            requiresSelectedTab: true
        ) {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled {
                counter.slowFinished = true
            }
        }

        _ = scheduler.tickEligibleTasksNow()
        XCTAssertTrue(scheduler.isTaskRunning(id: "slow.task"))
        try? await Task.sleep(for: .milliseconds(100))

        XCTAssertFalse(scheduler.isTaskRunning(id: "slow.task"))
        XCTAssertFalse(counter.slowFinished)
        XCTAssertEqual(scheduler.timedOutExecutionCount, 1)

        scheduler.unregisterAll()
        XCTAssertEqual(scheduler.activeTimerCount, 0)
        XCTAssertEqual(scheduler.registeredTaskCount, 0)
    }

    func testAppModelSolo100RoundTripsPreserveSavedVolumesAndMutes() throws {
        let suiteName = "PluginCoreTests.Solo.\(UUID().uuidString)"
        let pluginDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { pluginDefaults.removePersistentDomain(forName: suiteName) }

        let channelA = AudioProcessSnapshot(
            objectID: 701,
            processID: 7_001,
            bundleID: "com.example.alpha",
            displayName: "Alpha",
            isRunningOutput: true
        )
        let channelB = AudioProcessSnapshot(
            objectID: 702,
            processID: 7_002,
            bundleID: "com.example.beta",
            displayName: "Beta",
            isRunningOutput: true
        )
        let channelC = AudioProcessSnapshot(
            objectID: 703,
            processID: 7_003,
            bundleID: "com.example.gamma",
            displayName: "Gamma",
            isRunningOutput: true
        )

        let settingsStore = InMemoryMixerSettingsStore(initial: [
            "com.example.alpha": StoredMixerSetting(volume: 0.37, isMuted: false, isEnabled: true),
            "com.example.beta": StoredMixerSetting(volume: 0.81, isMuted: true, isEnabled: true),
            "com.example.gamma": StoredMixerSetting(volume: 0.64, isMuted: false, isEnabled: true)
        ])

        let model = AppModel(
            discovery: StaticPluginTestDiscovery(processes: [channelA, channelB, channelC]),
            settingsStore: settingsStore,
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: pluginDefaults
        )

        let snapA = try XCTUnwrap(model.visibleChannels.first(where: { $0.id == "com.example.alpha" }))
        let snapB = try XCTUnwrap(model.visibleChannels.first(where: { $0.id == "com.example.beta" }))
        let snapC = try XCTUnwrap(model.visibleChannels.first(where: { $0.id == "com.example.gamma" }))

        for round in 0..<100 {
            model.toggleSolo(for: snapA)
            XCTAssertEqual(model.soloedChannelID, snapA.id, "Round \(round)")
            XCTAssertFalse(model.control(for: snapA).isMuted)
            XCTAssertTrue(model.control(for: snapB).isMuted)
            XCTAssertTrue(model.control(for: snapC).isMuted)

            // Switching Solo directly from A -> B -> C without clearing in between.
            model.toggleSolo(for: snapB)
            XCTAssertEqual(model.soloedChannelID, snapB.id)
            XCTAssertTrue(model.control(for: snapA).isMuted)
            XCTAssertFalse(model.control(for: snapB).isMuted)
            XCTAssertTrue(model.control(for: snapC).isMuted)

            model.toggleSolo(for: snapC)
            XCTAssertEqual(model.soloedChannelID, snapC.id)
            XCTAssertTrue(model.control(for: snapA).isMuted)
            XCTAssertTrue(model.control(for: snapB).isMuted)
            XCTAssertFalse(model.control(for: snapC).isMuted)

            model.clearSolo()
            XCTAssertNil(model.soloedChannelID)
            XCTAssertEqual(model.control(for: snapA).volume, 0.37, accuracy: 0.0001)
            XCTAssertFalse(model.control(for: snapA).isMuted)
            XCTAssertEqual(model.control(for: snapB).volume, 0.81, accuracy: 0.0001)
            XCTAssertTrue(model.control(for: snapB).isMuted)
            XCTAssertEqual(model.control(for: snapC).volume, 0.64, accuracy: 0.0001)
            XCTAssertFalse(model.control(for: snapC).isMuted)
        }

        XCTAssertEqual(
            settingsStore.saveCount,
            0,
            "Solo round-trips must remain purely in-memory and never overwrite saved settings"
        )

        model.toggleSolo(for: snapA)
        XCTAssertEqual(model.soloedChannelID, snapA.id)
        model.restoreAllNative()
        XCTAssertNil(model.soloedChannelID)
        XCTAssertEqual(model.control(for: snapB).volume, 1)
        XCTAssertFalse(model.control(for: snapB).isMuted)
    }

    func testAppModelTemporaryDuckingViaEventBusRestoresOriginalVolumes() async throws {
        let suiteName = "PluginCoreTests.Duck.\(UUID().uuidString)"
        let pluginDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { pluginDefaults.removePersistentDomain(forName: suiteName) }

        let channel = AudioProcessSnapshot(
            objectID: 710,
            processID: 7_010,
            bundleID: "com.example.music",
            displayName: "Music",
            isRunningOutput: true
        )
        let settingsStore = InMemoryMixerSettingsStore(initial: [
            "com.example.music": StoredMixerSetting(volume: 0.80, isMuted: false, isEnabled: true)
        ])
        let model = AppModel(
            discovery: StaticPluginTestDiscovery(processes: [channel]),
            settingsStore: settingsStore,
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: pluginDefaults
        )
        let snap = try XCTUnwrap(model.visibleChannels.first)

        model.pluginEventBus.publish(.audioDuckRequested(duration: 0.08))

        XCTAssertTrue(model.isDucking)
        XCTAssertEqual(model.control(for: snap).volume, 0.20, accuracy: 0.001)
        XCTAssertEqual(settingsStore.saveCount, 0)

        try await Task.sleep(for: .milliseconds(160))

        XCTAssertFalse(model.isDucking)
        XCTAssertEqual(model.control(for: snap).volume, 0.80, accuracy: 0.001)
        XCTAssertEqual(settingsStore.saveCount, 0)
    }

    func testNowPlayingMonitorGracefulNilFallbackAndAutoCollapse() async {
        let unavailable = NowPlayingMonitor(provider: UnavailableNowPlayingProvider())
        XCTAssertFalse(unavailable.isProviderSupported)
        await unavailable.refreshNow()
        XCTAssertNil(unavailable.currentTrack)
        XCTAssertFalse(unavailable.hasTrack)

        let mockProvider = MockNowPlayingProvider()
        let monitor = NowPlayingMonitor(provider: mockProvider)
        XCTAssertTrue(monitor.isProviderSupported)

        mockProvider.nextSnapshot = NowPlayingSnapshot(
            title: "Midnight City",
            artist: "M83",
            appDisplayName: "Music",
            isPlaying: true
        )
        await monitor.refreshNow()
        XCTAssertTrue(monitor.hasTrack)
        XCTAssertEqual(monitor.currentTrack?.title, "Midnight City")

        mockProvider.nextSnapshot = nil
        await monitor.refreshNow()
        XCTAssertFalse(monitor.hasTrack)
        XCTAssertNil(monitor.currentTrack)
    }

    func testNotchIsland468To600TabSwitchingMaintainsZeroCenterDriftAndCornerClickThrough() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let suiteName = "PluginCoreTests.Notch.\(UUID().uuidString)"
        let pluginDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { pluginDefaults.removePersistentDomain(forName: suiteName) }

        let geometry = NotchScreenGeometry(
            notchWidth: 185,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let expectedCenter = floor(screen.frame.midX) + 0.5
        let model = AppModel(
            discovery: StaticPluginTestDiscovery(processes: []),
            settingsStore: InMemoryMixerSettingsStore(initial: [:]),
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: pluginDefaults
        )
        let widePlugin = MockIslandPlugin(
            id: "plugin.wide-monitor",
            name: "Wide Monitor",
            symbolName: "cpu",
            defaultEnabled: true,
            defaultOrder: 1,
            preferredWidth: PluginPanelLayoutSpec.wideWidth,
            preferredHeight: 420
        )
        model.pluginRegistry.register(widePlugin)

        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { _ in expectedCenter },
            reduceMotionProvider: { true }
        )
        defer { controller.invalidate() }

        controller.show()
        XCTAssertTrue(controller.revealForLaunch())
        settle(controller)

        // 1. Compact 468pt tab (AudioMixer)
        XCTAssertEqual(model.pluginRegistry.selectedPlugin?.id, AudioMixerPlugin.pluginID)
        let compactTabChrome = controller.chromeWindow.frame
        let compactTabContent = controller.window.frame
        XCTAssertEqual(compactTabChrome.midX, expectedCenter, accuracy: 0.001)
        XCTAssertEqual(compactTabContent.midX, expectedCenter, accuracy: 0.001)
        XCTAssertEqual(
            compactTabContent,
            NotchIslandWindowPlacement.contentFrame(inside: compactTabChrome)
        )
        assertWindowServerOpaqueCenterAndCornerPassthrough(
            chromeWindow: controller.chromeWindow,
            contentWindow: controller.window
        )

        // 2. Switch to 600pt wide tab
        model.pluginRegistry.selectTab(widePlugin.id)
        settle(controller)

        let wideTabChrome = controller.chromeWindow.frame
        let wideTabContent = controller.window.frame
        XCTAssertGreaterThanOrEqual(
            wideTabChrome.width,
            PluginPanelLayoutSpec.wideWidth + NotchIslandShape.topCurl * 2
        )
        XCTAssertGreaterThan(wideTabChrome.width, compactTabChrome.width)
        XCTAssertEqual(wideTabChrome.midX, expectedCenter, accuracy: 0.001)
        XCTAssertEqual(wideTabContent.midX, expectedCenter, accuracy: 0.001)
        XCTAssertEqual(
            wideTabContent,
            NotchIslandWindowPlacement.contentFrame(inside: wideTabChrome)
        )
        assertWindowServerOpaqueCenterAndCornerPassthrough(
            chromeWindow: controller.chromeWindow,
            contentWindow: controller.window
        )

        // 3. Re-selecting the same tab or updating channel counts must keep frames frozen.
        model.pluginRegistry.selectTab(widePlugin.id)
        controller.presentation.updateChannelCount(10)
        settle(controller)
        XCTAssertEqual(controller.chromeWindow.frame, wideTabChrome)
        XCTAssertEqual(controller.window.frame, wideTabContent)

        // 4. Switch back 600pt -> 468pt
        model.pluginRegistry.selectTab(AudioMixerPlugin.pluginID)
        settle(controller)

        XCTAssertEqual(controller.chromeWindow.frame.width, compactTabChrome.width)
        XCTAssertEqual(controller.chromeWindow.frame.midX, expectedCenter, accuracy: 0.001)
        XCTAssertEqual(controller.window.frame.midX, expectedCenter, accuracy: 0.001)
        assertWindowServerOpaqueCenterAndCornerPassthrough(
            chromeWindow: controller.chromeWindow,
            contentWindow: controller.window
        )
    }

    func testTabSwitchDuringExpandAnimationAppliesFinalWideFrameAfterTransitionCompletes() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let suiteName = "PluginCoreTests.NotchRace.\(UUID().uuidString)"
        let pluginDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { pluginDefaults.removePersistentDomain(forName: suiteName) }

        let geometry = NotchScreenGeometry(
            notchWidth: 185,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let expectedCenter = floor(screen.frame.midX) + 0.5
        let model = AppModel(
            discovery: StaticPluginTestDiscovery(processes: []),
            settingsStore: InMemoryMixerSettingsStore(initial: [:]),
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: pluginDefaults
        )
        let widePlugin = MockIslandPlugin(
            id: "plugin.wide-race",
            name: "Wide Race",
            symbolName: "cpu",
            defaultEnabled: true,
            defaultOrder: 1,
            preferredWidth: PluginPanelLayoutSpec.wideWidth,
            preferredHeight: 420
        )
        model.pluginRegistry.register(widePlugin)

        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { _ in expectedCenter },
            reduceMotionProvider: { false }
        )
        defer { controller.invalidate() }

        controller.show()
        controller.presentation.expand()
        let transitionStartDeadline = Date().addingTimeInterval(0.20)
        while !controller.transitionCoordinator.phase.isTransitioning && Date() < transitionStartDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }

        XCTAssertTrue(
            controller.transitionCoordinator.phase.isTransitioning,
            "Expected transitioning phase, got \(controller.transitionCoordinator.phase), windowVisible=\(controller.window.isVisible), chromeVisible=\(controller.chromeWindow.isVisible), chromeSize=\(controller.chromeWindow.frame.size)"
        )
        model.pluginRegistry.selectTab(widePlugin.id)

        let expectedWideWidth = PluginPanelLayoutSpec.wideWidth + NotchIslandShape.topCurl * 2
        let settleDeadline = Date().addingTimeInterval(1.50)
        while (controller.transitionCoordinator.phase.isTransitioning
               || controller.chromeWindow.frame.width < expectedWideWidth)
            && Date() < settleDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.chromeWindow.contentView?.layoutSubtreeIfNeeded()
        controller.window.display()
        controller.chromeWindow.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertFalse(controller.transitionCoordinator.phase.isTransitioning)
        XCTAssertGreaterThanOrEqual(
            controller.chromeWindow.frame.width,
            PluginPanelLayoutSpec.wideWidth + NotchIslandShape.topCurl * 2
        )
        XCTAssertEqual(controller.chromeWindow.frame.midX, expectedCenter, accuracy: 0.001)
        XCTAssertEqual(controller.window.frame.midX, expectedCenter, accuracy: 0.001)
        XCTAssertEqual(
            controller.window.frame,
            NotchIslandWindowPlacement.contentFrame(inside: controller.chromeWindow.frame)
        )
    }

    func testMenuBarPanelHostsTabsAndSwitchesBetween438And600WidthCleanly() throws {
        let suiteName = "PluginCoreTests.MenuBar.\(UUID().uuidString)"
        let pluginDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { pluginDefaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(
            discovery: StaticPluginTestDiscovery(processes: []),
            settingsStore: InMemoryMixerSettingsStore(initial: [:]),
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: pluginDefaults
        )
        let widePlugin = MockIslandPlugin(
            id: "plugin.wide-ai",
            name: "AI Coding",
            symbolName: "sparkles",
            defaultEnabled: true,
            defaultOrder: 1,
            preferredWidth: PluginPanelLayoutSpec.wideWidth,
            preferredHeight: 480
        )
        model.pluginRegistry.register(widePlugin)

        let controller = MenuBarPanelController(model: model, reduceMotionProvider: { true })
        defer { controller.invalidate() }

        controller.show()
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        controller.panel.display()
        controller.chromeWindow.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        XCTAssertEqual(controller.panel.frame.width, 438)
        XCTAssertTrue(controller.chromeWindow.ignoresMouseEvents)
        XCTAssertFalse(controller.panel.ignoresMouseEvents)
        assertWindowServerOpaqueCenterAndCornerPassthrough(
            chromeWindow: controller.chromeWindow,
            contentWindow: controller.panel
        )

        model.pluginRegistry.selectTab(widePlugin.id)
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        controller.panel.display()
        controller.chromeWindow.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        XCTAssertEqual(controller.panel.frame.width, PluginPanelLayoutSpec.wideWidth)
        XCTAssertEqual(
            controller.chromeWindow.frame.width,
            PluginPanelLayoutSpec.wideWidth + MenuBarPanelShape.hostingInset * 2
        )
        XCTAssertEqual(
            controller.panel.frame.midX,
            controller.chromeWindow.frame.midX,
            accuracy: 0.001
        )
        XCTAssertTrue(controller.chromeWindow.ignoresMouseEvents)
        XCTAssertFalse(controller.panel.ignoresMouseEvents)
        assertWindowServerOpaqueCenterAndCornerPassthrough(
            chromeWindow: controller.chromeWindow,
            contentWindow: controller.panel
        )
    }

    func testMenuBarPanelAnimatedTabSwitchAppliesFinalWideFrameAndResumesRefresh() throws {
        let suiteName = "PluginCoreTests.MenuBarAnimated.\(UUID().uuidString)"
        let pluginDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { pluginDefaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(
            discovery: StaticPluginTestDiscovery(processes: []),
            settingsStore: InMemoryMixerSettingsStore(initial: [:]),
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: pluginDefaults
        )
        let widePlugin = MockIslandPlugin(
            id: "plugin.wide-ai-animated",
            name: "AI Coding Animated",
            symbolName: "sparkles",
            defaultEnabled: true,
            defaultOrder: 1,
            preferredWidth: PluginPanelLayoutSpec.wideWidth,
            preferredHeight: 480
        )
        model.pluginRegistry.register(widePlugin)

        let controller = MenuBarPanelController(model: model, reduceMotionProvider: { false })
        defer { controller.invalidate() }

        controller.show()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        XCTAssertEqual(controller.panel.frame.width, 438)
        XCTAssertEqual(controller.panel.alphaValue, 1.0, accuracy: 0.01)
        XCTAssertEqual(controller.chromeWindow.alphaValue, 1.0, accuracy: 0.01)

        model.pluginRegistry.selectTab(widePlugin.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.40))
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        controller.panel.display()
        controller.chromeWindow.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(controller.panel.frame.width, PluginPanelLayoutSpec.wideWidth)
        XCTAssertEqual(controller.panel.frame.midX, controller.chromeWindow.frame.midX, accuracy: 0.001)
        XCTAssertEqual(controller.panel.alphaValue, 1.0, accuracy: 0.01)
        XCTAssertEqual(controller.chromeWindow.alphaValue, 1.0, accuracy: 0.01)
        XCTAssertEqual(model.visualRefreshCoordinator.suspensionCount(for: .surfaceTransition), 0)
        assertWindowServerOpaqueCenterAndCornerPassthrough(
            chromeWindow: controller.chromeWindow,
            contentWindow: controller.panel
        )
    }

    private func assertWindowServerOpaqueCenterAndCornerPassthrough(
        chromeWindow: NSWindow,
        contentWindow: NSWindow,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let frame = chromeWindow.frame
        let centerPoint = CGPoint(x: frame.midX, y: frame.midY)
        let cornerPoint = CGPoint(x: frame.minX + 1, y: frame.minY + 1)
        let decorativeEdgePoint = CGPoint(x: frame.minX + 5, y: frame.midY)

        XCTAssertEqual(
            frontmostWindowNumber(at: centerPoint),
            contentWindow.windowNumber,
            file: file,
            line: line
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: cornerPoint),
            contentWindow.windowNumber,
            file: file,
            line: line
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: cornerPoint),
            chromeWindow.windowNumber,
            file: file,
            line: line
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: decorativeEdgePoint),
            contentWindow.windowNumber,
            file: file,
            line: line
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: decorativeEdgePoint),
            chromeWindow.windowNumber,
            file: file,
            line: line
        )
    }

    private func settle(_ controller: NotchIslandWindowController) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.chromeWindow.contentView?.layoutSubtreeIfNeeded()
        controller.window.display()
        controller.chromeWindow.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private func frontmostWindowNumber(at point: CGPoint) -> Int {
        NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
    }

    func testPluginRegistryPersistsAndClampsGlassAppearancePreferences() throws {
        let suiteName = "PluginCoreTests.GlassPrefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let registry = PluginRegistry(userDefaults: defaults)
        XCTAssertEqual(registry.surfaceMaterial, .liquidGlass)
        XCTAssertEqual(registry.glassClarity, MixerGlassAppearanceConfig.defaultClarity, accuracy: 0.0001)
        XCTAssertEqual(registry.glassDarkTint, MixerGlassAppearanceConfig.defaultDarkTint, accuracy: 0.0001)
        XCTAssertEqual(registry.glassAppearanceConfig, MixerGlassAppearanceConfig())

        registry.setSurfaceMaterial(.classic)
        registry.setGlassClarity(9.0)
        registry.setGlassDarkTint(-2.0)
        XCTAssertEqual(registry.glassClarity, MixerGlassAppearanceConfig.clarityRange.upperBound, accuracy: 0.0001)
        XCTAssertEqual(registry.glassDarkTint, MixerGlassAppearanceConfig.darkTintRange.lowerBound, accuracy: 0.0001)

        registry.setGlassClarity(.nan)
        registry.setGlassDarkTint(.infinity)

        let reloaded = PluginRegistry(userDefaults: defaults)
        XCTAssertEqual(reloaded.surfaceMaterial, .classic)
        XCTAssertEqual(reloaded.glassClarity, MixerGlassAppearanceConfig.defaultClarity, accuracy: 0.0001)
        XCTAssertEqual(reloaded.glassDarkTint, MixerGlassAppearanceConfig.defaultDarkTint, accuracy: 0.0001)

        reloaded.setSurfaceMaterial(.liquidGlass)
        reloaded.setGlassClarity(0.20)
        reloaded.setGlassDarkTint(0.45)

        let reloadedClamped = PluginRegistry(userDefaults: defaults)
        XCTAssertEqual(reloadedClamped.surfaceMaterial, .liquidGlass)
        XCTAssertEqual(reloadedClamped.glassClarity, 0.20, accuracy: 0.0001)
        XCTAssertEqual(reloadedClamped.glassDarkTint, 0.45, accuracy: 0.0001)
        XCTAssertTrue(reloadedClamped.glassAppearanceConfig.usesLiquidGlass)
    }

    func testPluginRegistryPersistsAndResetsNativeGlassOptions() throws {
        let suiteName = "PluginCoreTests.NativeGlass.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let registry = PluginRegistry(userDefaults: defaults)
        XCTAssertEqual(registry.nativeGlassStyle, .clear)
        XCTAssertEqual(registry.glassAppearanceMode, .dark)
        XCTAssertEqual(registry.glassTintPreset, .none)
        XCTAssertEqual(registry.glassBlur, MixerGlassAppearanceConfig.defaultBlur, accuracy: 0.0001)
        XCTAssertEqual(registry.glassAppearanceConfig, MixerGlassAppearanceConfig())

        registry.setNativeGlassStyle(.regular)
        registry.setGlassAppearanceMode(.light)
        registry.setGlassTintPreset(.mint)
        registry.setGlassBlur(2.5)
        XCTAssertEqual(registry.glassBlur, MixerGlassAppearanceConfig.blurRange.upperBound, accuracy: 0.0001)

        registry.setGlassBlur(-0.5)
        XCTAssertEqual(registry.glassBlur, MixerGlassAppearanceConfig.blurRange.lowerBound, accuracy: 0.0001)

        registry.setGlassBlur(.nan)
        XCTAssertEqual(registry.glassBlur, MixerGlassAppearanceConfig.defaultBlur, accuracy: 0.0001)

        registry.setGlassBlur(0.65)
        XCTAssertEqual(registry.glassAppearanceConfig.nativeStyle, .regular)
        XCTAssertEqual(registry.glassAppearanceConfig.appearanceMode, .light)
        XCTAssertEqual(registry.glassAppearanceConfig.tintPreset, .mint)
        XCTAssertEqual(registry.glassAppearanceConfig.blurAmount, 0.65, accuracy: 0.0001)

        let reloaded = PluginRegistry(userDefaults: defaults)
        XCTAssertEqual(reloaded.nativeGlassStyle, .regular)
        XCTAssertEqual(reloaded.glassAppearanceMode, .light)
        XCTAssertEqual(reloaded.glassTintPreset, .mint)
        XCTAssertEqual(reloaded.glassBlur, 0.65, accuracy: 0.0001)

        reloaded.resetGlassAppearanceToDefaults()
        XCTAssertEqual(reloaded.surfaceMaterial, .liquidGlass)
        XCTAssertEqual(reloaded.nativeGlassStyle, .clear)
        XCTAssertEqual(reloaded.glassAppearanceMode, .dark)
        XCTAssertEqual(reloaded.glassTintPreset, .none)
        XCTAssertEqual(reloaded.glassBlur, MixerGlassAppearanceConfig.defaultBlur, accuracy: 0.0001)
        XCTAssertEqual(reloaded.glassAppearanceConfig, MixerGlassAppearanceConfig())
    }

    func testControlCenterWindowControllerLifecycleAndSurfaceVisibility() throws {
        let suiteName = "PluginCoreTests.ControlCenter.\(UUID().uuidString)"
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

        let controller = ControlCenterWindowController(model: model)
        defer { controller.invalidate() }

        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(MixerSurfaceStyle.desktopWindow.usesSpaciousLayout)
        XCTAssertFalse(MixerSurfaceStyle.notch.usesSpaciousLayout)
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(model.pluginRegistry.isSurfaceActive(.desktopWindow))
        XCTAssertEqual(model.visualRefreshCoordinator.activeMonitorCount, 0)
        XCTAssertFalse(model.visualRefreshCoordinator.isTimerRunning)

        controller.show(destination: .appearance)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.destinationForTesting, .appearance)
        XCTAssertTrue(model.pluginRegistry.isSurfaceActive(.desktopWindow))

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            XCTAssertTrue(controller.isAmbientAuroraVisibleForTesting)

            model.pluginRegistry.setGlassAppearanceMode(.light)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            XCTAssertFalse(controller.isAmbientAuroraVisibleForTesting)

            model.pluginRegistry.setGlassAppearanceMode(.dark)
            model.pluginRegistry.setSurfaceMaterial(.classic)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            XCTAssertFalse(controller.isAmbientAuroraVisibleForTesting)

            model.pluginRegistry.resetGlassAppearanceToDefaults()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            XCTAssertTrue(controller.isAmbientAuroraVisibleForTesting)
        }

        controller.show(destination: .plugin(AICodingPlugin.pluginID))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(controller.destinationForTesting, .plugin(AICodingPlugin.pluginID))
        XCTAssertEqual(model.pluginRegistry.selectedPlugin?.id, AICodingPlugin.pluginID)

        controller.closeWindow()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(model.pluginRegistry.isSurfaceActive(.desktopWindow))
        XCTAssertEqual(model.visualRefreshCoordinator.activeMonitorCount, 0)
        XCTAssertFalse(model.visualRefreshCoordinator.isTimerRunning)
    }

    func testBottomBarTrackSelectionPrefersRealDockOverFeedCardsAndFiltersChrome() throws {
        // 1. Standard 1049x722 window: feed cards in the 68%-82% vertical band must be excluded,
        // dock chrome badges must be filtered, and combined track+artist in the bottom dock must win.
        let qqWindow = CGRect(x: 204, y: 39, width: 1049, height: 722)
        let dockTop = SystemAccessibilityMediaPlayerBridge.dockTopY(for: qqWindow)
        XCTAssertGreaterThan(dockTop, qqWindow.minY + qqWindow.height * 0.82)

        let nodesWithFeedAndCombinedDock: [SystemAccessibilityMediaPlayerBridge.BottomBarTextNode] = [
            .init(role: "AXStaticText", frame: CGRect(x: 280, y: 560, width: 180, height: 22), candidates: ["你的歌单补给站"]),
            .init(role: "AXStaticText", frame: CGRect(x: 280, y: 590, width: 220, height: 18), candidates: ["热门节目，听点不一样的🌿"]),
            .init(role: "AXButton", frame: CGRect(x: 420, y: 690, width: 32, height: 18), candidates: ["VIP"]),
            .init(role: "AXButton", frame: CGRect(x: 340, y: 716, width: 40, height: 18), candidates: ["999+"]),
            .init(role: "AXStaticText", frame: CGRect(x: 610, y: 720, width: 42, height: 16), candidates: ["00:21"]),
            .init(role: "AXStaticText", frame: CGRect(x: 1020, y: 720, width: 42, height: 16), candidates: ["05:01"]),
            .init(role: "AXButton", frame: CGRect(x: 1180, y: 702, width: 30, height: 18), candidates: ["SQ"]),
            .init(role: "AXStaticText", frame: CGRect(x: 274, y: 702, width: 220, height: 20), candidates: ["永远不回头 - 沈腾 / 尹正"])
        ]
        let combinedResult = try XCTUnwrap(
            SystemAccessibilityMediaPlayerBridge.selectTrackFromBottomBarNodes(
                nodesWithFeedAndCombinedDock,
                windowFrame: qqWindow,
                appDisplayName: "QQ音乐"
            )
        )
        XCTAssertEqual(combinedResult.title, "永远不回头")
        XCTAssertEqual(combinedResult.artist, "沈腾 / 尹正")

        // 2. Split sibling nodes in the bottom dock (AXButton title + AXStaticText leading-dash artist).
        let splitDockNodes: [SystemAccessibilityMediaPlayerBridge.BottomBarTextNode] = [
            .init(role: "AXStaticText", frame: CGRect(x: 280, y: 575, width: 180, height: 22), candidates: ["你的歌单补给站"]),
            .init(role: "AXButton", frame: CGRect(x: 430, y: 688, width: 32, height: 16), candidates: ["VIP"]),
            .init(role: "AXButton", frame: CGRect(x: 340, y: 714, width: 40, height: 16), candidates: ["999+"]),
            .init(role: "AXButton", frame: CGRect(x: 274, y: 688, width: 88, height: 20), candidates: ["永远不回头"]),
            .init(role: "AXStaticText", frame: CGRect(x: 364, y: 689, width: 96, height: 18), candidates: ["- 沈腾 / 尹正"])
        ]
        let splitResult = try XCTUnwrap(
            SystemAccessibilityMediaPlayerBridge.selectTrackFromBottomBarNodes(
                splitDockNodes,
                windowFrame: qqWindow,
                appDisplayName: "QQ音乐"
            )
        )
        XCTAssertEqual(splitResult.title, "永远不回头")
        XCTAssertEqual(splitResult.artist, "沈腾 / 尹正")

        // 3. Mini-player window (< 140pt height) inspects full window bounds.
        let miniWindow = CGRect(x: 500, y: 400, width: 320, height: 72)
        let miniNodes: [SystemAccessibilityMediaPlayerBridge.BottomBarTextNode] = [
            .init(role: "AXStaticText", frame: CGRect(x: 556, y: 416, width: 160, height: 18), candidates: ["永远不回头 - 沈腾"])
        ]
        let miniResult = try XCTUnwrap(
            SystemAccessibilityMediaPlayerBridge.selectTrackFromBottomBarNodes(
                miniNodes,
                windowFrame: miniWindow,
                appDisplayName: "QQ音乐"
            )
        )
        XCTAssertEqual(miniResult.title, "永远不回头")
        XCTAssertEqual(miniResult.artist, "沈腾")

        // 4. Compact CJK hyphen splits while English hyphenated title stays intact and chrome/ranges return nil.
        let compactCJK = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("晴天-周杰伦", appDisplayName: "QQ音乐")
        )
        XCTAssertEqual(compactCJK.title, "晴天")
        XCTAssertEqual(compactCJK.artist, "周杰伦")

        let englishHyphen = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("Anti-Hero", appDisplayName: "Spotify")
        )
        XCTAssertEqual(englishHyphen.title, "Anti-Hero")
        XCTAssertNil(englishHyphen.artist)

        XCTAssertNil(SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("999+", appDisplayName: "QQ音乐"))
        XCTAssertNil(SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("00:21 / 05:01", appDisplayName: "QQ音乐"))
        XCTAssertNil(SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("VIP", appDisplayName: "QQ音乐"))
        XCTAssertNil(SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("SQ", appDisplayName: "QQ音乐"))
    }

    func testMixerGlassGroupAndInteractiveButtonsPreserveHitTesting() throws {
        var primaryClicks = 0
        var secondaryClicks = 0
        let rootView = MixerGlassGroup(spacing: 10) {
            HStack(spacing: 10) {
                PluginActionPill(
                    title: "主要操作",
                    prominence: .primary,
                    horizontalPadding: 14,
                    verticalPadding: 8
                ) {
                    primaryClicks += 1
                }
                .frame(width: 110, height: 34)

                PluginActionPill(
                    title: "次要操作",
                    prominence: .secondary,
                    horizontalPadding: 14,
                    verticalPadding: 8
                ) {
                    secondaryClicks += 1
                }
                .frame(width: 110, height: 34)
            }
        }
        .frame(width: 260, height: 60)
        .environment(\.colorScheme, .dark)
        .environment(\.mixerGlassColorScheme, .dark)
        .environment(\.mixerLiquidGlassEnabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)

        let host = MixerSurfaceHostingView(rootView: rootView)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: CGSize(width: 260, height: 60)),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.frame = CGRect(origin: .zero, size: CGSize(width: 260, height: 60))
        host.layoutSubtreeIfNeeded()
        window.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))

        let leftHit = host.hitTest(CGPoint(x: 70, y: 30))
        let rightHit = host.hitTest(CGPoint(x: 190, y: 30))
        XCTAssertNotNil(leftHit)
        XCTAssertNotNil(rightHit)

        if let children = host.accessibilityChildren() {
            let pressable = children.compactMap { $0 as? NSAccessibilityElement }.filter {
                ($0.accessibilityLabel() ?? "").contains("主要操作")
                    || ($0.accessibilityLabel() ?? "").contains("次要操作")
            }
            for element in pressable {
                _ = element.accessibilityPerformPress()
            }
            if pressable.count == 2 {
                XCTAssertEqual(primaryClicks, 1)
                XCTAssertEqual(secondaryClicks, 1)
            }
        }
    }
}

@MainActor
private final class MockIslandPlugin: IslandPlugin {
    let id: String
    let metadata: PluginMetadata
    let preferredWidth: CGFloat
    let preferredHeight: CGFloat
    let compactLeading: Bool
    let compactTrailing: Bool
    let onEnableAction: (@MainActor (PluginContext) -> Void)?
    let onDisableAction: (@MainActor () -> Void)?

    private(set) var enableCount = 0
    private(set) var disableCount = 0
    private(set) var lastVisibility: (isVisible: Bool, isSelectedTab: Bool)?
    private(set) var lastSuspended: Bool?

    init(
        id: String,
        name: String,
        symbolName: String,
        defaultEnabled: Bool = true,
        defaultOrder: Int = 0,
        preferredWidth: CGFloat = PluginPanelLayoutSpec.compactWidth,
        preferredHeight: CGFloat = 320,
        compactLeading: Bool = false,
        compactTrailing: Bool = false,
        onEnableAction: (@MainActor (PluginContext) -> Void)? = nil,
        onDisableAction: (@MainActor () -> Void)? = nil
    ) {
        self.id = id
        self.metadata = PluginMetadata(
            name: name,
            symbolName: symbolName,
            summary: "\(name) summary",
            permissionSummary: "无需权限",
            defaultEnabled: defaultEnabled,
            defaultOrder: defaultOrder
        )
        self.preferredWidth = preferredWidth
        self.preferredHeight = preferredHeight
        self.compactLeading = compactLeading
        self.compactTrailing = compactTrailing
        self.onEnableAction = onEnableAction
        self.onDisableAction = onDisableAction
    }

    var panelLayoutSpec: PluginPanelLayoutSpec? {
        PluginPanelLayoutSpec(preferredWidth: preferredWidth) { [preferredHeight] in
            preferredHeight
        }
    }

    func onEnable(context: PluginContext) {
        enableCount += 1
        onEnableAction?(context)
    }

    func onDisable() {
        disableCount += 1
        onDisableAction?()
    }

    func onSurfaceVisibilityChanged(isVisible: Bool, isSelectedTab: Bool) {
        lastVisibility = (isVisible, isSelectedTab)
    }

    func onInteractionSuspensionChanged(isSuspended: Bool) {
        lastSuspended = isSuspended
    }

    func makeCompactLeadingView() -> AnyView? {
        compactLeading ? AnyView(Text(metadata.name)) : nil
    }

    func makeCompactTrailingView() -> AnyView? {
        compactTrailing ? AnyView(Text(metadata.name)) : nil
    }

    func makePanelTabView() -> AnyView? {
        AnyView(
            VStack {
                Text(metadata.name)
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
    }
}

private struct StaticPluginTestDiscovery: AudioProcessDiscovering {
    let processes: [AudioProcessSnapshot]

    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        processes
    }
}

private final class InMemoryMixerSettingsStore: MixerSettingsStoring {
    private let initial: [String: StoredMixerSetting]
    private(set) var saveCount = 0

    init(initial: [String: StoredMixerSetting]) {
        self.initial = initial
    }

    func load() -> [String: StoredMixerSetting] {
        initial
    }

    func save(_ settings: [String: StoredMixerSetting]) {
        saveCount += 1
    }
}

@MainActor
private final class MockNowPlayingProvider: NowPlayingProviding {
    var nextSnapshot: NowPlayingSnapshot?

    func fetchNowPlaying() async -> NowPlayingSnapshot? {
        nextSnapshot
    }
}

@MainActor
private final class TestSchedulerCounter {
    var ticks = 0
    var slowFinished = false
}

extension PluginCoreTests {
    @MainActor
    func testBuiltInPluginFactoryRegistersAllFivePluginsInOrderAndDisablesWithZeroTimers() throws {
        let suiteName = "PluginCoreTests.Wave2.Factory.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(
            discovery: StaticPluginTestDiscovery(processes: []),
            settingsStore: InMemoryMixerSettingsStore(initial: [:]),
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults
        )
        defer {
            model.pluginRegistry.disableAllForTermination()
            model.stopAllAudioPreservingPreferences()
        }

        for plugin in NotchMixerAppDelegate.makeBuiltInPlugins(for: model, userDefaults: defaults) {
            model.pluginRegistry.register(plugin)
        }

        XCTAssertEqual(
            model.pluginRegistry.orderedPlugins.map(\.id),
            [
                AudioMixerPlugin.pluginID,
                AICodingPlugin.pluginID,
                SystemMonitorPlugin.pluginID,
                QuickSwitchesPlugin.pluginID,
                SmartCleanerPlugin.pluginID
            ]
        )
        XCTAssertEqual(model.pluginRegistry.compactLeadingPlugin?.id, AudioMixerPlugin.pluginID)
        XCTAssertEqual(model.pluginRegistry.compactTrailingPlugin?.id, AudioMixerPlugin.pluginID)

        let aiPlugin = try XCTUnwrap(
            model.pluginRegistry.plugin(for: AICodingPlugin.pluginID) as? AICodingPlugin
        )
        let sysPlugin = try XCTUnwrap(
            model.pluginRegistry.plugin(for: SystemMonitorPlugin.pluginID) as? SystemMonitorPlugin
        )
        let quickPlugin = try XCTUnwrap(
            model.pluginRegistry.plugin(for: QuickSwitchesPlugin.pluginID) as? QuickSwitchesPlugin
        )
        let smartPlugin = try XCTUnwrap(
            model.pluginRegistry.plugin(for: SmartCleanerPlugin.pluginID) as? SmartCleanerPlugin
        )

        XCTAssertNotNil(aiPlugin.makeCompactTrailingView())
        XCTAssertNotNil(sysPlugin.makeCompactTrailingView())

        // Expanding on AudioMixer must NOT mark unselected tabs visible or start their timers.
        model.pluginRegistry.setSurface(.notchExpanded, active: true)
        XCTAssertEqual(model.pluginRegistry.selectedPlugin?.id, AudioMixerPlugin.pluginID)
        XCTAssertFalse(aiPlugin.store.isVisible)
        XCTAssertFalse(aiPlugin.store.isTimerRunning)
        XCTAssertFalse(sysPlugin.store.isActiveForSampling)
        XCTAssertFalse(sysPlugin.store.isTimerRunning)
        XCTAssertFalse(smartPlugin.store.isSurfaceActive)

        // Switching to AI Coding / System Monitor and back stops non-selected tab timers cleanly.
        model.pluginRegistry.selectTab(AICodingPlugin.pluginID)
        XCTAssertTrue(aiPlugin.store.isVisible)
        XCTAssertTrue(aiPlugin.store.isTimerRunning)
        XCTAssertFalse(sysPlugin.store.isActiveForSampling)

        model.pluginRegistry.selectTab(SystemMonitorPlugin.pluginID)
        XCTAssertFalse(aiPlugin.store.isVisible)
        XCTAssertFalse(aiPlugin.store.isTimerRunning)
        XCTAssertTrue(sysPlugin.store.isActiveForSampling)
        XCTAssertTrue(sysPlugin.store.isTimerRunning)

        model.pluginRegistry.selectTab(AudioMixerPlugin.pluginID)
        XCTAssertFalse(sysPlugin.store.isActiveForSampling)
        XCTAssertFalse(sysPlugin.store.isTimerRunning)

        // Disabling non-audio plugins leaves zero active timers anywhere.
        for pluginID in [
            AICodingPlugin.pluginID,
            SystemMonitorPlugin.pluginID,
            QuickSwitchesPlugin.pluginID,
            SmartCleanerPlugin.pluginID
        ] {
            model.pluginRegistry.setEnabled(false, for: pluginID)
        }

        XCTAssertEqual(model.pluginScheduler.activeTimerCount, 0)
        XCTAssertFalse(aiPlugin.store.isTimerRunning)
        XCTAssertFalse(sysPlugin.store.isTimerRunning)
        XCTAssertFalse(quickPlugin.store.isCountdownDisplayTimerRunning)
        XCTAssertFalse(smartPlugin.store.isSurfaceActive)
        XCTAssertEqual(model.pluginRegistry.selectedPlugin?.id, AudioMixerPlugin.pluginID)
    }

    @MainActor
    func testCrossPluginEventBusLinksAISessionsToKeepAwakeAndWaitingApprovalToAudioDucking() async throws {
        let suiteName = "PluginCoreTests.Wave2.CrossPlugin.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let channel = AudioProcessSnapshot(
            objectID: 720,
            processID: 7_020,
            bundleID: "com.example.player",
            displayName: "Player",
            isRunningOutput: true
        )
        let settingsStore = InMemoryMixerSettingsStore(initial: [
            "com.example.player": StoredMixerSetting(volume: 0.80, isMuted: false, isEnabled: true)
        ])
        let model = AppModel(
            discovery: StaticPluginTestDiscovery(processes: [channel]),
            settingsStore: settingsStore,
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults
        )
        defer {
            model.pluginRegistry.disableAllForTermination()
            model.stopAllAudioPreservingPreferences()
        }
        let snap = try XCTUnwrap(model.visibleChannels.first(where: { $0.id == "com.example.player" }))

        let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)
        let localParser = MutableLocalSessionParser()
        let aiStore = AICodingStore(
            defaults: defaults,
            magpieClient: StaticMagpieClient(result: .disconnected(reason: "offline")),
            localParser: localParser,
            directQuotaProvider: EmptyDirectQuotaProvider(),
            nowProvider: { fixedNow }
        )
        aiStore.autoKeepAwakeOnActiveAI = true
        aiStore.audioDuckOnWaitingApproval = true
        let aiPlugin = AICodingPlugin(store: aiStore)

        let assertionBackend = MockPluginPowerAssertionBackend()
        let quickStore = QuickSwitchesStore(
            keepAwake: KeepAwakeController(backend: assertionBackend),
            microphoneMute: MicrophoneMuteController(backend: NoOpPluginMicrophoneMuteBackend()),
            systemToggles: SystemToggleService(
                commandRunner: NoOpPluginCommandRunner(),
                preferences: NoOpPluginSystemPreferencesBackend()
            ),
            screenClean: ScreenCleanOverlayController(presenter: NoOpPluginScreenCleanPresenter()),
            preferencesStore: UserDefaultsQuickSwitchesPreferencesStore(defaults: defaults, key: "quick-prefs")
        )
        let quickPlugin = QuickSwitchesPlugin(store: quickStore, defaults: defaults)

        model.pluginRegistry.register(aiPlugin)
        model.pluginRegistry.register(quickPlugin)

        // 1. Active AI sessions publish .aiActiveSessionCountChanged -> QuickSwitches holds IOPMAssertion.
        let runningSessions = [
            AISessionSummary(id: "claude:r1", provider: .claude, title: "Plan", state: .running, updatedAt: fixedNow),
            AISessionSummary(id: "codex:r2", provider: .codex, title: "Code", state: .running, updatedAt: fixedNow)
        ]
        await localParser.setResult(
            LocalAgentScanResult(
                sessions: runningSessions,
                providerTokens: [:],
                providerCostsUSD: [:],
                scannedAt: fixedNow
            )
        )
        await aiStore.refreshNow()

        XCTAssertEqual(aiStore.activeSessionCount, 2)
        XCTAssertTrue(quickPlugin.store.keepAwake.agentAutoHold)
        XCTAssertTrue(quickPlugin.store.keepAwake.isActive)
        XCTAssertEqual(assertionBackend.activeAssertionCount, 1)
        XCTAssertFalse(model.isDucking)

        // 2. Session enters waitingApproval -> .audioDuckRequested temporarily ducks AppModel without saving.
        let waitingSessions = [
            runningSessions[0],
            AISessionSummary(
                id: "codex:r2",
                provider: .codex,
                title: "Code",
                state: .waitingApproval,
                updatedAt: fixedNow
            )
        ]
        await localParser.setResult(
            LocalAgentScanResult(
                sessions: waitingSessions,
                providerTokens: [:],
                providerCostsUSD: [:],
                scannedAt: fixedNow
            )
        )
        await aiStore.refreshNow()

        XCTAssertTrue(aiStore.hasWaitingApproval)
        XCTAssertTrue(model.isDucking)
        XCTAssertEqual(model.control(for: snap).volume, 0.20, accuracy: 0.001)
        XCTAssertEqual(settingsStore.saveCount, 0)

        // 3. Clearing active sessions releases QuickSwitches wake hold.
        await localParser.setResult(.empty)
        await aiStore.refreshNow()

        XCTAssertEqual(aiStore.activeSessionCount, 0)
        XCTAssertFalse(quickPlugin.store.keepAwake.agentAutoHold)
        XCTAssertEqual(assertionBackend.activeAssertionCount, 0)

        // 4. Disabling AICodingPlugin while sessions are active also publishes count 0 and releases hold.
        await localParser.setResult(
            LocalAgentScanResult(
                sessions: runningSessions,
                providerTokens: [:],
                providerCostsUSD: [:],
                scannedAt: fixedNow
            )
        )
        await aiStore.refreshNow()
        XCTAssertTrue(quickPlugin.store.keepAwake.agentAutoHold)
        XCTAssertEqual(assertionBackend.activeAssertionCount, 1)

        model.pluginRegistry.setEnabled(false, for: AICodingPlugin.pluginID)
        XCTAssertFalse(quickPlugin.store.keepAwake.agentAutoHold)
        XCTAssertEqual(assertionBackend.activeAssertionCount, 0)
        XCTAssertFalse(aiStore.isTimerRunning)
        XCTAssertEqual(settingsStore.saveCount, 0)
    }

    @MainActor
    func testCompactSlotsFollowSelectedTabByDefaultAndRestoreSavedTabAcrossRestart() throws {
        let suiteName = "PluginCoreTests.CompactFollow.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let firstRegistry = PluginRegistry(
            userDefaults: defaults,
            keyPrefix: "test.compact.follow"
        )
        XCTAssertEqual(firstRegistry.compactSlotMode, .followSelectedTab)

        let pluginA = MockIslandPlugin(
            id: "plugin.a",
            name: "Alpha",
            symbolName: "a.circle",
            defaultOrder: 0,
            compactLeading: true,
            compactTrailing: true
        )
        let pluginB = MockIslandPlugin(
            id: "plugin.b",
            name: "Beta",
            symbolName: "b.circle",
            defaultOrder: 1,
            compactLeading: true,
            compactTrailing: true
        )

        firstRegistry.register(pluginA)
        firstRegistry.register(pluginB)

        XCTAssertEqual(firstRegistry.selectedTabID, "plugin.a")
        XCTAssertEqual(firstRegistry.compactLeadingPlugin?.id, "plugin.a")
        XCTAssertEqual(firstRegistry.compactTrailingPlugin?.id, "plugin.a")

        firstRegistry.selectTab("plugin.b")
        XCTAssertEqual(firstRegistry.selectedTabID, "plugin.b")
        XCTAssertEqual(firstRegistry.compactLeadingPlugin?.id, "plugin.b")
        XCTAssertEqual(firstRegistry.compactTrailingPlugin?.id, "plugin.b")

        // Compact surface activates ONLY the selected tab (with isSelectedTab == false), leaving others hidden.
        firstRegistry.setSurface(.notchCompact, active: true)
        XCTAssertEqual(pluginB.lastVisibility?.isVisible, true)
        XCTAssertEqual(pluginB.lastVisibility?.isSelectedTab, false)
        XCTAssertEqual(pluginA.lastVisibility?.isVisible, false)
        XCTAssertEqual(pluginA.lastVisibility?.isSelectedTab, false)

        // Switching selected tab while collapsed transfers compact visibility immediately.
        firstRegistry.selectTab("plugin.a")
        XCTAssertEqual(pluginA.lastVisibility?.isVisible, true)
        XCTAssertEqual(pluginA.lastVisibility?.isSelectedTab, false)
        XCTAssertEqual(pluginB.lastVisibility?.isVisible, false)
        XCTAssertEqual(pluginB.lastVisibility?.isSelectedTab, false)

        firstRegistry.selectTab("plugin.b")
        XCTAssertEqual(firstRegistry.selectedTabID, "plugin.b")

        // Relaunch with staggered registration: registering plugin.a first must NOT clobber saved plugin.b.
        let secondRegistry = PluginRegistry(
            userDefaults: defaults,
            keyPrefix: "test.compact.follow"
        )
        let reloadedA = MockIslandPlugin(
            id: "plugin.a",
            name: "Alpha",
            symbolName: "a.circle",
            defaultOrder: 0,
            compactLeading: true,
            compactTrailing: true
        )
        let reloadedB = MockIslandPlugin(
            id: "plugin.b",
            name: "Beta",
            symbolName: "b.circle",
            defaultOrder: 1,
            compactLeading: true,
            compactTrailing: true
        )
        secondRegistry.register(reloadedA)
        XCTAssertEqual(
            defaults.string(forKey: "test.compact.follow.selectedTab.v1"),
            "plugin.b",
            "Registering plugin.a first must not overwrite the persisted selectedTabID"
        )

        secondRegistry.register(reloadedB)
        XCTAssertEqual(secondRegistry.selectedTabID, "plugin.b")
        XCTAssertEqual(secondRegistry.selectedPlugin?.id, "plugin.b")
        XCTAssertEqual(secondRegistry.compactSlotMode, .followSelectedTab)
        XCTAssertEqual(secondRegistry.compactLeadingPlugin?.id, "plugin.b")
        XCTAssertEqual(secondRegistry.compactTrailingPlugin?.id, "plugin.b")

        // Explicit custom compact assignment switches mode to .custom and persists; reverting returns to follow mode.
        secondRegistry.setCompactTrailingPluginID("plugin.a")
        XCTAssertEqual(secondRegistry.compactSlotMode, .custom)
        XCTAssertEqual(secondRegistry.compactTrailingPlugin?.id, "plugin.a")

        let thirdRegistry = PluginRegistry(
            userDefaults: defaults,
            keyPrefix: "test.compact.follow"
        )
        thirdRegistry.register(
            MockIslandPlugin(id: "plugin.a", name: "Alpha", symbolName: "a.circle", defaultOrder: 0, compactLeading: true, compactTrailing: true)
        )
        thirdRegistry.register(
            MockIslandPlugin(id: "plugin.b", name: "Beta", symbolName: "b.circle", defaultOrder: 1, compactLeading: true, compactTrailing: true)
        )
        XCTAssertEqual(thirdRegistry.compactSlotMode, .custom)
        XCTAssertEqual(thirdRegistry.compactTrailingPlugin?.id, "plugin.a")

        thirdRegistry.setCompactSlotMode(.followSelectedTab)
        XCTAssertEqual(thirdRegistry.compactSlotMode, .followSelectedTab)
        XCTAssertEqual(thirdRegistry.compactLeadingPlugin?.id, "plugin.b")
        XCTAssertEqual(thirdRegistry.compactTrailingPlugin?.id, "plugin.b")
    }

    @MainActor
    func testAllBuiltInPluginsProvideCompactLeadingTrailingAndPeekViews() throws {
        let suiteName = "PluginCoreTests.BuiltInCompact.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("PluginCoreTests-Home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let model = AppModel(
            discovery: StaticPluginTestDiscovery(processes: []),
            settingsStore: InMemoryMixerSettingsStore(initial: [:]),
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults
        )
        defer { model.stopAllAudioPreservingPreferences() }

        let audioPlugin = AudioMixerPlugin(model: model, nowPlayingProvider: UnavailableNowPlayingProvider())
        let aiStore = AICodingStore(
            defaults: defaults,
            magpieClient: StaticMagpieClient(result: .disconnected(reason: "offline")),
            localParser: MutableLocalSessionParser(),
            directQuotaProvider: EmptyDirectQuotaProvider()
        )
        let aiPlugin = AICodingPlugin(store: aiStore)
        let sysPlugin = SystemMonitorPlugin(
            store: SystemMonitorStore(sampler: NoOpSystemTelemetrySampler(), defaults: defaults)
        )
        let quickStore = QuickSwitchesStore(
            keepAwake: KeepAwakeController(backend: MockPluginPowerAssertionBackend()),
            microphoneMute: MicrophoneMuteController(backend: NoOpPluginMicrophoneMuteBackend()),
            systemToggles: SystemToggleService(
                commandRunner: NoOpPluginCommandRunner(),
                preferences: NoOpPluginSystemPreferencesBackend()
            ),
            screenClean: ScreenCleanOverlayController(presenter: NoOpPluginScreenCleanPresenter()),
            preferencesStore: UserDefaultsQuickSwitchesPreferencesStore(defaults: defaults, key: "quick-prefs")
        )
        let quickPlugin = QuickSwitchesPlugin(store: quickStore, defaults: defaults)
        let smartStore = SmartCleanerStore(
            homeDirectory: tempHome,
            whitelistStore: CleanerWhitelistStore(
                fileURL: tempHome.appendingPathComponent("whitelist.json"),
                homeDirectory: tempHome
            ),
            auditLogStore: CleanerAuditLogStore(fileURL: tempHome.appendingPathComponent("audit.json")),
            defaults: defaults,
            categoriesDefaultsKey: "smart.categories"
        )
        let smartPlugin = SmartCleanerPlugin(store: smartStore)

        let allPlugins: [any IslandPlugin] = [
            audioPlugin,
            aiPlugin,
            sysPlugin,
            quickPlugin,
            smartPlugin
        ]

        for plugin in allPlugins {
            XCTAssertNotNil(plugin.makeCompactLeadingView(), "\(plugin.id) missing compact leading view")
            XCTAssertNotNil(plugin.makeCompactTrailingView(), "\(plugin.id) missing compact trailing view")
            XCTAssertNotNil(plugin.makeCompactPeekView(), "\(plugin.id) missing compact peek view")
        }
    }

    @MainActor
    func testNowPlayingProviderParsersChannelResolverAndMonitorControls() async throws {
        // 1. Distributed notifications: Apple Music Playing / Paused / Stopped + Spotify
        let musicPlaying = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseDistributedNotification(
                name: "com.apple.Music.playerInfo",
                userInfo: [
                    "Player State": "Playing",
                    "Name": "Clair de Lune",
                    "Artist": "Debussy",
                    "Album": "Suite bergamasque",
                    "Total Time": NSNumber(value: 300_000)
                ]
            )
        )
        XCTAssertEqual(musicPlaying.bundleID, SystemMediaNowPlayingProvider.appleMusicBundleID)
        XCTAssertEqual(musicPlaying.snapshot?.title, "Clair de Lune")
        XCTAssertEqual(musicPlaying.snapshot?.artist, "Debussy")
        XCTAssertEqual(musicPlaying.snapshot?.isPlaying, true)
        XCTAssertEqual(musicPlaying.snapshot?.durationSeconds ?? -1, 300.0, accuracy: 0.01)

        let musicPaused = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseDistributedNotification(
                name: "com.apple.Music.playerInfo",
                userInfo: [
                    "Player State": "Paused",
                    "Name": "Clair de Lune"
                ]
            )
        )
        XCTAssertEqual(musicPaused.snapshot?.isPlaying, false)

        let musicStopped = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseDistributedNotification(
                name: "com.apple.Music.playerInfo",
                userInfo: [
                    "Player State": "Stopped",
                    "Name": "Clair de Lune"
                ]
            )
        )
        XCTAssertNil(musicStopped.snapshot)

        let spotifyPlaying = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseDistributedNotification(
                name: "com.spotify.client.PlaybackStateChanged",
                userInfo: [
                    "Player State": "Playing",
                    "Name": "Veridis Quo",
                    "Artist": "Daft Punk",
                    "Duration": NSNumber(value: 345)
                ]
            )
        )
        XCTAssertEqual(spotifyPlaying.bundleID, SystemMediaNowPlayingProvider.spotifyBundleID)
        XCTAssertEqual(spotifyPlaying.snapshot?.title, "Veridis Quo")
        XCTAssertEqual(spotifyPlaying.snapshot?.isPlaying, true)

        // 2. AppleScript output parsers
        let parsedMusic = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseAppleScriptOutput(
                "playing\nReverie\nDebussy\nClassics\n240\n32.5",
                bundleID: SystemMediaNowPlayingProvider.appleMusicBundleID,
                appDisplayName: "Music"
            )
        )
        XCTAssertTrue(parsedMusic.isPlaying)
        XCTAssertEqual(parsedMusic.title, "Reverie")
        XCTAssertEqual(parsedMusic.durationSeconds ?? -1, 240, accuracy: 0.01)
        XCTAssertEqual(parsedMusic.elapsedSeconds ?? -1, 32.5, accuracy: 0.01)

        let parsedSpotify = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseAppleScriptOutput(
                "paused\nInstant Crush\nDaft Punk\nRAM\n337560\n12.0",
                bundleID: SystemMediaNowPlayingProvider.spotifyBundleID,
                appDisplayName: "Spotify"
            )
        )
        XCTAssertFalse(parsedSpotify.isPlaying)
        XCTAssertEqual(parsedSpotify.durationSeconds ?? -1, 337.56, accuracy: 0.01)
        XCTAssertNil(
            SystemMediaNowPlayingProvider.parseAppleScriptOutput(
                "STOPPED",
                bundleID: SystemMediaNowPlayingProvider.appleMusicBundleID,
                appDisplayName: "Music"
            )
        )

        // 3. AudioMediaChannelResolver priority: media player > browser > generic app (running outputs only)
        let stoppedMusic = AppChannelSnapshot(
            id: "com.apple.Music",
            bundleID: "com.apple.Music",
            displayName: "Music",
            processObjectIDs: [1],
            processIDs: [101],
            isRunningOutput: false
        )
        let runningGeneric = AppChannelSnapshot(
            id: "com.example.App",
            bundleID: "com.example.App",
            displayName: "App",
            processObjectIDs: [2],
            processIDs: [102],
            isRunningOutput: true
        )
        let runningBrowser = AppChannelSnapshot(
            id: "com.google.Chrome",
            bundleID: "com.google.Chrome",
            displayName: "Google Chrome",
            processObjectIDs: [3],
            processIDs: [103],
            isRunningOutput: true
        )
        let runningSpotify = AppChannelSnapshot(
            id: "com.spotify.client",
            bundleID: "com.spotify.client",
            displayName: "Spotify",
            processObjectIDs: [4],
            processIDs: [104],
            isRunningOutput: true
        )

        XCTAssertEqual(
            AudioMediaChannelResolver.activeMediaChannel(in: [stoppedMusic, runningGeneric, runningBrowser])?.id,
            "com.google.Chrome"
        )
        XCTAssertEqual(
            AudioMediaChannelResolver.activeMediaChannel(in: [runningGeneric, runningBrowser, runningSpotify])?.id,
            "com.spotify.client"
        )
        XCTAssertNil(AudioMediaChannelResolver.activeMediaChannel(in: [stoppedMusic]))

        // 4. NowPlayingMonitor visibility refresh + sendCommand optimistic & permission feedback
        let controllableProvider = ControllableMockNowPlayingProvider()
        controllableProvider.nextSnapshot = NowPlayingSnapshot(
            title: "Midnight City",
            artist: "M83",
            appDisplayName: "Music",
            bundleID: SystemMediaNowPlayingProvider.appleMusicBundleID,
            isPlaying: true
        )
        let monitor = NowPlayingMonitor(provider: controllableProvider)
        monitor.setVisibility(isVisible: true, isSelectedTab: false)
        for _ in 0..<20 where monitor.currentTrack == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(monitor.currentTrack?.title, "Midnight City")

        controllableProvider.nextCommandResult = .succeeded(optimisticIsPlaying: false)
        monitor.sendCommand(.togglePlayPause, preferredBundleID: nil)
        for _ in 0..<20 where monitor.isSendingCommand {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controllableProvider.sentCommands.map(\.command), [.togglePlayPause])
        XCTAssertEqual(monitor.currentTrack?.isPlaying, false)

        controllableProvider.nextCommandResult = .permissionRequired(
            .automation(appName: "Music"),
            "请在系统设置中允许控制 Music"
        )
        monitor.sendCommand(.nextTrack, preferredBundleID: nil)
        for _ in 0..<20 where monitor.isSendingCommand {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(monitor.controlFeedbackMessage, "请在系统设置中允许控制 Music")
        XCTAssertEqual(monitor.missingPermission, .automation(appName: "Music"))
    }

    @MainActor
    func testLiveMediaAutoTakeoverOverridesCompactAndPeekAndRestoresOriginalTab() throws {
        let suiteName = "PluginCoreTests.MediaTakeover.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(
            discovery: StaticPluginTestDiscovery(processes: []),
            settingsStore: InMemoryMixerSettingsStore(initial: [:]),
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults,
            registersDefaultPlugins: false
        )
        defer {
            model.pluginRegistry.disableAllForTermination()
            model.stopAllAudioPreservingPreferences()
        }

        let audioPlugin = AudioMixerPlugin(
            model: model,
            nowPlayingProvider: UnavailableNowPlayingProvider(),
            takeoverReleaseDelay: .zero
        )
        let sysPlugin = MockIslandPlugin(
            id: "plugin.sys",
            name: "系统监控",
            symbolName: "cpu",
            defaultOrder: 1,
            compactLeading: true,
            compactTrailing: true
        )

        model.pluginRegistry.register(audioPlugin)
        model.pluginRegistry.register(sysPlugin)
        model.pluginRegistry.selectTab("plugin.sys")
        model.pluginRegistry.setSurface(.notchCompact, active: true)

        XCTAssertTrue(model.pluginRegistry.autoTakeoverCompactOnMusic)
        XCTAssertEqual(model.pluginRegistry.selectedTabID, "plugin.sys")
        XCTAssertEqual(model.pluginRegistry.compactLeadingPlugin?.id, "plugin.sys")
        XCTAssertEqual(model.pluginRegistry.compactTrailingPlugin?.id, "plugin.sys")
        XCTAssertEqual(model.pluginRegistry.compactPeekPlugin?.id, "plugin.sys")

        // Music playback activates compact & peek takeover without clobbering stored selectedTabID.
        model.pluginRegistry.setLiveMediaTakeoverActive(true)
        XCTAssertEqual(model.pluginRegistry.compactLeadingPlugin?.id, AudioMixerPlugin.pluginID)
        XCTAssertEqual(model.pluginRegistry.compactTrailingPlugin?.id, AudioMixerPlugin.pluginID)
        XCTAssertEqual(model.pluginRegistry.compactPeekPlugin?.id, AudioMixerPlugin.pluginID)
        XCTAssertEqual(defaults.string(forKey: "notchmixer.plugins.selectedTab.v1"), "plugin.sys")

        // Expanding during live takeover opens directly on AudioMixer without overwriting saved tab.
        model.pluginRegistry.prepareForCompactExpand()
        model.pluginRegistry.setSurface(.notchExpanded, active: true)
        model.pluginRegistry.setSurface(.notchCompact, active: false)
        XCTAssertEqual(model.pluginRegistry.selectedPlugin?.id, AudioMixerPlugin.pluginID)
        XCTAssertEqual(defaults.string(forKey: "notchmixer.plugins.selectedTab.v1"), "plugin.sys")

        // Pausing while expanded does not yank the user's open panel; collapsing afterward restores plugin.sys.
        model.pluginRegistry.setLiveMediaTakeoverActive(false)
        XCTAssertEqual(model.pluginRegistry.selectedPlugin?.id, AudioMixerPlugin.pluginID)

        model.pluginRegistry.setSurface(.notchExpanded, active: false)
        model.pluginRegistry.setSurface(.notchCompact, active: true)
        XCTAssertEqual(model.pluginRegistry.selectedTabID, "plugin.sys")
        XCTAssertEqual(model.pluginRegistry.compactLeadingPlugin?.id, "plugin.sys")
        XCTAssertEqual(model.pluginRegistry.compactPeekPlugin?.id, "plugin.sys")

        // Disabling the toggle suppresses takeover and persists across registry reload.
        model.pluginRegistry.setAutoTakeoverCompactOnMusic(false)
        model.pluginRegistry.setLiveMediaTakeoverActive(true)
        XCTAssertEqual(model.pluginRegistry.compactLeadingPlugin?.id, "plugin.sys")
        XCTAssertEqual(model.pluginRegistry.compactPeekPlugin?.id, "plugin.sys")

        let reloadedRegistry = PluginRegistry(userDefaults: defaults)
        XCTAssertFalse(reloadedRegistry.autoTakeoverCompactOnMusic)
    }

    @MainActor
    func testAudioMixerPluginAutoTakeoverRespondsToMusicPlayerChannelsOnly() throws {
        let suiteName = "PluginCoreTests.AudioTakeoverChannels.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let meetingChannel = AppChannelSnapshot(
            id: "com.example.MeetingApp",
            bundleID: "com.example.MeetingApp",
            displayName: "Meeting",
            processObjectIDs: [10],
            processIDs: [1_010],
            isRunningOutput: true
        )
        let browserChannel = AppChannelSnapshot(
            id: "com.google.Chrome",
            bundleID: "com.google.Chrome",
            displayName: "Chrome",
            processObjectIDs: [11],
            processIDs: [1_011],
            isRunningOutput: true
        )
        let qqMusicChannel = AppChannelSnapshot(
            id: "com.tencent.QQMusicMac",
            bundleID: "com.tencent.QQMusicMac",
            displayName: "QQ音乐",
            processObjectIDs: [12],
            processIDs: [1_012],
            isRunningOutput: true
        )

        XCTAssertNil(AudioMediaChannelResolver.activeMusicPlayerChannel(in: [meetingChannel, browserChannel]))
        XCTAssertEqual(
            AudioMediaChannelResolver.activeMusicPlayerChannel(in: [meetingChannel, browserChannel, qqMusicChannel])?.id,
            "com.tencent.QQMusicMac"
        )

        let discovery = MutablePluginTestDiscovery(processes: [])
        let model = AppModel(
            discovery: discovery,
            settingsStore: InMemoryMixerSettingsStore(initial: [:]),
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults,
            registersDefaultPlugins: false
        )
        defer {
            model.pluginRegistry.disableAllForTermination()
            model.stopAllAudioPreservingPreferences()
        }

        let controllableProvider = ControllableMockNowPlayingProvider()
        let audioPlugin = AudioMixerPlugin(
            model: model,
            nowPlayingProvider: controllableProvider,
            takeoverReleaseDelay: .zero
        )
        model.pluginRegistry.register(audioPlugin)
        XCTAssertFalse(model.pluginRegistry.isLiveMediaTakeoverActive)

        // Meeting / browser audio alone does NOT hijack the compact notch.
        discovery.processes = [
            AudioProcessSnapshot(objectID: 10, processID: 1_010, bundleID: "com.example.MeetingApp", displayName: "Meeting", isRunningOutput: true),
            AudioProcessSnapshot(objectID: 11, processID: 1_011, bundleID: "com.google.Chrome", displayName: "Chrome", isRunningOutput: true)
        ]
        model.refresh()
        XCTAssertFalse(model.pluginRegistry.isLiveMediaTakeoverActive)

        // Running QQ Music audio triggers automatic live takeover; stopping releases it cleanly.
        discovery.processes = [
            AudioProcessSnapshot(objectID: 12, processID: 1_012, bundleID: "com.tencent.QQMusicMac", displayName: "QQ音乐", isRunningOutput: true)
        ]
        model.refresh()
        XCTAssertTrue(model.pluginRegistry.isLiveMediaTakeoverActive)

        discovery.processes = []
        model.refresh()
        XCTAssertFalse(model.pluginRegistry.isLiveMediaTakeoverActive)

        // NowPlaying notification updates also drive takeover directly.
        controllableProvider.emit(
            NowPlayingSnapshot(
                title: "稻香",
                artist: "周杰伦",
                appDisplayName: "Music",
                bundleID: SystemMediaNowPlayingProvider.appleMusicBundleID,
                isPlaying: true
            )
        )
        XCTAssertTrue(model.pluginRegistry.isLiveMediaTakeoverActive)

        controllableProvider.emit(nil)
        XCTAssertFalse(model.pluginRegistry.isLiveMediaTakeoverActive)
    }

    @MainActor
    func testAccessibilityMediaBridgeParsersAndPermissionPromptFlow() async throws {
        // 1. Menu title matcher
        XCTAssertEqual(
            SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("播放", for: .togglePlayPause).matched,
            true
        )
        XCTAssertEqual(
            SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("播放", for: .togglePlayPause).optimisticIsPlaying,
            true
        )
        XCTAssertEqual(
            SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("暂停", for: .togglePlayPause).optimisticIsPlaying,
            false
        )
        XCTAssertEqual(
            SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("播放/暂停", for: .togglePlayPause).matched,
            true
        )
        XCTAssertNil(
            SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("播放/暂停", for: .togglePlayPause).optimisticIsPlaying
        )
        XCTAssertTrue(SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("上一首", for: .previousTrack).matched)
        XCTAssertTrue(SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("下一首", for: .nextTrack).matched)
        XCTAssertTrue(SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("Play", for: .togglePlayPause).optimisticIsPlaying == true)
        XCTAssertTrue(SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("Pause", for: .togglePlayPause).optimisticIsPlaying == false)
        XCTAssertTrue(SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("Previous", for: .previousTrack).matched)
        XCTAssertTrue(SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("Next", for: .nextTrack).matched)

        XCTAssertFalse(SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("播放列表", for: .togglePlayPause).matched)
        XCTAssertFalse(SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("播放模式", for: .togglePlayPause).matched)
        XCTAssertFalse(SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("随机播放", for: .togglePlayPause).matched)
        XCTAssertFalse(SystemMediaNowPlayingProvider.matchPlaybackMenuTitle("Playback", for: .togglePlayPause).matched)

        // 2. Track title & artist parser
        let pair = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("晴天 - 周杰伦", appDisplayName: "QQ音乐")
        )
        XCTAssertEqual(pair.title, "晴天")
        XCTAssertEqual(pair.artist, "周杰伦")

        let stripped = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("晴天 - 周杰伦 - QQ音乐", appDisplayName: "QQ音乐")
        )
        XCTAssertEqual(stripped.title, "晴天")
        XCTAssertEqual(stripped.artist, "周杰伦")

        let middot = try XCTUnwrap(
            SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("Midnight City · M83", appDisplayName: "Spotify")
        )
        XCTAssertEqual(middot.title, "Midnight City")
        XCTAssertEqual(middot.artist, "M83")

        XCTAssertNil(SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("QQ音乐", appDisplayName: "QQ音乐"))
        XCTAssertNil(SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("QQ 音乐", appDisplayName: "QQ音乐"))
        XCTAssertNil(SystemMediaNowPlayingProvider.parseTrackTitleAndArtist("", appDisplayName: "QQ音乐"))

        // 3. Unauthorized sendCommand prompts Accessibility & Monitor clears once trusted
        let trustedState = MutableBoolBox(false)
        var promptCount = 0
        var openedURLs: [URL] = []
        var postedMediaKeys: [NowPlayingCommand] = []
        let mockBridge = MockAccessibilityMediaPlayerBridge()

        let provider = SystemMediaNowPlayingProvider(
            commandRunner: NoOpPluginCommandRunner(),
            runningBundleIDsProvider: { ["com.tencent.QQMusicMac"] },
            automationPermissionChecker: { _ in false },
            mediaKeyPoster: { command in
                postedMediaKeys.append(command)
                return true
            },
            accessibilityTrustedProvider: { trustedState.value },
            accessibilityPromptHandler: { promptCount += 1 },
            settingsURLOpener: { openedURLs.append($0) },
            axBridge: mockBridge
        )
        let monitor = NowPlayingMonitor(provider: provider)
        XCTAssertFalse(monitor.hasAccessibilityPermission)

        monitor.sendCommand(.togglePlayPause, preferredBundleID: "com.tencent.QQMusicMac")
        for _ in 0..<20 where monitor.isSendingCommand {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(promptCount, 1)
        XCTAssertEqual(monitor.missingPermission, .accessibility)
        XCTAssertTrue(postedMediaKeys.isEmpty)

        monitor.requestPermission(.accessibility)
        XCTAssertEqual(promptCount, 2)
        XCTAssertEqual(
            openedURLs.last?.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )

        // Flip permission -> refreshNow clears missingPermission & populates AX track
        trustedState.value = true
        mockBridge.snapshotToReturn = NowPlayingSnapshot(
            title: "七里香",
            artist: "周杰伦",
            appDisplayName: "QQ音乐",
            bundleID: "com.tencent.QQMusicMac",
            isPlaying: true
        )
        await monitor.refreshNow()
        XCTAssertTrue(monitor.hasAccessibilityPermission)
        XCTAssertNil(monitor.missingPermission)
        XCTAssertNil(monitor.controlFeedbackMessage)
        XCTAssertEqual(monitor.currentTrack?.title, "七里香")

        // 4. When authorized, AX bridge controls third-party player first; falls back to mediaKeyPoster on nil
        mockBridge.commandResultToReturn = .succeeded(optimisticIsPlaying: false)
        monitor.sendCommand(.togglePlayPause, preferredBundleID: "com.tencent.QQMusicMac")
        for _ in 0..<20 where monitor.isSendingCommand {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(mockBridge.performedCommands.map(\.command), [.togglePlayPause])
        XCTAssertEqual(monitor.currentTrack?.isPlaying, false)
        XCTAssertTrue(postedMediaKeys.isEmpty)

        mockBridge.commandResultToReturn = nil
        monitor.sendCommand(.nextTrack, preferredBundleID: "com.tencent.QQMusicMac")
        for _ in 0..<20 where monitor.isSendingCommand {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(postedMediaKeys, [.nextTrack])
    }

    func testSelectTabNotifiesListenersBeforeVisibilityAndKeepsCachedTabListsConsistent() {
        let suiteName = "PluginCoreTests.TabSwitchOrder.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Expected suite defaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let registry = PluginRegistry(userDefaults: defaults, keyPrefix: "test.taborder")
        var events: [String] = []

        let spyA = TabOrderSpyPlugin(id: "spy.a", name: "Spy A", order: 0) { events.append($0) }
        let spyB = TabOrderSpyPlugin(id: "spy.b", name: "Spy B", order: 1) { events.append($0) }
        registry.register(spyA)
        registry.register(spyB)
        registry.setSurface(.menuBarPanel, active: true)
        XCTAssertEqual(registry.tabPlugins.map(\.id), ["spy.a", "spy.b"])

        events.removeAll()
        let token = registry.addTabSelectionListener { newID in
            events.append("listener:\(newID ?? "nil")")
            registry.notifyInteractionSuspensionChanged(true)
        }
        defer { registry.removeTabSelectionListener(token) }

        var settingsChanges = 0
        let cancellable = registry.$isShowingSettings.dropFirst().sink { _ in settingsChanges += 1 }
        defer { cancellable.cancel() }

        registry.selectTab("spy.b")
        XCTAssertEqual(settingsChanges, 0, "Selecting a tab while settings are closed must not publish redundant isShowingSettings changes")
        XCTAssertEqual(
            Array(events.prefix(2)),
            ["listener:spy.b", "suspend:spy.a:true"]
        )
        XCTAssertTrue(events.contains("suspend:spy.b:true"))
        let listenerIdx = events.firstIndex(of: "listener:spy.b") ?? .max
        let bVisIdx = events.firstIndex(of: "vis:spy.b:true:true") ?? -1
        XCTAssertLessThan(listenerIdx, bVisIdx)

        registry.setEnabled(false, for: "spy.a")
        XCTAssertEqual(registry.tabPlugins.map(\.id), ["spy.b"])
        XCTAssertEqual(registry.enabledPlugins.map(\.id), ["spy.b"])

        registry.disableAllForTermination()
        XCTAssertTrue(registry.enabledPlugins.isEmpty)
        XCTAssertTrue(registry.tabPlugins.isEmpty)
    }

    func testNowPlayingMonitorDefersPermissionCheckOffVisibilityTickAndResumesOnUnsuspend() async throws {
        let trustState = LockedTrustSpy(initial: true)
        let mockBridge = MockAccessibilityMediaPlayerBridge()
        mockBridge.snapshotToReturn = NowPlayingSnapshot(
            title: "稻香",
            artist: "周杰伦",
            appDisplayName: "QQ音乐",
            bundleID: "com.tencent.QQMusicMac",
            isPlaying: true
        )
        let provider = SystemMediaNowPlayingProvider(
            commandRunner: NoOpPluginCommandRunner(),
            runningBundleIDsProvider: { ["com.tencent.QQMusicMac"] },
            automationPermissionChecker: { _ in false },
            mediaKeyPoster: { _ in true },
            accessibilityTrustedProvider: { trustState.checkTrust() },
            accessibilityPromptHandler: {},
            settingsURLOpener: { _ in },
            axBridge: mockBridge
        )
        let monitor = NowPlayingMonitor(provider: provider, transitionSettleDelay: .milliseconds(60))
        let checksAfterInit = trustState.totalChecks

        monitor.setSuspended(true)
        monitor.setVisibility(isVisible: true, isSelectedTab: true)
        XCTAssertEqual(trustState.totalChecks, checksAfterInit, "Visibility tick must not block @MainActor checking accessibility trust")

        monitor.setSuspended(false)
        for _ in 0..<40 where monitor.currentTrack == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(monitor.currentTrack?.title, "稻香")
        XCTAssertGreaterThan(trustState.totalChecks, checksAfterInit)
        XCTAssertGreaterThan(trustState.offMainThreadChecks, 0)
    }

    func testPluginAppIconCacheReturnsNilSynchronouslyOnMiss() {
        let missing = PluginAppIconCache.shared.cachedIcon(bundleID: "com.example.nonexistent.\(UUID().uuidString)")
        XCTAssertNil(missing)
    }
}

private final class LockedTrustSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var trusted: Bool
    private var total = 0
    private var offMain = 0

    init(initial: Bool) {
        self.trusted = initial
    }

    var totalChecks: Int { lock.withLock { total } }
    var offMainThreadChecks: Int { lock.withLock { offMain } }

    func checkTrust() -> Bool {
        let isMain = Thread.isMainThread
        return lock.withLock {
            total += 1
            if !isMain { offMain += 1 }
            return trusted
        }
    }
}

@MainActor
private final class TabOrderSpyPlugin: IslandPlugin {
    let id: String
    let metadata: PluginMetadata
    let panelLayoutSpec: PluginPanelLayoutSpec?
    let hasCompactLeadingView = false
    let hasCompactTrailingView = false
    let hasSettingsView = false
    private let record: (String) -> Void

    init(id: String, name: String, order: Int, record: @escaping (String) -> Void) {
        self.id = id
        self.metadata = PluginMetadata(name: name, symbolName: "sparkles", summary: name, defaultEnabled: true, defaultOrder: order)
        self.panelLayoutSpec = PluginPanelLayoutSpec(preferredWidth: 468) { 300 }
        self.record = record
    }

    func onEnable(context _: PluginContext) {}
    func onDisable() {}
    func onSurfaceVisibilityChanged(isVisible: Bool, isSelectedTab: Bool) {
        record("vis:\(id):\(isVisible):\(isSelectedTab)")
    }
    func onInteractionSuspensionChanged(isSuspended: Bool) {
        record("suspend:\(id):\(isSuspended)")
    }
}

private final class MutablePluginTestDiscovery: AudioProcessDiscovering, @unchecked Sendable {
    var processes: [AudioProcessSnapshot]

    init(processes: [AudioProcessSnapshot]) {
        self.processes = processes
    }

    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        processes
    }
}

private final class MutableBoolBox: @unchecked Sendable {
    var value: Bool
    init(_ value: Bool) { self.value = value }
}

@MainActor
private final class MockAccessibilityMediaPlayerBridge: AccessibilityMediaPlayerBridging {
    var snapshotToReturn: NowPlayingSnapshot?
    var commandResultToReturn: NowPlayingCommandResult?
    private(set) var performedCommands: [(command: NowPlayingCommand, bundleID: String)] = []

    func inspectPlayer(bundleID: String, appDisplayName: String) -> NowPlayingSnapshot? {
        snapshotToReturn
    }

    func performCommand(_ command: NowPlayingCommand, bundleID: String) -> NowPlayingCommandResult? {
        performedCommands.append((command, bundleID))
        return commandResultToReturn
    }
}

private struct NoOpSystemTelemetrySampler: SystemTelemetrySampling {
    func sampleAll(sortMode: ProcessSortMode, enableThermalProbe: Bool) async -> SystemMonitorSnapshot {
        SystemMonitorSnapshot(
            timestamp: Date(),
            cpu: .empty,
            memory: .empty,
            network: .empty,
            power: .empty,
            peripherals: [],
            processes: .empty,
            thermal: .unavailable
        )
    }

    func quit(app: AggregatedAppUsage, force: Bool) async -> Result<Int, ProcessTerminationError> {
        .success(1)
    }
}

@MainActor
private final class ControllableMockNowPlayingProvider: NowPlayingProviding {
    let isSupported = true
    let supportsPlaybackControl = true
    var nextSnapshot: NowPlayingSnapshot?
    var nextCommandResult: NowPlayingCommandResult = .succeeded(optimisticIsPlaying: nil)
    private var onChange: (@MainActor (NowPlayingSnapshot?) -> Void)?
    private(set) var sentCommands: [(command: NowPlayingCommand, preferredBundleID: String?)] = []

    func startObservingChanges(onChange: @escaping @MainActor (NowPlayingSnapshot?) -> Void) {
        self.onChange = onChange
    }

    func stopObservingChanges() {
        onChange = nil
    }

    func emit(_ snapshot: NowPlayingSnapshot?) {
        nextSnapshot = snapshot
        onChange?(snapshot)
    }

    func fetchNowPlaying() async -> NowPlayingSnapshot? {
        nextSnapshot
    }

    func sendCommand(
        _ command: NowPlayingCommand,
        preferredBundleID: String?
    ) async -> NowPlayingCommandResult {
        sentCommands.append((command, preferredBundleID))
        return nextCommandResult
    }
}

private struct StaticMagpieClient: MagpieGatewayClientProtocol {
    let result: MagpieFetchResult

    func fetchSnapshot(baseURL: URL, now: Date) async -> MagpieFetchResult {
        result
    }
}

private actor MutableLocalSessionParser: LocalAgentSessionParsing {
    private var result: LocalAgentScanResult = .empty

    func setResult(_ result: LocalAgentScanResult) {
        self.result = result
    }

    func scan(now: Date) async -> LocalAgentScanResult {
        result
    }
}

private final class MockPluginPowerAssertionBackend: PowerAssertionBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var nextID: UInt32 = 1
    private var activeIDs: Set<UInt32> = []

    var activeAssertionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeIDs.count
    }

    func createAssertion(type: KeepAwakeAssertionType, reason: String) throws -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        let id = nextID
        nextID += 1
        activeIDs.insert(id)
        return id
    }

    func releaseAssertion(id: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        activeIDs.remove(id)
    }
}

private struct NoOpPluginMicrophoneMuteBackend: MicrophoneMuteBackend {
    func defaultInputDevice() -> InputDeviceDescriptor? { nil }
    func readMute(deviceID: UInt32) throws -> Bool { false }
    func writeMute(_ muted: Bool, deviceID: UInt32) throws {}
    func readScalarVolume(deviceID: UInt32) throws -> Float { 0 }
    func writeScalarVolume(_ volume: Float, deviceID: UInt32) throws {}
    func startObserving(onChange: @escaping @Sendable () -> Void) {}
    func stopObserving() {}
}

private struct NoOpPluginCommandRunner: CommandRunning {
    func run(executablePath: String, arguments: [String], timeout: TimeInterval) async throws -> CommandOutput {
        CommandOutput(exitCode: 0, stdout: "", stderr: "")
    }
}

private struct NoOpPluginSystemPreferencesBackend: SystemPreferencesBackend {
    func readBool(domain: String, key: String, defaultValue: Bool) -> Bool { defaultValue }
    func writeBool(domain: String, key: String, value: Bool) {}
    func isDarkModeEnabled() -> Bool { false }
    func isLowPowerModeEnabled() -> Bool { false }
    @MainActor func isFinderRunning() -> Bool { false }
    @MainActor func openURL(_ url: URL) -> Bool { false }
}

@MainActor
private final class NoOpPluginScreenCleanPresenter: ScreenCleanOverlayPresenting {
    func presentOverlays(
        state: ScreenCleanOverlayState,
        onDismissRequested: @escaping @MainActor @Sendable () -> Void
    ) {}

    func dismissOverlays() {}
}
