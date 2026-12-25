import Foundation
import SQLite3

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 { state &+= 0x9E3779B97F4A7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
}

@main enum DomainHistoryTableTests {
    static var count = 0
    static func check(_ condition: Bool, _ line: Int = #line) { if !condition { fatalError("DomainHistoryTableTests failed at line \(line)") }; count += 1 }
    static func open() -> OpaquePointer {
        var handle: OpaquePointer?
        precondition(sqlite3_open(":memory:", &handle) == SQLITE_OK)
        sqlite3_exec(handle, "CREATE TABLE domain_day (day INTEGER NOT NULL, name TEXT NOT NULL, allowed INTEGER NOT NULL, blocked INTEGER NOT NULL, PRIMARY KEY (day, name)) WITHOUT ROWID;", nil, nil, nil)
        return handle!
    }
    static func rows(_ db: OpaquePointer, day: Int) -> [String: [Int]] {
        var statement: OpaquePointer?; var out: [String: [Int]] = [:]
        sqlite3_prepare_v2(db, "SELECT name, allowed, blocked FROM domain_day WHERE day = ?", -1, &statement, nil)
        sqlite3_bind_int64(statement, 1, Int64(day))
        while sqlite3_step(statement) == SQLITE_ROW { out[String(cString: sqlite3_column_text(statement, 0))] = [Int(sqlite3_column_int64(statement, 1)), Int(sqlite3_column_int64(statement, 2))] }
        sqlite3_finalize(statement); return out
    }
    static func main() {
        let day = 20_000
        // The same batches through the in-memory rule and through the table end in the same rows, including past the daily limit
        // A fixed seed, so a failure can be repeated; the failing case is printed by `check`'s line number and the seed below
        var generator = SeededGenerator(seed: UInt64(CommandLine.arguments.dropFirst().first.flatMap { UInt64($0) } ?? 20261225))
        for (names, batches, size) in [(40, 30, 25), (700, 60, 200), (1500, 40, 400)] {
            let db = open(); var reference: [String: (allowed: Int, blocked: Int)] = [:]
            for _ in 0..<batches {
                var taken: [(name: String, allowed: Int, blocked: Int)] = []
                for _ in 0..<size { taken.append(("host\(Int.random(in: 0..<names, using: &generator)).example.com", Int.random(in: 0...6, using: &generator), Int.random(in: 0...3, using: &generator))) }
                reference = DomainHistory.merge(day: day, existing: reference, taken: taken)
                DomainHistoryTable.add(taken, day: day, limit: DomainHistory.perDayLimit, to: db)
            }
            let stored = rows(db, day: day)
            check(stored.count == reference.count)
            check(reference.allSatisfy { stored[$0.key] == [$0.value.allowed, $0.value.blocked] })
            check(stored.keys.filter { !$0.isEmpty }.count <= DomainHistory.perDayLimit)
            // Nothing is lost: the totals are what was counted
            check(stored.values.reduce(0) { $0 + $1[0] + $1[1] } == reference.values.reduce(0) { $0 + $1.allowed + $1.blocked })
            sqlite3_close(db)
        }
        // Other days are never touched, and an empty batch writes nothing
        let db = open()
        DomainHistoryTable.add([("a.example", 1, 0)], day: day - 1, limit: 500, to: db)
        DomainHistoryTable.add([("a.example", 2, 1), ("b.example", 0, 3), ("a.example", 1, 0)], day: day, limit: 500, to: db)
        check(rows(db, day: day - 1) == ["a.example": [1, 0]])
        check(rows(db, day: day) == ["a.example": [3, 1], "b.example": [0, 3]])             // repeated names in one batch are added together
        DomainHistoryTable.add([], day: day, limit: 500, to: db)
        check(rows(db, day: day).count == 2)
        // The fold rule on a small limit: the least used go to "other", ties to the name that sorts last
        let small = open()
        DomainHistoryTable.add([("a", 5, 0), ("b", 1, 0), ("c", 1, 0), ("d", 9, 0)], day: day, limit: 2, to: small)
        check(rows(small, day: day) == ["a": [5, 0], "d": [9, 0], "": [2, 0]])
        // Three way tie for the last slot: the names that sort last are folded, the first one stays
        let tie = open()
        DomainHistoryTable.add([("a", 1, 0), ("b", 1, 0), ("c", 1, 0), ("d", 4, 0)], day: day, limit: 2, to: tie)
        check(rows(tie, day: day) == ["a": [1, 0], "d": [4, 0], "": [2, 0]])
        sqlite3_close(tie)
        // A failure rolls everything back and leaves no transaction open
        let broken = open()
        DomainHistoryTable.add([("x", 1, 0)], day: day, limit: 500, to: broken)
        sqlite3_exec(broken, "CREATE TRIGGER stop BEFORE INSERT ON domain_day WHEN NEW.name = 'bad' BEGIN SELECT RAISE(ABORT, 'no'); END;", nil, nil, nil)
        check(!DomainHistoryTable.add([("y", 2, 0), ("bad", 1, 0)], day: day, limit: 500, to: broken))
        check(rows(broken, day: day) == ["x": [1, 0]])                                            // "y" was not kept
        check(sqlite3_get_autocommit(broken) != 0)                                                // nothing is left open
        check(DomainHistoryTable.add([("z", 3, 1)], day: day, limit: 500, to: broken))
        check(rows(broken, day: day) == ["x": [1, 0], "z": [3, 1]])
        sqlite3_close(broken)
        sqlite3_close(small); sqlite3_close(db)
        print("Domain history table checks passed: \(count)")
    }
}
