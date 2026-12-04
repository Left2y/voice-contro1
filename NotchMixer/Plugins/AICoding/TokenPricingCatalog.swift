import Foundation

struct ModelPricing: Codable, Equatable, Hashable, Sendable {
    let modelKey: String
    let displayName: String
    let contextWindowTokens: Int
    let inputPerMillionUSD: Double
    let outputPerMillionUSD: Double
    let cacheReadMultiplier: Double
    let cacheWriteMultiplier: Double

    init(
        modelKey: String,
        displayName: String,
        contextWindowTokens: Int = 200_000,
        inputPerMillionUSD: Double,
        outputPerMillionUSD: Double,
        cacheReadMultiplier: Double = 0.1,
        cacheWriteMultiplier: Double = 1.0
    ) {
        self.modelKey = modelKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.displayName = displayName
        self.contextWindowTokens = max(contextWindowTokens, 1)
        self.inputPerMillionUSD = max(inputPerMillionUSD, 0)
        self.outputPerMillionUSD = max(outputPerMillionUSD, 0)
        self.cacheReadMultiplier = max(cacheReadMultiplier, 0)
        self.cacheWriteMultiplier = max(cacheWriteMultiplier, 0)
    }

    var cacheReadPerMillionUSD: Double { inputPerMillionUSD * cacheReadMultiplier }
    var cacheWritePerMillionUSD: Double { inputPerMillionUSD * cacheWriteMultiplier }

    func costUSD(for tokens: AITokenBreakdown) -> Double {
        let m = 1_000_000.0
        let total = (Double(tokens.inputTokens) / m) * inputPerMillionUSD
            + (Double(tokens.cacheReadTokens) / m) * cacheReadPerMillionUSD
            + (Double(tokens.cacheWriteTokens) / m) * cacheWritePerMillionUSD
            + (Double(tokens.totalOutputTokens) / m) * outputPerMillionUSD
        return total.isFinite ? max(total, 0) : 0
    }
}

@MainActor
protocol ModelPricingOverrideStoring: AnyObject {
    func load() -> [String: ModelPricing]
    func save(_ overrides: [String: ModelPricing])
}

@MainActor
final class UserDefaultsModelPricingOverrideStore: ModelPricingOverrideStoring {
    static let defaultKey = "aicoding.customModelPricingOverrides"
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = UserDefaultsModelPricingOverrideStore.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    func load() -> [String: ModelPricing] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: ModelPricing].self, from: data) else {
            return [:]
        }
        var normalized: [String: ModelPricing] = [:]
        for (rawKey, pricing) in decoded {
            let cleanKey = TokenPricingCatalog.normalizeModelName(rawKey)
            guard !cleanKey.isEmpty, !TokenPricingCatalog.isSyntheticModel(cleanKey) else { continue }
            normalized[cleanKey] = pricing
        }
        return normalized
    }

    func save(_ overrides: [String: ModelPricing]) {
        let filtered = overrides.filter { !$0.key.isEmpty && !TokenPricingCatalog.isSyntheticModel($0.key) }
        guard let data = try? JSONEncoder().encode(filtered) else { return }
        defaults.set(data, forKey: key)
    }
}

struct TokenPricingCatalog: Sendable {
    static let defaultUSDToCNYRate: Double = 7.25

    private static let modelSpecs: [(String, String, Int, Double, Double, Double, Double)] = [
        // Anthropic Claude
        ("claude-opus-5", "Claude Opus 5", 200_000, 5.0, 25.0, 0.10, 1.25),
        ("claude-opus-4-6", "Claude Opus 4.6", 200_000, 5.0, 25.0, 0.10, 1.25),
        ("claude-opus-4-5", "Claude Opus 4.5", 200_000, 5.0, 25.0, 0.10, 1.25),
        ("claude-opus-4-1", "Claude Opus 4.1", 200_000, 15.0, 75.0, 0.10, 1.25),
        ("claude-opus-4", "Claude Opus 4", 200_000, 15.0, 75.0, 0.10, 1.25),
        ("claude-opus", "Claude Opus", 200_000, 15.0, 75.0, 0.10, 1.25),
        ("claude-sonnet-5", "Claude Sonnet 5", 200_000, 3.0, 15.0, 0.10, 1.25),
        ("claude-sonnet-4-6", "Claude Sonnet 4.6", 200_000, 3.0, 15.0, 0.10, 1.25),
        ("claude-sonnet-4-5", "Claude Sonnet 4.5", 200_000, 3.0, 15.0, 0.10, 1.25),
        ("claude-sonnet-4", "Claude Sonnet 4", 200_000, 3.0, 15.0, 0.10, 1.25),
        ("claude-3-7-sonnet", "Claude 3.7 Sonnet", 200_000, 3.0, 15.0, 0.10, 1.25),
        ("claude-3-5-sonnet", "Claude 3.5 Sonnet", 200_000, 3.0, 15.0, 0.10, 1.25),
        ("claude-sonnet", "Claude Sonnet", 200_000, 3.0, 15.0, 0.10, 1.25),
        ("claude-haiku-4-5", "Claude Haiku 4.5", 200_000, 1.0, 5.0, 0.10, 1.25),
        ("claude-3-5-haiku", "Claude 3.5 Haiku", 200_000, 0.80, 4.0, 0.10, 1.25),
        ("claude-haiku", "Claude Haiku", 200_000, 0.80, 4.0, 0.10, 1.25),
        // OpenAI GPT-5 / o3 / Codex
        ("gpt-5.4", "GPT-5.4", 400_000, 2.50, 15.0, 0.10, 1.0),
        ("gpt-5.3-codex", "GPT-5.3 Codex", 400_000, 1.75, 14.0, 0.10, 1.0),
        ("gpt-5.2-codex", "GPT-5.2 Codex", 400_000, 1.75, 14.0, 0.10, 1.0),
        ("gpt-5-codex", "GPT-5 Codex", 400_000, 1.25, 10.0, 0.10, 1.0),
        ("gpt-5-mini", "GPT-5 Mini", 400_000, 0.25, 2.0, 0.10, 1.0),
        ("gpt-5-nano", "GPT-5 Nano", 400_000, 0.05, 0.40, 0.10, 1.0),
        ("gpt-5", "GPT-5", 400_000, 1.25, 10.0, 0.10, 1.0),
        ("codex-mini", "Codex Mini", 200_000, 1.50, 6.0, 0.25, 1.0),
        ("codex", "Codex", 200_000, 1.50, 6.0, 0.25, 1.0),
        ("o3-pro", "o3 Pro", 200_000, 20.0, 80.0, 0.25, 1.0),
        ("o3-mini", "o3 Mini", 200_000, 1.10, 4.40, 0.25, 1.0),
        ("o3", "o3", 200_000, 2.0, 8.0, 0.25, 1.0),
        ("o4-mini", "o4 Mini", 200_000, 1.10, 4.40, 0.25, 1.0),
        ("gpt-4.1", "GPT-4.1", 1_000_000, 2.0, 8.0, 0.25, 1.0),
        // Google Gemini & Antigravity
        ("gemini-4", "Gemini 4", 1_000_000, 2.0, 12.0, 0.10, 1.0),
        ("gemini-3.8-flash", "Gemini 3.8 Flash", 1_000_000, 0.40, 2.50, 0.10, 1.0),
        ("gemini-3.1-pro", "Gemini 3.1 Pro", 1_000_000, 2.0, 12.0, 0.10, 1.0),
        ("gemini-3-pro", "Gemini 3 Pro", 1_000_000, 2.0, 12.0, 0.10, 1.0),
        ("gemini-pro-orchestrator", "Gemini Pro Orchestrator", 1_000_000, 2.0, 12.0, 0.10, 1.0),
        ("gemini-3-flash", "Gemini 3 Flash", 1_000_000, 0.50, 3.0, 0.10, 1.0),
        ("gemini-2.5-pro", "Gemini 2.5 Pro", 1_000_000, 1.25, 10.0, 0.25, 1.0),
        ("gemini-2.5-flash", "Gemini 2.5 Flash", 1_000_000, 0.30, 2.50, 0.10, 1.0),
        ("gemini-pro", "Gemini Pro", 1_000_000, 1.25, 10.0, 0.25, 1.0),
        ("gemini-flash", "Gemini Flash", 1_000_000, 0.30, 2.50, 0.10, 1.0),
        // DeepSeek / Kimi / Qwen / GLM
        ("deepseek-reasoner", "DeepSeek Reasoner", 128_000, 0.55, 2.19, 0.25, 1.0),
        ("deepseek-r1", "DeepSeek R1", 128_000, 0.55, 2.19, 0.25, 1.0),
        ("deepseek-chat", "DeepSeek Chat", 128_000, 0.27, 1.10, 0.10, 1.0),
        ("deepseek-v3", "DeepSeek V3", 128_000, 0.27, 1.10, 0.10, 1.0),
        ("kimi-k2-thinking", "Kimi K2 Thinking", 256_000, 0.60, 2.50, 0.25, 1.0),
        ("kimi-k2", "Kimi K2", 128_000, 0.60, 2.50, 0.25, 1.0),
        ("moonshot-v1", "Moonshot V1", 128_000, 0.60, 2.50, 0.25, 1.0),
        ("qwen3", "Qwen 3", 256_000, 0.40, 1.60, 0.25, 1.0),
        ("glm-5", "GLM-5", 200_000, 0.60, 2.40, 0.25, 1.0)
    ]

    static let builtInModels: [ModelPricing] = modelSpecs.map {
        ModelPricing(modelKey: $0.0, displayName: $0.1, contextWindowTokens: $0.2, inputPerMillionUSD: $0.3, outputPerMillionUSD: $0.4, cacheReadMultiplier: $0.5, cacheWriteMultiplier: $0.6)
    }

    let customOverrides: [String: ModelPricing]
    let usdToCNYRate: Double
    private let builtInByKey: [String: ModelPricing]

    init(customOverrides: [String: ModelPricing] = [:], usdToCNYRate: Double = TokenPricingCatalog.defaultUSDToCNYRate) {
        self.customOverrides = Dictionary(customOverrides.compactMap { k, v in
            let norm = Self.normalizeModelName(k)
            return (!norm.isEmpty && !Self.isSyntheticModel(norm)) ? (norm, v) : nil
        }, uniquingKeysWith: { _, latest in latest })
        self.usdToCNYRate = (usdToCNYRate.isFinite && usdToCNYRate > 0) ? usdToCNYRate : Self.defaultUSDToCNYRate
        self.builtInByKey = Dictionary(Self.builtInModels.map { ($0.modelKey, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    static func isSyntheticModel(_ model: String?) -> Bool {
        guard let model else { return false }
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "<synthetic>" || lower == "synthetic" || lower.contains("<synthetic>")
    }

    static func isSyntheticEntry(
        model: String? = nil,
        messageID: String? = nil,
        rawType: String? = nil,
        source: String? = nil,
        isSyntheticFlag: Bool = false
    ) -> Bool {
        if isSyntheticFlag || isSyntheticModel(model) { return true }
        if let messageID, messageID.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<synthetic>") { return true }
        return [rawType, source].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .contains { $0 == "<synthetic>" || $0 == "synthetic" || $0.contains("<synthetic>") }
    }

    static func normalizeModelName(_ raw: String) -> String {
        var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["anthropic/", "openai/", "google/", "deepseek/", "moonshot/", "openrouter/", "azure/", "opencode-go/", "vertex/", "antigravity/", "copilot/", "bedrock/"]
        where normalized.hasPrefix(prefix) {
            normalized.removeFirst(prefix.count)
            break
        }
        return normalized
    }

    func pricing(for model: String?) -> ModelPricing? {
        guard let model, !Self.isSyntheticModel(model) else { return nil }
        let normalized = Self.normalizeModelName(model)
        guard !normalized.isEmpty else { return nil }
        return customOverrides[normalized]
            ?? bestPrefixOrContainsMatch(in: customOverrides, for: normalized)
            ?? builtInByKey[normalized]
            ?? bestPrefixOrContainsMatch(in: builtInByKey, for: normalized)
            ?? familyFallback(for: normalized)
    }

    func contextWindowTokens(for model: String?) -> Int? { pricing(for: model)?.contextWindowTokens }

    func billableTokens(_ tokens: AITokenBreakdown, model: String?, isSyntheticFlag: Bool = false) -> AITokenBreakdown {
        Self.isSyntheticEntry(model: model, isSyntheticFlag: isSyntheticFlag) ? .zero : tokens
    }

    func estimatedCostUSD(for tokens: AITokenBreakdown, model: String?, isSyntheticFlag: Bool = false) -> Double? {
        guard !Self.isSyntheticEntry(model: model, isSyntheticFlag: isSyntheticFlag),
              let modelPricing = pricing(for: model) else { return nil }
        return modelPricing.costUSD(for: tokens)
    }

    func convert(usd: Double, to currency: AICurrency) -> Double {
        currency == .usd ? usd : usd * usdToCNYRate
    }

    func formatCost(usd: Double?, currency: AICurrency) -> String {
        guard let usd, usd.isFinite, usd >= 0 else { return "—" }
        let converted = convert(usd: usd, to: currency)
        let locale = Locale(identifier: "en_US_POSIX")
        if converted == 0 { return "\(currency.symbol)0.00" }
        if converted < 0.001 { return "<\(currency.symbol)0.001" }
        if converted < 0.01 { return String(format: "%@%.3f", locale: locale, currency.symbol, converted) }
        return String(format: "%@%.2f", locale: locale, currency.symbol, converted)
    }

    static func formatCompactUSD(_ usd: Double?) -> String {
        guard let usd, usd.isFinite, usd >= 0 else { return "$--" }
        let locale = Locale(identifier: "en_US_POSIX")
        if usd == 0 { return "$0.00" }
        if usd < 0.01 { return "<$0.01" }
        if usd < 100 { return String(format: "$%.2f", locale: locale, usd) }
        if usd < 1_000 { return String(format: "$%.1f", locale: locale, usd) }
        return String(format: "$%.1fk", locale: locale, usd / 1_000.0)
    }

    private func bestPrefixOrContainsMatch(in table: [String: ModelPricing], for normalized: String) -> ModelPricing? {
        let tokenSegments = Set(normalized.split { $0 == "-" || $0 == "_" || $0 == "." || $0 == "/" || $0 == ":" || $0 == " " }.map(String.init))
        func matchesKey(_ key: String) -> Bool {
            if key.count <= 4 { return tokenSegments.contains(key) || normalized == key || normalized.hasPrefix("\(key)-") }
            return normalized.contains(key)
        }
        if let prefix = table.filter({ normalized.hasPrefix($0.key) && ($0.key.count > 4 || matchesKey($0.key)) }).max(by: { $0.key.count < $1.key.count })?.value {
            return prefix
        }
        return table.filter { matchesKey($0.key) }.max(by: { $0.key.count < $1.key.count })?.value
    }

    private func familyFallback(for normalized: String) -> ModelPricing? {
        if normalized.contains("opus") { return builtInByKey["claude-opus"] }
        if normalized.contains("sonnet") { return builtInByKey["claude-sonnet"] }
        if normalized.contains("haiku") { return builtInByKey["claude-haiku"] }
        if normalized.contains("codex") { return builtInByKey["gpt-5-codex"] }
        if normalized.contains("gpt-5") { return builtInByKey["gpt-5"] }
        if normalized.contains("o3") { return builtInByKey["o3"] }
        if normalized.contains("gemini") { return builtInByKey[normalized.contains("flash") ? "gemini-flash" : "gemini-pro"] }
        if normalized.contains("deepseek") { return builtInByKey[(normalized.contains("reason") || normalized.contains("r1")) ? "deepseek-reasoner" : "deepseek-chat"] }
        if normalized.contains("kimi") || normalized.contains("moonshot") { return builtInByKey["kimi-k2"] }
        if normalized.contains("qwen") { return builtInByKey["qwen3"] }
        if normalized.contains("glm") { return builtInByKey["glm-5"] }
        return nil
    }
}
