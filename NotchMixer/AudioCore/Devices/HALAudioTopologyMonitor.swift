import CoreAudio
import Dispatch

protocol AudioTopologyMonitoring: AnyObject, Sendable {
    func start(onEvent: @escaping @Sendable (HALAudioTopologyMonitor.TopologyChangeKind) -> Void) throws
    func stop()
}

final class HALAudioTopologyMonitor: AudioTopologyMonitoring, @unchecked Sendable {
    enum TopologyChangeKind: Equatable, Sendable {
        case availableDevicesChanged
        case outputTopologyChanged
        case serviceRestarted
    }

    struct TopologySnapshot: Equatable, Sendable {
        let defaultOutputDeviceID: AudioObjectID
        let defaultOutputDeviceUID: String?
        let isDefaultDeviceAlive: Bool
        let nominalSampleRate: Double
        let outputChannelCounts: [UInt32]
        let externalOutputDeviceIDs: [AudioObjectID]
    }

    private let queue = DispatchQueue(label: "com.cyleft.NotchMixer.audio-topology", qos: .utility)
    private let snapshotProvider: @Sendable () -> TopologySnapshot
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var observedDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var registeredDeviceAddresses: [AudioObjectPropertyAddress] = []
    private var lastSnapshot: TopologySnapshot?
    private var onEventHandler: (@Sendable (TopologyChangeKind) -> Void)?

    init(snapshotProvider: @escaping @Sendable () -> TopologySnapshot = HALAudioTopologyMonitor.liveSnapshot) {
        self.snapshotProvider = snapshotProvider
    }

    func start(onChange: @escaping @Sendable () -> Void) throws {
        try start { event in
            switch event {
            case .outputTopologyChanged, .serviceRestarted:
                onChange()
            case .availableDevicesChanged:
                break
            }
        }
    }

    func start(onEvent: @escaping @Sendable (TopologyChangeKind) -> Void) throws {
        try queue.sync {
            guard systemListener == nil else { return }
            self.onEventHandler = onEvent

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
                lastSnapshot = snapshotProvider()
            } catch {
                self.onEventHandler = nil
                self.lastSnapshot = nil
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
            self.lastSnapshot = nil
            self.onEventHandler = nil
        }
    }

    deinit {
        stop()
    }

    static func evaluateChange(
        previous: TopologySnapshot?,
        current: TopologySnapshot,
        serviceRestarted: Bool
    ) -> TopologyChangeKind? {
        if serviceRestarted {
            return .serviceRestarted
        }
        guard let previous else { return nil }
        if previous.defaultOutputDeviceID != current.defaultOutputDeviceID
            || previous.defaultOutputDeviceUID != current.defaultOutputDeviceUID
            || previous.isDefaultDeviceAlive != current.isDefaultDeviceAlive
            || abs(previous.nominalSampleRate - current.nominalSampleRate) >= 0.5
            || previous.outputChannelCounts != current.outputChannelCounts {
            return .outputTopologyChanged
        }
        if previous.externalOutputDeviceIDs != current.externalOutputDeviceIDs {
            return .availableDevicesChanged
        }
        return nil
    }

    static func liveSnapshot() -> TopologySnapshot {
        let defaultID = defaultOutputDeviceID()
        guard defaultID != kAudioObjectUnknown, !HALAudioOutputDevice.isOwnedAggregateDevice(objectID: defaultID) else {
            return TopologySnapshot(
                defaultOutputDeviceID: kAudioObjectUnknown,
                defaultOutputDeviceUID: nil,
                isDefaultDeviceAlive: false,
                nominalSampleRate: 0,
                outputChannelCounts: [],
                externalOutputDeviceIDs: HALAudioOutputDevice.externalOutputDeviceIDs()
            )
        }
        let uid = (try? CoreAudioPropertyReader.ownedString(
            objectID: defaultID,
            selector: kAudioDevicePropertyDeviceUID
        )) ?? nil
        let alive: UInt32 = (try? CoreAudioPropertyReader.value(
            objectID: defaultID,
            selector: kAudioDevicePropertyDeviceIsAlive,
            initialValue: UInt32(0)
        )) ?? 0
        let sampleRate = (try? CoreAudioPropertyReader.float64(
            objectID: defaultID,
            selector: kAudioDevicePropertyNominalSampleRate
        )) ?? 0
        let channelCounts = CoreAudioPropertyReader.outputChannelCounts(deviceID: defaultID)
        return TopologySnapshot(
            defaultOutputDeviceID: defaultID,
            defaultOutputDeviceUID: uid,
            isDefaultDeviceAlive: alive != 0,
            nominalSampleRate: sampleRate,
            outputChannelCounts: channelCounts,
            externalOutputDeviceIDs: HALAudioOutputDevice.externalOutputDeviceIDs()
        )
    }

    func evaluateSnapshotTransitionForTesting(_ current: TopologySnapshot, serviceRestarted: Bool = false) -> TopologyChangeKind? {
        queue.sync {
            let change = Self.evaluateChange(previous: lastSnapshot, current: current, serviceRestarted: serviceRestarted)
            lastSnapshot = current
            if let change {
                onEventHandler?(change)
            }
            return change
        }
    }

    private func handleSystemCallback(count: Int, addresses: UnsafePointer<AudioObjectPropertyAddress>) {
        dispatchPrecondition(condition: .onQueue(queue))
        let serviceRestarted = (0..<count).contains { addresses[$0].mSelector == kAudioHardwarePropertyServiceRestarted }
        if serviceRestarted {
            unbindCurrentDevice()
            reinstallSystemListeners()
        }
        bindCurrentDevice()
        emitIfTopologyChanged(serviceRestarted: serviceRestarted)
    }

    private func handleDeviceCallback() {
        dispatchPrecondition(condition: .onQueue(queue))
        emitIfTopologyChanged(serviceRestarted: false)
    }

    private func emitIfTopologyChanged(serviceRestarted: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        let current = snapshotProvider()
        let change = Self.evaluateChange(
            previous: lastSnapshot,
            current: current,
            serviceRestarted: serviceRestarted
        )
        lastSnapshot = current
        if let change {
            onEventHandler?(change)
        }
    }

    private func bindCurrentDevice() {
        dispatchPrecondition(condition: .onQueue(queue))
        let deviceID = Self.defaultOutputDeviceID()
        guard deviceID == kAudioObjectUnknown || !HALAudioOutputDevice.isOwnedAggregateDevice(objectID: deviceID) else {
            return
        }
        guard deviceID != observedDeviceID else { return }

        unbindCurrentDevice()
        guard deviceID != kAudioObjectUnknown else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleDeviceCallback()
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
