import AppKit

@MainActor
final class NotchMixerAppDelegate: NSObject, NSApplicationDelegate {
    private(set) static weak var current: NotchMixerAppDelegate?

    let model: AppModel
    private var islandController: NotchIslandWindowController?
    private var revealRequestObserver: NSObjectProtocol?
    private let existingInstance: NSRunningApplication?
    private let ownsAudioSession: Bool
    private static let revealRequestNotification = Notification.Name(
        "com.cyleft.NotchMixer.revealMixer"
    )

    override init() {
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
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
        observeRevealRequests()
        islandController?.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let revealRequestObserver {
            DistributedNotificationCenter.default().removeObserver(revealRequestObserver)
            self.revealRequestObserver = nil
        }
        islandController?.invalidate()
        islandController = nil
        if ownsAudioSession {
            model.restoreAllNative()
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
        islandController?.revealForLaunch()
    }

    private static func runningInstance() -> NSRunningApplication? {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier })
    }
}
