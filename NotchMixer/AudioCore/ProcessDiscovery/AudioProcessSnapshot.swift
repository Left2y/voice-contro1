import Foundation

struct AudioProcessSnapshot: Identifiable, Hashable, Sendable {
    let objectID: UInt32
    let processID: Int32
    let bundleID: String?
    let displayName: String
    let isRunningOutput: Bool

    var id: UInt32 { objectID }
}
