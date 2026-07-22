import OSLog

enum Diagnostics {
    static let discovery = Logger(subsystem: "com.cyleft.NotchMixer", category: "ProcessDiscovery")
    static let engine = Logger(subsystem: "com.cyleft.NotchMixer", category: "AudioEngine")
    static let recovery = Logger(subsystem: "com.cyleft.NotchMixer", category: "Recovery")
}
