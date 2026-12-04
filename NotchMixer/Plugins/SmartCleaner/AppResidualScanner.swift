import AppKit
import Darwin
import Foundation

struct InstalledAppInfo: Equatable, Sendable {
    let bundleID: String; let appName: String; let bundleURL: URL
}

protocol InstalledAppProviding: Sendable { func installedApps() -> [InstalledAppInfo] }

struct DirectoryInstalledAppProvider: InstalledAppProviding {
    let searchDirectories: [URL]

    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser, searchDirectories: [URL]? = nil) {
        self.searchDirectories = searchDirectories ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications", isDirectory: true)
        ]
    }

    func installedApps() -> [InstalledAppInfo] {
        let fm = FileManager.default
        var results: [InstalledAppInfo] = []; var seen: Set<String> = []
        func record(_ appURL: URL) {
            let std = appURL.standardizedFileURL.path.lowercased()
            if seen.insert(std).inserted, let info = Self.readInstalledAppInfo(at: appURL) { results.append(info) }
        }
        for dir in searchDirectories {
            guard let top = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for entry in top {
                if entry.pathExtension.lowercased() == "app" { record(entry) }
                else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                        let sub = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for item in sub where item.pathExtension.lowercased() == "app" { record(item) }
                }
            }
        }
        return results
    }

    static func readInstalledAppInfo(at appURL: URL) -> InstalledAppInfo? {
        let meta = AppBundleMetadata.read(from: appURL)
        guard let bid = meta.bundleID, !bid.isEmpty else { return nil }
        return InstalledAppInfo(bundleID: bid, appName: meta.appName, bundleURL: appURL)
    }
}

struct AppBundleMetadata: Equatable, Sendable {
    let appName: String; let bundleID: String?

    static func read(from appURL: URL) -> AppBundleMetadata {
        let fallback = appURL.deletingPathExtension().lastPathComponent
        for plistURL in [appURL.appendingPathComponent("Contents/Info.plist"), appURL.appendingPathComponent("Info.plist")] {
            guard let data = try? Data(contentsOf: plistURL),
                  let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else { continue }
            let rawID = (dict["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let names = [dict["CFBundleDisplayName"] as? String, dict["CFBundleName"] as? String, fallback]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? fallback
            return AppBundleMetadata(appName: names, bundleID: (rawID?.isEmpty == false) ? rawID : nil)
        }
        return AppBundleMetadata(appName: fallback, bundleID: nil)
    }
}

enum AppResidualScannerError: Error, Equatable, Sendable, LocalizedError {
    case invalidAppBundle(String)
    case protectedSystemApp(String)

    var errorDescription: String? {
        switch self {
        case let .invalidAppBundle(path): "所选路径不是有效的 .app 应用包：\(path)"
        case let .protectedSystemApp(reason): reason
        }
    }
}

final class AppResidualScanner: Sendable {
    private struct Rule: Sendable { let dir: String; let category: CleanCategory; let tier: SafetyTier; let selected: Bool; let matchName: Bool }

    private static let rules: [Rule] = [
        Rule(dir: "Library/Caches", category: .appCaches, tier: .safeCache, selected: true, matchName: true),
        Rule(dir: "Library/Saved Application State", category: .appSavedState, tier: .safeCache, selected: true, matchName: false),
        Rule(dir: "Library/Logs", category: .appLogs, tier: .safeCache, selected: true, matchName: true),
        Rule(dir: "Library/LaunchAgents", category: .appLaunchAgents, tier: .safeCache, selected: true, matchName: false),
        Rule(dir: "Library/Containers", category: .appContainers, tier: .personalData, selected: false, matchName: false),
        Rule(dir: "Library/Application Support", category: .appSupport, tier: .personalData, selected: false, matchName: true),
        Rule(dir: "Library/Preferences", category: .appPreferences, tier: .personalData, selected: false, matchName: false)
    ]
    private static let configFiles = [".zshrc", ".claude/settings.json", ".codex/config.toml"]

    let homeDirectory: URL
    private let sizer: any DirectorySizing
    private let installedAppProvider: any InstalledAppProviding
    private let whitelistStore: CleanerWhitelistStore
    private let trashRouter: any TrashRouting

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        sizer: any DirectorySizing = FileSystemDirectorySizer(),
        installedAppProvider: (any InstalledAppProviding)? = nil,
        whitelistStore: CleanerWhitelistStore? = nil,
        trashRouter: any TrashRouting = SystemTrashRouter()
    ) {
        self.homeDirectory = homeDirectory; self.sizer = sizer
        self.installedAppProvider = installedAppProvider ?? DirectoryInstalledAppProvider(homeDirectory: homeDirectory)
        self.whitelistStore = whitelistStore ?? CleanerWhitelistStore(homeDirectory: homeDirectory)
        self.trashRouter = trashRouter
    }

    private nonisolated static func isRegularDirectoryBundle(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "app" else { return false }
        let st = withUnsafeTemporaryAllocation(of: Darwin.stat.self, capacity: 1) { buf -> Darwin.stat? in
            guard let base = buf.baseAddress, Darwin.lstat(url.path, base) == 0 else { return nil }
            return buf[0]
        }
        guard let st else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    func analyze(appURL: URL) async throws -> AppUninstallPlan {
        try Task.checkCancellation()
        guard Self.isRegularDirectoryBundle(appURL) else { throw AppResidualScannerError.invalidAppBundle(appURL.path) }

        let fm = FileManager.default
        let meta = AppBundleMetadata.read(from: appURL)
        let folderName = appURL.deletingPathExtension().lastPathComponent
        let appSize = (try? await sizer.measure(url: appURL).sizeBytes) ?? 0
        let whitelist: [String]? = if case let .loaded(paths) = whitelistStore.loadState() { paths } else { nil }

        let targetStd = appURL.standardizedFileURL.path.lowercased()
        let targetRes = appURL.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        var reason = CleanerWhitelistStore.isProtectedSystemApp(url: appURL, bundleID: meta.bundleID)
        if reason == nil {
            let isRunning = await MainActor.run {
                NSWorkspace.shared.runningApplications.contains {
                    $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() == targetRes
                }
            }
            if isRunning { reason = "应用正在运行，请先退出后再卸载" }
        }
        if reason == nil {
            if let whitelist {
                if whitelistStore.isProtected(url: appURL, userWhitelist: whitelist) != nil { reason = "该应用位于白名单或系统保护目录中" }
            } else { reason = "白名单文件损坏，已阻止卸载执行" }
        }

        let otherApps = installedAppProvider.installedApps().filter {
            $0.bundleURL.standardizedFileURL.path.lowercased() != targetStd && $0.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() != targetRes
        }

        var safe: [CleanCandidate] = [], personal: [CleanCandidate] = [], shared: [String] = []
        for rule in Self.rules {
            try Task.checkCancellation()
            let rootURL = homeDirectory.appendingPathComponent(rule.dir, isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: rootURL.path)) ?? [] {
                try Task.checkCancellation()
                guard Self.matchesTargetApp(entryName: name, bundleID: meta.bundleID, appName: meta.appName, bundleFolderName: folderName, allowAppNameMatch: rule.matchName) else { continue }
                let entryURL = rootURL.appendingPathComponent(name)
                if Self.isSharedWithOtherApp(entryName: name, targetBundleID: meta.bundleID, otherApps: otherApps) {
                    shared.append(entryURL.path); continue
                }
                let measured = (try? await sizer.measure(url: entryURL)) ?? DirectorySizeResult(sizeBytes: 0, itemCount: 1, exists: true)
                let status: CandidateStatus = whitelist.map { whitelistStore.isProtected(url: entryURL, userWhitelist: $0) ?? .ready } ?? .protectedWhitelist
                let candidate = CleanCandidate(
                    id: "\(rule.category.rawValue):\(entryURL.path)", category: rule.category, title: name, path: entryURL.path,
                    sizeBytes: measured.sizeBytes, itemCount: max(1, measured.itemCount), safetyTier: rule.tier,
                    status: status, isSelected: status.isReady ? rule.selected : false, existsOnDisk: measured.exists
                )
                switch rule.tier {
                case .safeCache: safe.append(candidate)
                case .personalData: personal.append(candidate)
                case .sharedProtected: shared.append(entryURL.path)
                }
            }
        }

        return AppUninstallPlan(
            appURL: appURL, appName: meta.appName, bundleID: meta.bundleID, appSizeBytes: appSize,
            safeResiduals: safe.sorted { $0.path < $1.path }, personalData: personal.sorted { $0.path < $1.path },
            sharedKeptPaths: Array(Set(shared)).sorted(),
            configReferences: Self.scanReadOnlyConfigReferences(homeDirectory: homeDirectory, appURL: appURL, appName: meta.appName, bundleID: meta.bundleID),
            isProtectedSystemApp: reason != nil, protectionReason: reason
        )
    }

    func executeUninstall(plan: AppUninstallPlan, includeAppBundle: Bool = true) throws -> CleanerExecutionResult {
        if plan.isProtectedSystemApp {
            throw AppResidualScannerError.protectedSystemApp(plan.protectionReason ?? "受保护系统应用禁止卸载")
        }
        var items: [(url: URL, bytes: UInt64, count: Int)] = []
        if includeAppBundle {
            guard Self.isRegularDirectoryBundle(plan.appURL) else { throw AppResidualScannerError.invalidAppBundle(plan.appURL.path) }
            items.append((plan.appURL, plan.appSizeBytes, 1))
        }
        for c in (plan.safeResiduals + plan.personalData) where c.isSelected && c.status.isReady {
            items.append((c.url, c.sizeBytes, max(1, c.itemCount)))
        }
        guard !items.isEmpty else {
            _ = try whitelistStore.loadPathsOrThrow()
            return CleanerExecutionResult(freedBytes: 0, itemCount: 0, routedToTrash: true, skippedPaths: [], trashedOrCleanedPaths: [])
        }
        _ = try whitelistStore.validateExecution(urls: items.map(\.url))

        let fm = FileManager.default
        var freed: UInt64 = 0, count = 0, trashed: [String] = [], skipped: [String] = []
        for item in items {
            guard fm.fileExists(atPath: item.url.path) else { skipped.append(item.url.path); continue }
            _ = try trashRouter.trashItem(at: item.url)
            freed &+= item.bytes; count += item.count; trashed.append(item.url.path)
        }
        return CleanerExecutionResult(freedBytes: freed, itemCount: count, routedToTrash: true, skippedPaths: skipped, trashedOrCleanedPaths: trashed)
    }

    static func matchesTargetApp(entryName: String, bundleID: String?, appName: String, bundleFolderName: String, allowAppNameMatch: Bool) -> Bool {
        let lower = entryName.lowercased(), stem = stripSuffixes(lower)
        if let bid = bundleID?.lowercased(), !bid.isEmpty, lower == bid || stem == bid || lower.hasPrefix(bid + ".") { return true }
        guard allowAppNameMatch else { return false }
        let names = [appName, bundleFolderName].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { $0.count >= 3 }
        return names.contains { lower == $0 || stem == $0 }
    }

    static func isSharedWithOtherApp(entryName: String, targetBundleID: String?, otherApps: [InstalledAppInfo]) -> Bool {
        let lower = entryName.lowercased(), stem = stripSuffixes(lower)
        let targetParts = targetBundleID?.lowercased().split(separator: ".").map(String.init) ?? []
        for other in otherApps {
            let ob = other.bundleID.lowercased(), on = other.appName.lowercased()
            if let tid = targetBundleID?.lowercased(), ob == tid { return true }
            if lower == ob || stem == ob || lower.hasPrefix(ob + ".") { return true }
            if !on.isEmpty, lower == on || stem == on { return true }
            let oParts = ob.split(separator: ".").map(String.init)
            if targetParts.count >= 2, oParts.count >= 2, targetParts[0] == oParts[0], targetParts[1] == oParts[1] {
                let vp = "\(targetParts[0]).\(targetParts[1])", vn = targetParts[1]
                if stem == vp || (vn.count >= 3 && stem == vn) { return true }
            }
        }
        return false
    }

    static func scanReadOnlyConfigReferences(homeDirectory: URL, appURL: URL, appName: String, bundleID: String?) -> [String] {
        let fm = FileManager.default
        let appFile = appURL.lastPathComponent.lowercased(), appPath = appURL.path.lowercased(), trimName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let regex: NSRegularExpression? = trimName.count >= 4 ? try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_])\(NSRegularExpression.escapedPattern(for: trimName))(?![A-Za-z0-9_])", options: [.caseInsensitive]) : nil
        var refs: [String] = []

        for rel in configFiles {
            let url = homeDirectory.appendingPathComponent(rel)
            guard fm.fileExists(atPath: url.path),
                  ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) <= 5 * 1024 * 1024,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for (idx, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                let line = String(raw).trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                let low = line.lowercased()
                let match = low.contains(appPath) || low.contains(appFile)
                    || (bundleID.map { $0.count >= 4 && low.contains($0.lowercased()) } ?? false)
                    || (regex?.firstMatch(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)) != nil)
                if match {
                    refs.append("~/\(rel):\(idx + 1): \(line.count > 120 ? String(line.prefix(117)) + "..." : line)")
                }
            }
        }
        return refs
    }

    private static func stripSuffixes(_ s: String) -> String {
        for suffix in [".savedstate", ".plist"] where s.hasSuffix(suffix) { return String(s.dropLast(suffix.count)) }
        return s
    }
}
