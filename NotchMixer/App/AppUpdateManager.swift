import AppKit
import CryptoKit
import Darwin
import Foundation
import os

struct AppSemanticVersion: Comparable, Equatable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: String?
    let buildNumber: Int?

    var shortString: String {
        let base = "\(major).\(minor).\(patch)"
        if let prerelease, !prerelease.isEmpty {
            return "\(base)-\(prerelease)"
        }
        return base
    }

    var displayString: String {
        if let buildNumber {
            return "v\(shortString) (Build \(buildNumber))"
        }
        return "v\(shortString)"
    }

    init(major: Int, minor: Int, patch: Int, prerelease: String? = nil, buildNumber: Int? = nil) {
        self.major = max(major, 0)
        self.minor = max(minor, 0)
        self.patch = max(patch, 0)
        self.prerelease = prerelease?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? prerelease : nil
        self.buildNumber = buildNumber
    }

    init?(parsing raw: String, buildNumber: Int? = nil) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        guard !cleaned.isEmpty else { return nil }

        if let plusIdx = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIdx])
        }

        let corePart: String
        let prePart: String?
        if let dashIdx = cleaned.firstIndex(of: "-") {
            corePart = String(cleaned[..<dashIdx])
            let suffix = String(cleaned[cleaned.index(after: dashIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !suffix.isEmpty else { return nil }
            prePart = suffix
        } else {
            corePart = cleaned
            prePart = nil
        }

        let segments = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(segments.count) else { return nil }
        let numbers = segments.compactMap { Int($0) }
        guard numbers.count == segments.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }

        self.major = numbers[0]
        self.minor = numbers[1]
        self.patch = numbers.count == 3 ? numbers[2] : 0
        self.prerelease = prePart
        self.buildNumber = buildNumber
    }

    static func current(bundle: Bundle = .main) -> AppSemanticVersion {
        let short = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
        let buildRaw = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let build = buildRaw.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return AppSemanticVersion(parsing: short, buildNumber: build) ?? AppSemanticVersion(major: 0, minor: 0, patch: 0, buildNumber: build)
    }

    static func < (lhs: AppSemanticVersion, rhs: AppSemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            break
        case (nil, .some):
            return false
        case (.some, nil):
            return true
        case let (.some(lPre), .some(rPre)):
            let cmp = comparePrerelease(lPre, rPre)
            if cmp != .orderedSame { return cmp == .orderedAscending }
        }

        if let lb = lhs.buildNumber, let rb = rhs.buildNumber, lb != rb {
            return lb < rb
        }
        return false
    }

    private static func comparePrerelease(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lParts = lhs.split(separator: ".")
        let rParts = rhs.split(separator: ".")
        let count = max(lParts.count, rParts.count)
        for idx in 0..<count {
            if idx >= lParts.count { return .orderedAscending }
            if idx >= rParts.count { return .orderedDescending }
            let l = String(lParts[idx])
            let r = String(rParts[idx])
            if let li = Int(l), let ri = Int(r) {
                if li != ri { return li < ri ? .orderedAscending : .orderedDescending }
            } else if l != r {
                return l < r ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }
}

enum GitHubReleaseAssetKind: String, Equatable, Sendable {
    case zip
    case dmg
    case checksums
    case other

    static func classify(fileName: String) -> GitHubReleaseAssetKind {
        let lower = fileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasSuffix(".zip") { return .zip }
        if lower.hasSuffix(".dmg") { return .dmg }
        if lower == "sha256sums.txt" || lower.hasSuffix("sha256sums.txt") || lower.hasSuffix(".sha256") { return .checksums }
        return .other
    }
}

struct GitHubReleaseAsset: Equatable, Sendable {
    let name: String
    let downloadURL: URL
    let sizeBytes: Int64
    let sha256Digest: String?
    let kind: GitHubReleaseAssetKind
}

struct AppReleaseInfo: Equatable, Sendable {
    let tagName: String
    let version: AppSemanticVersion
    let title: String
    let releaseNotes: String
    let publishedAt: Date?
    let htmlURL: URL
    let isPrerelease: Bool
    let preferredAsset: GitHubReleaseAsset?
    let dmgAsset: GitHubReleaseAsset?
    let checksumAssetURL: URL?

    var formattedSize: String? {
        guard let bytes = preferredAsset?.sizeBytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

enum AppUpdateInstallMode: Equatable, Sendable {
    case inPlaceReplace
    case revealDownload
}

enum AppUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date, latestTag: String?)
    case available(AppReleaseInfo)
    case downloading(AppReleaseInfo, progress: Double, downloadedBytes: Int64, totalBytes: Int64)
    case verifying(AppReleaseInfo)
    case readyToInstall(AppReleaseInfo, stagedURL: URL, mode: AppUpdateInstallMode)
    case installing(AppReleaseInfo)
    case failed(message: String, release: AppReleaseInfo?)
}

enum AppUpdateError: LocalizedError, Equatable, Sendable {
    case invalidEndpointURL
    case untrustedURL(String)
    case httpStatus(code: Int, message: String)
    case rateLimited
    case invalidResponsePayload
    case noInstallableAsset
    case checksumMismatch(expected: String, actual: String)
    case archiveExtractionFailed(String)
    case appBundleNotFound
    case bundleIdentifierMismatch(expected: String, actual: String?)
    case versionDowngradeRejected
    case codeSignatureInvalid(String)
    case installHelperFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpointURL:
            return "GitHub 更新地址无效。"
        case let .untrustedURL(host):
            return "已拦截非受信任的更新源地址（\(host)）。"
        case let .httpStatus(code, message):
            return message.isEmpty ? "GitHub 服务返回状态码 \(code)。" : "GitHub 请求失败（\(code)）：\(message)"
        case .rateLimited:
            return "GitHub API 访问过于频繁（触发限流），请稍后再试或前往网页下载。"
        case .invalidResponsePayload:
            return "无法解析 GitHub Release 版本信息。"
        case .noInstallableAsset:
            return "该版本暂未上传适用于 macOS 的 ZIP 或 DMG 安装包。"
        case .checksumMismatch:
            return "安装包 SHA-256 校验未通过，文件可能损坏或已被篡改，已自动清理。"
        case let .archiveExtractionFailed(detail):
            return detail.isEmpty ? "解压或挂载更新包失败。" : "解压或挂载更新包失败：\(detail)"
        case .appBundleNotFound:
            return "更新包内未找到有效的应用包（.app）。"
        case let .bundleIdentifierMismatch(expected, actual):
            return "更新包 Bundle ID 不匹配（期望 \(expected)，实际 \(actual ?? "无")）。"
        case .versionDowngradeRejected:
            return "已阻止低于当前版本的应用包安装。"
        case let .codeSignatureInvalid(detail):
            return detail.isEmpty ? "新版本签名完整性校验未通过。" : "新版本签名校验失败：\(detail)"
        case let .installHelperFailed(detail):
            return detail.isEmpty ? "无法启动自动替换程序。" : "自动替换失败：\(detail)"
        }
    }
}

enum GitHubUpdateSecurity {
    static let allowedExactHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com",
        "codeload.github.com"
    ]

    static func isTrustedGitHubURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        if allowedExactHosts.contains(host) {
            return true
        }
        return host.hasSuffix(".githubusercontent.com") && host.count > ".githubusercontent.com".count
    }

    static func normalizeSHA256Digest(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !text.isEmpty else {
            return nil
        }
        if text.hasPrefix("sha256:") {
            text = String(text.dropFirst("sha256:".count))
        }
        guard text.count == 64,
              text.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
            return nil
        }
        return text
    }

    static func parseChecksum(from text: String, matchingFileName fileName: String) -> String? {
        let targetName = URL(fileURLWithPath: fileName).lastPathComponent.lowercased()
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 2,
                  let digest = normalizeSHA256Digest(String(parts[0])) else { continue }
            var namePart = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if namePart.hasPrefix("*") {
                namePart.removeFirst()
            }
            if URL(fileURLWithPath: namePart).lastPathComponent.lowercased() == targetName {
                return digest
            }
        }
        return nil
    }

    static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum GitHubReleaseParser {
    static func parseReleases(
        fromData data: Data,
        includePrereleases: Bool,
        isArrayEndpoint: Bool
    ) throws -> AppReleaseInfo? {
        let jsonObject = try JSONSerialization.jsonObject(with: data)
        let dictionaries: [[String: Any]]
        if isArrayEndpoint {
            guard let array = jsonObject as? [[String: Any]] else {
                throw AppUpdateError.invalidResponsePayload
            }
            dictionaries = array
        } else {
            guard let single = jsonObject as? [String: Any] else {
                throw AppUpdateError.invalidResponsePayload
            }
            dictionaries = [single]
        }

        let parsed = dictionaries.compactMap { parseSingleRelease($0, includePrereleases: includePrereleases) }
        return parsed.max(by: { $0.version < $1.version })
    }

    static func parseSingleRelease(_ dict: [String: Any], includePrereleases: Bool) -> AppReleaseInfo? {
        if (dict["draft"] as? Bool) == true { return nil }
        let isPrerelease = (dict["prerelease"] as? Bool) == true
        if isPrerelease && !includePrereleases { return nil }

        guard let tagName = (dict["tag_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tagName.isEmpty,
              let htmlURLString = dict["html_url"] as? String,
              let htmlURL = URL(string: htmlURLString),
              GitHubUpdateSecurity.isTrustedGitHubURL(htmlURL) else {
            return nil
        }

        let rawTitle = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let releaseTitle = (rawTitle?.isEmpty == false ? rawTitle! : tagName)
        let releaseNotes = (dict["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let publishedAt = (dict["published_at"] as? String).flatMap(parseISO8601Date)

        let rawAssets = (dict["assets"] as? [[String: Any]]) ?? []
        let assets: [GitHubReleaseAsset] = rawAssets.compactMap { assetDict in
            guard let name = (assetDict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty,
                  let downloadStr = assetDict["browser_download_url"] as? String,
                  let downloadURL = URL(string: downloadStr),
                  GitHubUpdateSecurity.isTrustedGitHubURL(downloadURL) else {
                return nil
            }
            let size = (assetDict["size"] as? NSNumber)?.int64Value ?? 0
            let digest = GitHubUpdateSecurity.normalizeSHA256Digest(assetDict["digest"] as? String)
            return GitHubReleaseAsset(
                name: name,
                downloadURL: downloadURL,
                sizeBytes: size,
                sha256Digest: digest,
                kind: GitHubReleaseAssetKind.classify(fileName: name)
            )
        }

        let inferredBuild = extractBuildNumber(fromReleaseTitle: releaseTitle, assetNames: assets.map(\.name))
        guard let semanticVersion = AppSemanticVersion(parsing: tagName, buildNumber: inferredBuild) else {
            return nil
        }

        let zipAsset = preferredArchive(ofKind: .zip, in: assets)
        let dmgAsset = preferredArchive(ofKind: .dmg, in: assets)
        let checksumAsset = assets.first(where: { $0.kind == .checksums })

        return AppReleaseInfo(
            tagName: tagName,
            version: semanticVersion,
            title: releaseTitle,
            releaseNotes: releaseNotes,
            publishedAt: publishedAt,
            htmlURL: htmlURL,
            isPrerelease: isPrerelease,
            preferredAsset: zipAsset ?? dmgAsset,
            dmgAsset: dmgAsset,
            checksumAssetURL: checksumAsset?.downloadURL
        )
    }

    static func extractBuildNumber(fromReleaseTitle title: String?, assetNames: [String]) -> Int? {
        for name in assetNames {
            if let match = firstCapturedInteger(pattern: #"(?i)-build(\d+)"#, in: name) {
                return match
            }
        }
        if let title, let match = firstCapturedInteger(pattern: #"(?i)\bbuild\s*#?(\d+)"#, in: title) {
            return match
        }
        return nil
    }

    private static func preferredArchive(ofKind kind: GitHubReleaseAssetKind, in assets: [GitHubReleaseAsset]) -> GitHubReleaseAsset? {
        let matching = assets.filter { $0.kind == kind }
        return matching.first(where: {
            let lower = $0.name.lowercased()
            return lower.contains("voice.contro1") || lower.contains("voicecontro1") || lower.contains("notchmixer")
        }) ?? matching.first
    }

    private static func firstCapturedInteger(pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Int(text[range])
    }

    private static func parseISO8601Date(_ raw: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFractional.date(from: raw) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }
}

struct UpdateHTTPResponse: Sendable {
    let statusCode: Int
    let data: Data
    let headers: [String: String]
}

protocol UpdateHTTPFetching: Sendable {
    func fetch(url: URL) async throws -> UpdateHTTPResponse
}

final class URLSessionUpdateHTTPFetcher: UpdateHTTPFetching, @unchecked Sendable {
    private final class RedirectValidatingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let blockedHostLock = OSAllocatedUnfairLock<String?>(initialState: nil)

        var blockedHost: String? {
            blockedHostLock.withLock { $0 }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let redirectURL = request.url, GitHubUpdateSecurity.isTrustedGitHubURL(redirectURL) else {
                let host = request.url?.host ?? "unknown"
                blockedHostLock.withLock { $0 = host }
                task.cancel()
                completionHandler(nil)
                return
            }
            var sanitized = request
            if redirectURL.host?.lowercased() != "api.github.com" {
                sanitized.setValue(nil, forHTTPHeaderField: "Accept")
                sanitized.setValue(nil, forHTTPHeaderField: "X-GitHub-Api-Version")
            }
            completionHandler(sanitized)
        }
    }

    private let userAgent: String

    init(userAgent: String = "VoiceContro1/\(AppSemanticVersion.current().shortString)") {
        self.userAgent = userAgent
    }

    func fetch(url: URL) async throws -> UpdateHTTPResponse {
        guard GitHubUpdateSecurity.isTrustedGitHubURL(url) else {
            throw AppUpdateError.untrustedURL(url.host ?? "unknown")
        }
        let redirectDelegate = RedirectValidatingDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        if url.host?.lowercased() == "api.github.com" {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if let blockedHost = redirectDelegate.blockedHost {
                throw AppUpdateError.untrustedURL(blockedHost)
            }
            throw error
        }
        if let blockedHost = redirectDelegate.blockedHost {
            throw AppUpdateError.untrustedURL(blockedHost)
        }
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.invalidResponsePayload
        }
        if let finalURL = http.url, !GitHubUpdateSecurity.isTrustedGitHubURL(finalURL) {
            throw AppUpdateError.untrustedURL(finalURL.host ?? "unknown")
        }
        var lowerHeaders: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            lowerHeaders[String(describing: key).lowercased()] = String(describing: value)
        }
        return UpdateHTTPResponse(statusCode: http.statusCode, data: data, headers: lowerHeaders)
    }
}

protocol UpdateAssetDownloading: Sendable {
    func download(
        url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (_ progress: Double, _ writtenBytes: Int64, _ totalBytes: Int64) -> Void
    ) async throws -> URL
}

final class URLSessionUpdateAssetDownloader: UpdateAssetDownloading, @unchecked Sendable {
    private let userAgent: String

    init(userAgent: String = "VoiceContro1/\(AppSemanticVersion.current().shortString)") {
        self.userAgent = userAgent
    }

    func download(
        url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (_ progress: Double, _ writtenBytes: Int64, _ totalBytes: Int64) -> Void
    ) async throws -> URL {
        guard GitHubUpdateSecurity.isTrustedGitHubURL(url) else {
            throw AppUpdateError.untrustedURL(url.host ?? "unknown")
        }
        let coordinator = DownloadCoordinator(destinationURL: destinationURL, onProgress: onProgress)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: coordinator, delegateQueue: nil)
        coordinator.attach(session: session)

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                coordinator.start(request: request, continuation: continuation)
            }
        } onCancel: {
            coordinator.cancel()
        }
    }

    private final class DownloadCoordinator: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private struct State: @unchecked Sendable {
            var session: URLSession?
            var task: URLSessionDownloadTask?
            var continuation: CheckedContinuation<URL, any Error>?
            var movedFileURL: URL?
            var internalError: (any Error)?
            var lastReportedFraction: Double = -1
            var lastReportUptime: TimeInterval = 0
            var finished = false
        }

        private let destinationURL: URL
        private let onProgress: @Sendable (Double, Int64, Int64) -> Void
        private let state = OSAllocatedUnfairLock(initialState: State())

        init(
            destinationURL: URL,
            onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
        ) {
            self.destinationURL = destinationURL
            self.onProgress = onProgress
        }

        func attach(session: URLSession) {
            state.withLock { $0.session = session }
        }

        func start(request: URLRequest, continuation: CheckedContinuation<URL, any Error>) {
            let taskToStart: URLSessionDownloadTask? = state.withLock { s in
                if s.finished {
                    return nil
                }
                s.continuation = continuation
                let task = s.session?.downloadTask(with: request)
                s.task = task
                return task
            }
            guard let taskToStart else {
                continuation.resume(throwing: CancellationError())
                return
            }
            taskToStart.resume()
        }

        func cancel() {
            let (task, cont, session, leftoverURL) = state.withLock { s -> (URLSessionDownloadTask?, CheckedContinuation<URL, any Error>?, URLSession?, URL?) in
                guard !s.finished else { return (nil, nil, nil, nil) }
                s.finished = true
                let t = s.task; s.task = nil
                let c = s.continuation; s.continuation = nil
                let sess = s.session; s.session = nil
                let moved = s.movedFileURL; s.movedFileURL = nil
                return (t, c, sess, moved)
            }
            task?.cancel()
            session?.finishTasksAndInvalidate()
            if let leftoverURL {
                try? FileManager.default.removeItem(at: leftoverURL)
            }
            cont?.resume(throwing: CancellationError())
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let redirectURL = request.url, GitHubUpdateSecurity.isTrustedGitHubURL(redirectURL) else {
                let host = request.url?.host ?? "unknown"
                state.withLock { $0.internalError = AppUpdateError.untrustedURL(host) }
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let fraction: Double = totalBytesExpectedToWrite > 0
                ? min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
                : 0
            let now = ProcessInfo.processInfo.systemUptime
            let shouldEmit = state.withLock { s -> Bool in
                guard !s.finished else { return false }
                if fraction >= 1.0 || s.lastReportedFraction < 0 || abs(fraction - s.lastReportedFraction) >= 0.01 || (now - s.lastReportUptime) >= 0.1 {
                    s.lastReportedFraction = fraction
                    s.lastReportUptime = now
                    return true
                }
                return false
            }
            if shouldEmit {
                onProgress(fraction, totalBytesWritten, totalBytesExpectedToWrite)
            }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: destinationURL.path) {
                    try fm.removeItem(at: destinationURL)
                }
                try fm.moveItem(at: location, to: destinationURL)
                state.withLock { $0.movedFileURL = destinationURL }
            } catch {
                state.withLock { $0.internalError = error }
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didCompleteWithError error: (any Error)?
        ) {
            let (cont, sess, movedURL, storedError) = state.withLock { s -> (CheckedContinuation<URL, any Error>?, URLSession?, URL?, (any Error)?) in
                guard !s.finished else { return (nil, nil, nil, nil) }
                s.finished = true
                s.task = nil
                let c = s.continuation; s.continuation = nil
                let se = s.session; s.session = nil
                let moved = s.movedFileURL; s.movedFileURL = nil
                let err = s.internalError
                return (c, se, moved, err)
            }
            sess?.finishTasksAndInvalidate()

            guard let cont else {
                if let movedURL { try? FileManager.default.removeItem(at: movedURL) }
                return
            }

            if let storedError {
                if let movedURL { try? FileManager.default.removeItem(at: movedURL) }
                cont.resume(throwing: storedError)
                return
            }
            if let error {
                if let movedURL { try? FileManager.default.removeItem(at: movedURL) }
                cont.resume(throwing: error)
                return
            }
            if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                if let movedURL { try? FileManager.default.removeItem(at: movedURL) }
                cont.resume(throwing: AppUpdateError.httpStatus(code: http.statusCode, message: "下载安装包失败"))
                return
            }
            if let movedURL {
                cont.resume(returning: movedURL)
            } else {
                cont.resume(throwing: AppUpdateError.archiveExtractionFailed("未找到下载后的安装包文件"))
            }
        }
    }
}

protocol UpdateBundleInstalling: Sendable {
    func canInstallInPlace(targetBundleURL: URL) -> Bool
    func prepareStagedApp(
        archiveURL: URL,
        assetKind: GitHubReleaseAssetKind,
        expectedBundleID: String,
        expectedMinimumVersion: AppSemanticVersion
    ) async throws -> URL
    func launchInPlaceReplacement(
        stagedAppURL: URL,
        targetAppURL: URL,
        currentPID: pid_t
    ) throws
    @MainActor func revealDownloadedArchive(archiveURL: URL, preferredFileName: String) throws -> URL
}

final class SystemUpdateBundleInstaller: UpdateBundleInstalling, Sendable {
    private let commandRunner: any CommandRunning

    init(commandRunner: any CommandRunning = SubprocessCommandRunner()) {
        self.commandRunner = commandRunner
    }

    func canInstallInPlace(targetBundleURL: URL) -> Bool {
        let standardized = targetBundleURL.standardizedFileURL
        guard standardized.pathExtension.lowercased() == "app" else { return false }
        let path = standardized.path
        if path.hasPrefix("/Volumes/") { return false }
        for disallowed in ["/DerivedData/", "/.build/", "/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"] {
            if path.contains(disallowed) { return false }
        }
        let fm = FileManager.default
        let parentPath = standardized.deletingLastPathComponent().path
        return fm.isWritableFile(atPath: path) && fm.isWritableFile(atPath: parentPath)
    }

    func prepareStagedApp(
        archiveURL: URL,
        assetKind: GitHubReleaseAssetKind,
        expectedBundleID: String,
        expectedMinimumVersion: AppSemanticVersion
    ) async throws -> URL {
        let fm = FileManager.default
        let workRoot = archiveURL.deletingLastPathComponent()
        let stagingDir = workRoot.appendingPathComponent("staged", isDirectory: true)
        if fm.fileExists(atPath: stagingDir.path) {
            try? fm.removeItem(at: stagingDir)
        }
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        switch assetKind {
        case .zip:
            let dittoOut = try await commandRunner.run(
                executablePath: "/usr/bin/ditto",
                arguments: ["-xk", archiveURL.path, stagingDir.path],
                timeout: 60
            )
            guard dittoOut.exitCode == 0 else {
                throw AppUpdateError.archiveExtractionFailed(dittoOut.stderr)
            }
        case .dmg:
            let mountBase = workRoot.appendingPathComponent("mount", isDirectory: true)
            try fm.createDirectory(at: mountBase, withIntermediateDirectories: true)
            let attachOut = try await commandRunner.run(
                executablePath: "/usr/bin/hdiutil",
                arguments: ["attach", "-nobrowse", "-readonly", "-mountrandom", mountBase.path, archiveURL.path],
                timeout: 60
            )
            guard attachOut.exitCode == 0, let mountPoint = Self.parseMountPoint(from: attachOut.stdout, mountBasePath: mountBase.path) else {
                throw AppUpdateError.archiveExtractionFailed(attachOut.stderr)
            }
            defer {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                proc.arguments = ["detach", mountPoint.path, "-force"]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try? proc.run()
                proc.waitUntilExit()
                try? fm.removeItem(at: mountBase)
            }
            guard let mountedApp = Self.locateAppBundle(under: mountPoint, expectedBundleID: expectedBundleID) else {
                throw AppUpdateError.appBundleNotFound
            }
            let copiedApp = stagingDir.appendingPathComponent(mountedApp.lastPathComponent, isDirectory: true)
            let copyOut = try await commandRunner.run(
                executablePath: "/usr/bin/ditto",
                arguments: [mountedApp.path, copiedApp.path],
                timeout: 60
            )
            guard copyOut.exitCode == 0 else {
                throw AppUpdateError.archiveExtractionFailed(copyOut.stderr)
            }
        case .checksums, .other:
            throw AppUpdateError.noInstallableAsset
        }

        guard let locatedApp = Self.locateAppBundle(under: stagingDir, expectedBundleID: expectedBundleID) else {
            throw AppUpdateError.appBundleNotFound
        }
        let normalizedAppURL = stagingDir.appendingPathComponent(locatedApp.lastPathComponent, isDirectory: true)
        let stagedApp: URL
        if locatedApp.standardizedFileURL != normalizedAppURL.standardizedFileURL {
            if fm.fileExists(atPath: normalizedAppURL.path) {
                try fm.removeItem(at: normalizedAppURL)
            }
            try fm.moveItem(at: locatedApp, to: normalizedAppURL)
            stagedApp = normalizedAppURL
        } else {
            stagedApp = locatedApp
        }

        let infoPlistURL = stagedApp.appendingPathComponent("Contents/Info.plist")
        guard let plistDict = NSDictionary(contentsOf: infoPlistURL) as? [String: Any] else {
            throw AppUpdateError.appBundleNotFound
        }
        let actualBundleID = plistDict["CFBundleIdentifier"] as? String
        guard actualBundleID == expectedBundleID else {
            throw AppUpdateError.bundleIdentifierMismatch(expected: expectedBundleID, actual: actualBundleID)
        }
        guard let executableName = plistDict["CFBundleExecutable"] as? String,
              !executableName.isEmpty,
              fm.isExecutableFile(atPath: stagedApp.appendingPathComponent("Contents/MacOS/\(executableName)").path) else {
            throw AppUpdateError.appBundleNotFound
        }

        let shortStr = (plistDict["CFBundleShortVersionString"] as? String) ?? "0.0.0"
        let buildInt = (plistDict["CFBundleVersion"] as? String).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let stagedVersion = AppSemanticVersion(parsing: shortStr, buildNumber: buildInt),
           stagedVersion < expectedMinimumVersion {
            throw AppUpdateError.versionDowngradeRejected
        }

        let signOut = try await commandRunner.run(
            executablePath: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", stagedApp.path],
            timeout: 45
        )
        guard signOut.exitCode == 0 else {
            throw AppUpdateError.codeSignatureInvalid(signOut.stderr)
        }

        return stagedApp
    }

    func launchInPlaceReplacement(
        stagedAppURL: URL,
        targetAppURL: URL,
        currentPID: pid_t
    ) throws {
        let fm = FileManager.default
        let cleanupRoot = stagedAppURL.deletingLastPathComponent().deletingLastPathComponent()
        let parentDir = targetAppURL.deletingLastPathComponent()
        let backupURL = parentDir.appendingPathComponent(".\(targetAppURL.lastPathComponent).backup.\(ProcessInfo.processInfo.processIdentifier)")
        let scriptURL = cleanupRoot.appendingPathComponent("apply_update.sh")

        let scriptBody = """
        #!/bin/sh
        set -eu
        trap '' HUP
        old_pid="$1"
        target="$2"
        staged="$3"
        backup="$4"
        cleanup_dir="$5"
        i=0
        while kill -0 "$old_pid" 2>/dev/null; do
            if [ "$i" -ge 150 ]; then
                exit 1
            fi
            sleep 0.1
            i=$((i + 1))
        done
        rm -rf "$backup"
        if [ -e "$target" ]; then
            mv "$target" "$backup"
        fi
        if ! mv "$staged" "$target"; then
            if [ -e "$backup" ] && [ ! -e "$target" ]; then
                mv "$backup" "$target" || true
            fi
            exit 1
        fi
        rm -rf "$backup" "$cleanup_dir"
        exec /usr/bin/open "$target"
        """
        do {
            try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [
                scriptURL.path,
                String(currentPID),
                targetAppURL.path,
                stagedAppURL.path,
                backupURL.path,
                cleanupRoot.path
            ]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            proc.standardInput = FileHandle.nullDevice
            try proc.run()
        } catch {
            throw AppUpdateError.installHelperFailed(error.localizedDescription)
        }
    }

    @MainActor
    func revealDownloadedArchive(archiveURL: URL, preferredFileName: String) throws -> URL {
        let fm = FileManager.default
        let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)

        let baseURL = downloads.appendingPathComponent(preferredFileName)
        var targetURL = baseURL
        if fm.fileExists(atPath: targetURL.path) {
            let stem = baseURL.deletingPathExtension().lastPathComponent
            let ext = baseURL.pathExtension
            var suffix = 2
            while fm.fileExists(atPath: targetURL.path) && suffix < 100 {
                let candidate = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                targetURL = downloads.appendingPathComponent(candidate)
                suffix += 1
            }
        }
        if fm.fileExists(atPath: targetURL.path) {
            try fm.removeItem(at: targetURL)
        }
        try fm.copyItem(at: archiveURL, to: targetURL)
        NSWorkspace.shared.activateFileViewerSelecting([targetURL])
        return targetURL
    }

    static func locateAppBundle(under root: URL, expectedBundleID: String? = nil) -> URL? {
        let fm = FileManager.default
        guard let topItems = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return nil
        }
        var candidates: [URL] = []
        for item in topItems where item.lastPathComponent != "__MACOSX" {
            if item.pathExtension.lowercased() == "app" {
                candidates.append(item)
            } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      let nested = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                candidates.append(contentsOf: nested.filter { $0.pathExtension.lowercased() == "app" })
            }
        }
        if let expectedBundleID {
            if let exact = candidates.first(where: {
                (NSDictionary(contentsOf: $0.appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"] as? String) == expectedBundleID
            }) {
                return exact
            }
        }
        return candidates.first
    }

    private static func parseMountPoint(from stdout: String, mountBasePath: String) -> URL? {
        for rawLine in stdout.components(separatedBy: .newlines).reversed() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = line.range(of: mountBasePath) {
                return URL(fileURLWithPath: String(line[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
            }
            if let range = line.range(of: "/Volumes/") {
                return URL(fileURLWithPath: String(line[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
            }
        }
        return nil
    }
}

@MainActor
final class AppUpdateManager: ObservableObject {
    nonisolated static let defaultRepository = "Left2y/voice-contro1"
    nonisolated static let defaultAutoCheckInterval: TimeInterval = 24 * 60 * 60
    nonisolated static let expectedBundleID = "com.cyleft.NotchMixer"

    @Published private(set) var state: AppUpdateState = .idle
    @Published var automaticallyChecksForUpdates: Bool {
        didSet {
            guard oldValue != automaticallyChecksForUpdates else { return }
            userDefaults.set(automaticallyChecksForUpdates, forKey: key("automaticallyChecks"))
        }
    }
    @Published var includePrereleases: Bool {
        didSet {
            guard oldValue != includePrereleases else { return }
            userDefaults.set(includePrereleases, forKey: key("includePrereleases"))
        }
    }
    @Published private(set) var skippedVersionTag: String?
    @Published private(set) var lastCheckedAt: Date?

    let repository: String
    let currentVersion: AppSemanticVersion

    private let bundleURL: URL
    private let bundleID: String
    private let userDefaults: UserDefaults
    private let keyPrefix: String
    private let httpFetcher: any UpdateHTTPFetching
    private let downloader: any UpdateAssetDownloading
    private let installer: any UpdateBundleInstalling
    private let tempRootURL: URL
    private let nowProvider: @Sendable () -> Date
    private let terminateHandler: @MainActor () -> Void
    private let urlOpener: @MainActor (URL) -> Void

    private var activeTask: Task<Void, Never>?
    private var delayedAutoCheckTask: Task<Void, Never>?
    private var activeTempDirectory: URL?
    private var isInvalidated = false

    init(
        repository: String = AppUpdateManager.defaultRepository,
        currentVersion: AppSemanticVersion = AppSemanticVersion.current(),
        bundleURL: URL = Bundle.main.bundleURL,
        bundleID: String = Bundle.main.bundleIdentifier ?? AppUpdateManager.expectedBundleID,
        userDefaults: UserDefaults = .standard,
        keyPrefix: String = "notchmixer.updater",
        httpFetcher: any UpdateHTTPFetching = URLSessionUpdateHTTPFetcher(),
        downloader: any UpdateAssetDownloading = URLSessionUpdateAssetDownloader(),
        installer: any UpdateBundleInstalling = SystemUpdateBundleInstaller(),
        tempRootURL: URL = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceContro1-Updates", isDirectory: true),
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        terminateHandler: @escaping @MainActor () -> Void = { NSApp?.terminate(nil) },
        urlOpener: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.repository = repository
        self.currentVersion = currentVersion
        self.bundleURL = bundleURL
        self.bundleID = bundleID
        self.userDefaults = userDefaults
        self.keyPrefix = keyPrefix
        self.httpFetcher = httpFetcher
        self.downloader = downloader
        self.installer = installer
        self.tempRootURL = tempRootURL
        self.nowProvider = nowProvider
        self.terminateHandler = terminateHandler
        self.urlOpener = urlOpener

        self.automaticallyChecksForUpdates = userDefaults.object(forKey: "\(keyPrefix).automaticallyChecks.v1") as? Bool ?? true
        self.includePrereleases = userDefaults.object(forKey: "\(keyPrefix).includePrereleases.v1") as? Bool ?? false
        self.skippedVersionTag = userDefaults.string(forKey: "\(keyPrefix).skippedTag.v1")
        if let ts = userDefaults.object(forKey: "\(keyPrefix).lastCheckedAt.v1") as? TimeInterval {
            self.lastCheckedAt = Date(timeIntervalSince1970: ts)
        }
    }

    var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases") ?? URL(string: "https://github.com")!
    }

    var canInPlaceUpdateCurrentBundle: Bool {
        installer.canInstallInPlace(targetBundleURL: bundleURL)
    }

    var availableUpdateTag: String? {
        switch state {
        case let .available(release):
            return release.tagName == skippedVersionTag ? nil : release.tagName
        case let .downloading(release, _, _, _),
             let .verifying(release),
             let .readyToInstall(release, _, _):
            return release.tagName
        case .idle, .checking, .upToDate, .installing, .failed:
            return nil
        }
    }

    var hasAvailableUpdateBadge: Bool {
        availableUpdateTag != nil
    }

    func scheduleAutomaticCheckIfNeeded(delaySeconds: UInt64 = 8) {
        guard !isInvalidated, automaticallyChecksForUpdates else { return }
        delayedAutoCheckTask?.cancel()
        delayedAutoCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
            guard !Task.isCancelled, let self, !self.isInvalidated else { return }
            self.checkForUpdatesIfDue()
        }
    }

    func checkForUpdatesIfDue() {
        guard !isInvalidated, automaticallyChecksForUpdates else { return }
        let now = nowProvider()
        if let lastCheckedAt, now.timeIntervalSince(lastCheckedAt) < Self.defaultAutoCheckInterval {
            return
        }
        checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) {
        guard !isInvalidated else { return }
        switch state {
        case .checking, .downloading, .verifying, .installing:
            return
        case .idle, .upToDate, .available, .readyToInstall, .failed:
            break
        }

        delayedAutoCheckTask?.cancel()
        delayedAutoCheckTask = nil
        activeTask?.cancel()
        cleanupActiveTempDirectory()

        let endpointPath = includePrereleases
            ? "https://api.github.com/repos/\(repository)/releases?per_page=10"
            : "https://api.github.com/repos/\(repository)/releases/latest"
        guard let url = URL(string: endpointPath), GitHubUpdateSecurity.isTrustedGitHubURL(url) else {
            if userInitiated {
                state = .failed(message: AppUpdateError.invalidEndpointURL.localizedDescription, release: nil)
            }
            return
        }

        let includePre = includePrereleases
        let isArrayEndpoint = includePre
        state = .checking

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let response = try await self.httpFetcher.fetch(url: url)
                guard !Task.isCancelled, !self.isInvalidated else { return }

                if response.statusCode == 403 || response.statusCode == 429 {
                    let bodyText = String(data: response.data, encoding: .utf8) ?? ""
                    if response.headers["x-ratelimit-remaining"] == "0" || bodyText.localizedCaseInsensitiveContains("rate limit") {
                        throw AppUpdateError.rateLimited
                    }
                }
                if response.statusCode == 404 {
                    let now = self.nowProvider()
                    self.recordLastChecked(now)
                    self.state = .upToDate(checkedAt: now, latestTag: nil)
                    return
                }
                guard (200...299).contains(response.statusCode) else {
                    throw AppUpdateError.httpStatus(code: response.statusCode, message: Self.extractGitHubMessage(from: response.data))
                }

                guard let release = try GitHubReleaseParser.parseReleases(
                    fromData: response.data,
                    includePrereleases: includePre,
                    isArrayEndpoint: isArrayEndpoint
                ) else {
                    let now = self.nowProvider()
                    self.recordLastChecked(now)
                    self.state = .upToDate(checkedAt: now, latestTag: nil)
                    return
                }

                let now = self.nowProvider()
                self.recordLastChecked(now)

                if release.version > self.currentVersion {
                    if !userInitiated, release.tagName == self.skippedVersionTag {
                        self.state = .upToDate(checkedAt: now, latestTag: release.tagName)
                    } else {
                        if userInitiated, release.tagName == self.skippedVersionTag {
                            self.setSkippedVersionTag(nil)
                        }
                        self.state = .available(release)
                    }
                } else {
                    self.state = .upToDate(checkedAt: now, latestTag: release.tagName)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, !self.isInvalidated else { return }
                if userInitiated {
                    self.state = .failed(message: error.localizedDescription, release: nil)
                } else {
                    self.state = .idle
                }
            }
        }
    }

    func downloadAndPrepareUpdate() {
        guard !isInvalidated else { return }
        let release: AppReleaseInfo
        switch state {
        case let .available(rel):
            release = rel
        case let .failed(_, .some(rel)):
            release = rel
        default:
            return
        }

        guard let asset = release.preferredAsset else {
            state = .failed(message: AppUpdateError.noInstallableAsset.localizedDescription, release: release)
            return
        }
        guard GitHubUpdateSecurity.isTrustedGitHubURL(asset.downloadURL) else {
            state = .failed(message: AppUpdateError.untrustedURL(asset.downloadURL.host ?? "unknown").localizedDescription, release: release)
            return
        }

        cleanupActiveTempDirectory()
        let sessionDir = tempRootURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        activeTempDirectory = sessionDir
        let archiveDestination = sessionDir.appendingPathComponent(asset.name)

        activeTask?.cancel()
        state = .downloading(release, progress: 0, downloadedBytes: 0, totalBytes: asset.sizeBytes)

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var expectedSHA = asset.sha256Digest
                if expectedSHA == nil, let checksumURL = release.checksumAssetURL {
                    let checksumResp = try? await self.httpFetcher.fetch(url: checksumURL)
                    if let checksumResp, (200...299).contains(checksumResp.statusCode),
                       let text = String(data: checksumResp.data, encoding: .utf8) {
                        expectedSHA = GitHubUpdateSecurity.parseChecksum(from: text, matchingFileName: asset.name)
                    }
                }

                let downloadedURL = try await self.downloader.download(url: asset.downloadURL, to: archiveDestination) { [weak self] fraction, written, expected in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isInvalidated else { return }
                        if case let .downloading(currentRel, _, _, currentTotal) = self.state,
                           currentRel.tagName == release.tagName {
                            let resolvedTotal = expected > 0 ? expected : currentTotal
                            self.state = .downloading(release, progress: fraction, downloadedBytes: written, totalBytes: resolvedTotal)
                        }
                    }
                }

                guard !Task.isCancelled, !self.isInvalidated else {
                    self.cleanupActiveTempDirectory()
                    return
                }

                self.state = .verifying(release)

                if let expectedSHA {
                    let actualSHA = try await Task.detached(priority: .userInitiated) {
                        try GitHubUpdateSecurity.sha256Hex(ofFileAt: downloadedURL)
                    }.value
                    guard !Task.isCancelled, !self.isInvalidated else {
                        self.cleanupActiveTempDirectory()
                        return
                    }
                    guard actualSHA == expectedSHA else {
                        throw AppUpdateError.checksumMismatch(expected: expectedSHA, actual: actualSHA)
                    }
                }

                let canInPlace = self.installer.canInstallInPlace(targetBundleURL: self.bundleURL)
                if canInPlace {
                    let stagedAppURL = try await self.installer.prepareStagedApp(
                        archiveURL: downloadedURL,
                        assetKind: asset.kind,
                        expectedBundleID: self.bundleID,
                        expectedMinimumVersion: self.currentVersion
                    )
                    guard !Task.isCancelled, !self.isInvalidated else {
                        self.cleanupActiveTempDirectory()
                        return
                    }
                    self.state = .readyToInstall(release, stagedURL: stagedAppURL, mode: .inPlaceReplace)
                } else {
                    self.state = .readyToInstall(release, stagedURL: downloadedURL, mode: .revealDownload)
                }
            } catch is CancellationError {
                self.cleanupActiveTempDirectory()
                if !self.isInvalidated {
                    self.state = .available(release)
                }
            } catch {
                self.cleanupActiveTempDirectory()
                guard !self.isInvalidated else { return }
                self.state = .failed(message: error.localizedDescription, release: release)
            }
        }
    }

    func installPreparedUpdate() {
        guard !isInvalidated,
              case let .readyToInstall(release, stagedURL, mode) = state else {
            return
        }

        switch mode {
        case .inPlaceReplace:
            state = .installing(release)
            do {
                try installer.launchInPlaceReplacement(
                    stagedAppURL: stagedURL,
                    targetAppURL: bundleURL,
                    currentPID: ProcessInfo.processInfo.processIdentifier
                )
                activeTempDirectory = nil
                terminateHandler()
            } catch {
                cleanupActiveTempDirectory()
                state = .failed(message: error.localizedDescription, release: release)
            }
        case .revealDownload:
            do {
                let fileName = release.preferredAsset?.name ?? stagedURL.lastPathComponent
                _ = try installer.revealDownloadedArchive(archiveURL: stagedURL, preferredFileName: fileName)
                cleanupActiveTempDirectory()
                state = .available(release)
            } catch {
                cleanupActiveTempDirectory()
                state = .failed(message: error.localizedDescription, release: release)
            }
        }
    }

    func cancelDownload() {
        activeTask?.cancel()
        activeTask = nil
        cleanupActiveTempDirectory()
        switch state {
        case let .downloading(release, _, _, _), let .verifying(release), let .readyToInstall(release, _, _):
            state = .available(release)
        case .checking:
            state = .idle
        default:
            break
        }
    }

    func skipRelease(_ release: AppReleaseInfo) {
        setSkippedVersionTag(release.tagName)
        if case let .available(current) = state, current.tagName == release.tagName {
            state = .upToDate(checkedAt: lastCheckedAt ?? nowProvider(), latestTag: release.tagName)
        }
    }

    func openReleasesPage() {
        urlOpener(releasesPageURL)
    }

    func openRelease(_ release: AppReleaseInfo) {
        urlOpener(release.htmlURL)
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        delayedAutoCheckTask?.cancel()
        delayedAutoCheckTask = nil
        activeTask?.cancel()
        activeTask = nil
        cleanupActiveTempDirectory()
    }

    private func setSkippedVersionTag(_ tag: String?) {
        skippedVersionTag = tag
        if let tag {
            userDefaults.set(tag, forKey: key("skippedTag"))
        } else {
            userDefaults.removeObject(forKey: key("skippedTag"))
        }
    }

    private func recordLastChecked(_ date: Date) {
        lastCheckedAt = date
        userDefaults.set(date.timeIntervalSince1970, forKey: key("lastCheckedAt"))
    }

    private func cleanupActiveTempDirectory() {
        guard let dir = activeTempDirectory else { return }
        activeTempDirectory = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func key(_ suffix: String) -> String { "\(keyPrefix).\(suffix).v1" }

    private static func extractGitHubMessage(from data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = obj["message"] as? String else {
            return ""
        }
        return message.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
