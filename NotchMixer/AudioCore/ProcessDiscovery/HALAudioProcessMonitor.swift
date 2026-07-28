import CoreAudio
import Dispatch

/// Mutable listener state is confined to `queue`. Core Audio invokes every
/// registered callback on that same queue.
final class HALAudioProcessMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.cyleft.NotchMixer.process-monitor", qos: .utility)
    private var processListListenerBlock: AudioObjectPropertyListenerBlock?
    private var processStateListenerBlock: AudioObjectPropertyListenerBlock?
    private var observedProcessObjectIDs: Set<AudioObjectID> = []

    func start(onChange: @escaping @Sendable () -> Void) throws {
        try queue.sync {
            guard processListListenerBlock == nil else { return }

            var address = Self.processListAddress
            let stateBlock: AudioObjectPropertyListenerBlock = { _, _ in
                onChange()
            }
            let listBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.refreshProcessStateListeners()
                onChange()
            }
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                queue,
                listBlock
            )
            guard status == noErr else {
                throw CoreAudioDiscoveryError.listenerRegistration(
                    selector: address.mSelector,
                    status: status
                )
            }
            processStateListenerBlock = stateBlock
            processListListenerBlock = listBlock
            refreshProcessStateListeners()
        }
    }

    func stop() {
        queue.sync {
            if let processListListenerBlock {
                var address = Self.processListAddress
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject),
                    &address,
                    queue,
                    processListListenerBlock
                )
            }
            if let processStateListenerBlock {
                var address = Self.processStateAddress
                for objectID in observedProcessObjectIDs {
                    AudioObjectRemovePropertyListenerBlock(
                        objectID,
                        &address,
                        queue,
                        processStateListenerBlock
                    )
                }
            }
            observedProcessObjectIDs.removeAll()
            processListListenerBlock = nil
            processStateListenerBlock = nil
        }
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

    private static var processStateAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private func refreshProcessStateListeners() {
        guard let processStateListenerBlock else { return }
        let nextObjectIDs: Set<AudioObjectID>
        do {
            nextObjectIDs = Set(try CoreAudioPropertyReader.processObjectIDs())
        } catch {
            Diagnostics.discovery.error(
                "Unable to refresh process-state listeners: \(error.localizedDescription, privacy: .public)"
            )
            return
        }

        let removed = observedProcessObjectIDs.subtracting(nextObjectIDs)
        let added = nextObjectIDs.subtracting(observedProcessObjectIDs)
        var address = Self.processStateAddress

        for objectID in removed {
            let status = AudioObjectRemovePropertyListenerBlock(
                objectID,
                &address,
                queue,
                processStateListenerBlock
            )
            if status != noErr {
                Diagnostics.discovery.debug(
                    "Process-state listener removal failed for \(objectID, privacy: .public): \(status, privacy: .public)"
                )
            }
        }

        for objectID in added {
            var candidateAddress = Self.processStateAddress
            guard AudioObjectHasProperty(objectID, &candidateAddress) else {
                continue
            }
            let status = AudioObjectAddPropertyListenerBlock(
                objectID,
                &candidateAddress,
                queue,
                processStateListenerBlock
            )
            guard status == noErr else {
                Diagnostics.discovery.error(
                    "Process-state listener registration failed for \(objectID, privacy: .public): \(status, privacy: .public)"
                )
                continue
            }
            observedProcessObjectIDs.insert(objectID)
        }
        observedProcessObjectIDs.subtract(removed)
    }
}
