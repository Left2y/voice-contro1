import CoreAudio
import Dispatch

final class HALAudioProcessMonitor {
    private let queue = DispatchQueue(label: "com.cyleft.NotchMixer.process-monitor", qos: .utility)
    private var listenerBlock: AudioObjectPropertyListenerBlock?

    func start(onChange: @escaping @Sendable () -> Void) throws {
        guard listenerBlock == nil else { return }

        var address = Self.processListAddress
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            onChange()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue,
            block
        )
        guard status == noErr else {
            throw CoreAudioDiscoveryError.listenerRegistration(selector: address.mSelector, status: status)
        }
        listenerBlock = block
    }

    func stop() {
        guard let listenerBlock else { return }
        var address = Self.processListAddress
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue,
            listenerBlock
        )
        self.listenerBlock = nil
    }

    deinit {
        stop()
    }

    private static var processListAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
