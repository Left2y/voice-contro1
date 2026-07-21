import CoreAudio
import Foundation

enum CoreAudioDiscoveryError: LocalizedError {
    case propertySize(selector: AudioObjectPropertySelector, status: OSStatus)
    case propertyData(selector: AudioObjectPropertySelector, status: OSStatus)
    case malformedProperty(selector: AudioObjectPropertySelector, byteCount: UInt32)
    case listenerRegistration(selector: AudioObjectPropertySelector, status: OSStatus)

    var errorDescription: String? {
        switch self {
        case let .propertySize(selector, status):
            return "无法读取 Core Audio 属性大小（\(Self.fourCharacterCode(selector))，OSStatus \(status)）"
        case let .propertyData(selector, status):
            return "无法读取 Core Audio 属性（\(Self.fourCharacterCode(selector))，OSStatus \(status)）"
        case let .malformedProperty(selector, byteCount):
            return "Core Audio 属性数据长度异常（\(Self.fourCharacterCode(selector))，\(byteCount) bytes）"
        case let .listenerRegistration(selector, status):
            return "无法监听 Core Audio 属性（\(Self.fourCharacterCode(selector))，OSStatus \(status)）"
        }
    }

    private static func fourCharacterCode(_ value: UInt32) -> String {
        let scalars = [24, 16, 8, 0]
            .map { UnicodeScalar((value >> UInt32($0)) & 0xff) ?? UnicodeScalar(0x3f)! }
        return String(String.UnicodeScalarView(scalars))
    }
}
