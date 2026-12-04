import Foundation

enum SafetyTier: String, Codable, Hashable, Sendable {
    case safeCache, personalData, sharedProtected

    var displayName: String {
        switch self {
        case .safeCache: "安全缓存"
        case .personalData: "个人数据"
        case .sharedProtected: "共享受保护"
        }
    }
}

enum CandidateStatus: Codable, Hashable, Sendable {
    case ready, skippedBusy(String), timedOut, protectedWhitelist

    var isReady: Bool { if case .ready = self { return true }; return false }

    var badgeText: String? {
        switch self {
        case .ready: nil
        case let .skippedBusy(p): "运行中: \(p)"
        case .timedOut: "扫描超时"
        case .protectedWhitelist: "白名单保护"
        }
    }
}

enum CleanCategory: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case xcodeDerivedData, coreSimulatorCaches, homebrewCache, npmCache, pnpmStore, yarnCache, pipCache, uvCache, cargoCache, userTrash
    case appBundle, appCaches, appSavedState, appLogs, appContainers, appSupport, appPreferences, appLaunchAgents

    var id: String { rawValue }

    static let devCacheCategories: [CleanCategory] = [
        .xcodeDerivedData, .coreSimulatorCaches, .homebrewCache, .npmCache, .pnpmStore,
        .yarnCache, .pipCache, .uvCache, .cargoCache, .userTrash
    ]

    var isDevCache: Bool { Self.devCacheCategories.contains(self) }
    var isAppResidual: Bool { !isDevCache }

    private static let specs: [CleanCategory: (name: String, symbol: String)] = [
        .xcodeDerivedData: ("Xcode DerivedData", "hammer"),
        .coreSimulatorCaches: ("CoreSimulator 缓存", "iphone"),
        .homebrewCache: ("Homebrew 缓存", "mug"),
        .npmCache: ("npm 缓存", "shippingbox"),
        .pnpmStore: ("pnpm Store", "shippingbox"),
        .yarnCache: ("Yarn 缓存", "shippingbox"),
        .pipCache: ("pip 缓存", "cube.box"),
        .uvCache: ("uv 缓存", "cube.box"),
        .cargoCache: ("Cargo 注册缓存", "gearshape.2"),
        .userTrash: ("用户废纸篓 (~/.Trash)", "trash"),
        .appBundle: ("应用本体 (.app)", "app.badge.checkmark"),
        .appCaches: ("应用缓存 (Caches)", "internaldrive"),
        .appSavedState: ("应用窗口状态 (Saved State)", "macwindow"),
        .appLogs: ("应用日志 (Logs)", "doc.text"),
        .appContainers: ("应用容器数据 (Containers)", "archivebox"),
        .appSupport: ("应用支持数据 (Application Support)", "folder.badge.person.crop"),
        .appPreferences: ("偏好配置 (Preferences)", "slider.horizontal.3"),
        .appLaunchAgents: ("用户启动项 (LaunchAgents)", "bolt.horizontal")
    ]

    var displayName: String { Self.specs[self]?.name ?? rawValue }
    var symbolName: String { Self.specs[self]?.symbol ?? "doc" }
}

struct CleanCandidate: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let category: CleanCategory
    let title: String
    let path: String
    let sizeBytes: UInt64
    let itemCount: Int
    let safetyTier: SafetyTier
    var status: CandidateStatus
    var isSelected: Bool
    var existsOnDisk: Bool

    init(
        id: String, category: CleanCategory, title: String, path: String,
        sizeBytes: UInt64, itemCount: Int, safetyTier: SafetyTier,
        status: CandidateStatus, isSelected: Bool, existsOnDisk: Bool = true
    ) {
        self.id = id; self.category = category; self.title = title; self.path = path
        self.sizeBytes = sizeBytes; self.itemCount = itemCount; self.safetyTier = safetyTier
        self.status = status; self.isSelected = status.isReady ? isSelected : false; self.existsOnDisk = existsOnDisk
    }

    var url: URL { URL(fileURLWithPath: path) }
    var canToggleSelection: Bool { status.isReady && existsOnDisk && (sizeBytes > 0 || itemCount > 0 || category.isAppResidual) }
}

struct AppUninstallPlan: Codable, Equatable, Sendable {
    let appURL: URL
    let appName: String
    let bundleID: String?
    let appSizeBytes: UInt64
    var safeResiduals: [CleanCandidate]
    var personalData: [CleanCandidate]
    let sharedKeptPaths: [String]
    let configReferences: [String]
    let isProtectedSystemApp: Bool
    let protectionReason: String?

    init(
        appURL: URL, appName: String, bundleID: String?, appSizeBytes: UInt64,
        safeResiduals: [CleanCandidate], personalData: [CleanCandidate],
        sharedKeptPaths: [String], configReferences: [String],
        isProtectedSystemApp: Bool = false, protectionReason: String? = nil
    ) {
        self.appURL = appURL; self.appName = appName; self.bundleID = bundleID; self.appSizeBytes = appSizeBytes
        self.safeResiduals = safeResiduals; self.personalData = personalData; self.sharedKeptPaths = sharedKeptPaths
        self.configReferences = configReferences; self.isProtectedSystemApp = isProtectedSystemApp; self.protectionReason = protectionReason
    }

    func selectedTrashBytes(includeAppBundle: Bool) -> UInt64 {
        let appBytes: UInt64 = (includeAppBundle && !isProtectedSystemApp) ? appSizeBytes : 0
        let safeBytes = safeResiduals.filter { $0.isSelected && $0.status.isReady }.reduce(into: UInt64(0)) { $0 &+= $1.sizeBytes }
        let personalBytes = personalData.filter { $0.isSelected && $0.status.isReady }.reduce(into: UInt64(0)) { $0 &+= $1.sizeBytes }
        return appBytes &+ safeBytes &+ personalBytes
    }
}

struct CleanerAuditEntry: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let action: String
    let freedBytes: UInt64
    let itemCount: Int
    let routedToTrash: Bool
    let details: [String]

    init(id: UUID = UUID(), timestamp: Date = Date(), action: String, freedBytes: UInt64, itemCount: Int, routedToTrash: Bool, details: [String] = []) {
        self.id = id; self.timestamp = timestamp; self.action = action; self.freedBytes = freedBytes
        self.itemCount = itemCount; self.routedToTrash = routedToTrash; self.details = details
    }

    private enum CodingKeys: String, CodingKey { case id, timestamp, action, freedBytes, itemCount, routedToTrash, details }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); timestamp = try c.decode(Date.self, forKey: .timestamp)
        action = try c.decode(String.self, forKey: .action); freedBytes = try c.decode(UInt64.self, forKey: .freedBytes)
        itemCount = try c.decode(Int.self, forKey: .itemCount); routedToTrash = try c.decode(Bool.self, forKey: .routedToTrash)
        details = try c.decodeIfPresent([String].self, forKey: .details) ?? []
    }
}

struct DiskSpaceStatus: Equatable, Sendable {
    let volumePath: String
    let totalBytes: UInt64
    let availableBytes: UInt64
    let trashBytes: UInt64
    let trashItemCount: Int
    let moCLIPath: String?

    var usedFraction: Double {
        guard totalBytes > 0, totalBytes > availableBytes else { return totalBytes > 0 ? 1 : 0 }
        return min(max(Double(totalBytes - availableBytes) / Double(totalBytes), 0), 1)
    }
}

struct DryRunPreview: Equatable, Sendable {
    let candidates: [CleanCandidate]
    let selectedBytes: UInt64
    let selectedItemCount: Int
    let skippedBusyCount: Int
    let protectedCount: Int
    let timedOutCount: Int
    let routesToTrashCount: Int
    let permanentlyEmptiesTrashCount: Int
}

struct CleanerExecutionResult: Equatable, Sendable {
    let freedBytes: UInt64
    let itemCount: Int
    let routedToTrash: Bool
    let skippedPaths: [String]
    let trashedOrCleanedPaths: [String]
}

enum CleanerFormatting {
    static func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
    }

    static func formatCompactBytes(_ bytes: UInt64) -> String {
        let loc = Locale(identifier: "en_US_POSIX")
        if bytes == 0 { return "0 KB" }
        if bytes < 1_000_000 { return "\(max(1, Int((Double(bytes) / 1_000.0).rounded()))) KB" }
        if bytes < 10_000_000 { return String(format: "%.1f MB", locale: loc, Double(bytes) / 1_000_000.0) }
        if bytes < 1_000_000_000 { return "\(Int((Double(bytes) / 1_000_000.0).rounded())) MB" }
        if bytes < 100_000_000_000 { return String(format: "%.1f GB", locale: loc, Double(bytes) / 1_000_000_000.0) }
        return String(format: "%.0f GB", locale: loc, Double(bytes) / 1_000_000_000.0)
    }

    static func abbreviatedHomePath(_ path: String, homePath: String = NSHomeDirectory()) -> String {
        if path == homePath { return "~" }
        let pfx = homePath.hasSuffix("/") ? homePath : homePath + "/"
        return path.hasPrefix(pfx) ? "~/" + path.dropFirst(pfx.count) : path
    }
}
