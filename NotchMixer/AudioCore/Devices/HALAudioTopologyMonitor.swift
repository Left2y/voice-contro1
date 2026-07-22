import CoreAudio
import Dispatch

final class HALAudioTopologyMonitor {
    private let queue = DispatchQueue(label: "com.cyleft.NotchMixer.audio-topology", qos: .utility)
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var observedDeviceID = AudioObjectID(kAudioObjectUnknown)

    func start(onChange: @escaping @Sendable () -> Void) throws {
        guard systemListener == nil else { return }

        let systemBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.bindCurrentDevice(onChange: onChange)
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
        for var address in Self.deviceAddresses {
            AudioObjectAddPropertyListenerBlock(deviceID, &address, queue, block)
        }
        observedDeviceID = deviceID
        deviceListener = block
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
