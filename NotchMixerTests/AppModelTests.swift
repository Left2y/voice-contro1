import CoreAudio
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
            currentSupport: builtIn.independentControlSupport,
            onSelect: { _ in }
        )
        let unrelatedRefresh = OutputDeviceMenu(
            devices: [builtIn],
            currentUID: builtIn.uid,
            currentName: builtIn.name,
            currentKind: builtIn.kind,
            currentSupport: builtIn.independentControlSupport,
            onSelect: { _ in XCTFail("Equality must not invoke menu actions") }
        )
        let changedSelection = OutputDeviceMenu(
            devices: [builtIn],
            currentUID: "display",
            currentName: "U27U",
            currentKind: .display,
            currentSupport: .supported,
            onSelect: { _ in }
        )
        let changedCompatibility = OutputDeviceMenu(
            devices: [builtIn],
            currentUID: builtIn.uid,
            currentName: builtIn.name,
            currentKind: builtIn.kind,
            currentSupport: .unavailable(reason: "仅原声"),
            onSelect: { _ in }
        )

        XCTAssertEqual(first, unrelatedRefresh)
        XCTAssertNotEqual(first, changedSelection)
        XCTAssertNotEqual(first, changedCompatibility)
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
        XCTAssertEqual(model.surfaceIssue?.kind, .outputDeviceSwitch)
        XCTAssertFalse(model.surfaceIssue?.replacesChannelContent == true)
    }

    func testUnsupportedOutputDeviceKeepsChannelsVisibleAndExplainsNativeFallback() {
        let device = HALAudioOutputDevice.Snapshot(
            objectID: 303,
            uid: "duplex-output",
            name: "USB Audio",
            isDefault: true,
            kind: .speaker,
            independentControlSupport: .unavailable(
                reason: "该设备同时包含输入通道，当前仅提供系统原声。"
            )
        )
        let model = AppModel(
            discovery: StaticAudioProcessDiscovery(processes: [
                AudioProcessSnapshot(
                    objectID: 304,
                    processID: 1_304,
                    bundleID: "com.example.music",
                    displayName: "Music",
                    isRunningOutput: true
                )
            ]),
            outputDevices: RecordingAudioOutputDeviceManager(
                devices: [device],
                currentUID: device.uid
            ),
            settingsStore: StaticMixerSettingsStore(settings: [:]),
            startsMonitoring: false,
            restoresStoredChannels: false
        )

        XCTAssertEqual(model.visibleChannels.map(\.displayName), ["Music"])
        XCTAssertEqual(model.surfaceIssue?.kind, .outputCompatibility)
        XCTAssertFalse(model.surfaceIssue?.replacesChannelContent == true)
        XCTAssertEqual(model.outputDeviceControlSupport, device.independentControlSupport)

        let channel = model.visibleChannels[0]
        model.setVolume(0.4, for: channel)
        guard case let .failed(failure) = model.control(for: channel).health else {
            return XCTFail("Unsupported devices must fail safe before creating an audio tap.")
        }
        XCTAssertEqual(failure.kind, .unsupportedOutput)
        XCTAssertTrue(failure.message.contains("保持系统原声"))
        XCTAssertFalse(model.hasControlledChannels)
    }

    func testAudioEngineErrorsMapToActionableFailureKinds() {
        let permissionFailure = MixerChannelFailure.from(
            NSError(
                domain: MixerChannelFailure.audioEngineErrorDomain,
                code: 7,
                userInfo: [NSLocalizedDescriptionKey: "tap failed"]
            )
        )
        let formatFailure = MixerChannelFailure.from(
            NSError(
                domain: MixerChannelFailure.audioEngineErrorDomain,
                code: 6,
                userInfo: [NSLocalizedDescriptionKey: "bad format"]
            )
        )

        XCTAssertEqual(permissionFailure.kind, .permission)
        XCTAssertTrue(permissionFailure.offersPermissionSettings)
        XCTAssertEqual(formatFailure.kind, .unsupportedOutput)
        XCTAssertFalse(formatFailure.offersPermissionSettings)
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

    func testIndependentControlAcceptsSingleOutputFloatDevice() {
        XCTAssertEqual(
            HALAudioOutputDevice.independentControlSupport(
                isAggregate: false,
                inputChannelCount: 0,
                outputStreamCount: 1,
                outputFormat: supportedFloatFormat()
            ),
            .supported
        )
    }

    func testIndependentControlRejectsDuplexAndMultiStreamDevices() {
        let duplex = HALAudioOutputDevice.independentControlSupport(
            isAggregate: false,
            inputChannelCount: 1,
            outputStreamCount: 1,
            outputFormat: supportedFloatFormat()
        )
        let multiStream = HALAudioOutputDevice.independentControlSupport(
            isAggregate: false,
            inputChannelCount: 0,
            outputStreamCount: 2,
            outputFormat: supportedFloatFormat()
        )

        XCTAssertFalse(duplex.isSupported)
        XCTAssertTrue(duplex.reason?.contains("输入通道") == true)
        XCTAssertFalse(multiStream.isSupported)
        XCTAssertTrue(multiStream.reason?.contains("多个输出音频流") == true)
    }

    func testIndependentControlRejectsNonInterleavedFormat() {
        var format = supportedFloatFormat()
        format.mFormatFlags |= kAudioFormatFlagIsNonInterleaved

        let support = HALAudioOutputDevice.independentControlSupport(
            isAggregate: false,
            inputChannelCount: 0,
            outputStreamCount: 1,
            outputFormat: format
        )

        XCTAssertFalse(support.isSupported)
        XCTAssertTrue(support.reason?.contains("32-bit Float") == true)
    }

    private func supportedFloatFormat() -> AudioStreamBasicDescription {
        var format = AudioStreamBasicDescription()
        format.mSampleRate = 48_000
        format.mFormatID = kAudioFormatLinearPCM
        format.mFormatFlags = kAudioFormatFlagIsFloat
            | kAudioFormatFlagIsPacked
        format.mBytesPerPacket = 8
        format.mFramesPerPacket = 1
        format.mBytesPerFrame = 8
        format.mChannelsPerFrame = 2
        format.mBitsPerChannel = 32
        return format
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
                kind: device.kind,
                independentControlSupport: device.independentControlSupport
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
