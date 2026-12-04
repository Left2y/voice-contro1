import Foundation

enum MixerChannelHealth: Equatable, Sendable {
    case native
    case starting
    case active
    case recovering
    case failed(String)

    var isControlled: Bool {
        switch self {
        case .starting, .active, .recovering: true
        case .native, .failed: false
        }
    }
}

struct MixerChannelControl: Equatable, Sendable {
    var volume: Float
    var isMuted: Bool
    var peak: Float
    var health: MixerChannelHealth

    static let native = MixerChannelControl(volume: 1, isMuted: false, peak: 0, health: .native)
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
        case volume, isMuted, isEnabled, isFavorite, isIgnored, lastUsedAt, deviceControls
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
        let c = try decoder.container(keyedBy: CodingKeys.self)
        volume = Self.clampedVolume(try c.decode(Float.self, forKey: .volume))
        isMuted = try c.decode(Bool.self, forKey: .isMuted)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isIgnored = try c.decodeIfPresent(Bool.self, forKey: .isIgnored) ?? false
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        deviceControls = (try c.decodeIfPresent([String: StoredDeviceControl].self, forKey: .deviceControls) ?? [:])
            .mapValues(\.normalized)
    }

    func control(forDeviceUID uid: String?) -> StoredDeviceControl {
        guard let uid, let deviceControl = deviceControls[uid] else {
            return StoredDeviceControl(volume: volume, isMuted: isMuted)
        }
        return deviceControl.normalized
    }

    fileprivate static func clampedVolume(_ volume: Float) -> Float {
        min(max(volume.isFinite ? volume : 1, 0), 1)
    }
}

struct StoredDeviceControl: Codable, Equatable, Sendable {
    var volume: Float
    var isMuted: Bool

    var normalized: StoredDeviceControl {
        StoredDeviceControl(volume: StoredMixerSetting.clampedVolume(volume), isMuted: isMuted)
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

protocol MixerSceneStoring {
    func load() -> [MixerScene]
    func save(_ scenes: [MixerScene])
}

private struct CodableUserDefaultsStore<Value: Codable> {
    let defaults: UserDefaults
    let key: String
    let fallback: Value

    func load() -> Value {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(Value.self, from: data) else {
            return fallback
        }
        return decoded
    }

    func save(_ value: Value) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}

struct UserDefaultsMixerSettingsStore: MixerSettingsStoring {
    private let storage: CodableUserDefaultsStore<[String: StoredMixerSetting]>

    init(defaults: UserDefaults = .standard, key: String = "mixer.channel.settings.v1") {
        storage = CodableUserDefaultsStore(defaults: defaults, key: key, fallback: [:])
    }

    func load() -> [String: StoredMixerSetting] { storage.load() }
    func save(_ settings: [String: StoredMixerSetting]) { storage.save(settings) }
}

struct UserDefaultsMixerSceneStore: MixerSceneStoring {
    private let storage: CodableUserDefaultsStore<[MixerScene]>

    init(defaults: UserDefaults = .standard, key: String = "mixer.scenes.v3") {
        storage = CodableUserDefaultsStore(defaults: defaults, key: key, fallback: [])
    }

    func load() -> [MixerScene] { storage.load() }
    func save(_ scenes: [MixerScene]) { storage.save(scenes) }
}
