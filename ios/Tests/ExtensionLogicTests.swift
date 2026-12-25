import Foundation

/// The parts of the extensions that can be checked without the system: the Shortcut inbox that holds a request until the app is ready,
/// and the clean-up of old rule copies in the content blocker.
@main struct ExtensionLogicTests {
    static var count = 0
    static func check(_ condition: Bool, _ line: Int = #line) { if !condition { fatalError("ExtensionLogicTests failed at line \(line)") }; count += 1 }
    @MainActor static func inbox() {
        // A request that arrives before the app is ready waits, and is delivered once when the handler is set
        var received: [ProtectionShortcut] = []
        ProtectionActionInbox.handler = nil
        ProtectionActionInbox.post(.networkOff)
        check(received.isEmpty)
        ProtectionActionInbox.handler = { received.append($0) }
        check(received == [.networkOff])
        ProtectionActionInbox.handler = { received.append($0) }                        // setting it again does not deliver the old one twice
        check(received == [.networkOff])
        // Afterwards requests go straight through
        ProtectionActionInbox.post(.vpnOn); ProtectionActionInbox.post(.adblockOff)
        check(received == [.networkOff, .vpnOn, .adblockOff])
        // Only the latest waiting request is kept (the user asked for the last thing last)
        ProtectionActionInbox.handler = nil
        ProtectionActionInbox.post(.dnsOnly); ProtectionActionInbox.post(.networkOff)
        var late: [ProtectionShortcut] = []
        ProtectionActionInbox.handler = { late.append($0) }
        check(late == [.networkOff])
        ProtectionActionInbox.handler = nil
    }
    static func cleanup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("blocker-copies-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = 1_800_000_000
        func make(_ name: String) { FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data("[]".utf8)) }
        let old = "\(now - 61)-\(UUID().uuidString).json", edge = "\(now - 60)-\(UUID().uuidString).json", fresh = "\(now - 5)-\(UUID().uuidString).json"
        for name in [old, edge, fresh, "notes.txt", "weird.json", "x-1.json", "\(now - 600)-copy.txt"] { make(name) }
        // Even a file whose own dates are brand new is removed when its name says it is old: the name is the age
        ContentBlockerRequestHandler.removeStaleSnapshots(in: folder, now: now)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        check(!left.contains(old))                                                      // older than a minute: removed
        check(left.contains(edge) && left.contains(fresh))                              // a minute or less: kept
        check(left.contains("notes.txt") && left.contains("weird.json") && left.contains("x-1.json") && left.contains("\(now - 600)-copy.txt"))   // names that are not ours stay
    }
    @MainActor static func main() throws {
        inbox()
        try cleanup()
        print("Extension logic checks passed: \(count)")
    }
}
