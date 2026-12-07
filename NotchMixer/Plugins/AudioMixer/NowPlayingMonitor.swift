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
    func checkAccessibilityPermission() async -> Bool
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
    func checkAccessibilityPermission() async -> Bool { hasAccessibilityPermission }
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
    struct BottomBarTextNode: Equatable, Sendable {
        let role: String
        let frame: CGRect
        let candidates: [String]
    }

    nonisolated private static let maxVisits = 400, maxDepth = 12, maxMenuItems = 150, ipcTimeoutSeconds: Float = 0.05
    nonisolated private static let maxBottomBarWallClockSeconds: TimeInterval = 0.18
    nonisolated private static let supportedBottomBarRoles: Set<String> = [
        kAXStaticTextRole as String,
        kAXButtonRole as String,
        "AXLink",
        kAXTextFieldRole as String
    ]

    func inspectPlayer(bundleID: String, appDisplayName: String) -> NowPlayingSnapshot? {
        Self.inspectPlayerOffMainActor(bundleID: bundleID, appDisplayName: appDisplayName)
    }

    nonisolated static func dockTopY(for windowFrame: CGRect) -> CGFloat {
        if windowFrame.height < 140 {
            return windowFrame.minY
        }
        let dockHeight = min(max(windowFrame.height * 0.16, 86), 124)
        return windowFrame.maxY - dockHeight
    }

    nonisolated static func selectTrackFromBottomBarNodes(
        _ nodes: [BottomBarTextNode],
        windowFrame: CGRect,
        appDisplayName: String
    ) -> (title: String, artist: String?)? {
        let dockTop = dockTopY(for: windowFrame)
        let dockMidY = (dockTop + windowFrame.maxY) / 2
        let combinedMaxX = windowFrame.minX + windowFrame.width * 0.62
        let singleMaxX = windowFrame.minX + windowFrame.width * 0.54
        let supportedRoles = Self.supportedBottomBarRoles

        let dockNodes = nodes.filter { node in
            supportedRoles.contains(node.role)
                && node.frame.height > 0
                && node.frame.height <= 72
                && node.frame.midY >= dockTop
        }

        var combinedMatches: [(minX: CGFloat, yDistance: CGFloat, track: (title: String, artist: String?))] = []
        for node in dockNodes where node.frame.midX <= combinedMaxX {
            for rawCandidate in node.candidates {
                let candidate = rawCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty, !SystemMediaNowPlayingProvider.isPlayerControlChromeText(candidate) else { continue }
                if let parsed = SystemMediaNowPlayingProvider.parseTrackTitleAndArtist(candidate, appDisplayName: appDisplayName),
                   parsed.artist != nil {
                    combinedMatches.append((node.frame.minX, abs(node.frame.midY - dockMidY), parsed))
                }
            }
        }
        if let bestCombined = combinedMatches.min(by: { lhs, rhs in
            if abs(lhs.minX - rhs.minX) > 4 { return lhs.minX < rhs.minX }
            return lhs.yDistance < rhs.yDistance
        }) {
            return bestCombined.track
        }

        let orderedLeftNodes = dockNodes
            .filter { $0.frame.midX <= singleMaxX }
            .sorted { lhs, rhs in
                if abs(lhs.frame.minY - rhs.frame.minY) > 4 { return lhs.frame.minY < rhs.frame.minY }
                return lhs.frame.minX < rhs.frame.minX
            }

        var titleText: String?
        var artistText: String?
        for node in orderedLeftNodes {
            for rawCandidate in node.candidates {
                let candidate = rawCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty else { continue }
                if titleText == nil {
                    guard !SystemMediaNowPlayingProvider.isPlayerControlChromeText(candidate),
                          let parsed = SystemMediaNowPlayingProvider.parseTrackTitleAndArtist(candidate, appDisplayName: appDisplayName),
                          !SystemMediaNowPlayingProvider.isPlayerControlChromeText(parsed.title) else { continue }
                    titleText = parsed.title
                    if let parsedArtist = parsed.artist {
                        artistText = parsedArtist
                        return (parsed.title, parsedArtist)
                    }
                    break
                } else {
                    let stripped = stripLeadingArtistSeparator(candidate)
                    guard !stripped.isEmpty,
                          stripped != titleText,
                          !SystemMediaNowPlayingProvider.isPlayerControlChromeText(stripped),
                          let parsed = SystemMediaNowPlayingProvider.parseTrackTitleAndArtist(stripped, appDisplayName: appDisplayName),
                          parsed.title != titleText,
                          !SystemMediaNowPlayingProvider.isPlayerControlChromeText(parsed.title) else { continue }
                    artistText = parsed.artist.map { "\(parsed.title) · \($0)" } ?? parsed.title
                    return (titleText!, artistText)
                }
            }
        }
        return titleText.map { ($0, artistText) }
    }

    nonisolated private static func stripLeadingArtistSeparator(_ text: String) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["- ", "– ", "— ", "· ", "-"] {
            if cleaned.hasPrefix(prefix) {
                cleaned = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return cleaned
    }

    nonisolated static func inspectPlayerOffMainActor(bundleID: String, appDisplayName: String) -> NowPlayingSnapshot? {
        guard AXIsProcessTrusted(), let appEl = applicationElement(forBundleID: bundleID) else { return nil }
        let inferredPlaying = findTransportMenuItem(in: appEl, for: .togglePlayPause)?.optimisticIsPlaying.map { !$0 }
        let windows = candidateWindows(in: appEl)
        var fallbackWindowTitle: (title: String, artist: String?)?
        for win in windows {
            if let raw = copyStr(win, kAXTitleAttribute as String),
               let parsed = SystemMediaNowPlayingProvider.parseTrackTitleAndArtist(raw, appDisplayName: appDisplayName) {
                if parsed.artist != nil {
                    return NowPlayingSnapshot(title: parsed.title, artist: parsed.artist, appDisplayName: appDisplayName, bundleID: bundleID, isPlaying: inferredPlaying ?? true)
                }
                if fallbackWindowTitle == nil {
                    fallbackWindowTitle = parsed
                }
            }
        }
        for win in orderedInspectableWindows(from: windows) {
            if let ext = extractTrackFromBottomBar(in: win, appElement: appEl, appDisplayName: appDisplayName) {
                return NowPlayingSnapshot(title: ext.title, artist: ext.artist, appDisplayName: appDisplayName, bundleID: bundleID, isPlaying: inferredPlaying ?? true)
            }
        }
        if let fallbackWindowTitle {
            return NowPlayingSnapshot(title: fallbackWindowTitle.title, artist: fallbackWindowTitle.artist, appDisplayName: appDisplayName, bundleID: bundleID, isPlaying: inferredPlaying ?? true)
        }
        if inferredPlaying == true {
            return NowPlayingSnapshot(title: appDisplayName, artist: "正在播放", appDisplayName: appDisplayName, bundleID: bundleID, isPlaying: true, isAppFallback: true)
        }
        return nil
    }

    func performCommand(_ command: NowPlayingCommand, bundleID: String) -> NowPlayingCommandResult? {
        guard AXIsProcessTrusted(), let appEl = Self.applicationElement(forBundleID: bundleID),
              let match = Self.findTransportMenuItem(in: appEl, for: command),
              AXUIElementPerformAction(match.element, kAXPressAction as CFString) == .success else { return nil }
        return .succeeded(optimisticIsPlaying: match.optimisticIsPlaying)
    }

    nonisolated private static func applicationElement(forBundleID bundleID: String) -> AXUIElement? {
        let lower = bundleID.lowercased()
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first(where: { !$0.isTerminated })
            ?? NSWorkspace.shared.runningApplications.first(where: { !$0.isTerminated && $0.bundleIdentifier?.lowercased() == lower })
        guard let app else { return nil }
        let el = AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(el, Self.ipcTimeoutSeconds); return el
    }

    nonisolated private static func findTransportMenuItem(in appEl: AXUIElement, for command: NowPlayingCommand) -> (element: AXUIElement, optimisticIsPlaying: Bool?)? {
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

    nonisolated private static func searchMenu(_ container: AXUIElement, depth: Int, visited: inout Int, command: NowPlayingCommand) -> (element: AXUIElement, optimisticIsPlaying: Bool?)? {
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

    nonisolated private static func candidateWindows(in appEl: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = [], seen = Set<CFHashCode>()
        func add(_ el: AXUIElement) { if seen.insert(CFHash(el)).inserted { result.append(el) } }
        if let m = copyAttr(appEl, kAXMainWindowAttribute as String).flatMap(asAXElement) { add(m) }
        if let f = copyAttr(appEl, kAXFocusedWindowAttribute as String).flatMap(asAXElement) { add(f) }
        if let list = copyAttr(appEl, kAXWindowsAttribute as String) as? [AnyObject] { for case let raw in list { if let w = asAXElement(raw) { add(w) } } }
        return result
    }

    nonisolated private static func orderedInspectableWindows(from windows: [AXUIElement]) -> [AXUIElement] {
        let ranked = windows.compactMap { w -> (AXUIElement, CGFloat)? in
            guard (copyAttr(w, kAXMinimizedAttribute as String) as? NSNumber)?.boolValue != true,
                  let f = copyFrame(w), f.width >= 200, f.height >= 48 else { return nil }
            return (w, f.width * f.height)
        }.sorted { $0.1 > $1.1 }.map(\.0)
        return ranked.isEmpty ? windows : ranked
    }

    nonisolated private static func extractTrackFromBottomBar(
        in window: AXUIElement,
        appElement: AXUIElement,
        appDisplayName: String
    ) -> (title: String, artist: String?)? {
        guard let wf = copyFrame(window), wf.height >= 48 else { return nil }
        let dockTop = dockTopY(for: wf)
        let dockHeight = max(wf.maxY - dockTop, 1)
        let deadline = ProcessInfo.processInfo.systemUptime + Self.maxBottomBarWallClockSeconds

        let probeXs = [
            wf.minX + min(wf.width * 0.16, 150),
            wf.minX + min(wf.width * 0.28, 260)
        ]
        let probeYs = [
            wf.maxY - min(dockHeight * 0.58, 52),
            wf.maxY - min(dockHeight * 0.32, 28)
        ]

        var hitNodes: [BottomBarTextNode] = []
        var visitedContainers = Set<CFHashCode>()
        for x in probeXs {
            for y in probeYs {
                guard ProcessInfo.processInfo.systemUptime < deadline else { break }
                var hitElement: AXUIElement?
                guard AXUIElementCopyElementAtPosition(appElement, Float(x), Float(y), &hitElement) == .success,
                      let hitElement else { continue }
                let container = compactDockContainer(startingAt: hitElement, dockTop: dockTop)
                let containerHash = CFHash(container)
                guard visitedContainers.insert(containerHash).inserted else { continue }
                hitNodes.append(contentsOf: collectBottomBarNodes(under: container, dockTop: dockTop, maxNodes: 64, deadline: deadline))
            }
        }
        if let immediateMatch = selectTrackFromBottomBarNodes(hitNodes, windowFrame: wf, appDisplayName: appDisplayName),
           immediateMatch.artist != nil {
            return immediateMatch
        }

        let scrollRoles: Set<String> = ["AXScrollArea", "AXTable", "AXOutline", "AXList"]
        var priorityQueue: [(AXUIElement, Int)] = [(window, 0)]
        var deferredScrollQueue: [(AXUIElement, Int)] = []
        var walkedNodes: [BottomBarTextNode] = []
        var visitedElements = Set<CFHashCode>()
        var visitCount = 0

        func processElement(_ el: AXUIElement, _ depth: Int) {
            visitCount += 1
            let elHash = CFHash(el)
            guard visitedElements.insert(elHash).inserted else { return }
            let role = copyStr(el, kAXRoleAttribute as String) ?? ""
            let frame = copyFrame(el)

            if depth > 0, let frame, frame.height > 0, frame.maxY < dockTop { return }
            if let frame, frame.height > 0, frame.maxY >= dockTop,
               let node = makeBottomBarNode(from: el, role: role, frame: frame) {
                walkedNodes.append(node)
            }

            guard depth < Self.maxDepth else { return }
            let children = copyChildren(el)
            var compactChildren: [(AXUIElement, Int)] = []
            var regularChildren: [(el: AXUIElement, minY: CGFloat)] = []
            for child in children {
                let cFrame = copyFrame(child)
                if let cFrame, cFrame.height > 0, cFrame.maxY < dockTop { continue }
                let cRole = copyStr(child, kAXRoleAttribute as String) ?? ""
                if let cFrame, cFrame.height > 0, cFrame.height <= 150, cFrame.minY >= dockTop - 16 {
                    compactChildren.append((child, depth + 1))
                } else if scrollRoles.contains(cRole), (cFrame?.height ?? 200) > 150 {
                    deferredScrollQueue.append((child, depth + 1))
                } else {
                    regularChildren.append((child, cFrame?.minY ?? -CGFloat.greatestFiniteMagnitude))
                }
            }
            if !regularChildren.isEmpty {
                regularChildren.sort { $0.minY > $1.minY }
                for item in regularChildren {
                    priorityQueue.append((item.el, depth + 1))
                }
            }
            if !compactChildren.isEmpty {
                priorityQueue.insert(contentsOf: compactChildren, at: 0)
            }
        }

        while !priorityQueue.isEmpty, visitCount < Self.maxVisits, ProcessInfo.processInfo.systemUptime < deadline {
            let (el, depth) = priorityQueue.removeFirst()
            processElement(el, depth)
        }

        let priorityCombined = selectTrackFromBottomBarNodes(hitNodes + walkedNodes, windowFrame: wf, appDisplayName: appDisplayName)
        if priorityCombined != nil {
            return priorityCombined
        }

        while !deferredScrollQueue.isEmpty, visitCount < Self.maxVisits, ProcessInfo.processInfo.systemUptime < deadline {
            let (el, depth) = deferredScrollQueue.removeFirst()
            processElement(el, depth)
        }

        return selectTrackFromBottomBarNodes(hitNodes + walkedNodes, windowFrame: wf, appDisplayName: appDisplayName)
    }

    nonisolated private static func compactDockContainer(startingAt element: AXUIElement, dockTop: CGFloat) -> AXUIElement {
        var current = element
        for _ in 0..<3 {
            guard let parent = copyAttr(current, kAXParentAttribute as String).flatMap(asAXElement),
                  let frame = copyFrame(parent),
                  frame.height > 0,
                  frame.height <= 140,
                  frame.midY >= dockTop else { break }
            current = parent
        }
        return current
    }

    nonisolated private static func collectBottomBarNodes(
        under root: AXUIElement,
        dockTop: CGFloat,
        maxNodes: Int,
        deadline: TimeInterval
    ) -> [BottomBarTextNode] {
        var results: [BottomBarTextNode] = []
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visits = 0
        while !queue.isEmpty, visits < maxNodes, ProcessInfo.processInfo.systemUptime < deadline {
            let (el, depth) = queue.removeFirst()
            visits += 1
            let role = copyStr(el, kAXRoleAttribute as String) ?? ""
            if let frame = copyFrame(el), frame.height > 0 {
                if depth > 0, frame.maxY < dockTop { continue }
                if frame.maxY >= dockTop, let node = makeBottomBarNode(from: el, role: role, frame: frame) {
                    results.append(node)
                }
            }
            if depth < 5 {
                for child in copyChildren(el) {
                    if visits + queue.count >= maxNodes { break }
                    queue.append((child, depth + 1))
                }
            }
        }
        return results
    }

    nonisolated private static func makeBottomBarNode(from element: AXUIElement, role: String, frame: CGRect) -> BottomBarTextNode? {
        let supportedRoles = Self.supportedBottomBarRoles
        guard supportedRoles.contains(role) else { return nil }
        let candidates = [
            copyStr(element, kAXValueAttribute as String),
            copyStr(element, kAXTitleAttribute as String),
            copyStr(element, kAXDescriptionAttribute as String),
            copyStr(element, kAXHelpAttribute as String)
        ].compactMap { $0 }
        guard !candidates.isEmpty else { return nil }
        return BottomBarTextNode(role: role, frame: frame, candidates: candidates)
    }

    nonisolated private static func copyAttr(_ el: AXUIElement, _ attr: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? v : nil }
    nonisolated private static func asAXElement(_ ref: CFTypeRef) -> AXUIElement? { CFGetTypeID(ref) == AXUIElementGetTypeID() ? unsafeDowncast(ref, to: AXUIElement.self) : nil }
    nonisolated private static func asAXValue(_ ref: CFTypeRef) -> AXValue? { CFGetTypeID(ref) == AXValueGetTypeID() ? unsafeDowncast(ref, to: AXValue.self) : nil }
    nonisolated private static func copyStr(_ el: AXUIElement, _ attr: String) -> String? { (copyAttr(el, attr) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
    nonisolated private static func copyChildren(_ el: AXUIElement) -> [AXUIElement] { (copyAttr(el, kAXChildrenAttribute as String) as? [AnyObject])?.compactMap(asAXElement) ?? [] }
    nonisolated private static func copyFrame(_ el: AXUIElement) -> CGRect? {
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

    func checkAccessibilityPermission() async -> Bool {
        let checker = accessibilityTrustedProvider
        return await Task.detached(priority: .utility) { checker() }.value
    }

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

        let applePlayers: [(String, String)] = [("Music", Self.appleMusicBundleID), ("Spotify", Self.spotifyBundleID)].filter { _, bid in
            running.contains(bid.lowercased()) && !appleScriptSeededBundleIDs.contains(bid)
        }
        let automationChecker = self.automationPermissionChecker
        for (appName, bid) in applePlayers {
            let authorized = await Task.detached(priority: .utility) { automationChecker(bid) }.value
            guard !Task.isCancelled, authorized else { continue }
            appleScriptSeededBundleIDs.insert(bid)
            if let snap = await queryAppleScriptPlayer(appName: appName, bundleID: bid) {
                cachedSnapshotsByBundleID[bid] = snap; if snap.isPlaying { return snap }
            }
        }
        if let playing = cachedSnapshotsByBundleID.values.first(where: \.isPlaying) { return playing }

        var pausedThird: NowPlayingSnapshot?
        let trusted = await checkAccessibilityPermission()
        guard !Task.isCancelled else { return nil }
        if trusted {
            let thirdPartyCandidates = Self.orderedThirdPartyPlayers.filter { running.contains($0.bundleID.lowercased()) }
            if axBridge is SystemAccessibilityMediaPlayerBridge {
                let inspected = await Task.detached(priority: .utility) { () -> (playing: NowPlayingSnapshot?, paused: NowPlayingSnapshot?) in
                    var firstPaused: NowPlayingSnapshot?
                    for p in thirdPartyCandidates {
                        if Task.isCancelled { break }
                        if let snap = SystemAccessibilityMediaPlayerBridge.inspectPlayerOffMainActor(bundleID: p.bundleID, appDisplayName: p.appName) {
                            if snap.isPlaying { return (snap, firstPaused) }
                            firstPaused = firstPaused ?? snap
                        }
                    }
                    return (nil, firstPaused)
                }.value
                if let playing = inspected.playing { return playing }
                pausedThird = inspected.paused
            } else {
                for p in thirdPartyCandidates {
                    if let snap = axBridge.inspectPlayer(bundleID: p.bundleID, appDisplayName: p.appName) {
                        if snap.isPlaying { return snap }; pausedThird = pausedThird ?? snap
                    }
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
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 140 else { return nil }
        let generic: Set<String> = [
            "qq音乐", "qqmusic", "qq music", "网易云音乐", "neteasecloudmusic", "neteasemusic",
            "酷狗音乐", "酷我音乐", "iina", "vlc", "tidal", "doppler", "vox",
            "podcasts", "播客", "quicktime player", "正在播放", "未在播放", appDisplayName.lowercased()
        ]
        func isGeneric(_ s: String) -> Bool {
            let l = s.lowercased()
            return generic.contains(l) || generic.contains(l.replacingOccurrences(of: " ", with: ""))
        }
        if isGeneric(cleaned) || isPlayerControlChromeText(cleaned) { return nil }
        for suffix in [appDisplayName, "QQ音乐", "QQ 音乐", "网易云音乐", "酷狗音乐", "酷我音乐", "IINA", "VLC"] {
            for sep in [" - ", " — ", " – ", " | "] {
                let tail = sep + suffix
                if cleaned.count > tail.count, cleaned.lowercased().hasSuffix(tail.lowercased()) {
                    cleaned = String(cleaned.dropLast(tail.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        guard !cleaned.isEmpty, !isGeneric(cleaned), !isPlayerControlChromeText(cleaned) else { return nil }
        for sep in [" - ", " — ", " – ", " · "] {
            let parts = cleaned.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if parts.count >= 2, !isPlayerControlChromeText(parts[0]) {
                return (parts[0], parts.dropFirst().joined(separator: " · "))
            }
        }
        if cleaned.range(of: #"\p{Han}"#, options: .regularExpression) != nil, cleaned.contains("-") {
            let compactParts = cleaned.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            if compactParts.count == 2,
               !compactParts[0].isEmpty,
               !compactParts[1].isEmpty,
               !isPlayerControlChromeText(compactParts[0]),
               !isPlayerControlChromeText(compactParts[1]) {
                return (compactParts[0], compactParts[1])
            }
        }
        return (cleaned, nil)
    }

    nonisolated static func isPlayerControlChromeText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if trimmed.range(of: #"^-?\d{1,2}(:\d{2}){1,2}(\s*/\s*-?\d{1,2}(:\d{2}){1,2})?$"#, options: .regularExpression) != nil {
            return true
        }
        if trimmed.range(of: #"^\d+(\.\d+)?[kKwWmM万亿]?\+?$"#, options: .regularExpression) != nil {
            return true
        }
        let chromeSet: Set<String> = [
            "播放", "暂停", "上一首", "上一曲", "下一首", "下一曲", "静音", "音量", "歌词", "词",
            "标准", "高品", "无损", "sq", "hq", "vip", "svip", "hr", "hi-res", "dolby", "atmos", "mv",
            "母带", "臻品", "臻品母带", "臻品全景声", "杜比", "全景声", "超品", "极高", "倍速",
            "桌面歌词", "喜欢", "我喜欢", "取消喜欢", "收藏", "评论", "下载",
            "音效", "音效开", "音效关", "播放列表", "播放队列", "队列", "更多", "分享",
            "单曲循环", "列表循环", "随机播放", "顺序播放", "心动模式", "私人漫游",
            "play", "pause", "next", "previous"
        ]
        return chromeSet.contains(trimmed.lowercased())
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
    private let transitionSettleDelay: Duration
    private var refreshTask, followUpTask, feedbackClearTask: Task<Void, Never>?
    private var needsRefreshOnResume = false

    init(provider: any NowPlayingProviding = UnavailableNowPlayingProvider(), transitionSettleDelay: Duration = .zero) {
        self.provider = provider
        self.transitionSettleDelay = transitionSettleDelay
        self.hasAccessibilityPermission = provider.hasAccessibilityPermission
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
        applyAccessibilityPermission(provider.hasAccessibilityPermission)
    }

    private func applyAccessibilityPermission(_ trusted: Bool) {
        if hasAccessibilityPermission != trusted { hasAccessibilityPermission = trusted }
        if trusted, missingPermission == .accessibility { missingPermission = nil; controlFeedbackMessage = nil }
    }

    func setVisibility(isVisible: Bool, isSelectedTab: Bool) {
        self.isVisible = isVisible; refreshTask?.cancel(); refreshTask = nil
        guard isVisible, provider.isSupported else {
            needsRefreshOnResume = false
            return
        }
        if isSuspended {
            needsRefreshOnResume = true
            return
        }
        needsRefreshOnResume = false
        let settleDelay: Duration = isSelectedTab ? transitionSettleDelay : .zero
        refreshTask = Task { @MainActor [weak self] in
            if settleDelay > .zero { try? await Task.sleep(for: settleDelay) }
            guard !Task.isCancelled, let self, self.isVisible, !self.isSuspended else { return }
            await self.refreshNow()
        }
    }

    func setSuspended(_ suspended: Bool) {
        isSuspended = suspended
        if suspended {
            refreshTask?.cancel(); refreshTask = nil
            if isVisible { needsRefreshOnResume = true }
        } else if isVisible, needsRefreshOnResume, provider.isSupported {
            needsRefreshOnResume = false
            refreshTask = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self, self.isVisible, !self.isSuspended else { return }
                await self.refreshNow()
            }
        }
    }

    func refreshNow() async {
        guard provider.isSupported else { currentTrack = nil; return }
        let trusted = await provider.checkAccessibilityPermission()
        guard !Task.isCancelled else { return }
        applyAccessibilityPermission(trusted)
        let snap = await provider.fetchNowPlaying()
        if !Task.isCancelled { applySnapshot(snap) }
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
            PluginAppIconView(bundleID: fallbackChannel.bundleID, fallbackTitle: fallbackChannel.displayName, size: 30)
        } else if let bid = track?.bundleID {
            PluginAppIconView(
                bundleID: bid,
                fallbackTitle: track?.appDisplayName ?? track?.title ?? "",
                size: 30,
                cornerRadius: 7,
                useMusicSymbolFallback: true,
                accent: accent
            )
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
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
