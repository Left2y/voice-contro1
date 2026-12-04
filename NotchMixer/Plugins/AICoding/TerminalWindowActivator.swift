import AppKit
import Foundation

enum TerminalAppTarget: String, CaseIterable, Sendable {
    case terminal, iTerm2, ghostty, warp, cursor, vsCode, t3Code, antigravity, codexApp

    var displayName: String {
        switch self {
        case .terminal: "Terminal"
        case .iTerm2: "iTerm2"
        case .ghostty: "Ghostty"
        case .warp: "Warp"
        case .cursor: "Cursor"
        case .vsCode: "VS Code"
        case .t3Code: "T3 Code"
        case .antigravity: "Antigravity"
        case .codexApp: "Codex"
        }
    }

    var primaryBundleID: String { bundleIdentifiers[0] }

    var bundleIdentifiers: [String] {
        switch self {
        case .terminal: ["com.apple.Terminal"]
        case .iTerm2: ["com.googlecode.iterm2"]
        case .ghostty: ["com.mitchellh.ghostty"]
        case .warp: ["dev.warp.Warp-Stable", "dev.warp.Warp"]
        case .cursor: ["com.todesktop.230313mzl4w4u92"]
        case .vsCode: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"]
        case .t3Code: ["com.t3tools.t3code", "com.t3.code", "com.t3code.app", "dev.t3.code", "com.ping.t3code"]
        case .antigravity: ["com.google.antigravity", "com.codeium.antigravity"]
        case .codexApp: ["com.openai.codex"]
        }
    }

    func matches(runningApp: RunningTerminalApp) -> Bool {
        if let bid = runningApp.bundleIdentifier?.lowercased() {
            if bundleIdentifiers.contains(where: { $0.lowercased() == bid }) { return true }
            if self == .t3Code && bid.contains("t3") && bid.contains("code") { return true }
            if self == .antigravity && bid.contains("antigravity") { return true }
        }
        if let name = runningApp.localizedName?.lowercased() {
            if self == .t3Code && (name == "t3 code" || (name.contains("t3") && name.contains("code"))) { return true }
            if self == .antigravity && name.contains("antigravity") { return true }
            if self == .codexApp && name == "codex" { return true }
        }
        return false
    }

    static func target(forBundleIdentifier bundleID: String) -> TerminalAppTarget? {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allCases.first {
            $0.bundleIdentifiers.contains(where: { $0.lowercased() == lower })
                || ($0 == .t3Code && lower.contains("t3") && lower.contains("code"))
                || ($0 == .antigravity && lower.contains("antigravity"))
        }
    }
}

struct RunningTerminalApp: Equatable, Sendable {
    let bundleIdentifier: String?
    let localizedName: String?
    let processIdentifier: pid_t
    let bundleURL: URL?
}

enum TerminalActivationResult: Equatable, Sendable {
    case activated(bundleID: String, appName: String)
    case openedProject(bundleID: String, appName: String)
    case notRunning
    case failed(String)
}

@MainActor
protocol WorkspaceApplicationActivating: AnyObject {
    func runningApplications() -> [RunningTerminalApp]
    func activateApplication(processIdentifier: pid_t) -> Bool
    func applicationURL(forBundleIdentifier bundleID: String) -> URL?
    func open(projectURL: URL, withApplicationAt appURL: URL) -> Bool
}

@MainActor
final class NSWorkspaceApplicationAdapter: WorkspaceApplicationActivating {
    func runningApplications() -> [RunningTerminalApp] {
        NSWorkspace.shared.runningApplications.map {
            RunningTerminalApp(bundleIdentifier: $0.bundleIdentifier, localizedName: $0.localizedName, processIdentifier: $0.processIdentifier, bundleURL: $0.bundleURL)
        }
    }

    func activateApplication(processIdentifier: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: processIdentifier) else { return false }
        if app.isHidden { app.unhide() }
        return app.activate(options: [.activateAllWindows])
    }

    func applicationURL(forBundleIdentifier bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    func open(projectURL: URL, withApplicationAt appURL: URL) -> Bool {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([projectURL], withApplicationAt: appURL, configuration: config, completionHandler: nil)
        return true
    }
}

@MainActor
final class TerminalWindowActivator {
    private let workspace: any WorkspaceApplicationActivating
    init(workspace: any WorkspaceApplicationActivating = NSWorkspaceApplicationAdapter()) { self.workspace = workspace }

    @discardableResult
    func activate(session: AISessionSummary) -> TerminalActivationResult {
        let running = workspace.runningApplications()

        if let reqID = session.terminalBundleID, !reqID.isEmpty {
            if let match = running.first(where: { $0.bundleIdentifier?.caseInsensitiveCompare(reqID) == .orderedSame }) {
                return performActivate(app: match, fallbackBundleID: reqID)
            }
            if let target = TerminalAppTarget.target(forBundleIdentifier: reqID),
               let match = running.first(where: { target.matches(runningApp: $0) }) {
                return performActivate(app: match, fallbackBundleID: target.primaryBundleID)
            }
        }

        let providerTarget: TerminalAppTarget? = switch session.provider {
        case .cursor: .cursor
        case .antigravity where session.terminalBundleID == nil: .antigravity
        case .codex where session.terminalBundleID == nil: .codexApp
        default: nil
        }
        if let providerTarget, let match = running.first(where: { providerTarget.matches(runningApp: $0) }) {
            return performActivate(app: match, fallbackBundleID: providerTarget.primaryBundleID)
        }

        let priority: [TerminalAppTarget] = [.t3Code, .antigravity, .codexApp, .ghostty, .iTerm2, .warp, .cursor, .vsCode, .terminal]
        for target in priority {
            if let match = running.first(where: { target.matches(runningApp: $0) }) {
                return performActivate(app: match, fallbackBundleID: target.primaryBundleID)
            }
        }

        if let projectPath = session.projectPath, !projectPath.isEmpty {
            let projectURL = URL(fileURLWithPath: projectPath)
            var candidates: [String] = []
            if let explicit = session.terminalBundleID, !explicit.isEmpty { candidates.append(explicit) }
            if let providerDefault: TerminalAppTarget = switch session.provider {
            case .cursor: .cursor; case .antigravity: .antigravity; case .codex: .codexApp; default: nil
            } { candidates.append(providerDefault.primaryBundleID) }

            for bid in candidates {
                if let appURL = workspace.applicationURL(forBundleIdentifier: bid),
                   workspace.open(projectURL: projectURL, withApplicationAt: appURL) {
                    let name = TerminalAppTarget.target(forBundleIdentifier: bid)?.displayName
                        ?? appURL.deletingPathExtension().lastPathComponent
                    return .openedProject(bundleID: bid, appName: name)
                }
            }
        }
        return .notRunning
    }

    @discardableResult
    func activate(target: TerminalAppTarget) -> TerminalActivationResult {
        guard let running = workspace.runningApplications().first(where: { target.matches(runningApp: $0) }) else { return .notRunning }
        return performActivate(app: running, fallbackBundleID: target.primaryBundleID)
    }

    private func performActivate(app: RunningTerminalApp, fallbackBundleID: String) -> TerminalActivationResult {
        let bundleID = app.bundleIdentifier ?? fallbackBundleID
        let name = app.localizedName ?? TerminalAppTarget.target(forBundleIdentifier: bundleID)?.displayName ?? bundleID
        return workspace.activateApplication(processIdentifier: app.processIdentifier)
            ? .activated(bundleID: bundleID, appName: name)
            : .failed("无法激活 \(name)")
    }
}
