import AppKit
import Darwin
import Foundation

protocol RunningProcessProviding: Sendable { func runningProcessNames() async -> Set<String> }

struct SystemRunningProcessProvider: RunningProcessProviding {
    func runningProcessNames() async -> Set<String> {
        let workspaceNames = await MainActor.run {
            NSWorkspace.shared.runningApplications.flatMap { app in
                [app.localizedName, app.bundleIdentifier, app.executableURL?.lastPathComponent, app.bundleURL?.deletingPathExtension().lastPathComponent].compactMap { $0 }.filter { !$0.isEmpty }
            }
        }
        let bsdNames = await Task.detached(priority: .utility) { Self.collectProcessNamesFromKernel() }.value
        return Set((workspaceNames + bsdNames).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }

    private nonisolated static func collectProcessNamesFromKernel() -> [String] {
        let est = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0); guard est > 0 else { return [] }
        let cap = Int(est) / MemoryLayout<pid_t>.stride + 64
        var pids = [pid_t](repeating: 0, count: cap)
        let actual = pids.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0.baseAddress, Int32($0.count)) }
        guard actual > 0 else { return [] }
        let count = min(cap, Int(actual) / MemoryLayout<pid_t>.stride)
        var names: [String] = []; names.reserveCapacity(count)
        var nameBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN)), pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for pid in pids.prefix(count) where pid > 0 {
            if proc_name(pid, &nameBuf, UInt32(nameBuf.count)) > 0 {
                let s = String(decoding: nameBuf.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self); if !s.isEmpty { names.append(s) }
            }
            if proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 {
                let exe = URL(fileURLWithPath: String(decoding: pathBuf.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)).lastPathComponent
                if !exe.isEmpty { names.append(exe) }
            }
        }
        return names
    }
}

struct BusyProcessSnapshot: Equatable, Sendable {
    let rawNames: Set<String>; private let lowercasedMap: [String: String]
    init(runningNames: Set<String>) {
        rawNames = runningNames; var map: [String: String] = [:]
        for n in runningNames { let k = n.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(); if !k.isEmpty, map[k] == nil { map[k] = n } }
        lowercasedMap = map
    }
    func matchingProcess(forKeywords keywords: [String]) -> String? { keywords.lazy.compactMap { lowercasedMap[$0.lowercased()] }.first }
}

struct BusyProcessGuard: Sendable {
    private let provider: any RunningProcessProviding
    init(provider: any RunningProcessProviding = SystemRunningProcessProvider()) { self.provider = provider }
    func takeSnapshot() async -> BusyProcessSnapshot { BusyProcessSnapshot(runningNames: await provider.runningProcessNames()) }
    func activeTool(for category: CleanCategory, in snapshot: BusyProcessSnapshot) -> String? {
        let kw = Self.watchedTools(for: category); return kw.isEmpty ? nil : snapshot.matchingProcess(forKeywords: kw)
    }
    static func watchedTools(for category: CleanCategory) -> [String] {
        switch category {
        case .xcodeDerivedData: ["xcodebuild", "Xcode", "com.apple.dt.Xcode", "swift-frontend", "IBDesignablesAgent"]
        case .coreSimulatorCaches: ["xcodebuild", "Xcode", "com.apple.dt.Xcode", "Simulator", "simctl", "com.apple.CoreSimulator.Simulator", "com.apple.iphonesimulator"]
        case .homebrewCache: ["brew", "brew.rb"]; case .npmCache: ["npm", "npx"]; case .pnpmStore: ["pnpm", "pnpx"]
        case .yarnCache: ["yarn", "yarnpkg"]; case .pipCache: ["pip", "pip3"]; case .uvCache: ["uv", "uvx"]
        case .cargoCache: ["cargo", "rustc"]; default: []
        }
    }
}

enum CleanerWhitelistError: Error, Equatable, Sendable, LocalizedError {
    case corrupted(String), protectedBuiltInPath(String), protectedWhitelistedPath(String), unsafeSymlink(String), cannotModifyWhileCorrupted
    var errorDescription: String? {
        switch self {
        case let .corrupted(d): "白名单配置损坏，已拒绝执行任何删除操作（Fail-Closed）：\(d)"
        case let .protectedBuiltInPath(p): "系统核心或受保护路径禁止修改：\(p)"
        case let .protectedWhitelistedPath(p): "路径位于用户白名单保护范围内：\(p)"
        case let .unsafeSymlink(p): "检测到指向受保护区域的符号链接，已阻止操作：\(p)"
        case .cannotModifyWhileCorrupted: "白名单文件已损坏，请先明确重置或修复白名单后再修改。"
        }
    }
}

enum WhitelistLoadState: Equatable, Sendable { case loaded([String]), corrupted(String) }
struct CleanerWhitelistDocument: Codable, Equatable, Sendable { var version: Int; var protectedPaths: [String] }

final class CleanerWhitelistStore: Sendable {
    static let builtInProtectedDisplayPaths = ["/System", "/usr", "/bin", "/sbin", "/Library/LaunchDaemons", "/Volumes/*/.Trashes"]
    let fileURL: URL, homeDirectory: URL

    init(fileURL: URL = CleanerWhitelistStore.defaultFileURL(), homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.fileURL = fileURL; self.homeDirectory = homeDirectory
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Voice Contro1/SmartCleaner/whitelist.json", isDirectory: false)
    }

    func loadState() -> WhitelistLoadState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .loaded([]) }
        guard let data = try? Data(contentsOf: fileURL) else { return .corrupted("无法读取白名单文件") }
        do {
            let doc = try JSONDecoder().decode(CleanerWhitelistDocument.self, from: data)
            guard doc.version == 1 else { return .corrupted("不支持的白名单版本：\(doc.version)") }
            return .loaded(Self.normalizeUniquePaths(doc.protectedPaths, homeDirectory: homeDirectory))
        } catch { return .corrupted("白名单 JSON 解析失败：\(error.localizedDescription)") }
    }

    func loadPathsOrThrow() throws -> [String] {
        switch loadState() { case let .loaded(p): return p; case let .corrupted(r): throw CleanerWhitelistError.corrupted(r) }
    }

    func addPath(_ rawPath: String) throws -> [String] {
        guard case var .loaded(paths) = loadState() else { throw CleanerWhitelistError.cannotModifyWhileCorrupted }
        let norm = Self.canonicalStandardizedPath(rawPath, homeDirectory: homeDirectory), lower = norm.lowercased()
        if !norm.isEmpty, !paths.contains(where: { $0.lowercased() == lower }) { paths.append(norm); paths.sort() }
        try save(paths: paths); return paths
    }

    func removePath(_ rawPath: String) throws -> [String] {
        guard case var .loaded(paths) = loadState() else { throw CleanerWhitelistError.cannotModifyWhileCorrupted }
        let normL = Self.canonicalStandardizedPath(rawPath, homeDirectory: homeDirectory).lowercased(), rawL = rawPath.lowercased()
        paths.removeAll { let l = $0.lowercased(); return l == normL || l == rawL }
        try save(paths: paths); return paths
    }

    func resetCorruptedWhitelist() throws { try save(paths: []) }

    @discardableResult
    func validateExecution(urls: [URL]) throws -> [String] {
        let userPaths = try loadPathsOrThrow()
        for url in urls { try assertSafeToOperate(on: url, userWhitelist: userPaths) }
        return userPaths
    }

    func isProtected(url: URL, userWhitelist: [String]) -> CandidateStatus? {
        (try? assertSafeToOperate(on: url, userWhitelist: userWhitelist)) == nil ? .protectedWhitelist : nil
    }

    func assertSafeToOperate(on url: URL, userWhitelist: [String]) throws {
        let rawStd = url.standardizedFileURL.path, resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        for cand in [rawStd, resolved] where Self.isBuiltInProtectedPath(cand, homeDirectory: homeDirectory) {
            throw cand != rawStd ? CleanerWhitelistError.unsafeSymlink(url.path) : CleanerWhitelistError.protectedBuiltInPath(cand)
        }
        for prot in userWhitelist {
            let protRes = URL(fileURLWithPath: prot).resolvingSymlinksInPath().standardizedFileURL.path
            for cand in [rawStd, resolved] where Self.pathsOverlap(cand, prot) || Self.pathsOverlap(cand, protRes) {
                throw (cand != rawStd && !Self.pathsOverlap(rawStd, prot)) ? CleanerWhitelistError.unsafeSymlink(url.path) : CleanerWhitelistError.protectedWhitelistedPath(prot)
            }
        }
    }

    static func isBuiltInProtectedPath(_ rawPath: String, homeDirectory: URL) -> Bool {
        let path = URL(fileURLWithPath: rawPath).standardizedFileURL.path.lowercased(); guard !path.isEmpty, path != "/" else { return true }
        let homes = Set([homeDirectory.standardizedFileURL.path.lowercased(), homeDirectory.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()])
        var prefixRoots = ["/system", "/usr", "/bin", "/sbin", "/library/launchdaemons", "/private/etc", "/etc", "/private/var/db"]
        var exactRoots: Set<String> = ["/library", "/volumes", "/applications", "/users", "/var", "/private", "/tmp", "/private/tmp"]
        for h in homes {
            for rel in ["desktop", "documents", ".ssh", ".gnupg", "library/keychains"] { prefixRoots.append((h as NSString).appendingPathComponent(rel).lowercased()) }
            exactRoots.insert(h)
            for rel in ["library", "downloads"] { exactRoots.insert((h as NSString).appendingPathComponent(rel).lowercased()) }
        }
        if prefixRoots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
        let comps = URL(fileURLWithPath: path).pathComponents
        if comps.count >= 4, comps[0] == "/", comps[1] == "volumes", comps[3] == ".trashes" { return true }
        return exactRoots.contains(path)
    }

    static func isProtectedSystemApp(url: URL, bundleID: String?) -> String? {
        let std = url.standardizedFileURL.path.lowercased(), res = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        if [std, res].contains(where: { $0.hasPrefix("/system/") || $0.hasPrefix("/usr/") }) { return "系统内置应用禁止卸载" }
        if res == Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() { return "不可卸载正在运行的应用自身" }
        if let bid = bundleID?.lowercased(), bid.hasPrefix("com.apple."), std.hasPrefix("/applications/safari.app") || std.hasPrefix("/system/") { return "Apple 系统核心应用禁止卸载" }
        return nil
    }

    private static func pathsOverlap(_ lhs: String, _ rhs: String) -> Bool { let l = lhs.lowercased(), r = rhs.lowercased(); return l == r || l.hasPrefix(r + "/") || r.hasPrefix(l + "/") }

    private static func normalizeUniquePaths(_ paths: [String], homeDirectory: URL) -> [String] {
        var unique: [String] = [], seen: Set<String> = []
        for raw in paths { let norm = canonicalStandardizedPath(raw, homeDirectory: homeDirectory); if !norm.isEmpty, seen.insert(norm.lowercased()).inserted { unique.append(norm) } }
        return unique.sorted()
    }

    static func canonicalStandardizedPath(_ rawPath: String, homeDirectory: URL) -> String {
        let t = rawPath.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return "" }
        let expanded = t == "~" ? homeDirectory.path : (t.hasPrefix("~/") ? homeDirectory.appendingPathComponent(String(t.dropFirst(2))).path : t)
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    private func save(paths: [String]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(CleanerWhitelistDocument(version: 1, protectedPaths: paths)).write(to: fileURL, options: .atomic)
    }
}

protocol TrashRouting: Sendable { @discardableResult func trashItem(at url: URL) throws -> URL? }

struct SystemTrashRouter: TrashRouting {
    @discardableResult func trashItem(at url: URL) throws -> URL? {
        var out: NSURL?; try FileManager.default.trashItem(at: url, resultingItemURL: &out); return out as URL?
    }
}

struct DirectorySizeResult: Equatable, Sendable { let sizeBytes: UInt64; let itemCount: Int; let exists: Bool }
protocol DirectorySizing: Sendable { func measure(url: URL) async throws -> DirectorySizeResult }

struct FileSystemDirectorySizer: DirectorySizing {
    func measure(url: URL) async throws -> DirectorySizeResult {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) { try Self.measureSynchronously(url: url) }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    nonisolated static func measureSynchronously(url: URL) throws -> DirectorySizeResult {
        try Task.checkCancellation()
        let rootStat: Darwin.stat? = withUnsafeTemporaryAllocation(of: Darwin.stat.self, capacity: 1) { b in
            b.baseAddress.flatMap { Darwin.lstat(url.path, $0) == 0 ? b[0] : nil }
        }
        guard let st = rootStat else { return DirectorySizeResult(sizeBytes: 0, itemCount: 0, exists: false) }
        let kind = st.st_mode & S_IFMT
        if kind == S_IFLNK { return DirectorySizeResult(sizeBytes: 0, itemCount: 1, exists: true) }
        if kind != S_IFDIR { return DirectorySizeResult(sizeBytes: kind == S_IFREG ? UInt64(max(0, st.st_size)) : 0, itemCount: 1, exists: true) }

        guard let cPath = strdup(url.path) else { return DirectorySizeResult(sizeBytes: 0, itemCount: 0, exists: true) }
        defer { free(cPath) }; var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let fts = argv.withUnsafeMutableBufferPointer({ fts_open($0.baseAddress, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) }) else {
            return DirectorySizeResult(sizeBytes: 0, itemCount: 0, exists: true)
        }
        defer { fts_close(fts) }
        var totalBytes: UInt64 = 0, totalItems = 0, steps = 0
        while let ent = fts_read(fts) {
            steps &+= 1; if (steps & 127) == 0 { try Task.checkCancellation() }
            guard ent.pointee.fts_level > 0 else { continue }
            switch Int32(ent.pointee.fts_info) {
            case FTS_F: if let sp = ent.pointee.fts_statp { totalBytes &+= UInt64(max(0, Int64(sp.pointee.st_size))) }; totalItems += 1
            case FTS_SL, FTS_SLNONE: totalItems += 1
            default: continue
            }
        }
        return DirectorySizeResult(sizeBytes: totalBytes, itemCount: totalItems, exists: true)
    }
}

protocol MoCLIDetecting: Sendable { func detectInstalledCLIPath() -> String? }

struct SystemMoCLIDetector: MoCLIDetecting {
    let homeDirectory: URL, searchPaths: [String]
    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser, searchPaths: [String]? = nil) {
        self.homeDirectory = homeDirectory
        if let searchPaths { self.searchPaths = searchPaths }
        else {
            var defaults = ["/opt/homebrew/bin/mo", "/usr/local/bin/mo", homeDirectory.appendingPathComponent(".local/bin/mo").path]
            for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
                let c = URL(fileURLWithPath: String(dir)).appendingPathComponent("mo").path
                if !defaults.contains(c) { defaults.append(c) }
            }
            self.searchPaths = defaults
        }
    }
    func detectInstalledCLIPath() -> String? { searchPaths.first { FileManager.default.isExecutableFile(atPath: $0) } }
}
