import AppKit
import CoreAudio
import Foundation

struct HALAudioProcessDiscovery: AudioProcessDiscovering {
    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        try CoreAudioPropertyReader.processObjectIDs().compactMap(makeSnapshot)
    }

    private func makeSnapshot(objectID: AudioObjectID) -> AudioProcessSnapshot? {
        guard let processID: pid_t = try? CoreAudioPropertyReader.value(
            objectID: objectID,
            selector: kAudioProcessPropertyPID,
            initialValue: pid_t(0)
        ), processID > 0 else {
            return nil
        }

        let bundleID = normalizedBundleID(
            try? CoreAudioPropertyReader.ownedString(
                objectID: objectID,
                selector: kAudioProcessPropertyBundleID
            )
        )
        let runningValue: UInt32 = (try? CoreAudioPropertyReader.value(
            objectID: objectID,
            selector: kAudioProcessPropertyIsRunningOutput,
            initialValue: UInt32(0)
        )) ?? 0

        let runningApplication = NSRunningApplication(processIdentifier: processID)
        let displayName = runningApplication?.localizedName
            ?? bundleID?.split(separator: ".").last.map(String.init)
            ?? "PID \(processID)"

        return AudioProcessSnapshot(
            objectID: objectID,
            processID: processID,
            bundleID: bundleID,
            displayName: displayName,
            isRunningOutput: runningValue != 0
        )
    }

    private func normalizedBundleID(_ bundleID: String?) -> String? {
        guard let value = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}
