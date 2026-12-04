import Foundation

struct DevCacheTarget: Identifiable, Hashable, Sendable {
    let id: String
    let category: CleanCategory
    let title: String
    let relativePath: String
    let isTrashTarget: Bool

    init(category: CleanCategory, title: String? = nil, relativePath: String, isTrashTarget: Bool = false) {
        self.id = category.rawValue; self.category = category
        self.title = title ?? category.displayName; self.relativePath = relativePath; self.isTrashTarget = isTrashTarget
    }

    func resolveURL(homeDirectory: URL) -> URL { homeDirectory.appendingPathComponent(relativePath, isDirectory: true) }

    static let builtInTargets: [DevCacheTarget] = [
        DevCacheTarget(category: .xcodeDerivedData, title: "Xcode DerivedData", relativePath: "Library/Developer/Xcode/DerivedData"),
        DevCacheTarget(category: .coreSimulatorCaches, title: "CoreSimulator 缓存", relativePath: "Library/Developer/CoreSimulator/Caches"),
        DevCacheTarget(category: .homebrewCache, title: "Homebrew 缓存", relativePath: "Library/Caches/Homebrew"),
        DevCacheTarget(category: .npmCache, title: "npm 缓存", relativePath: ".npm/_cacache"),
        DevCacheTarget(category: .pnpmStore, title: "pnpm Store", relativePath: "Library/pnpm/store"),
        DevCacheTarget(category: .yarnCache, title: "Yarn 缓存", relativePath: "Library/Caches/Yarn"),
        DevCacheTarget(category: .pipCache, title: "pip 缓存", relativePath: "Library/Caches/pip"),
        DevCacheTarget(category: .uvCache, title: "uv 缓存", relativePath: "Library/Caches/uv"),
        DevCacheTarget(category: .cargoCache, title: "Cargo 注册缓存", relativePath: ".cargo/registry/cache"),
        DevCacheTarget(category: .userTrash, title: "用户废纸篓 (~/.Trash)", relativePath: ".Trash", isTrashTarget: true)
    ]
}

protocol UserTrashEmptying: Sendable { func removeUserTrashItem(at url: URL) throws }

struct SystemUserTrashEmptier: UserTrashEmptying {
    func removeUserTrashItem(at url: URL) throws { try FileManager.default.removeItem(at: url) }
}

struct DevCacheCleanReport: Equatable, Sendable {
    let cacheCleanResult: CleanerExecutionResult?
    let userTrashEmptyResult: CleanerExecutionResult?
    let skippedPaths: [String]
    var totalFreedBytes: UInt64 { (cacheCleanResult?.freedBytes ?? 0) &+ (userTrashEmptyResult?.freedBytes ?? 0) }
    var totalItemCount: Int { (cacheCleanResult?.itemCount ?? 0) + (userTrashEmptyResult?.itemCount ?? 0) }
}

final class DevCacheScanner: Sendable {
    private enum ScanEvent: Sendable { case completed(index: Int, candidate: CleanCandidate); case totalTimeoutReached }
    private enum MeasureOutcome: Sendable { case measured(DirectorySizeResult); case failed; case timedOut }

    static let defaultPerTargetTimeout: Duration = .seconds(5)
    static let defaultTotalScanTimeout: Duration = .seconds(15)

    let homeDirectory: URL; let targets: [DevCacheTarget]; let perTargetTimeout: Duration; let totalScanTimeout: Duration
    private let sizer: any DirectorySizing; private let busyGuard: BusyProcessGuard
    private let whitelistStore: CleanerWhitelistStore; private let trashRouter: any TrashRouting; private let trashEmptier: any UserTrashEmptying

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        targets: [DevCacheTarget] = DevCacheTarget.builtInTargets,
        perTargetTimeout: Duration = DevCacheScanner.defaultPerTargetTimeout,
        totalScanTimeout: Duration = DevCacheScanner.defaultTotalScanTimeout,
        sizer: any DirectorySizing = FileSystemDirectorySizer(),
        busyGuard: BusyProcessGuard = BusyProcessGuard(),
        whitelistStore: CleanerWhitelistStore? = nil,
        trashRouter: any TrashRouting = SystemTrashRouter(),
        trashEmptier: any UserTrashEmptying = SystemUserTrashEmptier()
    ) {
        self.homeDirectory = homeDirectory; self.targets = targets; self.perTargetTimeout = perTargetTimeout; self.totalScanTimeout = totalScanTimeout
        self.sizer = sizer; self.busyGuard = busyGuard
        self.whitelistStore = whitelistStore ?? CleanerWhitelistStore(homeDirectory: homeDirectory)
        self.trashRouter = trashRouter; self.trashEmptier = trashEmptier
    }

    func scan(enabledCategories: Set<CleanCategory>? = nil) async throws -> [CleanCandidate] {
        try Task.checkCancellation()
        let active = targets.filter { enabledCategories?.contains($0.category) ?? true }
        guard !active.isEmpty else { return [] }

        let busySnap = await busyGuard.takeSnapshot()
        let whitelist: [String]? = if case let .loaded(paths) = whitelistStore.loadState() { paths } else { nil }
        var results = [CleanCandidate?](repeating: nil, count: active.count)

        try await withThrowingTaskGroup(of: ScanEvent.self) { group in
            group.addTask { try await Task.sleep(for: self.totalScanTimeout); return .totalTimeoutReached }
            for (index, target) in active.enumerated() {
                group.addTask {
                    .completed(index: index, candidate: await Self.scanTarget(
                        target, home: self.homeDirectory, budget: self.perTargetTimeout, sizer: self.sizer,
                        busyGuard: self.busyGuard, busySnap: busySnap, whitelistStore: self.whitelistStore, userWhitelist: whitelist
                    ))
                }
            }
            var done = 0
            while let ev = try await group.next() {
                switch ev {
                case let .completed(i, c):
                    results[i] = c; done += 1
                    if done >= active.count { group.cancelAll(); return }
                case .totalTimeoutReached:
                    group.cancelAll(); return
                }
            }
        }
        try Task.checkCancellation()

        return active.enumerated().map { i, target in
            results[i] ?? CleanCandidate(
                id: target.id, category: target.category, title: target.title,
                path: target.resolveURL(homeDirectory: homeDirectory).path, sizeBytes: 0, itemCount: 0,
                safetyTier: .safeCache, status: .timedOut, isSelected: false,
                existsOnDisk: FileManager.default.fileExists(atPath: target.resolveURL(homeDirectory: homeDirectory).path)
            )
        }
    }

    private static func scanTarget(
        _ target: DevCacheTarget, home: URL, budget: Duration, sizer: any DirectorySizing,
        busyGuard: BusyProcessGuard, busySnap: BusyProcessSnapshot, whitelistStore: CleanerWhitelistStore, userWhitelist: [String]?
    ) async -> CleanCandidate {
        let url = target.resolveURL(homeDirectory: home)
        let outcome = await withTaskGroup(of: MeasureOutcome.self) { g in
            g.addTask {
                do { return .measured(try await sizer.measure(url: url)) }
                catch is CancellationError { return .timedOut }
                catch { return .failed }
            }
            g.addTask { try? await Task.sleep(for: budget); return .timedOut }
            let first = await g.next() ?? .timedOut; g.cancelAll(); return first
        }

        let (measured, timedOut): (DirectorySizeResult, Bool) = switch outcome {
        case let .measured(r): (r, false)
        case .failed: (DirectorySizeResult(sizeBytes: 0, itemCount: 0, exists: false), false)
        case .timedOut: (DirectorySizeResult(sizeBytes: 0, itemCount: 0, exists: FileManager.default.fileExists(atPath: url.path)), true)
        }

        let status: CandidateStatus = if timedOut { .timedOut }
            else if let userWhitelist {
                whitelistStore.isProtected(url: url, userWhitelist: userWhitelist)
                    ?? busyGuard.activeTool(for: target.category, in: busySnap).map { .skippedBusy($0) }
                    ?? .ready
            } else { .protectedWhitelist }

        let hasContent = measured.exists && (measured.sizeBytes > 0 || measured.itemCount > 0)
        return CleanCandidate(
            id: target.id, category: target.category, title: target.title, path: url.path,
            sizeBytes: measured.sizeBytes, itemCount: measured.itemCount, safetyTier: .safeCache,
            status: status, isSelected: status.isReady && hasContent && !target.isTrashTarget, existsOnDisk: measured.exists
        )
    }

    func clean(candidates: [CleanCandidate]) async throws -> DevCacheCleanReport {
        try Task.checkCancellation()
        let selected = candidates.filter { $0.isSelected && $0.status.isReady }
        guard !selected.isEmpty else {
            _ = try whitelistStore.loadPathsOrThrow()
            return DevCacheCleanReport(cacheCleanResult: nil, userTrashEmptyResult: nil, skippedPaths: [])
        }
        let userWhitelist = try whitelistStore.validateExecution(urls: selected.map(\.url))
        let busySnap = await busyGuard.takeSnapshot()
        let ordered = selected.sorted { ($0.category == .userTrash ? 0 : 1) < ($1.category == .userTrash ? 0 : 1) }

        var skipped: [String] = []
        var cBytes: UInt64 = 0, cCount = 0, cPaths: [String] = []
        var tBytes: UInt64 = 0, tCount = 0, tPaths: [String] = []
        let fm = FileManager.default
        let expectedTrash = homeDirectory.appendingPathComponent(".Trash", isDirectory: true).standardizedFileURL.path.lowercased()

        for candidate in ordered {
            try Task.checkCancellation()
            if let tool = busyGuard.activeTool(for: candidate.category, in: busySnap) {
                skipped.append("\(candidate.path) (运行中: \(tool))"); continue
            }
            let url = candidate.url
            guard fm.fileExists(atPath: url.path) else { continue }
            if (try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink {
                skipped.append(candidate.path); continue
            }

            if candidate.category == .userTrash {
                guard url.standardizedFileURL.path.lowercased() == expectedTrash,
                      !CleanerWhitelistStore.isBuiltInProtectedPath(url.path, homeDirectory: homeDirectory) else {
                    throw CleanerWhitelistError.protectedBuiltInPath(url.path)
                }
                for child in (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] {
                    try Task.checkCancellation()
                    if whitelistStore.isProtected(url: child, userWhitelist: userWhitelist) != nil { skipped.append(child.path); continue }
                    let m = (try? FileSystemDirectorySizer.measureSynchronously(url: child)) ?? DirectorySizeResult(sizeBytes: 0, itemCount: 1, exists: true)
                    try trashEmptier.removeUserTrashItem(at: child)
                    tBytes &+= m.sizeBytes; tCount += max(1, m.itemCount); tPaths.append(child.path)
                }
            } else {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
                let items = isDir.boolValue ? ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []) : [url]
                for item in items {
                    try Task.checkCancellation()
                    if isDir.boolValue, whitelistStore.isProtected(url: item, userWhitelist: userWhitelist) != nil { skipped.append(item.path); continue }
                    let m = (try? FileSystemDirectorySizer.measureSynchronously(url: item)) ?? DirectorySizeResult(sizeBytes: 0, itemCount: 1, exists: true)
                    _ = try trashRouter.trashItem(at: item)
                    cBytes &+= m.sizeBytes; cCount += max(1, m.itemCount); cPaths.append(item.path)
                }
            }
        }

        let cacheRes = cPaths.isEmpty ? nil : CleanerExecutionResult(freedBytes: cBytes, itemCount: cCount, routedToTrash: true, skippedPaths: skipped, trashedOrCleanedPaths: cPaths)
        let trashRes = tPaths.isEmpty ? nil : CleanerExecutionResult(freedBytes: tBytes, itemCount: tCount, routedToTrash: false, skippedPaths: skipped, trashedOrCleanedPaths: tPaths)
        return DevCacheCleanReport(cacheCleanResult: cacheRes, userTrashEmptyResult: trashRes, skippedPaths: skipped)
    }
}
