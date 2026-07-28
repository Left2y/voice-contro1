import CoreAudio
import Dispatch

final class HALAudioTopologyMonitor {
    private let queue = DispatchQueue(label: "com.cyleft.NotchMixer.audio-topology", qos: .utility)
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var observedDeviceID = AudioObjectID(kAudioObjectUnknown)

    func start(onChange: @escaping @Sendable () -> Void) throws {
        guard systemListener == nil else { return }

        let systemBlock: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
            guard let self else { return }
            let serviceRestarted = (0..<Int(count)).contains { index in
                addresses[index].mSelector == kAudioHardwarePropertyServiceRestarted
            }
            if serviceRestarted {
                self.unbindCurrentDevice()
                // Audio-server restart invalidates cached HAL objects and may
                // invalidate listener registrations. Reinstall on the next
                // queue turn, then resolve the new default device from scratch.
                self.queue.async { [weak self] in
                    self?.reinstallSystemListeners()
                    self?.bindCurrentDevice(onChange: onChange)
                }
            } else {
                self.bindCurrentDevice(onChange: onChange)
            }
            onChange()
        }

        do {
            for var address in Self.systemAddresses {
                let status = AudioObjectAddPropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject),
                    &address,
                    queue,
                    systemBlock
                )
                guard status == noErr else {
                    throw CoreAudioDiscoveryError.listenerRegistration(
                        selector: address.mSelector,
                        status: status
                    )
                }
            }
            systemListener = systemBlock
            queue.async { [weak self] in
                self?.bindCurrentDevice(onChange: onChange)
            }
        } catch {
            for var address in Self.systemAddresses {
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

    func stop() {
        guard let systemListener else { return }
        queue.sync {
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
        }
    }

    deinit {
        stop()
    }

    private func bindCurrentDevice(onChange: @escaping @Sendable () -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        let deviceID = Self.defaultOutputDeviceID()
        guard deviceID != observedDeviceID else { return }

        unbindCurrentDevice()
        guard deviceID != kAudioObjectUnknown else { return }

        let block: AudioObjectPropertyListenerBlock = { _, _ in
            onChange()
        }
        var registeredAddresses: [AudioObjectPropertyAddress] = []
        for var address in Self.deviceAddresses {
            let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, queue, block)
            guard status == noErr else {
                for var registeredAddress in registeredAddresses {
                    AudioObjectRemovePropertyListenerBlock(
                        deviceID,
                        &registeredAddress,
                        queue,
                        block
                    )
                }
                Diagnostics.recovery.error(
                    "Failed to observe output topology selector \(address.mSelector, privacy: .public): \(status, privacy: .public)"
                )
                return
            }
            registeredAddresses.append(address)
        }
        observedDeviceID = deviceID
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
            let status = AudioObjectAddPropertyListenerBlock(
                system,
                &address,
                queue,
                systemListener
            )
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
        for var address in Self.deviceAddresses {
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &address, queue, deviceListener)
        }
        observedDeviceID = kAudioObjectUnknown
        self.deviceListener = nil
    }

    private static func defaultOutputDeviceID() -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : kAudioObjectUnknown
    }

    private static var systemAddresses: [AudioObjectPropertyAddress] {
        [
            AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyServiceRestarted,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
        ]
    }

    private static var deviceAddresses: [AudioObjectPropertyAddress] {
        [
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
}

// Core Audio callbacks and all mutable state are serialized on `queue`.
extension HALAudioTopologyMonitor: @unchecked Sendable {}
