import CoreAudio
import os
import XCTest
@testable import NotchMixer

@MainActor
final class AppModelTests: XCTestCase {
    func testShowsRunningAndPreviouslyControlledChannelsOnly() {
        let model = makeModel()

        XCTAssertEqual(model.visibleChannels.map(\.displayName), ["Meeting", "Music"])
        XCTAssertEqual(model.runningOutputCount, 1)
        XCTAssertEqual(model.control(for: model.visibleChannels[1]).volume, 0.55)
    }

    func testDiagnosticsContainsHealthButNoAudioContent() {
        let model = makeModel()

        let report = model.diagnosticsReport()

        XCTAssertTrue(report.contains("Voice Contro1 diagnostics"))
        XCTAssertTrue(report.contains("com.example.meeting"))
        XCTAssertTrue(report.contains("health=native"))
    }

    func testDuplicateInstanceCanLoadSettingsWithoutRestoringAudioTaps() {
        let discovery = StaticAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 103,
                processID: 1_003,
                bundleID: "com.example.music",
                displayName: "Music",
                isRunningOutput: true
            )
        ])
        let settings = StaticMixerSettingsStore(settings: [
            "com.example.music": StoredMixerSetting(volume: 0.55, isMuted: false, isEnabled: true)
        ])

        let model = AppModel(
            discovery: discovery,
            settingsStore: settings,
            startsMonitoring: false,
            restoresStoredChannels: false
        )

        XCTAssertFalse(model.hasControlledChannels)
        XCTAssertEqual(model.control(for: model.visibleChannels[0]).health, .native)
        XCTAssertEqual(model.control(for: model.visibleChannels[0]).volume, 0.55)
    }

    func testFavoritesSortFirstAndIgnoredAppsDisappear() throws {
        let discovery = StaticAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 110,
                processID: 1_010,
                bundleID: "com.example.meeting",
                displayName: "Meeting",
                isRunningOutput: true
            ),
            AudioProcessSnapshot(
                objectID: 111,
                processID: 1_011,
                bundleID: "com.example.music",
                displayName: "Music",
                isRunningOutput: false
            )
        ])
        let settings = StaticMixerSettingsStore(settings: [
            "com.example.music": StoredMixerSetting(
                volume: 0.5,
                isMuted: false,
                isEnabled: false,
                isFavorite: true
            )
        ])
        let model = AppModel(
            discovery: discovery,
            settingsStore: settings,
            startsMonitoring: false,
            restoresStoredChannels: false
        )

        XCTAssertEqual(model.visibleChannels.map(\.displayName), ["Music", "Meeting"])
        let music = try XCTUnwrap(model.visibleChannels.first)
        model.ignore(music)
        XCTAssertEqual(model.visibleChannels.map(\.displayName), ["Meeting"])

        model.unignore(music)
        XCTAssertEqual(model.visibleChannels.map(\.displayName), ["Meeting", "Music"])
    }

    func testExplicitFalseFavoriteDoesNotBreakRunningFirstSort() {
        let discovery = StaticAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 120,
                processID: 1_020,
                bundleID: "com.example.idle",
                displayName: "A Idle",
                isRunningOutput: false
            ),
            AudioProcessSnapshot(
                objectID: 121,
                processID: 1_021,
                bundleID: "com.example.playing",
                displayName: "Z Playing",
                isRunningOutput: true
            )
        ])
        let settings = StaticMixerSettingsStore(settings: [
            "com.example.idle": StoredMixerSetting(
                volume: 1,
                isMuted: false,
                isEnabled: false,
                isFavorite: false,
                lastUsedAt: Date()
            )
        ])
        let model = AppModel(
            discovery: discovery,
            settingsStore: settings,
            startsMonitoring: false,
            restoresStoredChannels: false
        )

        XCTAssertEqual(
            model.visibleChannels.map(\.displayName),
            ["Z Playing", "A Idle"]
        )
    }

    func testMultipleRunningChannelsKeepStableNameOrderInsteadOfRecentControlOrder() {
        let now = Date()
        let discovery = StaticAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 122,
                processID: 1_022,
                bundleID: "com.example.dia",
                displayName: "Dia",
                isRunningOutput: true
            ),
            AudioProcessSnapshot(
                objectID: 123,
                processID: 1_023,
                bundleID: "com.example.qqmusic",
                displayName: "QQ 音乐",
                isRunningOutput: true
            )
        ])
        let settings = StaticMixerSettingsStore(settings: [
            "com.example.dia": StoredMixerSetting(
                volume: 0.7,
                isMuted: false,
                isEnabled: true,
                lastUsedAt: now.addingTimeInterval(-30)
            ),
            "com.example.qqmusic": StoredMixerSetting(
                volume: 0.8,
                isMuted: false,
                isEnabled: true,
                lastUsedAt: now.addingTimeInterval(-10)
            )
        ])
        let model = AppModel(
            discovery: discovery,
            settingsStore: settings,
            startsMonitoring: false,
            restoresStoredChannels: false
        )

        XCTAssertEqual(model.visibleChannels.map(\.displayName), ["Dia", "QQ 音乐"])
    }

    func testOutputDeviceMenuIgnoresUnrelatedActionRefreshesButTracksDeviceState() {
        let builtIn = HALAudioOutputDevice.Snapshot(
            objectID: 101,
            uid: "built-in",
            name: "MacBook Pro扬声器",
            isDefault: true,
            kind: .laptop
        )
        let first = OutputDeviceMenu(
            devices: [builtIn],
            currentUID: builtIn.uid,
            currentName: builtIn.name,
            currentKind: builtIn.kind,
            onSelect: { _ in }
        )
        let unrelatedRefresh = OutputDeviceMenu(
            devices: [builtIn],
            currentUID: builtIn.uid,
            currentName: builtIn.name,
            currentKind: builtIn.kind,
            onSelect: { _ in XCTFail("Equality must not invoke menu actions") }
        )
        let changedSelection = OutputDeviceMenu(
            devices: [builtIn],
            currentUID: "display",
            currentName: "U27U",
            currentKind: .display,
            onSelect: { _ in }
        )

        XCTAssertEqual(first, unrelatedRefresh)
        XCTAssertNotEqual(first, changedSelection)
    }

    func testManualOutputSelectionRefreshesImmediatelyAndPreservesRouteOnFailure() {
        let builtIn = HALAudioOutputDevice.Snapshot(
            objectID: 101,
            uid: "built-in",
            name: "MacBook Pro扬声器",
            isDefault: true,
            kind: .laptop
        )
        let display = HALAudioOutputDevice.Snapshot(
            objectID: 202,
            uid: "display",
            name: "U27U",
            isDefault: false,
            kind: .display
        )
        let outputDevices = RecordingAudioOutputDeviceManager(
            devices: [builtIn, display],
            currentUID: builtIn.uid
        )
        let model = AppModel(
            discovery: StaticAudioProcessDiscovery(processes: []),
            outputDevices: outputDevices,
            settingsStore: StaticMixerSettingsStore(settings: [:]),
            startsMonitoring: false,
            restoresStoredChannels: false
        )

        model.selectOutputDevice(display.uid)

        XCTAssertEqual(outputDevices.selectedUIDs, [display.uid])
        XCTAssertEqual(model.outputDeviceUID, display.uid)
        XCTAssertEqual(model.outputDeviceName, display.name)
        XCTAssertEqual(model.outputDeviceKind, .display)
        XCTAssertTrue(
            model.availableOutputDevices.first(where: { $0.uid == display.uid })?.isDefault
                == true
        )
        XCTAssertNil(model.errorMessage)

        outputDevices.selectStatus = OSStatus(-1)
        model.selectOutputDevice(builtIn.uid)

        XCTAssertEqual(outputDevices.selectedUIDs, [display.uid, builtIn.uid])
        XCTAssertEqual(model.outputDeviceUID, display.uid)
        XCTAssertTrue(model.errorMessage?.contains("OSStatus -1") == true)
    }

    func testSceneLifecycleUsesFirstFreeNameAndNormalizesVolume() throws {
        let channelID = "com.example.music"
        let discovery = StaticAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 130,
                processID: 1_030,
                bundleID: channelID,
                displayName: "Music",
                isRunningOutput: false
            )
        ])
        let settings = StaticMixerSettingsStore(settings: [
            channelID: StoredMixerSetting(
                volume: 0.6,
                isMuted: false,
                isEnabled: false,
                isFavorite: true
            )
        ])
        let existingScene = MixerScene(
            name: "场景 2",
            channelControls: [
                channelID: StoredDeviceControl(volume: 3, isMuted: true)
            ]
        )
        let sceneStore = RecordingMixerSceneStore(scenes: [existingScene])
        let model = AppModel(
            discovery: discovery,
            settingsStore: settings,
            sceneStore: sceneStore,
            startsMonitoring: false,
            restoresStoredChannels: false
        )

        model.saveCurrentScene()
        XCTAssertEqual(model.scenes.map(\.name), ["场景 2", "场景 1"])
        XCTAssertEqual(sceneStore.savedScenes, model.scenes)

        model.applyScene(existingScene)
        let channel = try XCTUnwrap(model.visibleChannels.first)
        XCTAssertEqual(model.control(for: channel).volume, 1)
        XCTAssertTrue(model.control(for: channel).isMuted)

        model.deleteScene(existingScene)
        XCTAssertEqual(model.scenes.map(\.name), ["场景 1"])
        XCTAssertEqual(sceneStore.savedScenes, model.scenes)
    }

    func testSetVolumeSanitizesNaNAndTransientSoloDuckOrPIDNeverPersists() throws {
        let chBundle = AppChannelSnapshot(
            id: "com.example.bundle",
            bundleID: "com.example.bundle",
            displayName: "Bundle",
            processObjectIDs: [200],
            processIDs: [2_000],
            isRunningOutput: true
        )
        let chOther = AppChannelSnapshot(
            id: "com.example.other",
            bundleID: "com.example.other",
            displayName: "Other",
            processObjectIDs: [201],
            processIDs: [2_001],
            isRunningOutput: true
        )
        let chPID = AppChannelSnapshot(
            id: "pid:1234",
            bundleID: nil,
            displayName: "Helper",
            processObjectIDs: [202],
            processIDs: [1_234],
            isRunningOutput: true
        )
        let discovery = StaticAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(objectID: 200, processID: 2_000, bundleID: "com.example.bundle", displayName: "Bundle", isRunningOutput: true),
            AudioProcessSnapshot(objectID: 201, processID: 2_001, bundleID: "com.example.other", displayName: "Other", isRunningOutput: true),
            AudioProcessSnapshot(objectID: 202, processID: 1_234, bundleID: nil, displayName: "Helper", isRunningOutput: true)
        ])
        let store = CapturingMixerSettingsStore()
        let model = AppModel(discovery: discovery, settingsStore: store, startsMonitoring: false, restoresStoredChannels: false)

        model.setVolume(0.65, for: chBundle)
        model.setVolume(0.80, for: chOther)
        model.setVolume(.nan, for: chBundle)
        XCTAssertTrue(model.control(for: chBundle).volume.isFinite)
        XCTAssertEqual(model.control(for: chBundle).volume, 0.65, accuracy: 0.001)

        model.setVolume(2.5, for: chBundle)
        XCTAssertEqual(model.control(for: chBundle).volume, 1.0, accuracy: 0.001)
        model.setVolume(0.65, for: chBundle)

        // pid:-prefixed transient channel and Solo/Duck must not overwrite persistent bundle preferences.
        model.setVolume(0.40, for: chPID)
        model.toggleSolo(for: chBundle)
        XCTAssertTrue(model.control(for: chOther).isMuted)
        model.duckActiveChannelsTemporarily(duration: 2.0)
        XCTAssertTrue(model.isDucking)

        model.stopAllAudioPreservingPreferences()
        XCTAssertNil(store.saved["pid:1234"])
        XCTAssertEqual(store.saved["com.example.bundle"]?.volume ?? -1, 0.65, accuracy: 0.001)
        XCTAssertEqual(store.saved["com.example.other"]?.isMuted, false)
        XCTAssertEqual(store.saved["com.example.other"]?.volume ?? -1, 0.80, accuracy: 0.001)
    }

    func testTopologyMonitorIgnoresOwnedAggregateAndSeparatesAvailableDevices() {
        XCTAssertTrue(
            HALAudioOutputDevice.isOwnedAggregateDevice(
                uid: "com.cyleft.NotchMixer.graph.1234",
                name: "Any"
            )
        )
        XCTAssertTrue(
            HALAudioOutputDevice.isOwnedAggregateDevice(
                uid: "other-uid",
                name: HALAudioOutputDevice.ownedGraphDeviceName
            )
        )
        XCTAssertFalse(
            HALAudioOutputDevice.isOwnedAggregateDevice(
                uid: "BuiltInSpeakerDevice",
                name: "MacBook Pro扬声器"
            )
        )

        let baseline = HALAudioTopologyMonitor.TopologySnapshot(
            defaultOutputDeviceID: 10,
            defaultOutputDeviceUID: "built-in",
            isDefaultDeviceAlive: true,
            nominalSampleRate: 48_000,
            outputChannelCounts: [2],
            externalOutputDeviceIDs: [10]
        )

        // Identical snapshot (e.g. owned aggregate device added/removed and filtered out) -> no event.
        XCTAssertNil(
            HALAudioTopologyMonitor.evaluateChange(
                previous: baseline,
                current: baseline,
                serviceRestarted: false
            )
        )

        // Non-default external device added -> only availableDevicesChanged, no rebuild.
        let addedExternal = HALAudioTopologyMonitor.TopologySnapshot(
            defaultOutputDeviceID: 10,
            defaultOutputDeviceUID: "built-in",
            isDefaultDeviceAlive: true,
            nominalSampleRate: 48_000,
            outputChannelCounts: [2],
            externalOutputDeviceIDs: [10, 20]
        )
        XCTAssertEqual(
            HALAudioTopologyMonitor.evaluateChange(
                previous: baseline,
                current: addedExternal,
                serviceRestarted: false
            ),
            .availableDevicesChanged
        )

        // Sample rate / default device change -> outputTopologyChanged.
        let rateChanged = HALAudioTopologyMonitor.TopologySnapshot(
            defaultOutputDeviceID: 10,
            defaultOutputDeviceUID: "built-in",
            isDefaultDeviceAlive: true,
            nominalSampleRate: 44_100,
            outputChannelCounts: [2],
            externalOutputDeviceIDs: [10, 20]
        )
        XCTAssertEqual(
            HALAudioTopologyMonitor.evaluateChange(
                previous: addedExternal,
                current: rateChanged,
                serviceRestarted: false
            ),
            .outputTopologyChanged
        )

        XCTAssertEqual(
            HALAudioTopologyMonitor.evaluateChange(
                previous: baseline,
                current: baseline,
                serviceRestarted: true
            ),
            .serviceRestarted
        )
    }

    func testUnityControlNeverActivatesTapAndReleasesActiveTapBackToNative() async throws {
        let chMusic = AppChannelSnapshot(
            id: "com.example.music",
            bundleID: "com.example.music",
            displayName: "QQ 音乐",
            processObjectIDs: [300],
            processIDs: [3_000],
            isRunningOutput: true
        )
        let discovery = MutableAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 300,
                processID: 3_000,
                bundleID: "com.example.music",
                displayName: "QQ 音乐",
                isRunningOutput: true
            )
        ])
        let store = CapturingMixerSettingsStore()
        let graph = MockAudioGraph()
        let model = AppModel(
            discovery: discovery,
            settingsStore: store,
            startsMonitoring: false,
            restoresStoredChannels: false,
            audioGraph: graph,
            recoveryBackoff: { _ in .milliseconds(5) }
        )

        // Unity gain unmuted must never create a CoreAudio tap.
        model.setVolume(1.0, for: chMusic)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(graph.addChannelCallCount, 0)
        XCTAssertEqual(model.control(for: chMusic).health, .native)
        XCTAssertFalse(model.hasControlledChannels)
        try await waitUntil { store.saved["com.example.music"]?.isEnabled == false }

        // Toggling mute on and off at 100% activates during mute, then cleanly releases back to native.
        model.toggleMute(for: chMusic)
        try await waitUntil { model.control(for: chMusic).health == .active }
        XCTAssertEqual(graph.addChannelCallCount, 1)

        model.toggleMute(for: chMusic)
        try await waitUntil { graph.removeChannelCallCount == 1 }
        XCTAssertEqual(model.control(for: chMusic).health, .native)
        XCTAssertFalse(model.hasControlledChannels)
        XCTAssertEqual(model.activeChannelCount, 0)
        try await waitUntil { store.saved["com.example.music"]?.isEnabled == false }

        // Dragging down activates, dragging through 100% mid-gesture keeps tap smooth, ending at 100% releases cleanly.
        model.beginVolumeInteraction(for: chMusic)
        model.setVolume(0.55, for: chMusic)
        try await waitUntil { model.control(for: chMusic).health == .active }
        XCTAssertEqual(graph.addChannelCallCount, 2)

        model.setVolume(1.0, for: chMusic)
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(graph.removeChannelCallCount, 1, "Mid-drag sweep to 100% must not tear down the tap before interaction ends")

        model.volumeInteractionEnded(for: chMusic)
        try await waitUntil { graph.removeChannelCallCount == 2 }
        XCTAssertEqual(model.control(for: chMusic).health, .native)
        XCTAssertFalse(model.hasControlledChannels)
        XCTAssertEqual(store.saved["com.example.music"]?.isEnabled, false)
    }

    func testLegacyEnabledUnitySettingDoesNotAutoTapAndNormalizesDisabled() async throws {
        let discovery = MutableAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 301,
                processID: 3_001,
                bundleID: "com.tencent.QQMusicMac",
                displayName: "QQ 音乐",
                isRunningOutput: true
            ),
            AudioProcessSnapshot(
                objectID: 302,
                processID: 3_002,
                bundleID: "com.alma.app",
                displayName: "Alma",
                isRunningOutput: true
            )
        ])
        let store = CapturingMixerSettingsStore(initial: [
            "com.tencent.QQMusicMac": StoredMixerSetting(volume: 1.0, isMuted: false, isEnabled: true),
            "com.alma.app": StoredMixerSetting(volume: 1.0, isMuted: false, isEnabled: true)
        ])
        let graph = MockAudioGraph()
        let model = AppModel(
            discovery: discovery,
            settingsStore: store,
            startsMonitoring: false,
            restoresStoredChannels: true,
            audioGraph: graph,
            recoveryBackoff: { _ in .milliseconds(5) }
        )

        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(graph.addChannelCallCount, 0)
        XCTAssertFalse(model.hasControlledChannels)
        XCTAssertEqual(model.activeChannelCount, 0)
        for ch in model.visibleChannels {
            XCTAssertEqual(model.control(for: ch).health, .native)
        }
        try await waitUntil {
            store.saved["com.tencent.QQMusicMac"]?.isEnabled == false
                && store.saved["com.alma.app"]?.isEnabled == false
        }
    }

    func testAvailableDeviceChangeRefreshesMenuWithoutRebuildingActiveAudio() async throws {
        let speaker = HALAudioOutputDevice.Snapshot(
            objectID: 101,
            uid: "built-in",
            name: "MacBook Pro扬声器",
            isDefault: true,
            kind: .laptop
        )
        let usb = HALAudioOutputDevice.Snapshot(
            objectID: 202,
            uid: "usb-dac",
            name: "USB DAC",
            isDefault: false,
            kind: .speaker
        )
        let outputDevices = RecordingAudioOutputDeviceManager(devices: [speaker], currentUID: speaker.uid)
        let discovery = MutableAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 305,
                processID: 3_005,
                bundleID: "com.example.music",
                displayName: "Music",
                isRunningOutput: true
            )
        ])
        let topology = MockAudioTopologyMonitor()
        let graph = MockAudioGraph()
        let model = AppModel(
            discovery: discovery,
            topologyMonitor: topology,
            outputDevices: outputDevices,
            settingsStore: CapturingMixerSettingsStore(),
            startsMonitoring: true,
            restoresStoredChannels: true,
            audioGraph: graph,
            recoveryBackoff: { _ in .milliseconds(5) }
        )
        defer { model.stopAllAudioPreservingPreferences() }

        let ch = try XCTUnwrap(model.visibleChannels.first)
        model.setVolume(0.45, for: ch)
        try await waitUntil { model.control(for: ch).health == .active }

        outputDevices.setDevices([speaker, usb], currentUID: speaker.uid)
        topology.emit(.availableDevicesChanged)
        try await waitUntil { model.availableOutputDevices.count == 2 }
        XCTAssertEqual(graph.stopAllCallCount, 0)
        XCTAssertEqual(graph.removeChannelCallCount, 0)
        XCTAssertEqual(model.control(for: ch).health, .active)

        topology.emit(.outputTopologyChanged)
        try await waitUntil { graph.stopAllCallCount == 1 && graph.addChannelCallCount == 2 && model.control(for: ch).health == .active }
    }

    func testIdleHelperProcessChangeDoesNotRebuildActiveChannel() async throws {
        let discovery = MutableAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 401,
                processID: 4_001,
                bundleID: "com.tencent.QQMusicMac",
                displayName: "QQ 音乐",
                isRunningOutput: true
            )
        ])
        let graph = MockAudioGraph()
        let model = AppModel(
            discovery: discovery,
            settingsStore: CapturingMixerSettingsStore(),
            startsMonitoring: false,
            restoresStoredChannels: true,
            audioGraph: graph,
            recoveryBackoff: { _ in .milliseconds(5) }
        )
        let ch = try XCTUnwrap(model.visibleChannels.first)
        model.setVolume(0.6, for: ch)
        try await waitUntil { model.control(for: ch).health == .active }

        // Adding an idle helper (isRunningOutput == false) must not interrupt active audio.
        discovery.processes = [
            AudioProcessSnapshot(
                objectID: 401,
                processID: 4_001,
                bundleID: "com.tencent.QQMusicMac",
                displayName: "QQ 音乐",
                isRunningOutput: true
            ),
            AudioProcessSnapshot(
                objectID: 402,
                processID: 4_002,
                bundleID: "com.tencent.QQMusicMac",
                displayName: "QQ 音乐 Helper",
                isRunningOutput: false
            )
        ]
        model.refresh()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(graph.addChannelCallCount, 1)
        XCTAssertEqual(graph.removeChannelCallCount, 0)
        XCTAssertEqual(model.control(for: ch).health, .active)

        // When a brand-new running output process appears, rebuild once to include it.
        discovery.processes = [
            AudioProcessSnapshot(
                objectID: 401,
                processID: 4_001,
                bundleID: "com.tencent.QQMusicMac",
                displayName: "QQ 音乐",
                isRunningOutput: false
            ),
            AudioProcessSnapshot(
                objectID: 402,
                processID: 4_002,
                bundleID: "com.tencent.QQMusicMac",
                displayName: "QQ 音乐 Helper",
                isRunningOutput: true
            )
        ]
        model.refresh()
        try await waitUntil { graph.addChannelCallCount == 2 && model.control(for: ch).health == .active }
        XCTAssertEqual(graph.removeChannelCallCount, 1)
    }

    func testWatchdogIgnoresEmptyBuffersAndTripsCircuitBreakerToNativeOnRepeatedStall() async throws {
        let discovery = MutableAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 501,
                processID: 5_001,
                bundleID: "com.example.player",
                displayName: "Player",
                isRunningOutput: true
            )
        ])
        let store = CapturingMixerSettingsStore()
        let graph = MockAudioGraph()
        let model = AppModel(
            discovery: discovery,
            settingsStore: store,
            startsMonitoring: false,
            restoresStoredChannels: true,
            audioGraph: graph,
            recoveryBackoff: { _ in .milliseconds(5) }
        )
        let ch = try XCTUnwrap(model.visibleChannels.first)
        model.setVolume(0.5, for: ch)
        try await waitUntil { model.control(for: ch).health == .active }

        // Advancing callbacks with empty/silent buffers (e.g. paused stream) must NOT trigger stall rebuilds.
        for step in 1...6 {
            graph.setMetrics(
                AudioChannelMetricsSnapshot(
                    callbackCount: UInt64(step * 10),
                    validFrameCount: 0,
                    emptyBufferCount: UInt64(step * 10)
                ),
                for: ch.id
            )
            model.pollHealthTickForTesting()
        }
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(graph.addChannelCallCount, 1)
        XCTAssertEqual(graph.removeChannelCallCount, 0)
        XCTAssertEqual(model.control(for: ch).health, .active)

        // Frozen callbackCount for 3 consecutive polls triggers recovery attempt 1, then attempt 2, then circuit breaker -> .native.
        for attempt in 1...2 {
            // Initial baseline poll + 3 stalled polls.
            for _ in 0..<4 {
                model.pollHealthTickForTesting()
            }
            try await waitUntil { graph.addChannelCallCount == attempt + 1 && model.control(for: ch).health == .active }
        }

        // Third persistent stall exceeds maxRecoveryAttempts -> fails closed to .native and disables auto-restore.
        for _ in 0..<4 {
            model.pollHealthTickForTesting()
        }
        try await waitUntil { model.control(for: ch).health == .native && graph.removeChannelCallCount >= 3 }
        XCTAssertFalse(model.hasControlledChannels)
        XCTAssertEqual(store.saved[ch.id]?.isEnabled, false)

        // Subsequent process refreshes must NOT auto-retap after circuit breaker tripped.
        let addsBeforeRefresh = graph.addChannelCallCount
        model.refresh()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(graph.addChannelCallCount, addsBeforeRefresh)
        XCTAssertEqual(model.control(for: ch).health, .native)
    }

    func testRepeatedTopologyRebuildsTripCircuitBreakerBackToNative() async throws {
        let discovery = MutableAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 601,
                processID: 6_001,
                bundleID: "com.example.looping",
                displayName: "Looping",
                isRunningOutput: true
            )
        ])
        let store = CapturingMixerSettingsStore()
        let topology = MockAudioTopologyMonitor()
        let graph = MockAudioGraph()
        let model = AppModel(
            discovery: discovery,
            topologyMonitor: topology,
            settingsStore: store,
            startsMonitoring: true,
            restoresStoredChannels: true,
            audioGraph: graph,
            recoveryBackoff: { _ in .milliseconds(5) }
        )
        defer { model.stopAllAudioPreservingPreferences() }

        let ch = try XCTUnwrap(model.visibleChannels.first)
        model.setVolume(0.4, for: ch)
        try await waitUntil { model.control(for: ch).health == .active }

        // Fire 2 topology rebuilds -> stabilizes up to maxRecoveryAttempts.
        for expectedAdds in 2...3 {
            topology.emit(.outputTopologyChanged)
            try await waitUntil { graph.addChannelCallCount == expectedAdds && model.control(for: ch).health == .active }
        }

        // 3rd topology rebuild within recovery window trips circuit breaker -> native passthrough, no further loop.
        topology.emit(.outputTopologyChanged)
        try await waitUntil { model.control(for: ch).health == .native && !model.hasControlledChannels }
        XCTAssertEqual(store.saved[ch.id]?.isEnabled, false)

        let addsAfterTrip = graph.addChannelCallCount
        topology.emit(.outputTopologyChanged)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(graph.addChannelCallCount, addsAfterTrip)
        XCTAssertEqual(model.control(for: ch).health, .native)
    }

    func testSwitchingToDeviceWithUnitySettingReleasesActiveTap() async throws {
        let speaker = HALAudioOutputDevice.Snapshot(
            objectID: 101,
            uid: "speaker",
            name: "MacBook Pro扬声器",
            isDefault: true,
            kind: .laptop
        )
        let headphones = HALAudioOutputDevice.Snapshot(
            objectID: 202,
            uid: "headphones",
            name: "AirPods",
            isDefault: false,
            kind: .headphones
        )
        let outputDevices = RecordingAudioOutputDeviceManager(devices: [speaker, headphones], currentUID: speaker.uid)
        let discovery = MutableAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 701,
                processID: 7_001,
                bundleID: "com.example.music",
                displayName: "Music",
                isRunningOutput: true
            )
        ])
        let store = CapturingMixerSettingsStore(initial: [
            "com.example.music": StoredMixerSetting(
                volume: 0.5,
                isMuted: false,
                isEnabled: true,
                deviceControls: [
                    "speaker": StoredDeviceControl(volume: 0.5, isMuted: false),
                    "headphones": StoredDeviceControl(volume: 1.0, isMuted: false)
                ]
            )
        ])
        let graph = MockAudioGraph()
        let model = AppModel(
            discovery: discovery,
            outputDevices: outputDevices,
            settingsStore: store,
            startsMonitoring: false,
            restoresStoredChannels: true,
            audioGraph: graph,
            recoveryBackoff: { _ in .milliseconds(5) }
        )
        let ch = try XCTUnwrap(model.visibleChannels.first)
        try await waitUntil { model.control(for: ch).health == .active }

        model.selectOutputDevice(headphones.uid)
        try await waitUntil { graph.removeChannelCallCount == 1 }
        XCTAssertEqual(model.control(for: ch).health, .native)
        XCTAssertEqual(model.control(for: ch).volume, 1.0, accuracy: 0.001)
        XCTAssertFalse(model.hasControlledChannels)
        try await waitUntil { store.saved[ch.id]?.isEnabled == false }
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "Timed out waiting for async AppModel state condition")
    }

    private func makeModel() -> AppModel {
        let discovery = StaticAudioProcessDiscovery(processes: [
            AudioProcessSnapshot(
                objectID: 100,
                processID: 1_000,
                bundleID: "com.example.meeting",
                displayName: "Meeting",
                isRunningOutput: true
            ),
            AudioProcessSnapshot(
                objectID: 101,
                processID: 1_001,
                bundleID: "com.example.music",
                displayName: "Music",
                isRunningOutput: false
            ),
            AudioProcessSnapshot(
                objectID: 102,
                processID: 1_002,
                bundleID: "com.example.idle",
                displayName: "Idle",
                isRunningOutput: false
            )
        ])
        let settings = StaticMixerSettingsStore(settings: [
            "com.example.music": StoredMixerSetting(volume: 0.55, isMuted: false, isEnabled: true)
        ])
        return AppModel(
            discovery: discovery,
            settingsStore: settings,
            startsMonitoring: false
        )
    }
}

final class MixerInteractionRefreshGateTests: XCTestCase {
    func testRefreshRunsImmediatelyWithoutAnActiveSlider() {
        var gate = MixerInteractionRefreshGate()

        XCTAssertTrue(gate.shouldRunProcessRefreshNow())
        XCTAssertTrue(gate.shouldRunTopologyRefreshNow())
        XCTAssertEqual(gate.end(channelID: "missing"), .none)
    }

    func testProcessRefreshWaitsUntilTheFinalSliderEnds() {
        var gate = MixerInteractionRefreshGate()
        gate.begin(channelID: "music")
        gate.begin(channelID: "browser")

        XCTAssertFalse(gate.shouldRunProcessRefreshNow())
        XCTAssertEqual(gate.end(channelID: "music"), .none)
        XCTAssertTrue(gate.hasActiveInteractions)
        XCTAssertEqual(gate.end(channelID: "browser"), .process)
        XCTAssertFalse(gate.hasActiveInteractions)
        XCTAssertFalse(gate.hasDeferredProcessRefresh)
    }

    func testDeferredTopologyRefreshSupersedesProcessRefresh() {
        var gate = MixerInteractionRefreshGate()
        gate.begin(channelID: "music")

        XCTAssertFalse(gate.shouldRunProcessRefreshNow())
        XCTAssertFalse(gate.shouldRunTopologyRefreshNow())
        XCTAssertEqual(gate.end(channelID: "music"), .topology)
        XCTAssertFalse(gate.hasDeferredProcessRefresh)
        XCTAssertFalse(gate.hasDeferredTopologyRefresh)
    }
}

final class HALAudioOutputDeviceTests: XCTestCase {
    func testClassifiesMacBookBuiltInSpeakerAsLaptop() {
        XCTAssertEqual(
            HALAudioOutputDevice.kind(
                name: "MacBook Pro扬声器",
                transportType: kAudioDeviceTransportTypeBuiltIn,
                terminalType: kAudioStreamTerminalTypeSpeaker
            ),
            .laptop
        )
    }

    func testClassifiesDisplayByTransportBeforeSpeakerName() {
        XCTAssertEqual(
            HALAudioOutputDevice.kind(
                name: "Studio Display 扬声器",
                transportType: kAudioDeviceTransportTypeDisplayPort,
                terminalType: kAudioStreamTerminalTypeSpeaker
            ),
            .display
        )
    }

    func testClassifiesHeadphonesByTerminalOrBluetoothIdentity() {
        XCTAssertEqual(
            HALAudioOutputDevice.kind(
                name: "USB Audio",
                transportType: kAudioDeviceTransportTypeUSB,
                terminalType: kAudioStreamTerminalTypeHeadphones
            ),
            .headphones
        )
        XCTAssertEqual(
            HALAudioOutputDevice.kind(
                name: "AirPods Pro",
                transportType: kAudioDeviceTransportTypeBluetooth
            ),
            .headphones
        )
    }

    func testClassifiesExternalAndAirPlaySpeakers() {
        XCTAssertEqual(
            HALAudioOutputDevice.kind(
                name: "USB Speakers",
                transportType: kAudioDeviceTransportTypeUSB,
                terminalType: kAudioStreamTerminalTypeSpeaker
            ),
            .speaker
        )
        XCTAssertEqual(
            HALAudioOutputDevice.kind(
                name: "客厅 HomePod",
                transportType: kAudioDeviceTransportTypeAirPlay
            ),
            .speaker
        )
    }

    func testClassifiesVirtualAndGenericAirPlayDevices() {
        XCTAssertEqual(
            HALAudioOutputDevice.kind(
                name: "BlackHole 2ch",
                transportType: kAudioDeviceTransportTypeVirtual
            ),
            .virtual
        )
        XCTAssertEqual(
            HALAudioOutputDevice.kind(
                name: "客厅接收器",
                transportType: kAudioDeviceTransportTypeAirPlay
            ),
            .airPlay
        )
    }

    func testDeviceKindsUseExpectedSystemSymbols() {
        XCTAssertEqual(HALAudioOutputDevice.Kind.laptop.systemImageName, "laptopcomputer")
        XCTAssertEqual(HALAudioOutputDevice.Kind.display.systemImageName, "display")
        XCTAssertEqual(HALAudioOutputDevice.Kind.headphones.systemImageName, "headphones")
        XCTAssertEqual(HALAudioOutputDevice.Kind.speaker.systemImageName, "hifispeaker.2")
    }
}

private struct StaticAudioProcessDiscovery: AudioProcessDiscovering {
    let processes: [AudioProcessSnapshot]

    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        processes
    }
}

private struct StaticMixerSettingsStore: MixerSettingsStoring {
    let settings: [String: StoredMixerSetting]

    func load() -> [String: StoredMixerSetting] {
        settings
    }

    func save(_ settings: [String: StoredMixerSetting]) {}
}

private final class CapturingMixerSettingsStore: MixerSettingsStoring {
    private(set) var saved: [String: StoredMixerSetting]

    init(initial: [String: StoredMixerSetting] = [:]) {
        saved = initial
    }

    func load() -> [String: StoredMixerSetting] {
        saved
    }

    func save(_ settings: [String: StoredMixerSetting]) {
        saved = settings
    }
}

private final class MutableAudioProcessDiscovery: AudioProcessDiscovering, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[AudioProcessSnapshot]>(initialState: [])

    var processes: [AudioProcessSnapshot] {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    init(processes: [AudioProcessSnapshot]) {
        lock.withLock { $0 = processes }
    }

    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        lock.withLock { $0 }
    }
}

private final class MockAudioTopologyMonitor: AudioTopologyMonitoring, @unchecked Sendable {
    private let handlerLock = OSAllocatedUnfairLock<(@Sendable (HALAudioTopologyMonitor.TopologyChangeKind) -> Void)?>(initialState: nil)

    func start(onEvent: @escaping @Sendable (HALAudioTopologyMonitor.TopologyChangeKind) -> Void) throws {
        handlerLock.withLock { $0 = onEvent }
    }

    func stop() {
        handlerLock.withLock { $0 = nil }
    }

    func emit(_ event: HALAudioTopologyMonitor.TopologyChangeKind) {
        let handler = handlerLock.withLock { $0 }
        handler?(event)
    }
}

private final class MockAudioGraph: AudioGraphControlling, @unchecked Sendable {
    private struct State {
        var addChannelCallCount = 0
        var removeChannelCallCount = 0
        var stopAllCallCount = 0
        var activeChannelIDs: Set<String> = []
        var metricsByChannel: [String: AudioChannelMetricsSnapshot] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var addChannelCallCount: Int { state.withLock { $0.addChannelCallCount } }
    var removeChannelCallCount: Int { state.withLock { $0.removeChannelCallCount } }
    var stopAllCallCount: Int { state.withLock { $0.stopAllCallCount } }

    func setMetrics(_ metrics: AudioChannelMetricsSnapshot, for channelID: String) {
        state.withLock { $0.metricsByChannel[channelID] = metrics }
    }

    func addChannel(channelID: String, processObjectIDs _: Set<UInt32>, volume _: Float, muted _: Bool) async throws {
        state.withLock {
            $0.addChannelCallCount += 1
            $0.activeChannelIDs.insert(channelID)
        }
    }

    func removeChannel(channelID: String, gracefully _: Bool) async {
        state.withLock {
            $0.removeChannelCallCount += 1
            $0.activeChannelIDs.remove(channelID)
        }
    }

    func stopAllChannels() async {
        state.withLock {
            $0.stopAllCallCount += 1
            $0.activeChannelIDs.removeAll()
        }
    }

    func stopImmediatelySynchronously() {
        state.withLock {
            $0.activeChannelIDs.removeAll()
        }
    }

    func setControlSynchronously(channelID _: String, volume _: Float, muted _: Bool) {}

    func metricsSnapshotSynchronously(channelID: String) -> AudioChannelMetricsSnapshot {
        state.withLock { $0.metricsByChannel[channelID] ?? AudioChannelMetricsSnapshot() }
    }

    func metricsSnapshotsSynchronously(channelIDs: [String]) -> [String: AudioChannelMetricsSnapshot] {
        state.withLock { s in
            Dictionary(
                channelIDs.map { ($0, s.metricsByChannel[$0] ?? AudioChannelMetricsSnapshot()) },
                uniquingKeysWith: { _, latest in latest }
            )
        }
    }
}

private final class RecordingMixerSceneStore: MixerSceneStoring {
    private let initialScenes: [MixerScene]
    private(set) var savedScenes: [MixerScene] = []

    init(scenes: [MixerScene]) {
        initialScenes = scenes
    }

    func load() -> [MixerScene] {
        initialScenes
    }

    func save(_ scenes: [MixerScene]) {
        savedScenes = scenes
    }
}

private final class RecordingAudioOutputDeviceManager: AudioOutputDeviceManaging {
    private var devices: [HALAudioOutputDevice.Snapshot]
    private var currentUID: String?
    var selectStatus: OSStatus = noErr
    private(set) var selectedUIDs: [String] = []

    init(
        devices: [HALAudioOutputDevice.Snapshot],
        currentUID: String?
    ) {
        self.devices = devices
        self.currentUID = currentUID
    }

    func setDevices(_ devices: [HALAudioOutputDevice.Snapshot], currentUID: String?) {
        self.devices = devices
        self.currentUID = currentUID
    }

    func current() -> HALAudioOutputDevice.Snapshot? {
        available().first(where: \.isDefault)
    }

    func available() -> [HALAudioOutputDevice.Snapshot] {
        devices.map { device in
            HALAudioOutputDevice.Snapshot(
                objectID: device.objectID,
                uid: device.uid,
                name: device.name,
                isDefault: device.uid == currentUID,
                kind: device.kind
            )
        }
    }

    func select(uid: String) -> OSStatus {
        selectedUIDs.append(uid)
        guard selectStatus == noErr else { return selectStatus }
        guard devices.contains(where: { $0.uid == uid }) else {
            return kAudioHardwareBadObjectError
        }
        currentUID = uid
        return noErr
    }
}
