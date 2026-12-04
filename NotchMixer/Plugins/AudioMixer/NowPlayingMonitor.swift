import AppKit
import ApplicationServices
import Foundation
import SwiftUI

struct NowPlayingSnapshot: Equatable, Sendable {
    let title: String; let artist, album, appDisplayName, bundleID: String?
    let isPlaying, isAppFallback: Bool; let durationSeconds, elapsedSeconds: TimeInterval?

    init(
        title: String, artist: String? = nil, album: String? = nil, appDisplayName: String? = nil,
        bundleID: String? = nil, isPlaying: Bool = true, durationSeconds: TimeInterval? = nil,
        elapsedSeconds: TimeInterval? = nil, isAppFallback: Bool = false
    ) {
        self.title = title; self.artist = artist; self.album = album; self.appDisplayName = appDisplayName
        self.bundleID = bundleID; self.isPlaying = isPlaying; self.durationSeconds = durationSeconds
        self.elapsedSeconds = elapsedSeconds; self.isAppFallback = isAppFallback
    }
}

enum NowPlayingCommand: String, Equatable, Sendable { case previousTrack, togglePlayPause, nextTrack }
enum NowPlayingPermissionKind: Equatable, Sendable { case accessibility, automation(appName: String) }
enum NowPlayingCommandResult: Equatable, Sendable { case succeeded(optimisticIsPlaying: Bool?), permissionRequired(NowPlayingPermissionKind, String), unavailable(String) }

@MainActor
protocol NowPlayingProviding: AnyObject {
    var isSupported: Bool { get }
    var supportsPlaybackControl: Bool { get }
    var hasAccessibilityPermission: Bool { get }
    func fetchNowPlaying() async -> NowPlayingSnapshot?
    func startObservingChanges(onChange: @escaping @MainActor (NowPlayingSnapshot?) -> Void)
    func stopObservingChanges()
    func sendCommand(_ command: NowPlayingCommand, preferredBundleID: String?) async -> NowPlayingCommandResult
    func requestPermissionAndOpenSettings(_ kind: NowPlayingPermissionKind)
}

extension NowPlayingProviding {
    var isSupported: Bool { true }
    var supportsPlaybackControl: Bool { false }
    var hasAccessibilityPermission: Bool { true }
    func startObservingChanges(onChange _: @escaping @MainActor (NowPlayingSnapshot?) -> Void) {}
    func stopObservingChanges() {}
    func sendCommand(_ command: NowPlayingCommand, preferredBundleID _: String?) async -> NowPlayingCommandResult { .unavailable("当前播放器暂不支持控制") }
    func requestPermissionAndOpenSettings(_ kind: NowPlayingPermissionKind) {}
}

@MainActor
protocol AccessibilityMediaPlayerBridging: AnyObject {
    func inspectPlayer(bundleID: String, appDisplayName: String) -> NowPlayingSnapshot?
    func performCommand(_ command: NowPlayingCommand, bundleID: String) -> NowPlayingCommandResult?
}

@MainActor
final class UnavailableNowPlayingProvider: NowPlayingProviding {
    let isSupported = false
    init() {}
    func fetchNowPlaying() async -> NowPlayingSnapshot? { nil }
}

enum AudioMediaChannelResolver {
    private static let mediaPlayers: Set<String> = [
        "com.apple.music", "com.spotify.client", "com.tencent.qqmusicmac", "com.netease.163music",
        "com.kugou.mac", "com.kuwo.mac", "com.tidal.desktop", "com.colliderli.iina", "org.videolan.vlc",
        "com.brushedtype.doppler-macos", "com.coppertino.vox", "com.apple.podcasts", "com.apple.quicktimeplayerx"
    ]
    private static let browsers: Set<String> = [
        "com.google.chrome", "com.apple.safari", "company.thebrowser.browser", "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.browser"
    ]

    static func activeMusicPlayerChannel(in channels: [AppChannelSnapshot]) -> AppChannelSnapshot? {
        channels.first { $0.isRunningOutput && $0.bundleID.map { mediaPlayers.contains($0.lowercased()) } == true }
    }

    static func activeMediaChannel(in channels: [AppChannelSnapshot]) -> AppChannelSnapshot? {
        if let player = activeMusicPlayerChannel(in: channels) { return player }
        let running = channels.filter(\.isRunningOutput)
        return running.first { $0.bundleID.map { browsers.contains($0.lowercased()) } == true } ?? running.first
    }
}

@MainActor
final class SystemAccessibilityMediaPlayerBridge: AccessibilityMediaPlayerBridging {
    private static let maxVisits = 160, maxDepth = 6, maxMenuItems = 150, ipcTimeoutSeconds: Float = 0.05

    func inspectPlayer(bundleID: String, appDisplayName: String) -> NowPlayingSnapshot? {
        guard AXIsProcessTrusted(), let appEl = applicationElement(forBundleID: bundleID) else { return nil }
        let inferredPlaying = findTransportMenuItem(in: appEl, for: .togglePlayPause)?.optimisticIsPlaying.map { !$0 }
        let windows = candidateWindows(in: appEl)
        for win in windows {
            if let raw = copyStr(win, kAXTitleAttribute as String),
               let parsed = SystemMediaNowPlayingProvider.parseTrackTitleAndArtist(raw, appDisplayName: appDisplayName) {
                return NowPlayingSnapshot(title: parsed.title, artist: parsed.artist, appDisplayName: appDisplayName, bundleID: bundleID, isPlaying: inferredPlaying ?? true)
            }
        }
        if let primary = primaryWindow(from: windows), let ext = extractTrackFromBottomBar(in: primary, appDisplayName: appDisplayName) {
            return NowPlayingSnapshot(title: ext.title, artist: ext.artist, appDisplayName: appDisplayName, bundleID: bundleID, isPlaying: inferredPlaying ?? true)
        }
        if inferredPlaying == true {
            return NowPlayingSnapshot(title: appDisplayName, artist: "正在播放", appDisplayName: appDisplayName, bundleID: bundleID, isPlaying: true, isAppFallback: true)
        }
        return nil
    }

    func performCommand(_ command: NowPlayingCommand, bundleID: String) -> NowPlayingCommandResult? {
        guard AXIsProcessTrusted(), let appEl = applicationElement(forBundleID: bundleID),
              let match = findTransportMenuItem(in: appEl, for: command),
              AXUIElementPerformAction(match.element, kAXPressAction as CFString) == .success else { return nil }
        return .succeeded(optimisticIsPlaying: match.optimisticIsPlaying)
    }

    private func applicationElement(forBundleID bundleID: String) -> AXUIElement? {
        let lower = bundleID.lowercased()
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first(where: { !$0.isTerminated })
            ?? NSWorkspace.shared.runningApplications.first(where: { !$0.isTerminated && $0.bundleIdentifier?.lowercased() == lower })
        guard let app else { return nil }
        let el = AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(el, Self.ipcTimeoutSeconds); return el
    }

    private func findTransportMenuItem(in appEl: AXUIElement, for command: NowPlayingCommand) -> (element: AXUIElement, optimisticIsPlaying: Bool?)? {
        guard let menuBar = copyAttr(appEl, kAXMenuBarAttribute as String).flatMap(asAXElement) else { return nil }
        var visited = 0
        for top in copyChildren(menuBar) {
            let title = copyStr(top, kAXTitleAttribute as String) ?? ""; if title == "Apple" || title == "" { continue }
            for container in copyChildren(top) {
                if let found = searchMenu(container, depth: 0, visited: &visited, command: command) { return found }
                if visited >= Self.maxMenuItems { return nil }
            }
        }
        return nil
    }

    private func searchMenu(_ container: AXUIElement, depth: Int, visited: inout Int, command: NowPlayingCommand) -> (element: AXUIElement, optimisticIsPlaying: Bool?)? {
        guard depth <= 2, visited < Self.maxMenuItems else { return nil }
        for item in copyChildren(container) {
            visited += 1; if visited > Self.maxMenuItems { return nil }
            if copyStr(item, kAXRoleAttribute as String) == (kAXMenuItemRole as String), let t = copyStr(item, kAXTitleAttribute as String) {
                let m = SystemMediaNowPlayingProvider.matchPlaybackMenuTitle(t, for: command)
                if m.matched, (copyAttr(item, kAXEnabledAttribute as String) as? NSNumber)?.boolValue != false { return (item, m.optimisticIsPlaying) }
            }
            if depth < 2 { for sub in copyChildren(item) { if let nested = searchMenu(sub, depth: depth + 1, visited: &visited, command: command) { return nested } } }
        }
        return nil
    }

    private func candidateWindows(in appEl: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = [], seen = Set<CFHashCode>()
        func add(_ el: AXUIElement) { if seen.insert(CFHash(el)).inserted { result.append(el) } }
        if let m = copyAttr(appEl, kAXMainWindowAttribute as String).flatMap(asAXElement) { add(m) }
        if let f = copyAttr(appEl, kAXFocusedWindowAttribute as String).flatMap(asAXElement) { add(f) }
        if let list = copyAttr(appEl, kAXWindowsAttribute as String) as? [AnyObject] { for case let raw in list { if let w = asAXElement(raw) { add(w) } } }
        return result
    }

    private func primaryWindow(from windows: [AXUIElement]) -> AXUIElement? {
        windows.compactMap { w -> (AXUIElement, CGFloat)? in
            guard (copyAttr(w, kAXMinimizedAttribute as String) as? NSNumber)?.boolValue != true, let f = copyFrame(w), f.width >= 200, f.height >= 120 else { return nil }
            return (w, f.width * f.height)
        }.max(by: { $0.1 < $1.1 })?.0 ?? windows.first
    }

    private func extractTrackFromBottomBar(in window: AXUIElement, appDisplayName: String) -> (title: String, artist: String?)? {
        guard let wf = copyFrame(window), wf.height >= 160 else { return nil }
        let bottomY = wf.minY + wf.height * 0.68, leftMaxX = wf.minX + wf.width * 0.48
        var leftTexts: [String] = [], queue: [(AXUIElement, Int)] = [(window, 0)], idx = 0

        while idx < queue.count, idx < Self.maxVisits {
            let (el, depth) = queue[idx]; idx += 1
            let frame = copyFrame(el); if depth > 0, let frame, frame.height > 0, frame.maxY < bottomY { continue }
            let role = copyStr(el, kAXRoleAttribute as String) ?? ""
            if (role == (kAXStaticTextRole as String) || role == (kAXButtonRole as String)), let frame, frame.maxY >= bottomY {
                for cand in [copyStr(el, kAXValueAttribute as String), copyStr(el, kAXTitleAttribute as String)].compactMap({ $0 }) {
                    if let parsed = SystemMediaNowPlayingProvider.parseTrackTitleAndArtist(cand, appDisplayName: appDisplayName), parsed.artist != nil { return parsed }
                    if role == (kAXStaticTextRole as String), frame.midX <= leftMaxX,
                       let single = SystemMediaNowPlayingProvider.parseTrackTitleAndArtist(cand, appDisplayName: appDisplayName),
                       !SystemMediaNowPlayingProvider.isPlayerControlChromeText(single.title), !leftTexts.contains(single.title) { leftTexts.append(single.title) }
                }
            }
            if depth < Self.maxDepth { for c in copyChildren(el) { if queue.count >= Self.maxVisits { break }; queue.append((c, depth + 1)) } }
        }
        return leftTexts.first.map { ($0, leftTexts.count > 1 ? leftTexts[1] : nil) }
    }

    private func copyAttr(_ el: AXUIElement, _ attr: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? v : nil }
    private func asAXElement(_ ref: CFTypeRef) -> AXUIElement? { CFGetTypeID(ref) == AXUIElementGetTypeID() ? unsafeDowncast(ref, to: AXUIElement.self) : nil }
    private func asAXValue(_ ref: CFTypeRef) -> AXValue? { CFGetTypeID(ref) == AXValueGetTypeID() ? unsafeDowncast(ref, to: AXValue.self) : nil }
    private func copyStr(_ el: AXUIElement, _ attr: String) -> String? { (copyAttr(el, attr) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
    private func copyChildren(_ el: AXUIElement) -> [AXUIElement] { (copyAttr(el, kAXChildrenAttribute as String) as? [AnyObject])?.compactMap(asAXElement) ?? [] }
    private func copyFrame(_ el: AXUIElement) -> CGRect? {
        guard let pv = copyAttr(el, kAXPositionAttribute as String).flatMap(asAXValue), let sv = copyAttr(el, kAXSizeAttribute as String).flatMap(asAXValue),
              AXValueGetType(pv) == .cgPoint, AXValueGetType(sv) == .cgSize else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        return (AXValueGetValue(pv, .cgPoint, &p) && AXValueGetValue(sv, .cgSize, &s)) ? CGRect(origin: p, size: s) : nil
    }
}

@MainActor
final class SystemMediaNowPlayingProvider: NowPlayingProviding {
    nonisolated static let appleMusicBundleID = "com.apple.Music", spotifyBundleID = "com.spotify.client"
    nonisolated static let orderedThirdPartyPlayers: [(bundleID: String, appName: String)] = [
        ("com.tencent.QQMusicMac", "QQ音乐"), ("com.netease.163music", "网易云音乐"), ("com.kugou.mac", "酷狗音乐"),
        ("com.kuwo.mac", "酷我音乐"), ("com.tidal.desktop", "TIDAL"), ("com.colliderli.iina", "IINA"),
        ("org.videolan.vlc", "VLC"), ("com.brushedtype.doppler-macos", "Doppler"), ("com.coppertino.vox", "VOX")
    ]
    private static let appleScriptTimeout: TimeInterval = 1.5, osascriptExecutable = "/usr/bin/osascript"

    private let commandRunner: any CommandRunning
    private let runningBundleIDsProvider: @MainActor () -> Set<String>
    private let automationPermissionChecker: @Sendable (String) -> Bool
    private let mediaKeyPoster: @MainActor (NowPlayingCommand) -> Bool
    private let accessibilityTrustedProvider: @Sendable () -> Bool
    private let accessibilityPromptHandler: @MainActor () -> Void
    private let settingsURLOpener: @MainActor (URL) -> Void
    private let axBridge: any AccessibilityMediaPlayerBridging

    private var notificationObservers: [NSObjectProtocol] = [], cachedSnapshotsByBundleID: [String: NowPlayingSnapshot] = [:]
    private var appleScriptSeededBundleIDs: Set<String> = [], mostRecentNotificationBundleID: String?, onChangeHandler: (@MainActor (NowPlayingSnapshot?) -> Void)?

    let isSupported = true, supportsPlaybackControl = true
    var hasAccessibilityPermission: Bool { accessibilityTrustedProvider() }

    init(
        commandRunner: any CommandRunning = SubprocessCommandRunner(),
        runningBundleIDsProvider: @escaping @MainActor () -> Set<String> = { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) },
        automationPermissionChecker: @escaping @Sendable (String) -> Bool = { SystemMediaNowPlayingProvider.hasExistingAutomationPermission(forBundleID: $0) },
        mediaKeyPoster: @escaping @MainActor (NowPlayingCommand) -> Bool = { SystemMediaNowPlayingProvider.postSystemMediaKey($0) },
        accessibilityTrustedProvider: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() || CGPreflightPostEventAccess() },
        accessibilityPromptHandler: @escaping @MainActor () -> Void = { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt" as CFString: true as CFBoolean] as CFDictionary) },
        settingsURLOpener: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        axBridge: (any AccessibilityMediaPlayerBridging)? = nil
    ) {
        self.commandRunner = commandRunner; self.runningBundleIDsProvider = runningBundleIDsProvider
        self.automationPermissionChecker = automationPermissionChecker; self.mediaKeyPoster = mediaKeyPoster
        self.accessibilityTrustedProvider = accessibilityTrustedProvider; self.accessibilityPromptHandler = accessibilityPromptHandler
        self.settingsURLOpener = settingsURLOpener; self.axBridge = axBridge ?? SystemAccessibilityMediaPlayerBridge()
    }

    func requestPermissionAndOpenSettings(_ kind: NowPlayingPermissionKind) {
        if case .accessibility = kind { accessibilityPromptHandler() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(kind == .accessibility ? "Privacy_Accessibility" : "Privacy_Automation")") { settingsURLOpener(url) }
    }

    func startObservingChanges(onChange: @escaping @MainActor (NowPlayingSnapshot?) -> Void) {
        onChangeHandler = onChange; guard notificationObservers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        for name in ["com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            notificationObservers.append(center.addObserver(forName: NSNotification.Name(name), object: nil, queue: .main) { [weak self] note in
                let parsed = Self.parseDistributedNotification(name: note.name.rawValue, userInfo: note.userInfo)
                Task { @MainActor [weak self] in self?.handleParsedNotification(parsed) }
            })
        }
    }

    func stopObservingChanges() {
        let c = DistributedNotificationCenter.default(); notificationObservers.forEach { c.removeObserver($0) }
        notificationObservers.removeAll(); onChangeHandler = nil
    }

    func fetchNowPlaying() async -> NowPlayingSnapshot? {
        let running = Set(runningBundleIDsProvider().map { $0.lowercased() })
        cachedSnapshotsByBundleID = cachedSnapshotsByBundleID.filter { running.contains($0.key.lowercased()) }
        appleScriptSeededBundleIDs = appleScriptSeededBundleIDs.filter { running.contains($0.lowercased()) }
        if let r = mostRecentNotificationBundleID, !running.contains(r.lowercased()) { mostRecentNotificationBundleID = nil }

        for (appName, bid) in [("Music", Self.appleMusicBundleID), ("Spotify", Self.spotifyBundleID)] {
            guard running.contains(bid.lowercased()), !appleScriptSeededBundleIDs.contains(bid), automationPermissionChecker(bid) else { continue }
            appleScriptSeededBundleIDs.insert(bid)
            if let snap = await queryAppleScriptPlayer(appName: appName, bundleID: bid) {
                cachedSnapshotsByBundleID[bid] = snap; if snap.isPlaying { return snap }
            }
        }
        if let playing = cachedSnapshotsByBundleID.values.first(where: \.isPlaying) { return playing }

        var pausedThird: NowPlayingSnapshot?
        if accessibilityTrustedProvider() {
            for p in Self.orderedThirdPartyPlayers where running.contains(p.bundleID.lowercased()) {
                if let snap = axBridge.inspectPlayer(bundleID: p.bundleID, appDisplayName: p.appName) {
                    if snap.isPlaying { return snap }; pausedThird = pausedThird ?? snap
                }
            }
        }
        return mostRecentNotificationBundleID.flatMap { cachedSnapshotsByBundleID[$0] } ?? pausedThird ?? cachedSnapshotsByBundleID.values.first
    }

    func sendCommand(_ command: NowPlayingCommand, preferredBundleID: String?) async -> NowPlayingCommandResult {
        let running = Set(runningBundleIDsProvider().map { $0.lowercased() })
        let prefLower = preferredBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let scriptTarget: (appName: String, bundleID: String)? = {
            if let prefLower {
                if prefLower == Self.appleMusicBundleID.lowercased(), running.contains(prefLower) { return ("Music", Self.appleMusicBundleID) }
                if prefLower == Self.spotifyBundleID.lowercased(), running.contains(prefLower) { return ("Spotify", Self.spotifyBundleID) }
                return nil
            }
            for c in [mostRecentNotificationBundleID?.lowercased(), Self.appleMusicBundleID.lowercased(), Self.spotifyBundleID.lowercased()].compactMap({ $0 }) where running.contains(c) {
                return c == Self.appleMusicBundleID.lowercased() ? ("Music", Self.appleMusicBundleID) : ("Spotify", Self.spotifyBundleID)
            }
            return nil
        }()

        if let target = scriptTarget {
            appleScriptSeededBundleIDs.remove(target.bundleID)
            let verb = switch command { case .previousTrack: "previous track"; case .togglePlayPause: "playpause"; case .nextTrack: "next track" }
            let script = "tell application \"\(target.appName)\"\n\(verb)\ntry\nreturn player state as text\non error\nreturn \"\"\nend try\nend tell"
            if let out = try? await commandRunner.run(executablePath: Self.osascriptExecutable, arguments: ["-e", script], timeout: Self.appleScriptTimeout) {
                if out.exitCode == 0 {
                    let s = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return .succeeded(optimisticIsPlaying: s.contains("playing") ? true : ((s.contains("paused") || s.contains("stopped")) ? false : nil))
                }
                if out.stderr.contains("-1743") || out.stderr.localizedCaseInsensitiveContains("not authorized") {
                    if accessibilityTrustedProvider(), mediaKeyPoster(command) { return .succeeded(optimisticIsPlaying: nil) }
                    return .permissionRequired(.automation(appName: target.appName), "请在系统设置 -> 自动化中允许控制 \(target.appName)")
                }
            }
        }

        guard accessibilityTrustedProvider() else {
            accessibilityPromptHandler()
            return .permissionRequired(.accessibility, "请开启辅助功能权限以控制播放与读取曲目")
        }
        let axTarget: String? = if let preferredBundleID, let prefLower,
                                   prefLower != Self.appleMusicBundleID.lowercased(),
                                   prefLower != Self.spotifyBundleID.lowercased(),
                                   running.contains(prefLower) {
            preferredBundleID
        } else {
            Self.orderedThirdPartyPlayers.first { running.contains($0.bundleID.lowercased()) }?.bundleID
        }
        if let axTarget, let res = axBridge.performCommand(command, bundleID: axTarget) { return res }
        return mediaKeyPoster(command) ? .succeeded(optimisticIsPlaying: nil) : .unavailable("无法发送系统媒体按键")
    }

    nonisolated static func parseDistributedNotification(name: String, userInfo: [AnyHashable: Any]?) -> (bundleID: String, snapshot: NowPlayingSnapshot?)? {
        let lower = name.lowercased()
        let (bid, appName) = lower.contains("spotify") ? (spotifyBundleID, "Spotify") : ((lower.contains("music") || lower.contains("itunes")) ? (appleMusicBundleID, "Music") : ("", ""))
        guard !bid.isEmpty else { return nil }; guard let userInfo else { return (bid, nil) }
        let state = (userInfo["Player State"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if state == "stopped" { return (bid, nil) }
        guard let title = nonEmptyString(userInfo["Name"] as? String) else { return (bid, nil) }
        let dur = (userInfo["Total Time"] as? NSNumber).flatMap { $0.doubleValue > 0 ? $0.doubleValue / 1000 : nil }
            ?? (userInfo["Duration"] as? NSNumber).flatMap { $0.doubleValue > 0 ? ($0.doubleValue > 36_000 ? $0.doubleValue / 1000 : $0.doubleValue) : nil }
        return (bid, NowPlayingSnapshot(title: title, artist: nonEmptyString(userInfo["Artist"] as? String), album: nonEmptyString(userInfo["Album"] as? String), appDisplayName: appName, bundleID: bid, isPlaying: state != "paused", durationSeconds: dur))
    }

    nonisolated static func parseAppleScriptOutput(_ output: String, bundleID: String, appDisplayName: String) -> NowPlayingSnapshot? {
        let trimmed = output.trimmingCharacters(in: .newlines); guard !trimmed.isEmpty, trimmed.uppercased() != "STOPPED" else { return nil }
        let lines = trimmed.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        guard lines.count >= 2 else { return nil }
        let state = lines[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased(); guard state != "stopped", let title = nonEmptyString(lines[1]) else { return nil }
        let dur = (lines.count > 4 ? Double(lines[4].trimmingCharacters(in: .whitespacesAndNewlines)) : nil).flatMap { ($0.isFinite && $0 > 0) ? ((bundleID == spotifyBundleID && $0 > 1_000) ? $0 / 1000 : $0) : nil }
        let pos = (lines.count > 5 ? Double(lines[5].trimmingCharacters(in: .whitespacesAndNewlines)) : nil).flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        return NowPlayingSnapshot(title: title, artist: lines.count > 2 ? nonEmptyString(lines[2]) : nil, album: lines.count > 3 ? nonEmptyString(lines[3]) : nil, appDisplayName: appDisplayName, bundleID: bundleID, isPlaying: state != "paused", durationSeconds: dur, elapsedSeconds: pos)
    }

    nonisolated static func matchPlaybackMenuTitle(_ rawTitle: String, for command: NowPlayingCommand) -> (matched: Bool, optimisticIsPlaying: Bool?) {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines); guard !trimmed.isEmpty, trimmed.count <= 32 else { return (false, nil) }
        let compact = trimmed.replacingOccurrences(of: "\\s*/\\s*", with: "/", options: .regularExpression).lowercased()
        let blocked = ["列表", "模式", "历史", "队列", "循环", "随机", "播客", "设置", "歌词", "音量", "音效", "playlist", "mode", "history", "queue", "shuffle", "repeat", "settings", "lyrics", "playback"]
        if blocked.contains(where: compact.contains) { return (false, nil) }
        switch command {
        case .togglePlayPause:
            if ["暂停", "pause"].contains(compact) { return (true, false) }
            if ["播放", "继续", "继续播放", "play", "resume"].contains(compact) { return (true, true) }
            return (["播放/暂停", "play/pause"].contains(compact), nil)
        case .previousTrack: return (["上一首", "上一曲", "上一首歌", "previous", "previous track", "previous song", "prev"].contains(compact), nil)
        case .nextTrack: return (["下一首", "下一曲", "下一首歌", "next", "next track", "next song"].contains(compact), nil)
        }
    }

    nonisolated static func parseTrackTitleAndArtist(_ raw: String, appDisplayName: String) -> (title: String, artist: String?)? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines); guard !cleaned.isEmpty, cleaned.count <= 140 else { return nil }
        let generic: Set<String> = ["qq音乐", "qqmusic", "qq music", "网易云音乐", "neteasecloudmusic", "neteasemusic", "酷狗音乐", "酷我音乐", "iina", "vlc", "tidal", "doppler", "vox", "podcasts", "播客", "quicktime player", "正在播放", "未在播放", appDisplayName.lowercased()]
        func isGeneric(_ s: String) -> Bool { let l = s.lowercased(); return generic.contains(l) || generic.contains(l.replacingOccurrences(of: " ", with: "")) }
        if isGeneric(cleaned) { return nil }
        for suffix in [appDisplayName, "QQ音乐", "QQ 音乐", "网易云音乐", "酷狗音乐", "酷我音乐", "IINA", "VLC"] {
            for sep in [" - ", " — ", " – ", " | "] {
                let tail = sep + suffix
                if cleaned.count > tail.count, cleaned.lowercased().hasSuffix(tail.lowercased()) { cleaned = String(cleaned.dropLast(tail.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
            }
        }
        guard !cleaned.isEmpty, !isGeneric(cleaned), cleaned.range(of: #"^\d{1,2}(:\d{2}){1,2}$"#, options: .regularExpression) == nil else { return nil }
        for sep in [" - ", " — ", " – ", " · "] {
            let parts = cleaned.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if parts.count >= 2 { return (parts[0], parts.dropFirst().joined(separator: " · ")) }
        }
        return (cleaned, nil)
    }

    nonisolated static func isPlayerControlChromeText(_ text: String) -> Bool {
        Set(["播放", "暂停", "上一首", "上一曲", "下一首", "下一曲", "静音", "音量", "歌词", "词", "标准", "高品", "无损", "sq", "hq", "vip", "桌面歌词", "喜欢", "收藏", "评论", "下载", "play", "pause", "next", "previous"])
            .contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private func handleParsedNotification(_ parsed: (bundleID: String, snapshot: NowPlayingSnapshot?)?) {
        guard let parsed else { return }
        if let snap = parsed.snapshot {
            cachedSnapshotsByBundleID[parsed.bundleID] = snap; appleScriptSeededBundleIDs.insert(parsed.bundleID)
            mostRecentNotificationBundleID = parsed.bundleID; onChangeHandler?(snap)
        } else {
            cachedSnapshotsByBundleID.removeValue(forKey: parsed.bundleID)
            if mostRecentNotificationBundleID == parsed.bundleID { mostRecentNotificationBundleID = nil }
            onChangeHandler?(cachedSnapshotsByBundleID.values.first(where: \.isPlaying) ?? cachedSnapshotsByBundleID.values.first)
        }
    }

    private func queryAppleScriptPlayer(appName: String, bundleID: String) async -> NowPlayingSnapshot? {
        let script = "tell application \"\(appName)\"\nif player state is stopped then return \"STOPPED\"\nset st to (player state as text)\nset tName to \"\"\nset tArtist to \"\"\nset tAlbum to \"\"\nset tDur to 0\nset tPos to 0\ntry\nset tName to name of current track\nset tArtist to artist of current track\nset tAlbum to album of current track\nset tDur to duration of current track\nset tPos to player position\nend try\nreturn st & linefeed & tName & linefeed & tArtist & linefeed & tAlbum & linefeed & tDur & linefeed & tPos\nend tell"
        guard let out = try? await commandRunner.run(executablePath: Self.osascriptExecutable, arguments: ["-e", script], timeout: Self.appleScriptTimeout), out.exitCode == 0 else { return nil }
        return Self.parseAppleScriptOutput(out.stdout, bundleID: bundleID, appDisplayName: appName)
    }

    nonisolated private static func nonEmptyString(_ raw: String?) -> String? { raw?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }

    nonisolated private static func hasExistingAutomationPermission(forBundleID bundleID: String) -> Bool {
        var desc = AEAddressDesc()
        let status = Data(bundleID.utf8).withUnsafeBytes { buf -> OSErr in
            buf.baseAddress.map { AECreateDesc(DescType(typeApplicationBundleID), $0, buf.count, &desc) } ?? OSErr(paramErr)
        }
        guard status == noErr else { return false }; defer { AEDisposeDesc(&desc) }
        return AEDeterminePermissionToAutomateTarget(&desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), false) == noErr
    }

    nonisolated private static func postSystemMediaKey(_ command: NowPlayingCommand) -> Bool {
        let code: Int32 = switch command { case .togglePlayPause: 16; case .nextTrack: 17; case .previousTrack: 18 }
        func post(_ down: Bool) -> Bool {
            let bits = down ? 0xA00 : 0xB00
            guard let cg = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(bits)), timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, subtype: 8, data1: Int((code << 16) | Int32(bits)), data2: -1)?.cgEvent else { return false }
            cg.post(tap: .cghidEventTap); return true
        }
        return post(true) && post(false)
    }
}

@MainActor
final class NowPlayingMonitor: ObservableObject {
    static let taskID = "plugin.audio-mixer.now-playing"
    @Published private(set) var currentTrack: NowPlayingSnapshot?
    @Published private(set) var isVisible = false
    @Published private(set) var isSuspended = false
    @Published private(set) var isSendingCommand = false
    @Published private(set) var controlFeedbackMessage: String?
    @Published private(set) var hasAccessibilityPermission: Bool
    @Published private(set) var missingPermission: NowPlayingPermissionKind?

    private let provider: any NowPlayingProviding
    private var refreshTask, followUpTask, feedbackClearTask: Task<Void, Never>?

    init(provider: any NowPlayingProviding = UnavailableNowPlayingProvider()) {
        self.provider = provider; self.hasAccessibilityPermission = provider.hasAccessibilityPermission
    }

    var hasTrack: Bool { currentTrack != nil }
    var isProviderSupported: Bool { provider.isSupported }
    var supportsPlaybackControl: Bool { provider.supportsPlaybackControl }

    func displayTrack(fallbackChannel: AppChannelSnapshot?) -> NowPlayingSnapshot? {
        if let currentTrack { return currentTrack }
        guard let fallbackChannel else { return nil }
        return NowPlayingSnapshot(title: fallbackChannel.displayName, artist: "正在播放音频", appDisplayName: fallbackChannel.displayName, bundleID: fallbackChannel.bundleID, isPlaying: true, isAppFallback: true)
    }

    func attach(to scheduler: PluginScheduler, pluginID: String) {
        guard provider.isSupported else { currentTrack = nil; return }
        startPassiveObservation()
        scheduler.registerTask(id: Self.taskID, pluginID: pluginID, interval: 2.5, timeout: 1.5, requiresSelectedTab: false) { [weak self] in
            guard let self, self.isVisible else { return }; await self.refreshNow()
        }
    }

    func detach(from scheduler: PluginScheduler) { clear(); stopPassiveObservation(); scheduler.unregisterTask(id: Self.taskID) }
    func startPassiveObservation() { guard provider.isSupported else { return }; syncPermissionState(); provider.startObservingChanges { [weak self] in self?.applySnapshot($0) } }
    func stopPassiveObservation() { provider.stopObservingChanges() }
    func requestPermission(_ kind: NowPlayingPermissionKind) { provider.requestPermissionAndOpenSettings(kind) }

    func syncPermissionState() {
        let trusted = provider.hasAccessibilityPermission
        if hasAccessibilityPermission != trusted { hasAccessibilityPermission = trusted }
        if trusted, missingPermission == .accessibility { missingPermission = nil; controlFeedbackMessage = nil }
    }

    func setVisibility(isVisible: Bool, isSelectedTab _: Bool) {
        self.isVisible = isVisible; syncPermissionState(); refreshTask?.cancel(); refreshTask = nil
        guard isVisible, provider.isSupported, !isSuspended else { return }
        refreshTask = Task { @MainActor [weak self] in await self?.refreshNow() }
    }

    func setSuspended(_ suspended: Bool) { isSuspended = suspended; if suspended { refreshTask?.cancel(); refreshTask = nil } }

    func refreshNow() async {
        syncPermissionState(); guard provider.isSupported else { currentTrack = nil; return }
        let snap = await provider.fetchNowPlaying(); if !Task.isCancelled { applySnapshot(snap) }
    }

    func sendCommand(_ command: NowPlayingCommand, preferredBundleID: String?) {
        guard provider.supportsPlaybackControl else { return }
        syncPermissionState(); isSendingCommand = true; controlFeedbackMessage = nil; missingPermission = nil
        feedbackClearTask?.cancel(); feedbackClearTask = nil
        let targetBundle = currentTrack?.bundleID ?? preferredBundleID
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.provider.sendCommand(command, preferredBundleID: targetBundle)
            self.isSendingCommand = false; self.syncPermissionState()
            switch result {
            case let .succeeded(opt):
                self.missingPermission = nil
                if let e = self.currentTrack, let next = opt ?? (command == .togglePlayPause ? !e.isPlaying : nil) {
                    self.currentTrack = NowPlayingSnapshot(title: e.title, artist: e.artist, album: e.album, appDisplayName: e.appDisplayName, bundleID: e.bundleID, isPlaying: next, durationSeconds: e.durationSeconds, elapsedSeconds: e.elapsedSeconds, isAppFallback: e.isAppFallback)
                }
                self.followUpTask?.cancel()
                self.followUpTask = Task { @MainActor [weak self] in try? await Task.sleep(for: .milliseconds(350)); if !Task.isCancelled { await self?.refreshNow() } }
            case let .permissionRequired(kind, msg):
                if kind == .accessibility && self.provider.hasAccessibilityPermission { self.missingPermission = nil } else { self.missingPermission = kind; self.controlFeedbackMessage = msg }
            case let .unavailable(msg):
                self.controlFeedbackMessage = msg; self.feedbackClearTask?.cancel()
                self.feedbackClearTask = Task { @MainActor [weak self] in try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { self?.controlFeedbackMessage = nil } }
            }
        }
    }

    func clear() {
        refreshTask?.cancel(); refreshTask = nil; followUpTask?.cancel(); followUpTask = nil; feedbackClearTask?.cancel(); feedbackClearTask = nil
        currentTrack = nil; controlFeedbackMessage = nil; missingPermission = nil; isSendingCommand = false
    }

    private func applySnapshot(_ snapshot: NowPlayingSnapshot?) {
        if let snapshot, !snapshot.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { if currentTrack != snapshot { currentTrack = snapshot } }
        else if currentTrack != nil { currentTrack = nil }
    }
}

struct NowPlayingStripView: View {
    @ObservedObject var monitor: NowPlayingMonitor
    var fallbackChannel: AppChannelSnapshot? = nil, accent: Color = PluginPalette.mint

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let track = monitor.displayTrack(fallbackChannel: fallbackChannel), playing = track?.isPlaying ?? false
        let smoothMotion = AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                leadingArtwork(track: track)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(track?.title ?? "未检测到正在播放音乐").font(.system(size: 11.5, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(track != nil ? 0.95 : 0.55)).lineLimit(1)
                    Text(subtitle(for: track)).font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.48)).lineLimit(1)
                }
                .animation(smoothMotion, value: track?.title)
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    transportBtn("backward.fill", "上一曲", false, playing: false) { monitor.sendCommand(.previousTrack, preferredBundleID: fallbackChannel?.bundleID) }
                    transportBtn(playing ? "pause.fill" : "play.fill", playing ? "暂停" : "播放", true, playing: playing) { monitor.sendCommand(.togglePlayPause, preferredBundleID: fallbackChannel?.bundleID) }
                    transportBtn("forward.fill", "下一曲", false, playing: false) { monitor.sendCommand(.nextTrack, preferredBundleID: fallbackChannel?.bundleID) }
                }
            }
            if let prompt = activePermissionPrompt(for: track) {
                HStack(spacing: 6) {
                    Text(prompt.message).font(.system(size: 8.5, weight: .medium, design: .rounded)).foregroundStyle(PluginPalette.amber).lineLimit(1)
                    Spacer(minLength: 4)
                    Button("去授权") { monitor.requestPermission(prompt.kind) }.buttonStyle(.appleTactile(scale: 0.94))
                        .font(.system(size: 8.5, weight: .bold, design: .rounded)).foregroundStyle(.black.opacity(0.9))
                        .padding(.horizontal, 7).padding(.vertical, 2.5).background(PluginPalette.amber, in: Capsule()).contentShape(Capsule())
                }
                .transition(.opacity)
            } else if let fb = monitor.controlFeedbackMessage {
                Text(fb).font(.system(size: 8.5, weight: .medium, design: .rounded)).foregroundStyle(PluginPalette.amber).lineLimit(1)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7).pluginCard(cornerRadius: 12, fillOpacity: 0.05, strokeOpacity: 0.06)
        .animation(smoothMotion, value: playing)
        .accessibilityElement(children: .contain).accessibilityLabel(track.map { "音乐控制 \($0.title)" } ?? "音乐播放控制")
    }

    private func activePermissionPrompt(for track: NowPlayingSnapshot?) -> (kind: NowPlayingPermissionKind, message: String)? {
        if let kind = monitor.missingPermission { return (kind, monitor.controlFeedbackMessage ?? (kind == .accessibility ? "开启辅助功能以控制播放并显示歌名" : "请允许自动化控制播放器")) }
        guard monitor.supportsPlaybackControl, !monitor.hasAccessibilityPermission, let track, track.isAppFallback,
              track.bundleID?.lowercased() != SystemMediaNowPlayingProvider.appleMusicBundleID.lowercased(),
              track.bundleID?.lowercased() != SystemMediaNowPlayingProvider.spotifyBundleID.lowercased() else { return nil }
        return (.accessibility, "开启辅助功能可显示曲名并控制播放")
    }

    @ViewBuilder
    private func leadingArtwork(track: NowPlayingSnapshot?) -> some View {
        if let fallbackChannel, track?.bundleID == nil || track?.bundleID?.caseInsensitiveCompare(fallbackChannel.bundleID ?? "") == .orderedSame {
            AppIconView(channel: fallbackChannel, size: 30)
        } else if let bid = track?.bundleID, let icon = AppIconCache.shared.icon(for: bid) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accent.opacity(track != nil ? 0.16 : 0.08))
                Image(systemName: (track?.isPlaying ?? false) ? "music.note" : "music.note.list").font(.system(size: 13, weight: .semibold)).foregroundStyle(track != nil ? accent : .white.opacity(0.42))
            }.frame(width: 30, height: 30)
        }
    }

    private func transportBtn(_ symbol: String, _ label: String, _ primary: Bool, playing: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: primary ? 11 : 10, weight: .bold))
                .contentTransition(.symbolEffect(.replace.downUp.byLayer))
                .foregroundStyle(primary ? accent : .white.opacity(0.76))
                .frame(width: primary ? 28 : 24, height: primary ? 28 : 24)
                .background(primary ? accent.opacity(playing ? 0.24 : 0.16) : Color.white.opacity(0.06), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.appleTactile(scale: 0.88))
        .help(label)
        .accessibilityLabel(label)
    }

    private func subtitle(for track: NowPlayingSnapshot?) -> String {
        guard let track else { return "点击播放控制当前媒体" }
        let parts = [track.artist, track.album].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        return (track.appDisplayName?.isEmpty == false ? track.appDisplayName! : nil) ?? (track.isPlaying ? "正在播放" : "已暂停")
    }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
