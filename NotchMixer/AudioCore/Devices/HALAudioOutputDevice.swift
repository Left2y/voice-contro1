import CoreAudio
import Foundation

enum HALAudioOutputDevice {
    static let ownedAggregateDeviceUIDPrefix = "com.cyleft.NotchMixer."
    static let ownedGraphDeviceName = "Voice Contro1 · Shared Audio Graph"

    enum Kind: String, Equatable, Sendable {
        case laptop
        case display
        case headphones
        case speaker
        case airPlay
        case virtual

        var systemImageName: String {
            switch self {
            case .laptop: "laptopcomputer"
            case .display: "display"
            case .headphones: "headphones"
            case .speaker: "hifispeaker.2"
            case .airPlay: "airplayaudio"
            case .virtual: "waveform.path"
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
        let deviceID = defaultDeviceID()
        guard deviceID != kAudioObjectUnknown else { return nil }
        return snapshot(deviceID: deviceID, defaultDeviceID: deviceID, excludeAggregate: false)
    }

    static func available() -> [Snapshot] {
        let deviceIDs = (try? CoreAudioPropertyReader.array(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDevices,
            repeating: AudioObjectID(kAudioObjectUnknown)
        )) ?? []
        let defaultID = defaultDeviceID()
        return deviceIDs
            .compactMap { snapshot(deviceID: $0, defaultDeviceID: defaultID, excludeAggregate: true) }
            .sorted {
                if $0.isDefault != $1.isDefault { return $0.isDefault }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }

    @discardableResult
    static func select(uid: String) -> OSStatus {
        let deviceID: AudioObjectID? = translateUIDToDevice(uid)
            ?? available().first(where: { $0.uid == uid })?.objectID
        guard let deviceID, deviceID != kAudioObjectUnknown else {
            return kAudioHardwareBadObjectError
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var targetID = deviceID
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioObjectID>.size),
            &targetID
        )
    }

    private static func defaultDeviceID() -> AudioObjectID {
        (try? CoreAudioPropertyReader.value(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            initialValue: AudioObjectID(kAudioObjectUnknown)
        )) ?? kAudioObjectUnknown
    }

    private static func translateUIDToDevice(_ uid: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID: CFString = uid as CFString
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &cfUID) { qualifier in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                qualifier,
                &size,
                &deviceID
            )
        }
        guard status == noErr,
              deviceID != kAudioObjectUnknown,
              snapshot(deviceID: deviceID, defaultDeviceID: kAudioObjectUnknown, excludeAggregate: true) != nil else {
            return nil
        }
        return deviceID
    }

    private static func snapshot(
        deviceID: AudioObjectID,
        defaultDeviceID: AudioObjectID,
        excludeAggregate: Bool
    ) -> Snapshot? {
        let transportType: UInt32 = (try? CoreAudioPropertyReader.value(
            objectID: deviceID,
            selector: kAudioDevicePropertyTransportType,
            initialValue: UInt32(kAudioDeviceTransportTypeUnknown)
        )) ?? kAudioDeviceTransportTypeUnknown
        if excludeAggregate && transportType == kAudioDeviceTransportTypeAggregate {
            return nil
        }
        let streams = outputStreamIDs(deviceID)
        guard !streams.isEmpty else { return nil }

        guard let name = (try? CoreAudioPropertyReader.ownedString(objectID: deviceID, selector: kAudioObjectPropertyName)) ?? nil,
              let uid = (try? CoreAudioPropertyReader.ownedString(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID)) ?? nil,
              !name.isEmpty,
              !uid.isEmpty else {
            return nil
        }
        let modelUID = (try? CoreAudioPropertyReader.ownedString(objectID: deviceID, selector: kAudioDevicePropertyModelUID)) ?? nil
        let terminalType = outputTerminalType(streams: streams)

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

    private static func outputStreamIDs(_ deviceID: AudioObjectID) -> [AudioStreamID] {
        ((try? CoreAudioPropertyReader.array(
            objectID: deviceID,
            selector: kAudioDevicePropertyStreams,
            scope: kAudioDevicePropertyScopeOutput,
            repeating: AudioStreamID(kAudioObjectUnknown)
        )) ?? []).filter { $0 != kAudioObjectUnknown }
    }

    private static func outputTerminalType(streams: [AudioStreamID]) -> UInt32 {
        for streamID in streams {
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

    static func kind(
        name: String,
        uid: String = "",
        modelUID: String? = nil,
        transportType: UInt32,
        terminalType: UInt32 = kAudioStreamTerminalTypeUnknown
    ) -> Kind {
        let identity = "\(name) \(uid) \(modelUID ?? "")".lowercased()

        if transportType == kAudioDeviceTransportTypeHDMI
            || transportType == kAudioDeviceTransportTypeDisplayPort
            || terminalType == kAudioStreamTerminalTypeHDMI
            || terminalType == kAudioStreamTerminalTypeDisplayPort
            || containsAny(identity, ["display", "monitor", "screen", "apple tv", "显示器", "屏幕", "电视"]) {
            return .display
        }
        if transportType == kAudioDeviceTransportTypeVirtual {
            return .virtual
        }
        if terminalType == kAudioStreamTerminalTypeHeadphones
            || containsAny(identity, ["airpods", "earpods", "earbud", "earphone", "headphone", "headset", "耳机", "耳麦", "耳塞"]) {
            return .headphones
        }
        if transportType == kAudioDeviceTransportTypeBuiltIn, identity.contains("macbook") {
            return .laptop
        }
        if terminalType == kAudioStreamTerminalTypeSpeaker
            || terminalType == kAudioStreamTerminalTypeLFESpeaker
            || terminalType == kAudioStreamTerminalTypeReceiverSpeaker
            || containsAny(identity, ["speaker", "soundbar", "homepod", "扬声器", "音箱", "音响"]) {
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

    static func isOwnedAggregateDevice(uid: String?, name: String?) -> Bool {
        if let uid, uid.hasPrefix(ownedAggregateDeviceUIDPrefix) {
            return true
        }
        if let name, name == ownedGraphDeviceName {
            return true
        }
        return false
    }

    static func isOwnedAggregateDevice(objectID: AudioObjectID) -> Bool {
        guard objectID != kAudioObjectUnknown else { return false }
        let transportType: UInt32 = (try? CoreAudioPropertyReader.value(
            objectID: objectID,
            selector: kAudioDevicePropertyTransportType,
            initialValue: UInt32(kAudioDeviceTransportTypeUnknown)
        )) ?? kAudioDeviceTransportTypeUnknown
        guard transportType == kAudioDeviceTransportTypeAggregate else { return false }
        let uid = (try? CoreAudioPropertyReader.ownedString(
            objectID: objectID,
            selector: kAudioDevicePropertyDeviceUID
        )) ?? nil
        let name = (try? CoreAudioPropertyReader.ownedString(
            objectID: objectID,
            selector: kAudioObjectPropertyName
        )) ?? nil
        return isOwnedAggregateDevice(uid: uid, name: name)
    }

    static func externalOutputDeviceIDs() -> [AudioObjectID] {
        available().map(\.objectID).sorted()
    }
}

protocol AudioOutputDeviceManaging {
    func current() -> HALAudioOutputDevice.Snapshot?
    func available() -> [HALAudioOutputDevice.Snapshot]
    func select(uid: String) -> OSStatus
}

struct HALAudioOutputDeviceManager: AudioOutputDeviceManaging {
    func current() -> HALAudioOutputDevice.Snapshot? { HALAudioOutputDevice.current() }
    func available() -> [HALAudioOutputDevice.Snapshot] { HALAudioOutputDevice.available() }
    func select(uid: String) -> OSStatus { HALAudioOutputDevice.select(uid: uid) }
}
