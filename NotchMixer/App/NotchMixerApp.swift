import SwiftUI

@main
@MainActor
struct NotchMixerApp: App {
    @NSApplicationDelegateAdaptor(NotchMixerAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(model: appDelegate.model)
        } label: {
            MenuBarStatusLabel(model: appDelegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarStatusLabel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Label("Notch Mixer", systemImage: statusSymbol)
            .accessibilityLabel(accessibilitySummary)
    }

    private var statusSymbol: String {
        if model.hasControlledChannels {
            return "slider.horizontal.3"
        }
        return model.hasRunningOutput ? "speaker.wave.2.fill" : "speaker.wave.2"
    }

    private var accessibilitySummary: String {
        if model.activeChannelCount > 0 {
            return "Notch Mixer，正在独立控制 \(model.activeChannelCount) 个应用"
        }
        if model.hasControlledChannels {
            return "Notch Mixer，正在建立独立控制"
        }
        return "Notch Mixer，\(model.runningOutputCount) 个应用正在发声"
    }
}
