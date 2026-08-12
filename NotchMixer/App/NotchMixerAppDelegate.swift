import AppKit
import Carbon.HIToolbox

@MainActor
final class NotchMixerAppDelegate: NSObject, NSApplicationDelegate {
    private(set) static weak var current: NotchMixerAppDelegate?

    let model: AppModel
    private var islandController: NotchIslandWindowController?
    private var menuBarController: MenuBarPanelController?
    private var trustCenterController: TrustCenterWindowController?
    private var revealRequestObserver: NSObjectProtocol?
    private var systemLifecycleObservers: [NSObjectProtocol] = []
    private var wakeRecoveryTask: Task<Void, Never>?
    private var globalHotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private let existingInstance: NSRunningApplication?
    private let ownsAudioSession: Bool
    private static let revealRequestNotification = Notification.Name(
        "com.cyleft.NotchMixer.revealMixer"
    )

    override init() {
        let isRunningTests = NotchMixerRuntime.isRunningTests
        let existingInstance = isRunningTests ? nil : Self.runningInstance()
        self.existingInstance = existingInstance
        ownsAudioSession = !isRunningTests && existingInstance == nil
        model = AppModel(
            startsMonitoring: !isRunningTests && existingInstance == nil,
            restoresStoredChannels: !isRunningTests && existingInstance == nil
        )
        super.init()
        Self.current = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let existingInstance {
            DistributedNotificationCenter.default().postNotificationName(
                Self.revealRequestNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            existingInstance.activate(options: [.activateAllWindows])
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        islandController = NotchIslandWindowController(mixer: model)
        menuBarController = MenuBarPanelController(model: model)
        if let islandController, let menuBarController {
            islandController.onWillExpand = { [weak menuBarController] in
                menuBarController?.hide()
            }
            menuBarController.onWillShow = { [weak islandController] in
                islandController?.collapse()
            }
        }
        observeRevealRequests()
        observeSystemLifecycle()
        registerGlobalHotKey()
        islandController?.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let revealRequestObserver {
            DistributedNotificationCenter.default().removeObserver(revealRequestObserver)
            self.revealRequestObserver = nil
        }
        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = nil
        for observer in systemLifecycleObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        systemLifecycleObservers.removeAll()
        menuBarController?.invalidate()
        menuBarController = nil
        islandController?.invalidate()
        islandController = nil
        trustCenterController?.invalidate()
        trustCenterController = nil
        unregisterGlobalHotKey()
        if ownsAudioSession {
            model.stopAllAudioPreservingPreferences()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        revealMixer()
        return true
    }

    private func observeRevealRequests() {
        revealRequestObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.revealRequestNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.revealMixer()
            }
        }
    }

    private func revealMixer() {
        menuBarController?.hide()
        if islandController?.revealForLaunch() != true {
            menuBarController?.show()
        }
    }

    func showTrustCenter() {
        menuBarController?.hide()
        islandController?.collapse()
        if trustCenterController == nil {
            trustCenterController = TrustCenterWindowController(model: model)
        }
        trustCenterController?.show()
    }

    private func observeSystemLifecycle() {
        let center = NSWorkspace.shared.notificationCenter
        let sleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.wakeRecoveryTask?.cancel()
                self.wakeRecoveryTask = nil
                self.model.prepareForSystemSleep()
            }
        }
        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.wakeRecoveryTask?.cancel()
                self.wakeRecoveryTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(750))
                    guard !Task.isCancelled, let self else { return }
                    self.wakeRecoveryTask = nil
                    self.model.resumeAfterSystemWake()
                }
            }
        }
        systemLifecycleObservers = [sleepObserver, wakeObserver]
    }

    /// Carbon hot keys provide a global shortcut without asking for
    /// Accessibility or Input Monitoring permission.
    private func registerGlobalHotKey() {
        guard globalHotKey == nil, hotKeyHandler == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let context = UnsafeMutableRawPointer(
            Unmanaged.passUnretained(self).toOpaque()
        )
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.hotKeyCallback,
            1,
            &eventType,
            context,
            &hotKeyHandler
        )
        guard installStatus == noErr else {
            hotKeyHandler = nil
            return
        }

        let hotKeyID = EventHotKeyID(
            signature: OSType(0x4E_4D_58_52), // "NMXR"
            id: 1
        )
        let registerStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_M),
            UInt32(cmdKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &globalHotKey
        )
        if registerStatus != noErr {
            unregisterGlobalHotKey()
        }
    }

    private func unregisterGlobalHotKey() {
        if let globalHotKey {
            UnregisterEventHotKey(globalHotKey)
            self.globalHotKey = nil
        }
        if let hotKeyHandler {
            RemoveEventHandler(hotKeyHandler)
            self.hotKeyHandler = nil
        }
    }

    private static let hotKeyCallback: EventHandlerUPP = { _, event, context in
        guard let event, let context else {
            return OSStatus(eventNotHandledErr)
        }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr, hotKeyID.id == 1 else {
            return OSStatus(eventNotHandledErr)
        }
        let delegate = Unmanaged<NotchMixerAppDelegate>
            .fromOpaque(context)
            .takeUnretainedValue()
        Task { @MainActor in
            delegate.revealMixer()
        }
        return noErr
    }

    private static func runningInstance() -> NSRunningApplication? {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier })
    }
}
