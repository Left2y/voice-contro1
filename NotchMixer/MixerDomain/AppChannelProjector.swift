import Foundation

struct AppChannelSnapshot: Identifiable, Equatable, Sendable {
    let id: String
    let bundleID: String?
    let displayName: String
    let processObjectIDs: Set<UInt32>
    let processIDs: Set<Int32>
    let isRunningOutput: Bool
}

enum AppChannelProjector {
    static func project(_ processes: [AudioProcessSnapshot]) -> [AppChannelSnapshot] {
        var channels: [String: AppChannelSnapshot] = [:]

        for process in processes {
            let key = process.bundleID ?? "pid:\(process.processID)"
            if let current = channels[key] {
                channels[key] = AppChannelSnapshot(
                    id: key,
                    bundleID: current.bundleID,
                    displayName: preferredName(current.displayName, process.displayName),
                    processObjectIDs: current.processObjectIDs.union([process.objectID]),
                    processIDs: current.processIDs.union([process.processID]),
                    isRunningOutput: current.isRunningOutput || process.isRunningOutput
                )
            } else {
                channels[key] = AppChannelSnapshot(
                    id: key,
                    bundleID: process.bundleID,
                    displayName: process.displayName,
                    processObjectIDs: [process.objectID],
                    processIDs: [process.processID],
                    isRunningOutput: process.isRunningOutput
                )
            }
        }

        return channels.values.sorted { lhs, rhs in
            if lhs.isRunningOutput != rhs.isRunningOutput {
                return lhs.isRunningOutput && !rhs.isRunningOutput
            }
            let nameOrder = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    private static func preferredName(_ current: String, _ candidate: String) -> String {
        if current.hasPrefix("PID "), !candidate.hasPrefix("PID ") {
            return candidate
        }
        return current
    }
}
