import Darwin
import Foundation
import os
import SwiftUI

enum AICurrency: String, Codable, CaseIterable, Sendable { case usd = "USD", cny = "CNY"; var symbol: String { self == .usd ? "$" : "¥" } }
enum AIQuotaDisplayMode: String, Codable, CaseIterable, Sendable { case remaining, used; var shortLabel: String { self == .remaining ? "余量" : "已用" } }

enum AIDataSource: String, Codable, Equatable, Hashable, Sendable {
    case magpie, direct, localCache, localLogs, unavailable
    var label: String {
        switch self { case .magpie: "Magpie"; case .direct: "直连探测"; case .localCache: "本地缓存"; case .localLogs: "本地日志"; case .unavailable: "不可用" }
    }
}

struct AIProviderKind: RawRepresentable, Codable, Equatable, Hashable, Sendable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    static let claude = AIProviderKind(rawValue: "claude"), codex = AIProviderKind(rawValue: "codex"), cursor = AIProviderKind(rawValue: "cursor")
    static let antigravity = AIProviderKind(rawValue: "antigravity"), gemini = AIProviderKind(rawValue: "gemini"), copilot = AIProviderKind(rawValue: "copilot")
    static let opencode = AIProviderKind(rawValue: "opencode"), deepseek = AIProviderKind(rawValue: "deepseek"), kimi = AIProviderKind(rawValue: "kimi")
    static let workbuddy = AIProviderKind(rawValue: "workbuddy"), qwen = AIProviderKind(rawValue: "qwen"), openrouter = AIProviderKind(rawValue: "openrouter")
    static let windsurf = AIProviderKind(rawValue: "windsurf"), kiro = AIProviderKind(rawValue: "kiro")
    static let trackedDefaultProviders: [AIProviderKind] = [.claude, .codex, .cursor, .antigravity]

    private struct Spec: Sendable { let priority: Int; let displayName, shortLabel: String; let color: (Double, Double, Double) }
    private static let specs: [AIProviderKind: Spec] = [
        .antigravity: Spec(priority: 0, displayName: "Antigravity", shortLabel: "AGY", color: (0.66, 0.52, 0.96)),
        .claude: Spec(priority: 1, displayName: "Claude Code", shortLabel: "Claude", color: (0.92, 0.56, 0.34)),
        .codex: Spec(priority: 2, displayName: "Codex", shortLabel: "Codex", color: (0.35, 0.86, 0.72)),
        .cursor: Spec(priority: 3, displayName: "Cursor", shortLabel: "Cursor", color: (0.36, 0.66, 0.98)),
        .gemini: Spec(priority: 4, displayName: "Gemini", shortLabel: "Gemini", color: (0.28, 0.76, 0.95)),
        .copilot: Spec(priority: 5, displayName: "GitHub Copilot", shortLabel: "Copilot", color: (0.52, 0.74, 0.98)),
        .opencode: Spec(priority: 6, displayName: "OpenCode", shortLabel: "OpenCode", color: (0.44, 0.84, 0.62)),
        .deepseek: Spec(priority: 7, displayName: "DeepSeek", shortLabel: "DeepSeek", color: (0.38, 0.58, 0.98)),
        .kimi: Spec(priority: 8, displayName: "Kimi", shortLabel: "Kimi", color: (0.86, 0.50, 0.82)),
        .workbuddy: Spec(priority: 9, displayName: "WorkBuddy", shortLabel: "WorkBuddy", color: (0.94, 0.66, 0.32)),
        .qwen: Spec(priority: 10, displayName: "Qwen", shortLabel: "Qwen", color: (0.56, 0.60, 0.98)),
        .openrouter: Spec(priority: 11, displayName: "OpenRouter", shortLabel: "OpenRouter", color: (0.72, 0.64, 0.96)),
        .windsurf: Spec(priority: 12, displayName: "Windsurf", shortLabel: "Windsurf", color: (0.26, 0.82, 0.80)),
        .kiro: Spec(priority: 13, displayName: "Kiro", shortLabel: "Kiro", color: (0.90, 0.52, 0.68))
    ]

    var sortPriority: Int { Self.specs[self]?.priority ?? 100 }
    var displayName: String { Self.specs[self]?.displayName ?? (rawValue.isEmpty ? "Unknown" : rawValue.capitalized) }
    var shortLabel: String { Self.specs[self]?.shortLabel ?? displayName }
    var accentColor: Color { let c = Self.specs[self]?.color ?? (0.55, 0.72, 0.88); return Color(red: c.0, green: c.1, blue: c.2) }

    static func normalized(from raw: String) -> AIProviderKind {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("antigravity") || lower == "agy" || lower.hasPrefix("agy-") || lower.hasPrefix("agy/") { return .antigravity }
        let rules: [(AIProviderKind, [String])] = [
            (.claude, ["claude", "anthropic"]), (.codex, ["codex", "openai", "chatgpt"]), (.cursor, ["cursor"]), (.copilot, ["copilot"]),
            (.opencode, ["opencode"]), (.workbuddy, ["workbuddy"]), (.qwen, ["qwen", "dashscope", "alibaba"]), (.openrouter, ["openrouter"]),
            (.windsurf, ["windsurf", "codeium"]), (.kiro, ["kiro"]), (.gemini, ["gemini", "google"]), (.deepseek, ["deepseek"]), (.kimi, ["kimi", "moonshot"])
        ]
        for (kind, keywords) in rules where keywords.contains(where: lower.contains) { return kind }
        return AIProviderKind(rawValue: lower)
    }
}

struct AITokenBreakdown: Codable, Equatable, Hashable, Sendable {
    let inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens, reasoningTokens: Int
    static let zero = AITokenBreakdown()

    init(inputTokens: Int = 0, outputTokens: Int = 0, cacheReadTokens: Int = 0, cacheWriteTokens: Int = 0, reasoningTokens: Int = 0) {
        self.inputTokens = max(inputTokens, 0); self.outputTokens = max(outputTokens, 0)
        self.cacheReadTokens = max(cacheReadTokens, 0); self.cacheWriteTokens = max(cacheWriteTokens, 0); self.reasoningTokens = max(reasoningTokens, 0)
    }

    var totalPromptTokens: Int { inputTokens + cacheReadTokens + cacheWriteTokens }
    var totalOutputTokens: Int { outputTokens + reasoningTokens }
    var totalTokens: Int { totalPromptTokens + totalOutputTokens }
    var cacheHitRate: Double { let p = totalPromptTokens; return p > 0 ? min(max(Double(cacheReadTokens) / Double(p), 0), 1) : 0 }

    func adding(_ o: AITokenBreakdown) -> AITokenBreakdown {
        AITokenBreakdown(inputTokens: inputTokens + o.inputTokens, outputTokens: outputTokens + o.outputTokens, cacheReadTokens: cacheReadTokens + o.cacheReadTokens, cacheWriteTokens: cacheWriteTokens + o.cacheWriteTokens, reasoningTokens: reasoningTokens + o.reasoningTokens)
    }
    static func + (lhs: AITokenBreakdown, rhs: AITokenBreakdown) -> AITokenBreakdown { lhs.adding(rhs) }

    static func formatCompactCount(_ count: Int) -> String {
        let n = max(count, 0), loc = Locale(identifier: "en_US_POSIX")
        if n >= 1_000_000 { return String(format: "%.1fM", locale: loc, Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fK", locale: loc, Double(n) / 1_000) }
        return "\(n)"
    }
}

struct AIQuotaWindow: Identifiable, Codable, Equatable, Hashable, Sendable {
    enum Status: String, Codable, Equatable, Hashable, Sendable { case connected, disconnected, error }

    let id, label: String
    let usedFraction: Double?
    let resetsAt: Date?
    let status: Status
    let detailMessage: String?

    init(id: String? = nil, label: String, usedFraction: Double?, resetsAt: Date? = nil, status: Status, detailMessage: String? = nil) {
        self.id = id ?? label; self.label = label
        self.usedFraction = usedFraction.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        self.resetsAt = resetsAt; self.status = status; self.detailMessage = detailMessage
    }

    var effectiveUsedFraction: Double? { status == .connected ? usedFraction : nil }
    var remainingFraction: Double? { effectiveUsedFraction.map { min(max(1 - $0, 0), 1) } }
    var usedPercentageText: String { formatPercent(effectiveUsedFraction) }
    var remainingPercentageText: String { formatPercent(remainingFraction) }

    private func formatPercent(_ value: Double?) -> String {
        guard let value else { return switch status { case .connected: "—"; case .disconnected: "未连接"; case .error: "异常" } }
        return "\(Int((value * 100).rounded()))%"
    }

    func resetCountdownText(relativeTo now: Date = Date()) -> String? { status == .connected ? Self.formatCountdown(to: resetsAt, relativeTo: now) : nil }

    static func formatCountdown(to resetsAt: Date?, relativeTo now: Date = Date()) -> String? {
        guard let resetsAt else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining.isFinite else { return nil }
        if remaining <= 0 { return "已重置" }
        let sec = Int(min(remaining.rounded(.down), Double(365 * 86_400 * 10)))
        if sec < 60 { return "<1m" }
        let mins = sec / 60, d = mins / 1_440, h = (mins % 1_440) / 60, m = mins % 60
        if d > 0 { return h > 0 ? "\(d)d \(h)h" : "\(d)d" }
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        return "\(m)m"
    }
}

struct AISessionSummary: Identifiable, Codable, Equatable, Hashable, Sendable {
    enum State: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
        case running, waitingApproval, compacting, completed, stale
        var isActive: Bool { switch self { case .running, .waitingApproval, .compacting: true; case .completed, .stale: false } }
        var displayName: String {
            switch self { case .running: "运行中"; case .waitingApproval: "待确认"; case .compacting: "压缩中"; case .completed: "已完成"; case .stale: "已超时" }
        }
        var sortPriority: Int {
            switch self { case .waitingApproval: 0; case .running: 1; case .compacting: 2; case .completed: 3; case .stale: 4 }
        }
    }

    let id: String; let provider: AIProviderKind; let title: String; let projectPath, gitBranch: String?
    let state: State; let contextFillFraction, estimatedCostUSD, todayEstimatedCostUSD: Double?
    let tokens: AITokenBreakdown; let todayTokens: AITokenBreakdown?; let updatedAt: Date
    let terminalBundleID, modelID: String?; let source: AIDataSource

    init(
        id: String, provider: AIProviderKind, title: String, projectPath: String? = nil, gitBranch: String? = nil,
        state: State, contextFillFraction: Double? = nil, tokens: AITokenBreakdown = .zero,
        estimatedCostUSD: Double? = nil, todayTokens: AITokenBreakdown? = nil, todayEstimatedCostUSD: Double? = nil,
        updatedAt: Date, terminalBundleID: String? = nil, modelID: String? = nil, source: AIDataSource = .localLogs
    ) {
        self.id = id; self.provider = provider; self.title = title; self.projectPath = projectPath; self.gitBranch = gitBranch
        self.state = state; self.contextFillFraction = contextFillFraction.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        self.tokens = tokens; self.estimatedCostUSD = estimatedCostUSD.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.todayTokens = todayTokens; self.todayEstimatedCostUSD = todayEstimatedCostUSD.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.updatedAt = updatedAt; self.terminalBundleID = terminalBundleID; self.modelID = modelID; self.source = source
    }

    var projectDisplayName: String? {
        guard let projectPath, !projectPath.isEmpty else { return nil }
        return URL(fileURLWithPath: projectPath).lastPathComponent
    }
}

struct AIProviderSnapshot: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: String; let provider: AIProviderKind; let displayName: String; let planName, statusMessage, balanceDisplayText: String?
    let connectionStatus: AIQuotaWindow.Status; let quotas: [AIQuotaWindow]
    let tokens, todayTokens: AITokenBreakdown
    let estimatedCostUSD, todayEstimatedCostUSD, accountBalanceUSD: Double?
    let activeSessionCount: Int; let hasWaitingApproval: Bool; let source: AIDataSource; let updatedAt: Date?

    init(
        id: String? = nil, provider: AIProviderKind, displayName: String? = nil, planName: String? = nil,
        connectionStatus: AIQuotaWindow.Status, statusMessage: String? = nil, quotas: [AIQuotaWindow] = [],
        tokens: AITokenBreakdown = .zero, estimatedCostUSD: Double? = nil, todayTokens: AITokenBreakdown = .zero,
        todayEstimatedCostUSD: Double? = nil, accountBalanceUSD: Double? = nil, balanceDisplayText: String? = nil,
        activeSessionCount: Int = 0, hasWaitingApproval: Bool = false, source: AIDataSource = .unavailable, updatedAt: Date? = nil
    ) {
        self.id = id ?? provider.rawValue; self.provider = provider; self.displayName = displayName ?? provider.displayName
        self.planName = planName; self.connectionStatus = connectionStatus; self.statusMessage = statusMessage
        self.quotas = quotas; self.tokens = tokens
        self.estimatedCostUSD = estimatedCostUSD.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.todayTokens = todayTokens
        self.todayEstimatedCostUSD = todayEstimatedCostUSD.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.accountBalanceUSD = accountBalanceUSD.flatMap { $0.isFinite ? $0 : nil }
        self.balanceDisplayText = balanceDisplayText.flatMap { let t = $0.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
        self.activeSessionCount = max(activeSessionCount, 0); self.hasWaitingApproval = hasWaitingApproval
        self.source = source; self.updatedAt = updatedAt
    }

    var connectedQuotas: [AIQuotaWindow] { quotas.filter { $0.status == .connected && $0.effectiveUsedFraction != nil } }
    var primaryUsedFraction: Double? { connectedQuotas.first?.effectiveUsedFraction }
}

enum AICodingDateParser {
    private final class Formatters: @unchecked Sendable {
        let fractional = makeFormatter(fractional: true), plain = makeFormatter(fractional: false)
    }
    private static let formatterLock = NSLock(), formatters = Formatters()
    private static func makeFormatter(fractional: Bool) -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter(); f.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]; return f
    }

    static func parse(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if let fast = parseFastISO8601(trimmed) { return fast }
        if let unix = Double(trimmed) { return dateFromUnix(unix) }
        formatterLock.lock(); defer { formatterLock.unlock() }
        return formatters.fractional.date(from: trimmed) ?? formatters.plain.date(from: trimmed)
    }

    static func dateFromUnix(_ value: Double) -> Date? {
        guard value.isFinite, value > 0 else { return nil }
        return Date(timeIntervalSince1970: value > 10_000_000_000 ? value / 1_000 : value)
    }

    /// Zero-allocation parser for ISO-8601 & SQLite timestamps: `YYYY-MM-DD[T| ]HH:MM:SS(.frac)?(Z|z|[+-]HH:?MM)?`
    private static func parseFastISO8601(_ str: String) -> Date? {
        let bytes = Array(str.utf8)
        guard bytes.count >= 19, bytes[4] == 0x2D, bytes[7] == 0x2D,
              (bytes[10] == 0x54 || bytes[10] == 0x74 || bytes[10] == 0x20), bytes[13] == 0x3A, bytes[16] == 0x3A else { return nil }
        func digits(_ start: Int, _ count: Int) -> Int? {
            var val = 0
            for i in start..<(start + count) {
                let d = Int(bytes[i]) - 48; guard (0...9).contains(d) else { return nil }; val = val * 10 + d
            }
            return val
        }
        guard let year = digits(0, 4), let month = digits(5, 2), (1...12).contains(month),
              let day = digits(8, 2), (1...31).contains(day), let hour = digits(11, 2), (0...23).contains(hour),
              let minute = digits(14, 2), (0...59).contains(minute), let second = digits(17, 2), (0...60).contains(second) else { return nil }

        var idx = 19, fractional = 0.0
        if idx < bytes.count, bytes[idx] == 0x2E {
            idx += 1; var scale = 0.1, saw = false
            while idx < bytes.count, bytes[idx] >= 48, bytes[idx] <= 57 { saw = true; fractional += Double(bytes[idx] - 48) * scale; scale *= 0.1; idx += 1 }
            guard saw else { return nil }
        }
        var tzOffsetSeconds = 0
        if idx < bytes.count {
            let b = bytes[idx]
            if (b == 0x5A || b == 0x7A) && idx + 1 == bytes.count { tzOffsetSeconds = 0 }
            else if b == 0x2B || b == 0x2D {
                let sign = (b == 0x2B) ? 1 : -1; idx += 1
                guard idx + 2 <= bytes.count, let tzH = digits(idx, 2) else { return nil }; idx += 2
                if idx < bytes.count && bytes[idx] == 0x3A { idx += 1 }
                let tzM: Int
                if idx < bytes.count { guard idx + 2 == bytes.count, let m = digits(idx, 2) else { return nil }; tzM = m } else { tzM = 0 }
                tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
            } else { return nil }
        }
        var tmValue = tm()
        tmValue.tm_year = Int32(year - 1900); tmValue.tm_mon = Int32(month - 1); tmValue.tm_mday = Int32(day)
        tmValue.tm_hour = Int32(hour); tmValue.tm_min = Int32(minute); tmValue.tm_sec = Int32(second)
        let utcSeconds = timegm(&tmValue)
        guard utcSeconds != -1 || year == 1969 else { return nil }
        return Date(timeIntervalSince1970: Double(utcSeconds - tzOffsetSeconds) + fractional)
    }
}
