import XCTest
@testable import NotchMixer

final class AudioChannelEngineLifecycleTests: XCTestCase {
    func testRejectsEmptyProcessListWithoutCreatingAudioObjects() {
        let engine = NMAudioChannelEngine()

        XCTAssertThrowsError(
            try engine.start(
                channelID: "empty",
                processObjectIDs: [],
                volume: 0.5,
                muted: false
            )
        )
        XCTAssertFalse(engine.isRunning)

        engine.stopImmediately()
        engine.stopImmediately()
        XCTAssertFalse(engine.isRunning)
    }
}
