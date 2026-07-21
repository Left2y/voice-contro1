import XCTest
@testable import NotchMixer

final class HALAudioProcessDiscoveryTests: XCTestCase {
    func testProcessDiscoveryReadsHALWithoutDuplicateObjectIDs() throws {
        let processes = try HALAudioProcessDiscovery().discoverProcesses()
        let objectIDs = processes.map(\.objectID)

        XCTAssertEqual(Set(objectIDs).count, objectIDs.count)
        XCTAssertTrue(processes.allSatisfy { $0.processID > 0 })
    }
}
