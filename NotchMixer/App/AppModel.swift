import Foundation

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var channels: [AppChannelSnapshot] = []
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var errorMessage: String?

    private let discovery: any AudioProcessDiscovering
    private let processMonitor: HALAudioProcessMonitor

    init(
        discovery: any AudioProcessDiscovering = HALAudioProcessDiscovery(),
        processMonitor: HALAudioProcessMonitor = HALAudioProcessMonitor()
    ) {
        self.discovery = discovery
        self.processMonitor = processMonitor
        refresh()
        startMonitoring()
    }

    var hasRunningOutput: Bool {
        channels.contains(where: \.isRunningOutput)
    }

    var runningOutputCount: Int {
        channels.count(where: \.isRunningOutput)
    }

    func refresh() {
        do {
            let processes = try discovery.discoverProcesses()
            channels = AppChannelProjector.project(processes)
            lastUpdatedAt = Date()
            errorMessage = nil
            Diagnostics.discovery.info(
                "Refreshed process list: \(processes.count, privacy: .public) processes, \(self.channels.count, privacy: .public) logical apps"
            )
        } catch {
            errorMessage = error.localizedDescription
            Diagnostics.discovery.error("Process discovery failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func startMonitoring() {
        do {
            try processMonitor.start { [weak self] in
                Task { @MainActor in
                    self?.refresh()
                }
            }
        } catch {
            Diagnostics.discovery.error("Process monitor unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }
}
