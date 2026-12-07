import AppKit
import Carbon.HIToolbox

@MainActor
final class NotchMixerAppDelegate: NSObject, NSApplicationDelegate {
    private(set) static weak var current: NotchMixerAppDelegate?

    let model: AppModel
    private var islandController: NotchIslandWindowController?
    private var menuBarController: MenuBarPanelController?
    private var controlCenterController: ControlCenterWindowController?
    private var revealRequestObserver: NSObjectProtocol?
    private var globalHotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private let existingInstance: NSRunningApplication?
    private let ownsAudioSession: Bool
    private static let revealRequestNotification = Notification.Name("com.cyleft.NotchMixer.revealMixer")

    override init() {
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let existingInstance = isRunningTests ? nil : Self.runningInstance()
        self.existingInstance = existingInstance
        ownsAudioSession = !isRunningTests && existingInstance == nil
        model = AppModel(
            startsMonitoring: !isRunningTests && existingInstance == nil,
            restoresStoredChannels: !isRunningTests && existingInstance == nil,
            registersDefaultPlugins: false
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
        registerBuiltInPlugins()
        islandController = NotchIslandWindowController(mixer: model)
        menuBarController = MenuBarPanelController(model: model)
        let controlCenterController = ControlCenterWindowController(model: model)
        self.controlCenterController = controlCenterController

        model.pluginRegistry.onRequestOpenControlCenter = { [weak controlCenterController] destination in
            controlCenterController?.show(destination: destination)
        }
        controlCenterController.onWillShow = { [weak islandController, weak menuBarController] in
            islandController?.collapse()
            menuBarController?.hide()
        }
        controlCenterController.onRequestRevealNotch = { [weak self] in
            self?.revealMixer()
        }
        if let islandController, let menuBarController {
            islandController.onWillExpand = { [weak menuBarController] in menuBarController?.hide() }
            menuBarController.onWillShow = { [weak islandController] in islandController?.collapse() }
            menuBarController.onOpenControlCenter = { [weak controlCenterController] destination in
                controlCenterController?.show(destination: destination)
            }
        }
        observeRevealRequests()
        registerGlobalHotKey()
        islandController?.show()
        if ownsAudioSession {
            model.updateManager.scheduleAutomaticCheckIfNeeded()
        }
    }

    func registerBuiltInPlugins() {
        for plugin in Self.makeBuiltInPlugins(for: model) {
            model.pluginRegistry.register(plugin)
        }
    }

    static func makeBuiltInPlugins(
        for model: AppModel,
        userDefaults: UserDefaults = .standard
    ) -> [any IslandPlugin] {
        [
            AudioMixerPlugin(model: model),
            AICodingPlugin(defaults: userDefaults),
            SystemMonitorPlugin(defaults: userDefaults),
            QuickSwitchesPlugin(
                defaults: userDefaults,
                onOpenSettings: { @MainActor [weak model] in model?.pluginRegistry.isShowingSettings = true }
            ),
            SmartCleanerPlugin(defaults: userDefaults)
        ]
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let revealRequestObserver {
            DistributedNotificationCenter.default().removeObserver(revealRequestObserver)
            self.revealRequestObserver = nil
        }
        controlCenterController?.invalidate()
        controlCenterController = nil
        menuBarController?.invalidate()
        menuBarController = nil
        islandController?.invalidate()
        islandController = nil
        model.pluginRegistry.disableAllForTermination()
        model.updateManager.invalidate()
        unregisterGlobalHotKey()
        if ownsAudioSession {
            model.stopAllAudioPreservingPreferences()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        revealMixer()
        return true
    }

    func toggleMixerShortcut() {
        if islandController?.isExpandedOrPeeking == true {
            islandController?.collapse()
        } else if menuBarController?.isVisible == true {
            menuBarController?.hide()
        } else {
            revealMixer()
        }
    }

    private func observeRevealRequests() {
        revealRequestObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.revealRequestNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.revealMixer() }
        }
    }

    private func revealMixer() {
        menuBarController?.hide()
        if islandController?.revealForLaunch() != true {
            menuBarController?.show()
        }
    }

    private func registerGlobalHotKey() {
        guard globalHotKey == nil, hotKeyHandler == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let context = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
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
        let hotKeyID = EventHotKeyID(signature: OSType(0x4E_4D_58_52), id: 1)
        if RegisterEventHotKey(
            UInt32(kVK_ANSI_M),
            UInt32(cmdKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &globalHotKey
        ) != noErr {
            unregisterGlobalHotKey()
        }
    }

    private func unregisterGlobalHotKey() {
        if let globalHotKey { UnregisterEventHotKey(globalHotKey); self.globalHotKey = nil }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler); self.hotKeyHandler = nil }
    }

    private static let hotKeyCallback: EventHandlerUPP = { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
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
        guard status == noErr, hotKeyID.id == 1 else { return OSStatus(eventNotHandledErr) }
        let delegate = Unmanaged<NotchMixerAppDelegate>.fromOpaque(context).takeUnretainedValue()
        Task { @MainActor in delegate.toggleMixerShortcut() }
        return noErr
    }

    private static func runningInstance() -> NSRunningApplication? {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier })
    }
}
