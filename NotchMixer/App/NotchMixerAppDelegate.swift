import AppKit

@MainActor
final class NotchMixerAppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var islandController: NotchIslandWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        islandController = NotchIslandWindowController(mixer: model)
        islandController?.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        islandController?.invalidate()
        islandController = nil
        model.restoreAllNative()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
