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
    var isFavorite: Bool = false
    var isIgnored: Bool = false
    var lastUsedAt: Date?
    var deviceControls: [String: StoredDeviceControl] = [:]

    static let native = StoredMixerSetting(volume: 1, isMuted: false, isEnabled: false)

    private enum CodingKeys: String, CodingKey {
        case volume
        case isMuted
        case isEnabled
        case isFavorite
        case isIgnored
        case lastUsedAt
        case deviceControls
    }

    init(
        volume: Float,
        isMuted: Bool,
        isEnabled: Bool,
        isFavorite: Bool = false,
        isIgnored: Bool = false,
        lastUsedAt: Date? = nil,
        deviceControls: [String: StoredDeviceControl] = [:]
    ) {
        self.volume = Self.clampedVolume(volume)
        self.isMuted = isMuted
        self.isEnabled = isEnabled
        self.isFavorite = isFavorite
        self.isIgnored = isIgnored
        self.lastUsedAt = lastUsedAt
        self.deviceControls = deviceControls.mapValues(\.normalized)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        volume = Self.clampedVolume(
            try container.decode(Float.self, forKey: .volume)
        )
        isMuted = try container.decode(Bool.self, forKey: .isMuted)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isIgnored = try container.decodeIfPresent(Bool.self, forKey: .isIgnored) ?? false
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        deviceControls = (try container.decodeIfPresent(
            [String: StoredDeviceControl].self,
            forKey: .deviceControls
        ) ?? [:]).mapValues(\.normalized)
    }

    func control(forDeviceUID uid: String?) -> StoredDeviceControl {
        guard let uid, let deviceControl = deviceControls[uid] else {
            return StoredDeviceControl(volume: volume, isMuted: isMuted)
        }
        return deviceControl.normalized
    }

    private static func clampedVolume(_ volume: Float) -> Float {
        min(max(volume.isFinite ? volume : 1, 0), 1)
    }
}

struct StoredDeviceControl: Codable, Equatable, Sendable {
    var volume: Float
    var isMuted: Bool

    var normalized: StoredDeviceControl {
        StoredDeviceControl(
            volume: min(max(volume.isFinite ? volume : 1, 0), 1),
            isMuted: isMuted
        )
    }
}

struct MixerScene: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var channelControls: [String: StoredDeviceControl]
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        channelControls: [String: StoredDeviceControl],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.channelControls = channelControls
        self.createdAt = createdAt
    }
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

protocol MixerSceneStoring {
    func load() -> [MixerScene]
    func save(_ scenes: [MixerScene])
}

struct UserDefaultsMixerSceneStore: MixerSceneStoring {
    private let defaults: UserDefaults
    private let key: String

    init(
        defaults: UserDefaults = .standard,
        key: String = "mixer.scenes.v3"
    ) {
        self.defaults = defaults
        self.key = key
    }

    func load() -> [MixerScene] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([MixerScene].self, from: data)) ?? []
    }

    func save(_ scenes: [MixerScene]) {
        guard let data = try? JSONEncoder().encode(scenes) else { return }
        defaults.set(data, forKey: key)
    }
}
