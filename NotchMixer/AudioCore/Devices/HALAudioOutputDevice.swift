import CoreAudio
import Foundation

enum HALAudioOutputDevice {
    enum Kind: String, Equatable, Sendable {
        case laptop
        case display
        case headphones
        case speaker
        case airPlay
        case virtual

        var systemImageName: String {
            switch self {
            case .laptop:
                "laptopcomputer"
            case .display:
                "display"
            case .headphones:
                "headphones"
            case .speaker:
                "hifispeaker.2"
            case .airPlay:
                "airplayaudio"
            case .virtual:
                "waveform.path"
            }
        }
    }

    struct Snapshot: Identifiable, Equatable, Sendable {
        let objectID: AudioObjectID
        let uid: String
        let name: String
        let isDefault: Bool
        let kind: Kind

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
        let modelUID = (try? CoreAudioPropertyReader.ownedString(
            objectID: deviceID,
            selector: kAudioDevicePropertyModelUID
        )) ?? nil
        let transportType: UInt32 = (try? CoreAudioPropertyReader.value(
            objectID: deviceID,
            selector: kAudioDevicePropertyTransportType,
            initialValue: UInt32(kAudioDeviceTransportTypeUnknown)
        )) ?? kAudioDeviceTransportTypeUnknown
        let terminalType = outputTerminalType(deviceID)

        return Snapshot(
            objectID: deviceID,
            uid: uid,
            name: name,
            isDefault: deviceID == defaultDeviceID,
            kind: kind(
                name: name,
                uid: uid,
                modelUID: modelUID,
                transportType: transportType,
                terminalType: terminalType
            )
        )
    }

    private static func hasOutputStreams(_ deviceID: AudioObjectID) -> Bool {
        !outputStreamIDs(deviceID).isEmpty
    }

    private static func outputStreamIDs(_ deviceID: AudioObjectID) -> [AudioStreamID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let stride = UInt32(MemoryLayout<AudioStreamID>.stride)
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size >= stride,
              size.isMultiple(of: stride) else {
            return []
        }

        var streamIDs = [AudioStreamID](
            repeating: kAudioObjectUnknown,
            count: Int(size / stride)
        )
        let status = streamIDs.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(
                deviceID,
                &address,
                0,
                nil,
                &size,
                buffer.baseAddress!
            )
        }
        guard status == noErr else { return [] }
        return streamIDs.filter { $0 != kAudioObjectUnknown }
    }

    private static func outputTerminalType(_ deviceID: AudioObjectID) -> UInt32 {
        for streamID in outputStreamIDs(deviceID) {
            let terminalType: UInt32? = try? CoreAudioPropertyReader.value(
                objectID: streamID,
                selector: kAudioStreamPropertyTerminalType,
                initialValue: UInt32(kAudioStreamTerminalTypeUnknown)
            )
            if let terminalType, terminalType != kAudioStreamTerminalTypeUnknown {
                return terminalType
            }
        }
        return kAudioStreamTerminalTypeUnknown
    }

    private static func isAggregateDevice(_ deviceID: AudioObjectID) -> Bool {
        let transport: UInt32 = (try? CoreAudioPropertyReader.value(
            objectID: deviceID,
            selector: kAudioDevicePropertyTransportType,
            initialValue: UInt32(0)
        )) ?? 0
        return transport == kAudioDeviceTransportTypeAggregate
    }

    static func kind(
        name: String,
        uid: String = "",
        modelUID: String? = nil,
        transportType: UInt32,
        terminalType: UInt32 = kAudioStreamTerminalTypeUnknown
    ) -> Kind {
        let identity = [name, uid, modelUID ?? ""]
            .joined(separator: " ")
            .lowercased()

        if transportType == kAudioDeviceTransportTypeHDMI
            || transportType == kAudioDeviceTransportTypeDisplayPort
            || terminalType == kAudioStreamTerminalTypeHDMI
            || terminalType == kAudioStreamTerminalTypeDisplayPort
            || containsAny(
                identity,
                ["display", "monitor", "screen", "apple tv", "显示器", "屏幕", "电视"]
            ) {
            return .display
        }

        if transportType == kAudioDeviceTransportTypeVirtual {
            return .virtual
        }

        if terminalType == kAudioStreamTerminalTypeHeadphones
            || containsAny(
                identity,
                [
                    "airpods", "earpods", "earbud", "earphone", "headphone", "headset",
                    "耳机", "耳麦", "耳塞"
                ]
            ) {
            return .headphones
        }

        if transportType == kAudioDeviceTransportTypeBuiltIn,
           identity.contains("macbook") {
            return .laptop
        }

        if terminalType == kAudioStreamTerminalTypeSpeaker
            || terminalType == kAudioStreamTerminalTypeLFESpeaker
            || terminalType == kAudioStreamTerminalTypeReceiverSpeaker
            || containsAny(
                identity,
                ["speaker", "soundbar", "homepod", "扬声器", "音箱", "音响"]
            ) {
            return .speaker
        }

        if transportType == kAudioDeviceTransportTypeBluetooth
            || transportType == kAudioDeviceTransportTypeBluetoothLE {
            return .headphones
        }

        if transportType == kAudioDeviceTransportTypeAirPlay {
            return .airPlay
        }

        return .speaker
    }

    private static func containsAny(_ value: String, _ candidates: [String]) -> Bool {
        candidates.contains(where: value.contains)
    }
}

protocol AudioOutputDeviceManaging {
    func current() -> HALAudioOutputDevice.Snapshot?
    func available() -> [HALAudioOutputDevice.Snapshot]
    func select(uid: String) -> OSStatus
}

struct HALAudioOutputDeviceManager: AudioOutputDeviceManaging {
    func current() -> HALAudioOutputDevice.Snapshot? {
        HALAudioOutputDevice.current()
    }

    func available() -> [HALAudioOutputDevice.Snapshot] {
        HALAudioOutputDevice.available()
    }

    func select(uid: String) -> OSStatus {
        HALAudioOutputDevice.select(uid: uid)
    }
}
