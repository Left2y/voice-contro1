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

        XCTAssertTrue(report.contains("Notch Mixer diagnostics"))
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
