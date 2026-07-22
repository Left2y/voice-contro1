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
}
