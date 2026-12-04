import CoreAudio
import Dispatch

final class HALAudioTopologyMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.cyleft.NotchMixer.audio-topology", qos: .utility)
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var observedDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var registeredDeviceAddresses: [AudioObjectPropertyAddress] = []
    private var onChangeHandler: (@Sendable () -> Void)?

    func start(onChange: @escaping @Sendable () -> Void) throws {
        try queue.sync {
            guard systemListener == nil else { return }
            self.onChangeHandler = onChange

            let systemBlock: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
                self?.handleSystemCallback(count: Int(count), addresses: addresses)
            }
            var registeredSystemAddresses: [AudioObjectPropertyAddress] = []
            do {
                for var address in Self.systemAddresses {
                    let status = AudioObjectAddPropertyListenerBlock(
                        AudioObjectID(kAudioObjectSystemObject),
                        &address,
                        queue,
                        systemBlock
                    )
                    guard status == noErr else {
                        throw CoreAudioDiscoveryError.listenerRegistration(selector: address.mSelector, status: status)
                    }
                    registeredSystemAddresses.append(address)
                }
                systemListener = systemBlock
                bindCurrentDevice()
            } catch {
                self.onChangeHandler = nil
                for var address in registeredSystemAddresses {
                    AudioObjectRemovePropertyListenerBlock(
                        AudioObjectID(kAudioObjectSystemObject),
                        &address,
                        queue,
                        systemBlock
                    )
                }
                throw error
            }
        }
    }

    func stop() {
        queue.sync {
            guard let systemListener else { return }
            unbindCurrentDevice()
            for var address in Self.systemAddresses {
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject),
                    &address,
                    queue,
                    systemListener
                )
            }
            self.systemListener = nil
            self.onChangeHandler = nil
        }
    }

    deinit {
        stop()
    }

    private func handleSystemCallback(count: Int, addresses: UnsafePointer<AudioObjectPropertyAddress>) {
        dispatchPrecondition(condition: .onQueue(queue))
        let serviceRestarted = (0..<count).contains { addresses[$0].mSelector == kAudioHardwarePropertyServiceRestarted }
        if serviceRestarted {
            unbindCurrentDevice()
            reinstallSystemListeners()
        }
        bindCurrentDevice()
        onChangeHandler?()
    }

    private func bindCurrentDevice() {
        dispatchPrecondition(condition: .onQueue(queue))
        let deviceID = Self.defaultOutputDeviceID()
        guard deviceID != observedDeviceID else { return }

        unbindCurrentDevice()
        guard deviceID != kAudioObjectUnknown else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onChangeHandler?()
        }
        var registered: [AudioObjectPropertyAddress] = []
        for var address in Self.deviceAddresses {
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, queue, block)
            guard status == noErr else {
                for var regAddress in registered {
                    AudioObjectRemovePropertyListenerBlock(deviceID, &regAddress, queue, block)
                }
                Diagnostics.recovery.error(
                    "Failed to observe output topology selector \(address.mSelector, privacy: .public): \(status, privacy: .public)"
                )
                return
            }
            registered.append(address)
        }
        observedDeviceID = deviceID
        registeredDeviceAddresses = registered
        deviceListener = block
    }

    private func reinstallSystemListeners() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let systemListener else { return }
        let system = AudioObjectID(kAudioObjectSystemObject)
        for var address in Self.systemAddresses {
            AudioObjectRemovePropertyListenerBlock(system, &address, queue, systemListener)
        }
        for var address in Self.systemAddresses {
            let status = AudioObjectAddPropertyListenerBlock(system, &address, queue, systemListener)
            if status != noErr {
                Diagnostics.recovery.error(
                    "Failed to reinstall HAL listener \(address.mSelector, privacy: .public): \(status, privacy: .public)"
                )
            }
        }
    }

    private func unbindCurrentDevice() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard observedDeviceID != kAudioObjectUnknown, let deviceListener else { return }
        for var address in registeredDeviceAddresses {
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &address, queue, deviceListener)
        }
        observedDeviceID = kAudioObjectUnknown
        registeredDeviceAddresses.removeAll()
        self.deviceListener = nil
    }

    private static func defaultOutputDeviceID() -> AudioObjectID {
        (try? CoreAudioPropertyReader.value(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            initialValue: AudioObjectID(kAudioObjectUnknown)
        )) ?? kAudioObjectUnknown
    }

    private static let systemAddresses: [AudioObjectPropertyAddress] = [
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyServiceRestarted,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    ]

    private static let deviceAddresses: [AudioObjectPropertyAddress] = [
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    ]
}
