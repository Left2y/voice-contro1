import CoreAudio
import Darwin
import Dispatch
import Foundation

/// Mutable listener state is confined to `queue`. Core Audio invokes every
/// registered callback on that same queue.
final class HALAudioProcessMonitor: @unchecked Sendable {
    static let defaultReconciliationInterval: TimeInterval = 30.0
    static let processStateAddresses: [AudioObjectPropertyAddress] = [
        AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunning,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    ]

    private let queue = DispatchQueue(label: "com.cyleft.NotchMixer.process-monitor", qos: .utility)
    private let reconciliationInterval: TimeInterval
    private var systemListenerBlock: AudioObjectPropertyListenerBlock?
    private var processStateListenerBlock: AudioObjectPropertyListenerBlock?
    private var observedProcessListeners: [AudioObjectID: [AudioObjectPropertyAddress]] = [:]
    private var lastObservedRunningOutputs: [AudioObjectID: Bool] = [:]
    private var cachedPIDsByObjectID: [AudioObjectID: pid_t] = [:]
    private var reconciliationTimer: DispatchSourceTimer?
    private var onChangeHandler: (@Sendable () -> Void)?

    init(reconciliationInterval: TimeInterval = HALAudioProcessMonitor.defaultReconciliationInterval) {
        self.reconciliationInterval = max(reconciliationInterval, 0.25)
    }

    func start(onChange: @escaping @Sendable () -> Void) throws {
        try queue.sync {
            guard systemListenerBlock == nil else { return }
            self.onChangeHandler = onChange

            let stateBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.handleProcessStateCallback()
            }
            let systemBlock: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
                self?.handleSystemCallback(count: Int(count), addresses: addresses)
            }
            var registered: [AudioObjectPropertyAddress] = []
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
                    registered.append(address)
                }
            } catch {
                self.onChangeHandler = nil
                for var address in registered {
                    AudioObjectRemovePropertyListenerBlock(
                        AudioObjectID(kAudioObjectSystemObject),
                        &address,
                        queue,
                        systemBlock
                    )
                }
                throw error
            }
            processStateListenerBlock = stateBlock
            systemListenerBlock = systemBlock
            refreshProcessStateListeners()
            lastObservedRunningOutputs = readRunningOutputStates()
            startReconciliationTimer()
        }
    }

    func stop() {
        queue.sync {
            reconciliationTimer?.cancel()
            reconciliationTimer = nil

            if let systemListenerBlock {
                for var address in Self.systemAddresses {
                    AudioObjectRemovePropertyListenerBlock(
                        AudioObjectID(kAudioObjectSystemObject),
                        &address,
                        queue,
                        systemListenerBlock
                    )
                }
            }
            removeAllObservedProcessListeners()
            observedProcessListeners.removeAll()
            lastObservedRunningOutputs.removeAll()
            cachedPIDsByObjectID.removeAll()
            systemListenerBlock = nil
            processStateListenerBlock = nil
            onChangeHandler = nil
        }
    }

    deinit {
        stop()
    }

    static func hasRunningOutputStateChanged(
        previous: [AudioObjectID: Bool],
        current: [AudioObjectID: Bool]
    ) -> Bool {
        previous != current
    }

    private static let systemAddresses: [AudioObjectPropertyAddress] = [
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyServiceRestarted,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    ]

    private func handleProcessStateCallback() {
        lastObservedRunningOutputs = readRunningOutputStates()
        onChangeHandler?()
    }

    private func handleSystemCallback(count: Int, addresses: UnsafePointer<AudioObjectPropertyAddress>) {
        let restarted = (0..<count).contains { addresses[$0].mSelector == kAudioHardwarePropertyServiceRestarted }
        if restarted {
            removeAllObservedProcessListeners()
            cachedPIDsByObjectID.removeAll()
            reinstallSystemListeners()
        }
        refreshProcessStateListeners()
        lastObservedRunningOutputs = readRunningOutputStates()
        onChangeHandler?()
    }

    private func reinstallSystemListeners() {
        guard let systemListenerBlock else { return }
        let system = AudioObjectID(kAudioObjectSystemObject)
        for var address in Self.systemAddresses {
            AudioObjectRemovePropertyListenerBlock(system, &address, queue, systemListenerBlock)
        }
        for var address in Self.systemAddresses {
            let status = AudioObjectAddPropertyListenerBlock(system, &address, queue, systemListenerBlock)
            if status != noErr {
                Diagnostics.discovery.error(
                    "Failed to reinstall process-list listener \(address.mSelector, privacy: .public): \(status, privacy: .public)"
                )
            }
        }
    }

    private func removeAllObservedProcessListeners() {
        guard let processStateListenerBlock else { return }
        for (objectID, addresses) in observedProcessListeners {
            for address in addresses {
                var mutableAddress = address
                AudioObjectRemovePropertyListenerBlock(objectID, &mutableAddress, queue, processStateListenerBlock)
            }
        }
        observedProcessListeners.removeAll()
    }

    private func startReconciliationTimer() {
        reconciliationTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let intervalMs = max(Int((reconciliationInterval * 1000).rounded()), 250)
        timer.schedule(
            deadline: .now() + .milliseconds(intervalMs),
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(500)
        )
        timer.setEventHandler { [weak self] in
            self?.reconcileRunningOutputStatesIfChanged()
        }
        reconciliationTimer = timer
        timer.resume()
    }

    private func reconcileRunningOutputStatesIfChanged() {
        guard systemListenerBlock != nil else { return }
        let current = readRunningOutputStates()
        guard Self.hasRunningOutputStateChanged(previous: lastObservedRunningOutputs, current: current) else {
            return
        }
        lastObservedRunningOutputs = current
        refreshProcessStateListeners()
        onChangeHandler?()
    }

    private func activeObjectIDs(from objectIDs: [AudioObjectID]) -> [AudioObjectID] {
        let currentPID = getpid()
        let liveSet = Set(objectIDs)
        cachedPIDsByObjectID = cachedPIDsByObjectID.filter { liveSet.contains($0.key) }

        return objectIDs.filter { objectID in
            let pid: pid_t
            if let cached = cachedPIDsByObjectID[objectID] {
                pid = cached
            } else if let fetched: pid_t = try? CoreAudioPropertyReader.value(
                objectID: objectID,
                selector: kAudioProcessPropertyPID,
                initialValue: pid_t(0)
            ) {
                cachedPIDsByObjectID[objectID] = fetched
                pid = fetched
            } else {
                return false
            }
            return pid > 0 && pid != currentPID
        }
    }

    private func readRunningOutputStates() -> [AudioObjectID: Bool] {
        guard let objectIDs = try? CoreAudioPropertyReader.processObjectIDs() else {
            return lastObservedRunningOutputs
        }
        let filtered = activeObjectIDs(from: objectIDs)
        var states: [AudioObjectID: Bool] = [:]
        states.reserveCapacity(filtered.count)
        for objectID in filtered {
            let runningOutput: UInt32 = (try? CoreAudioPropertyReader.value(
                objectID: objectID,
                selector: kAudioProcessPropertyIsRunningOutput,
                initialValue: UInt32(0)
            )) ?? 0
            states[objectID] = runningOutput != 0
        }
        return states
    }

    private func refreshProcessStateListeners() {
        guard let processStateListenerBlock else { return }
        let nextObjectIDs: Set<AudioObjectID>
        do {
            nextObjectIDs = Set(activeObjectIDs(from: try CoreAudioPropertyReader.processObjectIDs()))
        } catch {
            Diagnostics.discovery.error(
                "Unable to refresh process-state listeners: \(error.localizedDescription, privacy: .public)"
            )
            return
        }

        let currentObservedIDs = Set(observedProcessListeners.keys)
        for objectID in currentObservedIDs.subtracting(nextObjectIDs) {
            for address in observedProcessListeners.removeValue(forKey: objectID) ?? [] {
                var mutableAddress = address
                AudioObjectRemovePropertyListenerBlock(objectID, &mutableAddress, queue, processStateListenerBlock)
            }
        }

        for objectID in nextObjectIDs.subtracting(currentObservedIDs) {
            var registeredAddresses: [AudioObjectPropertyAddress] = []
            for address in Self.processStateAddresses {
                var candidateAddress = address
                guard AudioObjectHasProperty(objectID, &candidateAddress) else { continue }
                let status = AudioObjectAddPropertyListenerBlock(
                    objectID,
                    &candidateAddress,
                    queue,
                    processStateListenerBlock
                )
                guard status == noErr else {
                    Diagnostics.discovery.error(
                        "Process-state listener registration failed for \(objectID, privacy: .public) selector \(candidateAddress.mSelector, privacy: .public): \(status, privacy: .public)"
                    )
                    continue
                }
                registeredAddresses.append(candidateAddress)
            }
            if !registeredAddresses.isEmpty {
                observedProcessListeners[objectID] = registeredAddresses
            }
        }
    }
}
