import SwiftUI

@main
@MainActor
struct NotchMixerApp: App {
    @NSApplicationDelegateAdaptor(NotchMixerAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
