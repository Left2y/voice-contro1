import AppKit
import Darwin
import Foundation
import os

struct CommandOutput: Equatable, Sendable { let exitCode: Int32; let stdout, stderr: String }

enum CommandExecutionError: LocalizedError, Equatable, Sendable {
    case executableNotFound(String), nonZeroExit(code: Int32, stderr: String), timedOut(seconds: TimeInterval), launchFailed(String)
    var errorDescription: String? {
        switch self {
        case let .executableNotFound(p): return "未找到系统工具：\(p)"
        case let .nonZeroExit(code, err): let d = err.trimmingCharacters(in: .whitespacesAndNewlines); return d.isEmpty ? "命令执行失败（退出码 \(code)）" : "命令执行失败（\(code)）：\(d)"
        case let .timedOut(sec): return "执行超时（超过 \(Int(sec.rounded())) 秒）"
        case let .launchFailed(r): return "无法启动命令：\(r)"
        }
    }
}

protocol CommandRunning: Sendable { func run(executablePath: String, arguments: [String], timeout: TimeInterval) async throws -> CommandOutput }

/// Timeout- and cancellation-safe subprocess runner.
final class SubprocessCommandRunner: CommandRunning, @unchecked Sendable {
    private static let maxCapturedBytes = 4 * 1024 * 1024
    private struct RunState: @unchecked Sendable {
        var process: Process?; var timeoutTask: Task<Void, Never>?; var continuation: CheckedContinuation<CommandOutput, any Error>?
        var cancelled = false, resumed = false, exited = false, stdoutEOF = false, stderrEOF = false, exitCode: Int32 = -1
        var stdout = Data(), stderr = Data()
    }

    func run(executablePath: String, arguments: [String], timeout: TimeInterval) async throws -> CommandOutput {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else { throw CommandExecutionError.executableNotFound(executablePath) }
        let clampedTimeout = max(timeout, 0.01), state = OSAllocatedUnfairLock(initialState: RunState()), process = Process()
        let stdoutPipe = Pipe(), stderrPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executablePath); process.arguments = arguments
        process.standardOutput = stdoutPipe; process.standardError = stderrPipe; process.standardInput = FileHandle.nullDevice

        @Sendable func finish(_ result: Result<CommandOutput, any Error>, terminateChild: Bool) {
            let (cont, timer, proc) = state.withLock { s -> (CheckedContinuation<CommandOutput, any Error>?, Task<Void, Never>?, Process?) in
                guard !s.resumed else { return (nil, nil, nil) }
                if case .failure = result { s.cancelled = true }; s.resumed = true
                let c = s.continuation; s.continuation = nil; let t = s.timeoutTask; s.timeoutTask = nil
                return (c, t, terminateChild ? s.process : nil)
            }
            timer?.cancel()
            if let proc, proc.isRunning {
                let pid = proc.processIdentifier; proc.terminate()
                if pid > 0 { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) { if proc.isRunning { Darwin.kill(pid, SIGKILL) } } }
            }
            cont?.resume(with: result)
        }

        @Sendable func tryCompleteNormally() {
            let out: CommandOutput? = state.withLock { s in
                guard !s.resumed, s.exited, s.stdoutEOF, s.stderrEOF else { return nil }
                return CommandOutput(exitCode: s.exitCode, stdout: String(data: s.stdout, encoding: .utf8) ?? "", stderr: String(data: s.stderr, encoding: .utf8) ?? "")
            }
            if let out { finish(.success(out), terminateChild: false) }
        }

        @Sendable func attachReader(_ handle: FileHandle, isStdout: Bool) {
            handle.readabilityHandler = { h in
                let chunk = h.availableData
                if chunk.isEmpty {
                    h.readabilityHandler = nil
                    state.withLock { if isStdout { $0.stdoutEOF = true } else { $0.stderrEOF = true } }
                    tryCompleteNormally()
                } else {
                    state.withLock {
                        if isStdout { if $0.stdout.count < Self.maxCapturedBytes { $0.stdout.append(chunk) } }
                        else { if $0.stderr.count < Self.maxCapturedBytes { $0.stderr.append(chunk) } }
                    }
                }
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let abort = state.withLock { s -> Bool in if Task.isCancelled || s.cancelled { s.resumed = true; return true }; s.continuation = continuation; return false }
                if abort { continuation.resume(throwing: CancellationError()); return }

                attachReader(stdoutPipe.fileHandleForReading, isStdout: true); attachReader(stderrPipe.fileHandleForReading, isStdout: false)
                process.terminationHandler = { finished in
                    let done = state.withLock { s -> Bool in s.exited = true; s.exitCode = finished.terminationStatus; if s.resumed { s.process = nil }; return s.resumed }
                    if done { stdoutPipe.fileHandleForReading.readabilityHandler = nil; stderrPipe.fileHandleForReading.readabilityHandler = nil }
                    else { tryCompleteNormally() }
                }
                let timeoutTask = Task { try? await Task.sleep(for: .seconds(clampedTimeout)); guard !Task.isCancelled else { return }; finish(.failure(CommandExecutionError.timedOut(seconds: clampedTimeout)), terminateChild: true) }
                state.withLock { $0.timeoutTask = timeoutTask; $0.process = process }

                do {
                    try process.run(); try? stdoutPipe.fileHandleForWriting.close(); try? stderrPipe.fileHandleForWriting.close()
                    if state.withLock({ $0.cancelled || $0.resumed }), process.isRunning { process.terminate() }
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil; stderrPipe.fileHandleForReading.readabilityHandler = nil
                    process.terminationHandler = nil; state.withLock { $0.process = nil }
                    finish(.failure(CommandExecutionError.launchFailed(error.localizedDescription)), terminateChild: false)
                }
            }
        } onCancel: { finish(.failure(CancellationError()), terminateChild: true) }
    }
}

enum ShortcutListParser {
    static func parse(_ output: String) -> [String] {
        var seen: Set<String> = []
        return output.components(separatedBy: .newlines).compactMap { let t = $0.trimmingCharacters(in: .whitespacesAndNewlines); return (!t.isEmpty && seen.insert(t).inserted) ? t : nil }
    }
}

enum SystemDefaultsBoolParser {
    static func parse(_ rawValue: Any?) -> Bool? {
        if let b = rawValue as? Bool { return b }; if let n = rawValue as? NSNumber { return n.boolValue }
        guard let str = (rawValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        switch str { case "1", "true", "yes", "on": return true; case "0", "false", "no", "off": return false; default: return nil }
    }
}

enum SystemToggleError: LocalizedError, Equatable, Sendable {
    case appearanceAuthorizationRequired, emptyShortcutName, commandFailed(String)
    var errorDescription: String? {
        switch self {
        case .appearanceAuthorizationRequired: "切换深色外观需要允许控制“系统事件”（系统设置 -> 隐私与安全性 -> 自动化）"
        case .emptyShortcutName: "快捷指令名称不能为空"
        case let .commandFailed(detail): detail
        }
    }
}

protocol SystemPreferencesBackend: Sendable {
    func readBool(domain: String, key: String, defaultValue: Bool) -> Bool
    func writeBool(domain: String, key: String, value: Bool)
    func isDarkModeEnabled() -> Bool; func isLowPowerModeEnabled() -> Bool
    @MainActor func isFinderRunning() -> Bool; @MainActor func openURL(_ url: URL) -> Bool
}

struct LiveSystemPreferencesBackend: SystemPreferencesBackend {
    func readBool(domain: String, key: String, defaultValue: Bool) -> Bool { SystemDefaultsBoolParser.parse(CFPreferencesCopyAppValue(key as CFString, domain as CFString)) ?? defaultValue }
    func writeBool(domain: String, key: String, value: Bool) { CFPreferencesSetAppValue(key as CFString, value ? kCFBooleanTrue : kCFBooleanFalse, domain as CFString); CFPreferencesAppSynchronize(domain as CFString) }
    func isDarkModeEnabled() -> Bool { (CFPreferencesCopyValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String)?.caseInsensitiveCompare("Dark") == .orderedSame }
    func isLowPowerModeEnabled() -> Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
    @MainActor func isFinderRunning() -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty }
    @MainActor func openURL(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }
}

protocol SystemToggling: Sendable {
    func isDesktopIconsVisible() -> Bool; func setDesktopIconsVisible(_ visible: Bool) async throws
    func isFinderHiddenFilesVisible() -> Bool; func setFinderHiddenFilesVisible(_ visible: Bool) async throws
    func isDarkModeEnabled() -> Bool; func setDarkModeEnabled(_ enabled: Bool) async throws
    func isLowPowerModeEnabled() -> Bool; @MainActor @discardableResult func openBatterySettings() -> Bool
    func listShortcuts() async throws -> [String]; func runShortcut(named name: String, timeout: TimeInterval) async throws
}
extension SystemToggling { func runShortcut(named name: String) async throws { try await runShortcut(named: name, timeout: SystemToggleService.shortcutsTimeout) } }

final class SystemToggleService: SystemToggling {
    static let finderDomain = "com.apple.finder", createDesktopKey = "CreateDesktop", showAllFilesKey = "AppleShowAllFiles"
    static let shortcutsExecutable = "/usr/bin/shortcuts", killallExecutable = "/usr/bin/killall", osascriptExecutable = "/usr/bin/osascript"
    static let shortcutsTimeout: TimeInterval = 10, utilityCommandTimeout: TimeInterval = 5
    static let batterySettingsURL = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!
    static let legacyBatterySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.battery")!

    private let commandRunner: any CommandRunning, preferences: any SystemPreferencesBackend
    init(commandRunner: any CommandRunning = SubprocessCommandRunner(), preferences: any SystemPreferencesBackend = LiveSystemPreferencesBackend()) {
        self.commandRunner = commandRunner; self.preferences = preferences
    }

    func isDesktopIconsVisible() -> Bool { preferences.readBool(domain: Self.finderDomain, key: Self.createDesktopKey, defaultValue: true) }
    func setDesktopIconsVisible(_ visible: Bool) async throws { preferences.writeBool(domain: Self.finderDomain, key: Self.createDesktopKey, value: visible); try await refreshFinderIfRunning() }
    func isFinderHiddenFilesVisible() -> Bool { preferences.readBool(domain: Self.finderDomain, key: Self.showAllFilesKey, defaultValue: false) }
    func setFinderHiddenFilesVisible(_ visible: Bool) async throws { preferences.writeBool(domain: Self.finderDomain, key: Self.showAllFilesKey, value: visible); try await refreshFinderIfRunning() }
    func isDarkModeEnabled() -> Bool { preferences.isDarkModeEnabled() }

    func setDarkModeEnabled(_ enabled: Bool) async throws {
        let out = try await commandRunner.run(executablePath: Self.osascriptExecutable, arguments: ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(enabled ? "true" : "false")"], timeout: Self.utilityCommandTimeout)
        guard out.exitCode == 0 else {
            let err = out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if err.contains("-1743") || err.localizedCaseInsensitiveContains("not authorized") { throw SystemToggleError.appearanceAuthorizationRequired }
            throw CommandExecutionError.nonZeroExit(code: out.exitCode, stderr: out.stderr)
        }
    }

    func isLowPowerModeEnabled() -> Bool { preferences.isLowPowerModeEnabled() }
    @MainActor @discardableResult func openBatterySettings() -> Bool { preferences.openURL(Self.batterySettingsURL) || preferences.openURL(Self.legacyBatterySettingsURL) }

    func listShortcuts() async throws -> [String] {
        let out = try await commandRunner.run(executablePath: Self.shortcutsExecutable, arguments: ["list"], timeout: Self.shortcutsTimeout)
        guard out.exitCode == 0 else { throw CommandExecutionError.nonZeroExit(code: out.exitCode, stderr: out.stderr) }
        return ShortcutListParser.parse(out.stdout)
    }

    func runShortcut(named name: String, timeout: TimeInterval = shortcutsTimeout) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines); guard !trimmed.isEmpty else { throw SystemToggleError.emptyShortcutName }
        let out = try await commandRunner.run(executablePath: Self.shortcutsExecutable, arguments: ["run", trimmed], timeout: timeout)
        guard out.exitCode == 0 else { throw CommandExecutionError.nonZeroExit(code: out.exitCode, stderr: out.stderr) }
    }

    private func refreshFinderIfRunning() async throws {
        guard await MainActor.run(body: { preferences.isFinderRunning() }) else { return }
        let out = try await commandRunner.run(executablePath: Self.killallExecutable, arguments: ["Finder"], timeout: Self.utilityCommandTimeout)
        if out.exitCode != 0 && out.exitCode != 1 { throw CommandExecutionError.nonZeroExit(code: out.exitCode, stderr: out.stderr) }
    }
}
