import Foundation

enum AudioCaptureAccessState: Equatable, Sendable {
    case unknown
    case requesting
    case available
    case needsReview
}

struct MixerChannelFailure: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case permission
        case unsupportedOutput
        case timeout
        case stalled
        case engine
    }

    static let audioEngineErrorDomain = "com.cyleft.NotchMixer.AudioChannel"

    let kind: Kind
    let message: String

    var offersPermissionSettings: Bool {
        kind == .permission
    }

    static func from(_ error: any Error) -> MixerChannelFailure {
        let error = error as NSError
        guard error.domain == audioEngineErrorDomain else {
            return MixerChannelFailure(
                kind: .engine,
                message: error.localizedDescription
            )
        }

        // These values mirror EngineError in NMAudioChannelEngine.mm. Keep the
        // public presentation typed even though Core Audio reaches Swift as
        // NSError through the Objective-C bridge.
        switch error.code {
        case 4, 5, 6, 10:
            return MixerChannelFailure(
                kind: .unsupportedOutput,
                message: error.localizedDescription
            )
        case 7:
            return MixerChannelFailure(
                kind: .permission,
                message: "Voice Contro1 无法读取该应用的系统音频。请检查“录屏与系统录音”权限后重试。"
            )
        default:
            return MixerChannelFailure(
                kind: .engine,
                message: error.localizedDescription
            )
        }
    }

    static func timeout(message: String) -> MixerChannelFailure {
        MixerChannelFailure(kind: .timeout, message: message)
    }

    static func stalled(message: String) -> MixerChannelFailure {
        MixerChannelFailure(kind: .stalled, message: message)
    }
}

enum MixerChannelHealth: Equatable, Sendable {
    case native
    case starting
    case active
    case recovering
    case failed(MixerChannelFailure)

    var isControlled: Bool {
        switch self {
        case .starting, .active, .recovering:
            true
        case .native, .failed:
            false
        }
    }
}

struct MixerSurfaceIssue: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case discovery
        case outputDeviceSwitch
        case outputCompatibility
    }

    let kind: Kind
    let title: String
    let message: String

    var id: Kind { kind }

    var replacesChannelContent: Bool {
        kind == .discovery
    }

    var systemImageName: String {
        switch kind {
        case .discovery:
            "exclamationmark.triangle.fill"
        case .outputDeviceSwitch:
            "speaker.slash.fill"
        case .outputCompatibility:
            "waveform.badge.exclamationmark"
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
