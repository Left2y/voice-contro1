import SwiftUI

@main
@MainActor
struct NotchMixerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(model: model)
        } label: {
            Label("Notch Mixer", systemImage: model.hasRunningOutput ? "waveform.badge.mic" : "waveform")
        }
        .menuBarExtraStyle(.window)
    }
}
