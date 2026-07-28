import CoreAudio
import Foundation

enum HALAudioOutputDevice {
    struct Snapshot: Identifiable, Equatable, Sendable {
        let objectID: AudioObjectID
        let uid: String
        let name: String
        let isDefault: Bool

        var id: String { uid }
    }

    static func currentName() -> String? {
        current()?.name
    }

    static func current() -> Snapshot? {
        guard let deviceID: AudioObjectID = try? CoreAudioPropertyReader.value(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            initialValue: AudioObjectID(kAudioObjectUnknown)
        ), deviceID != kAudioObjectUnknown else {
            return nil
        }
        return snapshot(deviceID: deviceID, defaultDeviceID: deviceID)
    }

    static func available() -> [Snapshot] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size > 0,
              size.isMultiple(of: UInt32(MemoryLayout<AudioObjectID>.stride)) else {
            return []
        }
        var deviceIDs = [AudioObjectID](
            repeating: kAudioObjectUnknown,
            count: Int(size) / MemoryLayout<AudioObjectID>.stride
        )
        let readStatus = deviceIDs.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(
                system,
                &address,
                0,
                nil,
                &size,
                buffer.baseAddress!
            )
        }
        guard readStatus == noErr else { return [] }

        let defaultID: AudioObjectID = (try? CoreAudioPropertyReader.value(
            objectID: system,
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            initialValue: AudioObjectID(kAudioObjectUnknown)
        )) ?? kAudioObjectUnknown

        return deviceIDs
            .filter { hasOutputStreams($0) && !isAggregateDevice($0) }
            .compactMap { snapshot(deviceID: $0, defaultDeviceID: defaultID) }
            .sorted {
                if $0.isDefault != $1.isDefault { return $0.isDefault }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }

    @discardableResult
    static func select(uid: String) -> OSStatus {
        guard let device = available().first(where: { $0.uid == uid }) else {
            return kAudioHardwareBadObjectError
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = device.objectID
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioObjectID>.size),
            &deviceID
        )
    }

    private static func snapshot(
        deviceID: AudioObjectID,
        defaultDeviceID: AudioObjectID
    ) -> Snapshot? {
        guard let name = (try? CoreAudioPropertyReader.ownedString(
            objectID: deviceID,
            selector: kAudioObjectPropertyName
        )) ?? nil,
        let uid = (try? CoreAudioPropertyReader.ownedString(
            objectID: deviceID,
            selector: kAudioDevicePropertyDeviceUID
        )) ?? nil,
        !name.isEmpty,
        !uid.isEmpty else {
            return nil
        }
        return Snapshot(
            objectID: deviceID,
            uid: uid,
            name: name,
            isDefault: deviceID == defaultDeviceID
        )
    }

    private static func hasOutputStreams(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr
            && size >= UInt32(MemoryLayout<AudioStreamID>.size)
    }

    private static func isAggregateDevice(_ deviceID: AudioObjectID) -> Bool {
        let transport: UInt32 = (try? CoreAudioPropertyReader.value(
            objectID: deviceID,
            selector: kAudioDevicePropertyTransportType,
            initialValue: UInt32(0)
        )) ?? 0
        return transport == kAudioDeviceTransportTypeAggregate
    }
}
