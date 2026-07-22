import CoreAudio

enum HALAudioOutputDevice {
    static func currentName() -> String? {
        guard let deviceID: AudioObjectID = try? CoreAudioPropertyReader.value(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            initialValue: AudioObjectID(kAudioObjectUnknown)
        ), deviceID != kAudioObjectUnknown else {
            return nil
        }
        return try? CoreAudioPropertyReader.ownedString(
            objectID: deviceID,
            selector: kAudioObjectPropertyName
        )
    }
}
