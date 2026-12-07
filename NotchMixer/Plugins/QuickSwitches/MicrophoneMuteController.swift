import CoreAudio
import Dispatch
import Foundation
import os

struct InputDeviceDescriptor: Equatable, Sendable {
    let id: UInt32
    let uid: String
    let name: String
    let supportsHardwareMute: Bool
    let supportsScalarVolume: Bool

    var canControlMute: Bool { supportsHardwareMute || supportsScalarVolume }
}

enum MicrophoneMuteError: LocalizedError, Equatable, Sendable {
    case noInputDevice
    case controlUnsupported(deviceName: String)
    case coreAudioFailure(selector: UInt32, status: OSStatus)

    var errorDescription: String? {
        switch self {
        case .noInputDevice: "未检测到可用麦克风输入设备"
        case let .controlUnsupported(deviceName): "\(deviceName) 不支持静音或音量控制"
        case let .coreAudioFailure(selector, status):
            "读取或设置麦克风状态失败（\(Self.fourCC(selector))，OSStatus \(status)）"
        }
    }

    private static func fourCC(_ value: UInt32) -> String {
        String(String.UnicodeScalarView([24, 16, 8, 0].map { UnicodeScalar((value >> UInt32($0)) & 0xff) ?? UnicodeScalar(0x3f)! }))
    }
}

protocol MicrophoneMuteBackend: Sendable {
    func defaultInputDevice() -> InputDeviceDescriptor?
    func readMute(deviceID: UInt32) throws -> Bool
    func writeMute(_ muted: Bool, deviceID: UInt32) throws
    func readScalarVolume(deviceID: UInt32) throws -> Float
    func writeScalarVolume(_ volume: Float, deviceID: UInt32) throws
    func startObserving(onChange: @escaping @Sendable () -> Void)
    func stopObserving()
}

final class HALMicrophoneMuteBackend: MicrophoneMuteBackend, @unchecked Sendable {
    private struct CacheKey: Hashable { let deviceID: AudioObjectID; let selector: AudioObjectPropertySelector }
    private static let queueKey = DispatchSpecificKey<UInt8>()
    private static let systemAddresses = [
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain),
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyServiceRestarted, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    ]

    private let queue = DispatchQueue(label: "com.cyleft.NotchMixer.quickswitches.mic-mute", qos: .utility)
    private let cacheLock = OSAllocatedUnfairLock<[CacheKey: [AudioObjectPropertyElement]]>(initialState: [:])
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var observedDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var observedAddresses: [AudioObjectPropertyAddress] = []

    init() { queue.setSpecific(key: Self.queueKey, value: 1) }
    deinit { stopObserving() }

    func defaultInputDevice() -> InputDeviceDescriptor? {
        let deviceID = Self.defaultInputDeviceID()
        guard deviceID != kAudioObjectUnknown else { return nil }
        let name = ((try? CoreAudioPropertyReader.ownedString(objectID: deviceID, selector: kAudioObjectPropertyName)) ?? nil) ?? "默认麦克风"
        let uid = ((try? CoreAudioPropertyReader.ownedString(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID)) ?? nil) ?? "input-\(deviceID)"
        return InputDeviceDescriptor(
            id: deviceID, uid: uid, name: name,
            supportsHardwareMute: !settableElements(deviceID: deviceID, selector: kAudioDevicePropertyMute).isEmpty,
            supportsScalarVolume: !settableElements(deviceID: deviceID, selector: kAudioDevicePropertyVolumeScalar).isEmpty
        )
    }

    func readMute(deviceID: UInt32) throws -> Bool {
        let elements = try requireElements(deviceID: deviceID, selector: kAudioDevicePropertyMute)
        for el in elements {
            var val: UInt32 = 0, addr = Self.inputAddr(kAudioDevicePropertyMute, el), size = UInt32(MemoryLayout<UInt32>.size)
            let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &val)
            guard status == noErr else { throw MicrophoneMuteError.coreAudioFailure(selector: kAudioDevicePropertyMute, status: status) }
            if val == 0 { return false }
        }
        return true
    }

    func writeMute(_ muted: Bool, deviceID: UInt32) throws {
        for el in try requireElements(deviceID: deviceID, selector: kAudioDevicePropertyMute) {
            var val: UInt32 = muted ? 1 : 0, addr = Self.inputAddr(kAudioDevicePropertyMute, el)
            let status = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &val)
            guard status == noErr else { throw MicrophoneMuteError.coreAudioFailure(selector: kAudioDevicePropertyMute, status: status) }
        }
    }

    func readScalarVolume(deviceID: UInt32) throws -> Float {
        let elements = try requireElements(deviceID: deviceID, selector: kAudioDevicePropertyVolumeScalar)
        var total: Float = 0
        for el in elements {
            var val: Float32 = 0, addr = Self.inputAddr(kAudioDevicePropertyVolumeScalar, el), size = UInt32(MemoryLayout<Float32>.size)
            let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &val)
            guard status == noErr else { throw MicrophoneMuteError.coreAudioFailure(selector: kAudioDevicePropertyVolumeScalar, status: status) }
            total += val
        }
        return min(max(total / Float(elements.count), 0), 1)
    }

    func writeScalarVolume(_ volume: Float, deviceID: UInt32) throws {
        let clamped = Float32(min(max(volume, 0), 1))
        for el in try requireElements(deviceID: deviceID, selector: kAudioDevicePropertyVolumeScalar) {
            var val = clamped, addr = Self.inputAddr(kAudioDevicePropertyVolumeScalar, el)
            let status = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &val)
            guard status == noErr else { throw MicrophoneMuteError.coreAudioFailure(selector: kAudioDevicePropertyVolumeScalar, status: status) }
        }
    }

    func startObserving(onChange: @escaping @Sendable () -> Void) {
        queue.sync {
            guard systemListener == nil else { return }
            let block: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
                guard let self else { return }
                let restarted = (0..<Int(count)).contains { addresses[$0].mSelector == kAudioHardwarePropertyServiceRestarted }
                if restarted {
                    self.unbindCurrentDevice()
                    self.queue.async { [weak self] in
                        guard let self else { return }
                        self.reinstallSystemListeners()
                        self.bindCurrentDevice(onChange: onChange)
                        onChange()
                    }
                } else {
                    self.bindCurrentDevice(onChange: onChange)
                    onChange()
                }
            }
            let sys = AudioObjectID(kAudioObjectSystemObject)
            for var addr in Self.systemAddresses { AudioObjectAddPropertyListenerBlock(sys, &addr, queue, block) }
            systemListener = block
            bindCurrentDevice(onChange: onChange)
        }
    }

    func stopObserving() {
        if DispatchQueue.getSpecific(key: Self.queueKey) == 1 { performStopObserving() }
        else { queue.sync { performStopObserving() } }
    }

    private func performStopObserving() {
        unbindCurrentDevice()
        guard let systemListener else { return }
        let sys = AudioObjectID(kAudioObjectSystemObject)
        for var addr in Self.systemAddresses { AudioObjectRemovePropertyListenerBlock(sys, &addr, queue, systemListener) }
        self.systemListener = nil
    }

    private func bindCurrentDevice(onChange: @escaping @Sendable () -> Void) {
        let deviceID = Self.defaultInputDeviceID()
        guard deviceID != observedDeviceID else { return }
        unbindCurrentDevice()
        guard deviceID != kAudioObjectUnknown else { return }

        var addrs = [AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)]
        addrs.append(contentsOf: settableElements(deviceID: deviceID, selector: kAudioDevicePropertyMute).map { Self.inputAddr(kAudioDevicePropertyMute, $0) })
        addrs.append(contentsOf: settableElements(deviceID: deviceID, selector: kAudioDevicePropertyVolumeScalar).map { Self.inputAddr(kAudioDevicePropertyVolumeScalar, $0) })

        let block: AudioObjectPropertyListenerBlock = { _, _ in onChange() }
        for var addr in addrs { AudioObjectAddPropertyListenerBlock(deviceID, &addr, queue, block) }
        observedDeviceID = deviceID
        observedAddresses = addrs
        deviceListener = block
    }

    private func unbindCurrentDevice() {
        cacheLock.withLock { $0.removeAll() }
        guard observedDeviceID != kAudioObjectUnknown, let deviceListener else { return }
        for var addr in observedAddresses { AudioObjectRemovePropertyListenerBlock(observedDeviceID, &addr, queue, deviceListener) }
        observedDeviceID = kAudioObjectUnknown
        observedAddresses.removeAll()
        self.deviceListener = nil
    }

    private func reinstallSystemListeners() {
        guard let systemListener else { return }
        let sys = AudioObjectID(kAudioObjectSystemObject)
        for var addr in Self.systemAddresses { AudioObjectRemovePropertyListenerBlock(sys, &addr, queue, systemListener) }
        for var addr in Self.systemAddresses { AudioObjectAddPropertyListenerBlock(sys, &addr, queue, systemListener) }
    }

    private func requireElements(deviceID: UInt32, selector: AudioObjectPropertySelector) throws -> [AudioObjectPropertyElement] {
        let els = settableElements(deviceID: deviceID, selector: selector)
        guard !els.isEmpty else { throw MicrophoneMuteError.controlUnsupported(deviceName: "麦克风") }
        return els
    }

    private func settableElements(deviceID: AudioObjectID, selector: AudioObjectPropertySelector) -> [AudioObjectPropertyElement] {
        let key = CacheKey(deviceID: deviceID, selector: selector)
        if let cached = cacheLock.withLock({ $0[key] }) { return cached }
        let els = Self.probeSettableElements(deviceID: deviceID, selector: selector)
        cacheLock.withLock { $0[key] = els }
        return els
    }

    private static func inputAddr(_ selector: AudioObjectPropertySelector, _ el: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput, mElement: el)
    }

    private static func defaultInputDeviceID() -> AudioObjectID {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr ? id : kAudioObjectUnknown
    }

    private static func probeSettableElements(deviceID: AudioObjectID, selector: AudioObjectPropertySelector) -> [AudioObjectPropertyElement] {
        func isSettable(_ addr: inout AudioObjectPropertyAddress) -> Bool {
            guard AudioObjectHasProperty(deviceID, &addr) else { return false }
            var settable: DarwinBoolean = false
            return AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr && settable.boolValue
        }
        var main = inputAddr(selector, kAudioObjectPropertyElementMain)
        if isSettable(&main) { return [kAudioObjectPropertyElementMain] }
        var channels: [AudioObjectPropertyElement] = []
        for ch in UInt32(1)...UInt32(8) {
            var addr = inputAddr(selector, ch)
            if isSettable(&addr) { channels.append(ch) } else if !channels.isEmpty { break }
        }
        return channels
    }
}

@MainActor
final class MicrophoneMuteController: ObservableObject {
    private static let savedVolumeDefaultsKey = "QuickSwitches.SavedPreMuteMicVolumeByUID"

    @Published private(set) var isMuted = false
    @Published private(set) var isAvailable = false
    @Published private(set) var deviceName = "无输入设备"
    @Published private(set) var deviceUID: String?
    @Published private(set) var usesVolumeFallback = false
    @Published private(set) var lastError: String?

    var onMuteStateChanged: ((Bool) -> Void)?

    private let backend: any MicrophoneMuteBackend
    private let defaults: UserDefaults
    private var savedPreMuteVolumeByDeviceUID: [String: Float]
    private var isObserving = false
    private var refreshTask: Task<Void, Never>?

    var usesLiveHALBackend: Bool { backend is HALMicrophoneMuteBackend }

    init(backend: any MicrophoneMuteBackend = HALMicrophoneMuteBackend(), defaults: UserDefaults = .standard) {
        self.backend = backend
        self.defaults = defaults
        let stored = defaults.dictionary(forKey: Self.savedVolumeDefaultsKey) as? [String: NSNumber] ?? [:]
        self.savedPreMuteVolumeByDeviceUID = stored.mapValues(\.floatValue).filter { $0.value > 0.001 && $0.value <= 1.0 }
    }

    deinit { backend.stopObserving() }

    func start() {
        if usesLiveHALBackend {
            scheduleRefreshAsync()
        } else {
            refresh()
        }
        guard !isObserving else { return }
        isObserving = true
        backend.startObserving { [weak self] in
            Task { @MainActor [weak self] in self?.scheduleRefreshAsync() }
        }
    }

    func stop() {
        refreshTask?.cancel(); refreshTask = nil
        guard isObserving else { return }
        isObserving = false
        backend.stopObserving()
    }

    func scheduleRefreshAsync() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            await self?.refreshAsync()
        }
    }

    func refreshAsync() async {
        let backend = self.backend
        let result = await Task.detached(priority: .utility) { () -> (device: InputDeviceDescriptor?, hardwareMuted: Bool?, scalarVolume: Float?, error: String?) in
            guard let device = backend.defaultInputDevice() else {
                return (nil, nil, nil, nil)
            }
            do {
                if device.supportsHardwareMute {
                    return (device, try backend.readMute(deviceID: device.id), nil, nil)
                } else if device.supportsScalarVolume {
                    return (device, nil, try backend.readScalarVolume(deviceID: device.id), nil)
                } else {
                    return (device, nil, nil, MicrophoneMuteError.controlUnsupported(deviceName: device.name).localizedDescription)
                }
            } catch {
                return (device, nil, nil, error.localizedDescription)
            }
        }.value
        guard !Task.isCancelled else { return }
        applyRefreshedResult(device: result.device, hardwareMuted: result.hardwareMuted, scalarVolume: result.scalarVolume, error: result.error)
    }

    func refresh() {
        guard let device = backend.defaultInputDevice() else {
            applyRefreshedResult(device: nil, hardwareMuted: nil, scalarVolume: nil, error: nil)
            return
        }
        do {
            if device.supportsHardwareMute {
                applyRefreshedResult(device: device, hardwareMuted: try backend.readMute(deviceID: device.id), scalarVolume: nil, error: nil)
            } else if device.supportsScalarVolume {
                applyRefreshedResult(device: device, hardwareMuted: nil, scalarVolume: try backend.readScalarVolume(deviceID: device.id), error: nil)
            } else {
                applyRefreshedResult(device: device, hardwareMuted: nil, scalarVolume: nil, error: MicrophoneMuteError.controlUnsupported(deviceName: device.name).localizedDescription)
            }
        } catch {
            applyRefreshedResult(device: device, hardwareMuted: nil, scalarVolume: nil, error: error.localizedDescription)
        }
    }

    private func applyRefreshedResult(device: InputDeviceDescriptor?, hardwareMuted: Bool?, scalarVolume: Float?, error: String?) {
        guard let device else {
            applyUnavailable(name: "无输入设备", uid: nil, error: nil)
            return
        }
        if deviceName != device.name { deviceName = device.name }
        if deviceUID != device.uid { deviceUID = device.uid }
        if let error {
            applyUnavailable(name: device.name, uid: device.uid, error: error)
            return
        }
        if let hardwareMuted {
            if !isAvailable { isAvailable = true }
            if usesVolumeFallback { usesVolumeFallback = false }
            if lastError != nil { lastError = nil }
            updateMutedState(hardwareMuted)
        } else if let scalarVolume {
            let muted = scalarVolume <= 0.001
            if !muted { savePreMuteVolume(scalarVolume, forUID: device.uid) }
            if !isAvailable { isAvailable = true }
            if !usesVolumeFallback { usesVolumeFallback = true }
            if lastError != nil { lastError = nil }
            updateMutedState(muted)
        }
    }

    func toggleMute() { setMuted(!isMuted) }

    func setMuted(_ muted: Bool) {
        guard let device = backend.defaultInputDevice() else {
            applyUnavailable(name: "无输入设备", uid: nil, error: MicrophoneMuteError.noInputDevice.localizedDescription)
            return
        }
        deviceName = device.name; deviceUID = device.uid
        do {
            if device.supportsHardwareMute {
                try backend.writeMute(muted, deviceID: device.id)
                usesVolumeFallback = false; isAvailable = true; lastError = nil
                updateMutedState(muted)
            } else if device.supportsScalarVolume {
                if muted {
                    let cur = try backend.readScalarVolume(deviceID: device.id)
                    if cur > 0.001 { savePreMuteVolume(cur, forUID: device.uid) }
                    try backend.writeScalarVolume(0, deviceID: device.id)
                } else {
                    let saved = savedPreMuteVolumeByDeviceUID[device.uid] ?? 1.0
                    try backend.writeScalarVolume(saved > 0.001 ? saved : 1.0, deviceID: device.id)
                }
                usesVolumeFallback = true; isAvailable = true; lastError = nil
                updateMutedState(muted)
            } else {
                applyUnavailable(name: device.name, uid: device.uid, error: MicrophoneMuteError.controlUnsupported(deviceName: device.name).localizedDescription)
            }
        } catch {
            lastError = error.localizedDescription
            refresh()
        }
    }

    private func savePreMuteVolume(_ volume: Float, forUID uid: String) {
        let clamped = min(max(volume, 0), 1)
        guard abs((savedPreMuteVolumeByDeviceUID[uid] ?? 0) - clamped) > 0.001 else { return }
        savedPreMuteVolumeByDeviceUID[uid] = clamped
        defaults.set(savedPreMuteVolumeByDeviceUID, forKey: Self.savedVolumeDefaultsKey)
    }

    private func applyUnavailable(name: String, uid: String?, error: String?) {
        if deviceName != name { deviceName = name }
        if deviceUID != uid { deviceUID = uid }
        if isAvailable { isAvailable = false }
        if usesVolumeFallback { usesVolumeFallback = false }
        if lastError != error { lastError = error }
        updateMutedState(false)
    }

    private func updateMutedState(_ muted: Bool) {
        guard isMuted != muted else { return }
        isMuted = muted
        onMuteStateChanged?(muted)
    }
}
