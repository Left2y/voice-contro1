import Foundation
import XCTest
@testable import NotchMixer

final class MixerSettingsStoreTests: XCTestCase {
    func testRoundTripsChannelSettings() throws {
        let suiteName = "MixerSettingsStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsMixerSettingsStore(defaults: defaults, key: "test")
        let expected = [
            "com.example.music": StoredMixerSetting(volume: 0.42, isMuted: true, isEnabled: true)
        ]

        store.save(expected)

        XCTAssertEqual(store.load(), expected)
    }

    func testMalformedSettingsFailClosedToEmpty() throws {
        let suiteName = "MixerSettingsStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(Data("not-json".utf8), forKey: "test")
        let store = UserDefaultsMixerSettingsStore(defaults: defaults, key: "test")

        XCTAssertTrue(store.load().isEmpty)
    }

    func testV1SettingsMigrateWithV3Defaults() throws {
        let suiteName = "MixerSettingsStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let legacyJSON = """
        {
          "com.example.music": {
            "volume": 0.55,
            "isMuted": false,
            "isEnabled": true
          }
        }
        """
        defaults.set(Data(legacyJSON.utf8), forKey: "test")
        let store = UserDefaultsMixerSettingsStore(defaults: defaults, key: "test")

        let migrated = try XCTUnwrap(store.load()["com.example.music"])

        XCTAssertEqual(migrated.volume, 0.55)
        XCTAssertFalse(migrated.isFavorite)
        XCTAssertFalse(migrated.isIgnored)
        XCTAssertNil(migrated.lastUsedAt)
        XCTAssertTrue(migrated.deviceControls.isEmpty)
    }

    func testLoadedVolumesAreNormalizedBeforeUse() throws {
        let suiteName = "MixerSettingsStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let JSON = """
        {
          "com.example.music": {
            "volume": 4,
            "isMuted": false,
            "isEnabled": true,
            "deviceControls": {
              "speaker": {
                "volume": -2,
                "isMuted": true
              }
            }
          }
        }
        """
        defaults.set(Data(JSON.utf8), forKey: "test")
        let store = UserDefaultsMixerSettingsStore(defaults: defaults, key: "test")

        let loaded = try XCTUnwrap(store.load()["com.example.music"])

        XCTAssertEqual(loaded.volume, 1)
        XCTAssertEqual(
            loaded.control(forDeviceUID: "speaker"),
            StoredDeviceControl(volume: 0, isMuted: true)
        )
    }

    func testRoundTripsPerDeviceSettingsAndScenes() throws {
        let suiteName = "MixerSettingsStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = UserDefaultsMixerSettingsStore(defaults: defaults, key: "settings")
        let sceneStore = UserDefaultsMixerSceneStore(defaults: defaults, key: "scenes")
        let setting = StoredMixerSetting(
            volume: 0.42,
            isMuted: false,
            isEnabled: true,
            isFavorite: true,
            lastUsedAt: Date(timeIntervalSince1970: 123),
            deviceControls: [
                "speaker": StoredDeviceControl(volume: 0.42, isMuted: false),
                "headphones": StoredDeviceControl(volume: 0.2, isMuted: true)
            ]
        )
        let scene = MixerScene(
            id: UUID(uuidString: "8E61B773-52F7-40CD-9835-4225BBA2F147")!,
            name: "会议",
            channelControls: [
                "com.example.music": StoredDeviceControl(volume: 0.2, isMuted: false)
            ],
            createdAt: Date(timeIntervalSince1970: 456)
        )

        settingsStore.save(["com.example.music": setting])
        sceneStore.save([scene])

        XCTAssertEqual(settingsStore.load()["com.example.music"], setting)
        XCTAssertEqual(sceneStore.load(), [scene])
    }
}
