import Foundation

enum MixerChannelHealth: Equatable, Sendable {
    case native
    case starting
    case active
    case recovering
    case failed(String)

    var isControlled: Bool {
        switch self {
        case .starting, .active, .recovering:
            true
        case .native, .failed:
            false
        }
    }
}

struct MixerChannelControl: Equatable, Sendable {
    var volume: Float
    var isMuted: Bool
    var peak: Float
    var health: MixerChannelHealth

    static let native = MixerChannelControl(
        volume: 1,
        isMuted: false,
        peak: 0,
        health: .native
    )
}

struct StoredMixerSetting: Codable, Equatable, Sendable {
    var volume: Float
    var isMuted: Bool
    var isEnabled: Bool

    static let native = StoredMixerSetting(volume: 1, isMuted: false, isEnabled: false)
}

protocol MixerSettingsStoring {
    func load() -> [String: StoredMixerSetting]
    func save(_ settings: [String: StoredMixerSetting])
}

struct UserDefaultsMixerSettingsStore: MixerSettingsStoring {
    private let defaults: UserDefaults
    private let key: String

    init(
        defaults: UserDefaults = .standard,
        key: String = "mixer.channel.settings.v1"
    ) {
        self.defaults = defaults
        self.key = key
    }

    func load() -> [String: StoredMixerSetting] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: StoredMixerSetting].self, from: data)) ?? [:]
    }

    func save(_ settings: [String: StoredMixerSetting]) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}
