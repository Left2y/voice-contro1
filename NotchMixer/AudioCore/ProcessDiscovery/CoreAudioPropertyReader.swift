import CoreAudio
import Foundation

enum CoreAudioPropertyReader {
    static func processObjectIDs() throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var byteCount: UInt32 = 0

        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &byteCount
        )
        guard sizeStatus == noErr else {
            throw CoreAudioDiscoveryError.propertySize(selector: address.mSelector, status: sizeStatus)
        }

        let stride = UInt32(MemoryLayout<AudioObjectID>.stride)
        guard byteCount.isMultiple(of: stride) else {
            throw CoreAudioDiscoveryError.malformedProperty(selector: address.mSelector, byteCount: byteCount)
        }
        guard byteCount > 0 else { return [] }

        var values = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(byteCount / stride))
        let dataStatus = values.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &byteCount,
                buffer.baseAddress!
            )
        }
        guard dataStatus == noErr else {
            throw CoreAudioDiscoveryError.propertyData(selector: address.mSelector, status: dataStatus)
        }

        return values
    }

    static func value<T: FixedWidthInteger>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        initialValue: T
    ) throws -> T {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = initialValue
        var byteCount = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { buffer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &byteCount, buffer.baseAddress!)
        }
        guard status == noErr else {
            throw CoreAudioDiscoveryError.propertyData(selector: selector, status: status)
        }
        return value
    }

    static func ownedString(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector
    ) throws -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }

        var value: Unmanaged<CFString>?
        var byteCount = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &byteCount, &value)
        guard status == noErr else {
            throw CoreAudioDiscoveryError.propertyData(selector: selector, status: status)
        }
        guard let value else { return nil }

        return value.takeRetainedValue() as String
    }
}
