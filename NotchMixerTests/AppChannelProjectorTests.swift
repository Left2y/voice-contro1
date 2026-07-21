import XCTest
@testable import NotchMixer

final class AppChannelProjectorTests: XCTestCase {
    func testAggregatesHelperProcessesByBundleID() {
        let processes = [
            AudioProcessSnapshot(
                objectID: 10,
                processID: 100,
                bundleID: "com.example.browser",
                displayName: "Browser",
                isRunningOutput: false
            ),
            AudioProcessSnapshot(
                objectID: 11,
                processID: 101,
                bundleID: "com.example.browser",
                displayName: "Browser Helper",
                isRunningOutput: true
            )
        ]

        let channels = AppChannelProjector.project(processes)

        XCTAssertEqual(channels.count, 1)
        XCTAssertEqual(channels[0].processObjectIDs, [10, 11])
        XCTAssertEqual(channels[0].processIDs, [100, 101])
        XCTAssertTrue(channels[0].isRunningOutput)
    }

    func testKeepsProcessesWithoutBundleIDsSeparate() {
        let processes = [
            AudioProcessSnapshot(
                objectID: 20,
                processID: 200,
                bundleID: nil,
                displayName: "PID 200",
                isRunningOutput: false
            ),
            AudioProcessSnapshot(
                objectID: 21,
                processID: 201,
                bundleID: nil,
                displayName: "PID 201",
                isRunningOutput: false
            )
        ]

        let channels = AppChannelProjector.project(processes)

        XCTAssertEqual(Set(channels.map(\.id)), ["pid:200", "pid:201"])
    }

    func testPlacesRunningOutputBeforeIdleChannels() {
        let processes = [
            AudioProcessSnapshot(
                objectID: 30,
                processID: 300,
                bundleID: "com.example.alpha",
                displayName: "Alpha",
                isRunningOutput: false
            ),
            AudioProcessSnapshot(
                objectID: 31,
                processID: 301,
                bundleID: "com.example.zulu",
                displayName: "Zulu",
                isRunningOutput: true
            )
        ]

        let channels = AppChannelProjector.project(processes)

        XCTAssertEqual(channels.map(\.displayName), ["Zulu", "Alpha"])
    }
}
