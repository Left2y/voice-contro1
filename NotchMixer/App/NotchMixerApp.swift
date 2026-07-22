import SwiftUI

@main
@MainActor
struct NotchMixerApp: App {
    @NSApplicationDelegateAdaptor(NotchMixerAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(model: appDelegate.model)
        } label: {
            Label(
                "Notch Mixer",
                systemImage: appDelegate.model.hasRunningOutput ? "waveform.badge.mic" : "waveform"
            )
        }
        .menuBarExtraStyle(.window)
    }
}
