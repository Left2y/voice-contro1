import Foundation

enum AIJSON {
    static func object(from data: Data) -> [String: Any]? {
        guard !data.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Fast raw-bytes JSON object parser: skips leading/trailing ASCII whitespace
    /// and rejects non-`{` lines before touching `JSONSerialization`.
    static func object(fromLineData data: Data) -> [String: Any]? {
        guard let start = data.firstIndex(where: { !isASCIIWhitespace($0) }),
              let end = data.lastIndex(where: { !isASCIIWhitespace($0) }),
              data[start] == 0x7B else { // '{'
            return nil
        }
        return (try? JSONSerialization.jsonObject(with: data[start...end])) as? [String: Any]
    }

    static func object(fromLine line: String) -> [String: Any]? {
        object(fromLineData: Data(line.utf8))
    }

    static func string(_ raw: Any?) -> String? {
        guard let str = raw as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func string(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = string(dict[key]) { return value }
        }
        return nil
    }

    static func int(_ raw: Any?) -> Int? {
        if let num = raw as? NSNumber {
            guard CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
            if !CFNumberIsFloatType(num) {
                return Int(exactly: num.int64Value)
            }
            let d = num.doubleValue
            guard d.isFinite, abs(d) <= 9_000_000_000_000_000_000 else { return nil }
            return Int(d)
        }
        if let str = raw as? String {
            return Int(str.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    static func int(in dict: [String: Any], keys: [String]) -> Int? {
        for key in keys {
            if let value = int(dict[key]) { return value }
        }
        return nil
    }

    static func double(_ raw: Any?) -> Double? {
        if let num = raw as? NSNumber {
            guard CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
            let value = num.doubleValue
            return value.isFinite ? value : nil
        }
        if let str = raw as? String,
           let value = Double(str.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return value.isFinite ? value : nil
        }
        return nil
    }

    static func double(in dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let value = double(dict[key]) { return value }
        }
        return nil
    }

    static func bool(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool { return value }
        if let num = raw as? NSNumber { return num.boolValue }
        if let str = raw as? String {
            switch str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    static func bool(in dict: [String: Any], keys: [String]) -> Bool? {
        for key in keys {
            if let value = bool(dict[key]) { return value }
        }
        return nil
    }

    static func date(_ raw: Any?) -> Date? {
        if let str = raw as? String { return AICodingDateParser.parse(str) }
        if let num = double(raw) { return AICodingDateParser.dateFromUnix(num) }
        return nil
    }

    static func date(in dict: [String: Any], keys: [String]) -> Date? {
        for key in keys {
            if let value = date(dict[key]) { return value }
        }
        return nil
    }

    static func standardTokens(from usage: [String: Any]) -> AITokenBreakdown {
        AITokenBreakdown(
            inputTokens: int(in: usage, keys: ["input_tokens", "inputTokens", "input"]) ?? 0,
            outputTokens: int(in: usage, keys: ["output_tokens", "outputTokens", "output"]) ?? 0,
            cacheReadTokens: int(in: usage, keys: ["cache_read_input_tokens", "cache_read_tokens", "cacheReadTokens", "cached_input_tokens", "cached"]) ?? 0,
            cacheWriteTokens: int(in: usage, keys: ["cache_creation_input_tokens", "cache_write_input_tokens", "cache_write_tokens", "cacheWriteTokens"]) ?? 0,
            reasoningTokens: int(in: usage, keys: ["reasoning_output_tokens", "reasoning_tokens", "thinking_tokens", "reasoningTokens", "thoughts"]) ?? 0
        )
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0A
    }
}
