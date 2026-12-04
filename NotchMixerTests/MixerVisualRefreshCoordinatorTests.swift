import Combine
import XCTest
@testable import NotchMixer

@MainActor
final class MixerVisualRefreshCoordinatorTests: XCTestCase {
    func testVisibleChannelMonitorsShareOneRefreshClock() {
        let model = makeModel()
        let coordinator = model.visualRefreshCoordinator
        coordinator.suspend(.surfaceTransition)
        let monitors = (0..<5).map { index in
            ChannelLevelMonitor(
                mixer: model,
                channel: makeChannel(index)
            )
        }

        monitors.forEach { $0.start() }

        XCTAssertEqual(coordinator.activeMonitorCount, 5)
        XCTAssertFalse(coordinator.isTimerRunning)
        XCTAssertTrue(monitors.allSatisfy(\.isRunning))

        coordinator.resume(.surfaceTransition)

        XCTAssertTrue(coordinator.isTimerRunning)

        monitors.forEach { $0.stop() }

        XCTAssertEqual(coordinator.activeMonitorCount, 0)
        XCTAssertFalse(coordinator.isTimerRunning)
    }

    func testNestedInteractionSuspensionsRequireMatchingResumes() {
        let model = makeModel()
        let coordinator = model.visualRefreshCoordinator
        let monitor = ChannelLevelMonitor(
            mixer: model,
            channel: makeChannel(0)
        )
        monitor.start()

        XCTAssertTrue(coordinator.isTimerRunning)

        coordinator.suspend(.nativeControlTracking)
        coordinator.suspend(.nativeMenuTracking)

        XCTAssertTrue(coordinator.isSuspended)
        XCTAssertFalse(coordinator.isTimerRunning)
        XCTAssertEqual(
            coordinator.suspensionCount(for: .nativeControlTracking),
            1
        )
        XCTAssertEqual(
            coordinator.suspensionCount(for: .nativeMenuTracking),
            1
        )

        coordinator.resume(.nativeControlTracking)

        XCTAssertTrue(coordinator.isSuspended)
        XCTAssertFalse(coordinator.isTimerRunning)

        coordinator.resume(.nativeMenuTracking)

        XCTAssertFalse(coordinator.isSuspended)
        XCTAssertTrue(coordinator.isTimerRunning)

        monitor.stop()
    }

    func testCompactWaveformSharesClockAndPausesItsTimeline() {
        let model = makeModel()
        let coordinator = model.visualRefreshCoordinator
        let monitor = AudioLevelMonitor(mixer: model)

        monitor.start()

        XCTAssertEqual(coordinator.activeCompactMonitorCount, 1)
        XCTAssertTrue(coordinator.isTimerRunning)
        XCTAssertFalse(monitor.isRefreshPaused)

        coordinator.suspend(.surfaceTransition)

        XCTAssertFalse(coordinator.isTimerRunning)
        XCTAssertTrue(monitor.isRefreshPaused)

        coordinator.resume(.surfaceTransition)

        XCTAssertTrue(coordinator.isTimerRunning)
        XCTAssertFalse(monitor.isRefreshPaused)

        monitor.stop()

        XCTAssertEqual(coordinator.activeCompactMonitorCount, 0)
        XCTAssertFalse(coordinator.isTimerRunning)
        XCTAssertTrue(monitor.isRefreshPaused)
    }

    func testSuspendedCoordinatorDoesNotPublishFrames() {
        let model = makeModel()
        let coordinator = model.visualRefreshCoordinator
        let monitor = ChannelLevelMonitor(
            mixer: model,
            channel: makeChannel(0)
        )
        coordinator.suspend(.nativeControlTracking)
        monitor.start()
        let initialFrameCount = coordinator.deliveredFrameCount

        coordinator.tick(at: 1_000)

        XCTAssertEqual(
            coordinator.deliveredFrameCount,
            initialFrameCount
        )

        coordinator.resume(.nativeControlTracking)
        let resumedFrameCount = coordinator.deliveredFrameCount
        coordinator.tick(at: ProcessInfo.processInfo.systemUptime + 0.02)

        XCTAssertEqual(
            coordinator.deliveredFrameCount,
            resumedFrameCount + 1
        )

        monitor.stop()
    }

    func testSilentAudioLevelMonitorDoesNotPublishRedundantFrames() {
        let model = makeModel()
        let monitor = AudioLevelMonitor(mixer: model)
        var emittedCount = 0
        let sub = monitor.$frame.dropFirst().sink { _ in emittedCount += 1 }
        defer { sub.cancel() }

        monitor.start()
        monitor.ingest(peak: 0)
        monitor.ingest(peak: 0)
        XCTAssertEqual(emittedCount, 0)

        monitor.ingest(peak: 0.8)
        XCTAssertEqual(emittedCount, 1)
        XCTAssertTrue(monitor.frame.hasVisibleEnergy)
        monitor.stop()
    }

    func testAppModelKeepsVisualWorkPausedUntilEverySliderEnds() {
        let model = makeModel()
        let coordinator = model.visualRefreshCoordinator
        let first = makeChannel(0)
        let second = makeChannel(1)

        model.beginVolumeInteraction(for: first)
        model.beginVolumeInteraction(for: second)

        XCTAssertTrue(coordinator.isSuspended)
        XCTAssertEqual(
            coordinator.suspensionCount(for: .nativeControlTracking),
            1,
            "Multiple sliders share one global native-tracking suspension"
        )

        model.volumeInteractionEnded(for: first)

        XCTAssertTrue(coordinator.isSuspended)

        model.volumeInteractionEnded(for: second)

        XCTAssertFalse(coordinator.isSuspended)
        XCTAssertEqual(
            coordinator.suspensionCount(for: .nativeControlTracking),
            0
        )
    }

    func testCoordinatorUsesDefaultRunLoopModeForNativeControls() {
        XCTAssertEqual(
            MixerVisualRefreshCoordinator.timerRunLoopMode,
            .default
        )
        XCTAssertNotEqual(
            MixerVisualRefreshCoordinator.timerRunLoopMode,
            .common
        )
    }

    private func makeModel() -> AppModel {
        AppModel(
            discovery: RefreshCoordinatorTestDiscovery(),
            settingsStore: RefreshCoordinatorTestSettingsStore(),
            startsMonitoring: false,
            restoresStoredChannels: false
        )
    }

    private func makeChannel(_ index: Int) -> AppChannelSnapshot {
        AppChannelSnapshot(
            id: "com.example.route-\(index)",
            bundleID: "com.example.route-\(index)",
            displayName: "Route \(index)",
            processObjectIDs: [UInt32(index + 1)],
            processIDs: [Int32(index + 100)],
            isRunningOutput: true
        )
    }
}

private struct RefreshCoordinatorTestDiscovery:
    AudioProcessDiscovering {
    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        []
    }
}

private struct RefreshCoordinatorTestSettingsStore:
    MixerSettingsStoring {
    func load() -> [String: StoredMixerSetting] {
        [:]
    }

    func save(_ settings: [String: StoredMixerSetting]) {}
}
