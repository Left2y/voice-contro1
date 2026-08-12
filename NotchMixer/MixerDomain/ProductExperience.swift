import Foundation

enum NotchMixerRuntime {
    static var isRunningTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }
}

enum FirstSuccessStep: Equatable, Sendable {
    case playAudio
    case adjustOneApp
    case reviewPermission
    case complete
}

enum LocalProductSignal: Equatable, Sendable {
    case volumeAdjustment
    case muteToggle
    case soloStarted
    case recovery
    case independentControlStarted
}

/// Small, privacy-preserving counters that help a tester describe whether the
/// product reached its core value. These values never leave UserDefaults
/// unless the user explicitly copies the diagnostics report.
struct ProductExperienceSnapshot: Codable, Equatable, Sendable {
    var firstLaunchedAt: Date
    var firstSuccessAt: Date?
    var hasCompletedFirstSuccess: Bool
    var volumeAdjustmentCount: Int
    var muteToggleCount: Int
    var soloSessionCount: Int
    var recoveryCount: Int
    var independentControlStartCount: Int

    static func fresh(now: Date = Date()) -> ProductExperienceSnapshot {
        ProductExperienceSnapshot(
            firstLaunchedAt: now,
            firstSuccessAt: nil,
            hasCompletedFirstSuccess: false,
            volumeAdjustmentCount: 0,
            muteToggleCount: 0,
            soloSessionCount: 0,
            recoveryCount: 0,
            independentControlStartCount: 0
        )
    }

    mutating func record(_ signal: LocalProductSignal, now: Date = Date()) {
        switch signal {
        case .volumeAdjustment:
            volumeAdjustmentCount = Self.incremented(volumeAdjustmentCount)
        case .muteToggle:
            muteToggleCount = Self.incremented(muteToggleCount)
        case .soloStarted:
            soloSessionCount = Self.incremented(soloSessionCount)
        case .recovery:
            recoveryCount = Self.incremented(recoveryCount)
        case .independentControlStarted:
            independentControlStartCount = Self.incremented(
                independentControlStartCount
            )
            if !hasCompletedFirstSuccess {
                hasCompletedFirstSuccess = true
                firstSuccessAt = now
            }
        }
    }

    private static func incremented(_ value: Int) -> Int {
        value == Int.max ? value : value + 1
    }

    private enum CodingKeys: String, CodingKey {
        case firstLaunchedAt
        case firstSuccessAt
        case hasCompletedFirstSuccess
        case volumeAdjustmentCount
        case muteToggleCount
        case soloSessionCount
        case recoveryCount
        case independentControlStartCount
    }

    init(
        firstLaunchedAt: Date,
        firstSuccessAt: Date?,
        hasCompletedFirstSuccess: Bool,
        volumeAdjustmentCount: Int,
        muteToggleCount: Int,
        soloSessionCount: Int,
        recoveryCount: Int,
        independentControlStartCount: Int
    ) {
        self.firstLaunchedAt = firstLaunchedAt
        self.firstSuccessAt = firstSuccessAt
        self.hasCompletedFirstSuccess = hasCompletedFirstSuccess
        self.volumeAdjustmentCount = max(volumeAdjustmentCount, 0)
        self.muteToggleCount = max(muteToggleCount, 0)
        self.soloSessionCount = max(soloSessionCount, 0)
        self.recoveryCount = max(recoveryCount, 0)
        self.independentControlStartCount = max(
            independentControlStartCount,
            0
        )
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        firstLaunchedAt = try container.decodeIfPresent(
            Date.self,
            forKey: .firstLaunchedAt
        ) ?? Date()
        firstSuccessAt = try container.decodeIfPresent(
            Date.self,
            forKey: .firstSuccessAt
        )
        hasCompletedFirstSuccess = try container.decodeIfPresent(
            Bool.self,
            forKey: .hasCompletedFirstSuccess
        ) ?? false
        volumeAdjustmentCount = max(
            try container.decodeIfPresent(
                Int.self,
                forKey: .volumeAdjustmentCount
            ) ?? 0,
            0
        )
        muteToggleCount = max(
            try container.decodeIfPresent(Int.self, forKey: .muteToggleCount)
                ?? 0,
            0
        )
        soloSessionCount = max(
            try container.decodeIfPresent(Int.self, forKey: .soloSessionCount)
                ?? 0,
            0
        )
        recoveryCount = max(
            try container.decodeIfPresent(Int.self, forKey: .recoveryCount)
                ?? 0,
            0
        )
        independentControlStartCount = max(
            try container.decodeIfPresent(
                Int.self,
                forKey: .independentControlStartCount
            ) ?? 0,
            0
        )
    }
}

protocol ProductExperienceStoring {
    func load() -> ProductExperienceSnapshot
    func save(_ snapshot: ProductExperienceSnapshot)
}

struct UserDefaultsProductExperienceStore: ProductExperienceStoring {
    private let defaults: UserDefaults
    private let key: String

    init(
        defaults: UserDefaults = .standard,
        key: String = "product.experience.v1"
    ) {
        self.defaults = defaults
        self.key = key
    }

    func load() -> ProductExperienceSnapshot {
        guard let data = defaults.data(forKey: key),
              let snapshot = try? JSONDecoder().decode(
                  ProductExperienceSnapshot.self,
                  from: data
              ) else {
            return .fresh()
        }
        return snapshot
    }

    func save(_ snapshot: ProductExperienceSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: key)
    }
}

final class VolatileProductExperienceStore: ProductExperienceStoring {
    private var snapshot: ProductExperienceSnapshot

    init(snapshot: ProductExperienceSnapshot = .fresh()) {
        self.snapshot = snapshot
    }

    func load() -> ProductExperienceSnapshot {
        snapshot
    }

    func save(_ snapshot: ProductExperienceSnapshot) {
        self.snapshot = snapshot
    }
}

enum ProductExperienceStoreFactory {
    static func makeDefault() -> any ProductExperienceStoring {
        if NotchMixerRuntime.isRunningTests {
            return VolatileProductExperienceStore()
        }
        return UserDefaultsProductExperienceStore()
    }
}
