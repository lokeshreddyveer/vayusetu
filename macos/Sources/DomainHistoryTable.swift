import Foundation
import SQLite3

/// Adds counts to one day of the domain history in place. Only the names that were counted are written, so a merge costs the same
/// whether the day holds ten domains or the full limit; the earlier version read the whole day, deleted it and wrote it back every time.
/// The result is the same as `DomainHistory.merge` (the in-memory rule the tests compare against): at most `perDayLimit` named domains
/// stay, and the least used ones are folded into the nameless "other" row. It is all or nothing: if any step fails the transaction is
/// rolled back, so counts are never half written and a failed commit never leaves a transaction open for the next merge.
enum DomainHistoryTable {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    @discardableResult
    static func add(_ taken: [(name: String, allowed: Int, blocked: Int)], day: Int, limit: Int, to db: OpaquePointer) -> Bool {
        guard !taken.isEmpty else { return true }
        guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { return false }
        if write(taken, day: day, db), fold(db, day: day, limit: limit), sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK { return true }
        sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        return false
    }
    private static let upsert = "INSERT INTO domain_day (day, name, allowed, blocked) VALUES (?, ?, ?, ?) ON CONFLICT (day, name) DO UPDATE SET allowed = allowed + excluded.allowed, blocked = blocked + excluded.blocked"

    private static func write(_ rows: [(name: String, allowed: Int, blocked: Int)], day: Int, _ db: OpaquePointer) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, upsert, -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        for row in rows {
            sqlite3_reset(statement)
            sqlite3_bind_int64(statement, 1, Int64(day)); sqlite3_bind_text(statement, 2, row.name, -1, transient)
            sqlite3_bind_int64(statement, 3, Int64(row.allowed)); sqlite3_bind_int64(statement, 4, Int64(row.blocked))
            guard sqlite3_step(statement) == SQLITE_DONE else { return false }
        }
        return true
    }
    /// Folds the least used named domains into the "other" row when the day holds more than `limit` of them. Ties go to the name that sorts last,
    /// as in `DomainHistory.merge`.
    private static func fold(_ db: OpaquePointer, day: Int, limit: Int) -> Bool {
        var count: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM domain_day WHERE day = ? AND name <> ''", -1, &count, nil) == SQLITE_OK else { return false }
        sqlite3_bind_int64(count, 1, Int64(day))
        guard sqlite3_step(count) == SQLITE_ROW else { sqlite3_finalize(count); return false }
        let named = Int(sqlite3_column_int64(count, 0)); sqlite3_finalize(count)
        guard named > limit else { return true }
        var pick: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT name, allowed, blocked FROM domain_day WHERE day = ? AND name <> '' ORDER BY allowed + blocked ASC, name DESC LIMIT ?", -1, &pick, nil) == SQLITE_OK else { return false }
        sqlite3_bind_int64(pick, 1, Int64(day)); sqlite3_bind_int64(pick, 2, Int64(named - limit))
        var victims: [(name: String, allowed: Int, blocked: Int)] = []
        var code = sqlite3_step(pick)
        while code == SQLITE_ROW { victims.append((String(cString: sqlite3_column_text(pick, 0)), Int(sqlite3_column_int64(pick, 1)), Int(sqlite3_column_int64(pick, 2)))); code = sqlite3_step(pick) }
        sqlite3_finalize(pick)
        guard code == SQLITE_DONE else { return false }
        var remove: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM domain_day WHERE day = ? AND name = ?", -1, &remove, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(remove) }
        for victim in victims {
            sqlite3_reset(remove); sqlite3_bind_int64(remove, 1, Int64(day)); sqlite3_bind_text(remove, 2, victim.name, -1, transient)
            guard sqlite3_step(remove) == SQLITE_DONE else { return false }
        }
        return write([("", victims.reduce(0) { $0 + $1.allowed }, victims.reduce(0) { $0 + $1.blocked })], day: day, db)
    }
}
