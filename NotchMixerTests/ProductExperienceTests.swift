import XCTest
@testable import NotchMixer

final class ProductExperienceSnapshotTests: XCTestCase {
    func testRuntimeDetectsXCTestWithoutDependingOnOneEnvironmentKey() {
        XCTAssertTrue(NotchMixerRuntime.isRunningTests)
        XCTAssertTrue(
            ProductExperienceStoreFactory.makeDefault()
                is VolatileProductExperienceStore
        )
    }

    func testFirstIndependentControlCompletesFirstSuccessOnlyOnce() throws {
        let launch = Date(timeIntervalSince1970: 1_000)
        let firstSuccess = Date(timeIntervalSince1970: 2_000)
        let laterStart = Date(timeIntervalSince1970: 3_000)
        var snapshot = ProductExperienceSnapshot.fresh(now: launch)

        snapshot.record(.independentControlStarted, now: firstSuccess)
        snapshot.record(.independentControlStarted, now: laterStart)

        XCTAssertTrue(snapshot.hasCompletedFirstSuccess)
        XCTAssertEqual(snapshot.firstSuccessAt, firstSuccess)
        XCTAssertEqual(snapshot.independentControlStartCount, 2)
    }

    func testLocalSignalsCountActionsWithoutCollectingContent() {
        var snapshot = ProductExperienceSnapshot.fresh()

        snapshot.record(.volumeAdjustment)
        snapshot.record(.muteToggle)
        snapshot.record(.soloStarted)
        snapshot.record(.recovery)

        XCTAssertEqual(snapshot.volumeAdjustmentCount, 1)
        XCTAssertEqual(snapshot.muteToggleCount, 1)
        XCTAssertEqual(snapshot.soloSessionCount, 1)
        XCTAssertEqual(snapshot.recoveryCount, 1)
    }

    func testExperienceSnapshotRoundTripsThroughJSON() throws {
        var original = ProductExperienceSnapshot.fresh(
            now: Date(timeIntervalSince1970: 4_000)
        )
        original.record(
            .independentControlStarted,
            now: Date(timeIntervalSince1970: 4_100)
        )
        original.record(.soloStarted)

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(
            ProductExperienceSnapshot.self,
            from: data
        )

        XCTAssertEqual(decoded, original)
    }
}

final class MixerSoloSessionTests: XCTestCase {
    func testSoloTemporarilyMutesPeersAndKeepsTargetAudible() throws {
        let controls = [
            "meeting": MixerChannelControl(
                volume: 0.8,
                isMuted: true,
                peak: 0,
                health: .active
            ),
            "music": MixerChannelControl(
                volume: 0.6,
                isMuted: false,
                peak: 0,
                health: .active
            )
        ]

        let session = try XCTUnwrap(
            MixerSoloSession.make(
                targetChannelID: "meeting",
                activeChannelIDs: ["meeting", "music"],
                controls: controls
            )
        )

        XCTAssertEqual(
            session.originalMuteStates,
            ["meeting": true, "music": false]
        )
        XCTAssertEqual(
            session.isolatedMuteStates,
            ["meeting": false, "music": true]
        )
    }

    func testSoloRequiresTwoCompleteActiveControlSnapshots() {
        let oneControl = [
            "music": MixerChannelControl(
                volume: 0.6,
                isMuted: false,
                peak: 0,
                health: .active
            )
        ]

        XCTAssertNil(
            MixerSoloSession.make(
                targetChannelID: "music",
                activeChannelIDs: ["music"],
                controls: oneControl
            )
        )
        XCTAssertNil(
            MixerSoloSession.make(
                targetChannelID: "music",
                activeChannelIDs: ["music", "browser"],
                controls: oneControl
            )
        )
    }
}
