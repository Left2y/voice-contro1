import Foundation

final class CleanerAuditLogStore: Sendable {
    static let maxEntries = 100

    let fileURL: URL

    init(fileURL: URL = CleanerAuditLogStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    static func defaultFileURL() -> URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Voice Contro1", isDirectory: true)
            .appendingPathComponent("SmartCleaner", isDirectory: true)
            .appendingPathComponent("audit-log.json", isDirectory: false)
    }

    func loadEntries() -> [CleanerAuditEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([CleanerAuditEntry].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(Self.maxEntries))
    }

    @discardableResult
    func append(_ entry: CleanerAuditEntry) throws -> [CleanerAuditEntry] {
        var entries = loadEntries()
        entries.insert(entry, at: 0)
        if entries.count > Self.maxEntries {
            entries = Array(entries.prefix(Self.maxEntries))
        }
        try save(entries)
        return entries
    }

    func clear() throws {
        try save([])
    }

    func exportJSON() throws -> Data {
        let entries = loadEntries()
        return try encode(entries)
    }

    private func save(_ entries: [CleanerAuditEntry]) throws {
        let fm = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encode(entries)
        try data.write(to: fileURL, options: .atomic)
    }

    private func encode(_ entries: [CleanerAuditEntry]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(entries)
    }
}
