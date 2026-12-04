import Foundation
import SQLite3

enum SQLiteReadOnlyError: Error, Sendable {
    case queryFailed(Int32, String)
}

struct SQLiteReadOnlyReader: Sendable {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func withDatabase<T>(at url: URL, _ body: (OpaquePointer) throws -> T) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard openRC == SQLITE_OK, let db else {
            if let db { sqlite3_close_v2(db) }
            return nil
        }
        defer { sqlite3_close_v2(db) }
        sqlite3_busy_timeout(db, 150)
        _ = sqlite3_exec(db, "PRAGMA query_only=ON;", nil, nil, nil)
        return try? body(db)
    }

    static func tableExists(_ db: OpaquePointer, named tableName: String) -> Bool {
        let rows: [Int64] = (try? queryRows(
            db: db,
            sql: "SELECT 1 FROM sqlite_master WHERE type='table' AND name=? LIMIT 1",
            bind: { bindText($0, index: 1, value: tableName) },
            rowMapper: { int64Column($0, index: 0) }
        )) ?? []
        return !rows.isEmpty
    }

    static func queryRows<T>(
        db: OpaquePointer,
        sql: String,
        bind: ((OpaquePointer) -> Void)? = nil,
        rowMapper: (OpaquePointer) -> T?
    ) throws -> [T] {
        var statement: OpaquePointer?
        let prepareRC = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepareRC == SQLITE_OK, let statement else {
            if let statement { sqlite3_finalize(statement) }
            throw SQLiteReadOnlyError.queryFailed(prepareRC, String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        bind?(statement)

        var results: [T] = []
        while true {
            let stepRC = sqlite3_step(statement)
            if stepRC == SQLITE_ROW {
                if let mapped = rowMapper(statement) { results.append(mapped) }
            } else if stepRC == SQLITE_DONE {
                break
            } else {
                throw SQLiteReadOnlyError.queryFailed(stepRC, String(cString: sqlite3_errmsg(db)))
            }
        }
        return results
    }

    static func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        value.withCString { _ = sqlite3_bind_text(stmt, index, $0, -1, sqliteTransient) }
    }

    static func stringColumn(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    static func int64Column(_ stmt: OpaquePointer, index: Int32) -> Int64? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, index)
    }

    static func doubleColumn(_ stmt: OpaquePointer, index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        let val = sqlite3_column_double(stmt, index)
        return val.isFinite ? val : nil
    }
}
