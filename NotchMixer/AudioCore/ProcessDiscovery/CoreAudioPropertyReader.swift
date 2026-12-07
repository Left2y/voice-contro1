import CoreAudio
import Foundation

enum CoreAudioPropertyReader {
    static func processObjectIDs() throws -> [AudioObjectID] {
        try array(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessObjectList,
            repeating: AudioObjectID(kAudioObjectUnknown)
        )
    }

    static func array<Element>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        repeating placeholder: Element
    ) throws -> [Element] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        var byteCount: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &byteCount)
        guard sizeStatus == noErr else {
            throw CoreAudioDiscoveryError.propertySize(selector: selector, status: sizeStatus)
        }
        let stride = UInt32(MemoryLayout<Element>.stride)
        guard byteCount.isMultiple(of: stride) else {
            throw CoreAudioDiscoveryError.malformedProperty(selector: selector, byteCount: byteCount)
        }
        guard byteCount > 0 else { return [] }

        var values = [Element](repeating: placeholder, count: Int(byteCount / stride))
        let dataStatus = values.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &byteCount, buffer.baseAddress!)
        }
        guard dataStatus == noErr else {
            throw CoreAudioDiscoveryError.propertyData(selector: selector, status: dataStatus)
        }
        return values
    }

    static func value<T: FixedWidthInteger>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        initialValue: T
    ) throws -> T {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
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
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(objectID, &address) else { return nil }

        var value: Unmanaged<CFString>?
        var byteCount = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &byteCount, &value)
        guard status == noErr else {
            throw CoreAudioDiscoveryError.propertyData(selector: selector, status: status)
        }
        return value?.takeRetainedValue() as String?
    }

    static func float64(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> Float64 {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        var value: Float64 = 0
        var byteCount = UInt32(MemoryLayout<Float64>.size)
        let status = withUnsafeMutableBytes(of: &value) { buffer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &byteCount, buffer.baseAddress!)
        }
        guard status == noErr else {
            throw CoreAudioDiscoveryError.propertyData(selector: selector, status: status)
        }
        return value
    }

    static func outputChannelCounts(deviceID: AudioObjectID) -> [UInt32] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var byteCount: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &byteCount) == noErr,
              byteCount >= UInt32(MemoryLayout<UInt32>.size) else {
            return []
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(byteCount),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &byteCount, raw) == noErr else {
            return []
        }
        let bufferCount = raw.load(as: UInt32.self)
        guard bufferCount > 0,
              let buffersOffset = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers),
              Int(byteCount) >= buffersOffset + Int(bufferCount) * MemoryLayout<AudioBuffer>.stride else {
            return []
        }
        let listPtr = raw.assumingMemoryBound(to: AudioBufferList.self)
        return UnsafeMutableAudioBufferListPointer(listPtr).map(\.mNumberChannels)
    }
}
