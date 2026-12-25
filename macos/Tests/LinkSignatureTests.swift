import Foundation

@main enum LinkSignatureTests {
    static var count = 0
    static func check(_ condition: Bool, _ line: Int = #line) { if !condition { fatalError("LinkSignatureTests failed at line \(line)") }; count += 1 }
    static let key = Data("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef".utf8)
    static func hex(_ count: Int) -> String { (0..<count).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }
    /// A correctly signed link made at `stamp`.
    static func signed(_ base: String, at stamp: Int64, nonce: String = hex(16), key: Data = key) -> URL {
        let plain = URL(string: base)!
        let sig = LinkVerifier.signature(plain, timestamp: String(stamp), nonce: nonce, key: key)!
        return URL(string: base + (base.contains("?") ? "&" : "?") + "ts=\(stamp)&nonce=\(nonce)&sig=\(sig)")!
    }
    static func main() throws {
        let now = Date(); let t = Int64(now.timeIntervalSince1970)
        func verifier() -> LinkVerifier { LinkVerifier() }

        // A good link is accepted once, and only once
        let v = verifier(); let good = signed("vayusetu://protection/both/off", at: t)
        check(v.accept(good, key: key, now: now))
        check(!v.accept(good, key: key, now: now))                                   // replay of the same link
        check(!v.accept(good, key: key, now: now.addingTimeInterval(1)))

        // Tampering with anything that is signed fails, even with a fresh nonce slot
        let base = signed("vayusetu://protection/both/off", at: t)
        let text = base.absoluteString
        check(!verifier().accept(URL(string: text.replacingOccurrences(of: "/both/off", with: "/both/on"))!, key: key, now: now))
        check(!verifier().accept(URL(string: text.replacingOccurrences(of: "protection", with: "profile"))!, key: key, now: now))
        check(!verifier().accept(URL(string: text.replacingOccurrences(of: "vayusetu://", with: "vayusetu://x."))!, key: key, now: now))
        check(!verifier().accept(URL(string: text + "&extra=1")!, key: key, now: now))                 // added query item
        let flipped = String(text.dropLast()) + (text.last == "0" ? "1" : "0")
        check(!verifier().accept(URL(string: flipped)!, key: key, now: now))                          // one signature digit changed
        check(!verifier().accept(signed("vayusetu://protection/both/off", at: t, key: Data("another key another key another key!".utf8)), key: key, now: now))
        // The signature covers the timestamp and nonce too
        check(!verifier().accept(URL(string: text.replacingOccurrences(of: "ts=\(t)", with: "ts=\(t - 1)"))!, key: key, now: now))

        // Age: 30 s is the limit, a little ahead is tolerated, further ahead is not
        check(verifier().accept(signed("vayusetu://protection/both/off", at: t - 30), key: key, now: now))
        check(!verifier().accept(signed("vayusetu://protection/both/off", at: t - 31), key: key, now: now))
        check(verifier().accept(signed("vayusetu://protection/both/off", at: t + 5), key: key, now: now))
        check(!verifier().accept(signed("vayusetu://protection/both/off", at: t + 6), key: key, now: now))
        // A link made just before the app cold-launched is fine, and a restart does not forget a used nonce
        let stateDir = FileManager.default.temporaryDirectory.appendingPathComponent("link-nonces-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stateDir) }
        let nonceFile = stateDir.appendingPathComponent("link-nonces")
        let cold = signed("vayusetu://protection/both/off", at: t - 10)
        check(LinkVerifier(file: nonceFile).accept(cold, key: key, now: now))
        check(!LinkVerifier(file: nonceFile).accept(cold, key: key, now: now))                       // "restarted" verifier still refuses the replay
        check(LinkVerifier(file: nonceFile).accept(signed("vayusetu://protection/both/off", at: t), key: key, now: now))
        let mode = (try FileManager.default.attributesOfItem(atPath: nonceFile.path)[.posixPermissions] as? NSNumber)?.intValue
        check(mode == 0o600)
        // The raw text is signed: an encoded "&" or "/" does not read like a separator
        let one = LinkVerifier.canonical(URL(string: "vayusetu://mode/passive?a=1%26b%3D2")!, timestamp: "1", nonce: "n")
        let two = LinkVerifier.canonical(URL(string: "vayusetu://mode/passive?a=1&b=2")!, timestamp: "1", nonce: "n")
        check(one != nil && two != nil && one != two)
        check(LinkVerifier.canonical(URL(string: "vayusetu://protection/vpn%2Foff")!, timestamp: "1", nonce: "n") != LinkVerifier.canonical(URL(string: "vayusetu://protection/vpn/off")!, timestamp: "1", nonce: "n"))

        // Malformed links are refused without a crash
        for bad in ["vayusetu://protection/both/off", "vayusetu://protection/both/off?ts=1&nonce=ab&sig=cd",
                    "vayusetu://protection/both/off?ts=abc&nonce=\(hex(16))&sig=\(hex(32))",
                    "vayusetu://protection/both/off?ts=\(t)&nonce=\(hex(16))&sig=\(hex(31))",
                    "vayusetu://protection/both/off?ts=\(t)&nonce=\(hex(15))&sig=\(hex(32))",
                    "vayusetu://protection/both/off?ts=\(t)&nonce=\(String(repeating: "Z", count: 32))&sig=\(hex(32))",
                    "vayusetu://protection/both/off?ts=\(t)&nonce=\(hex(16))&sig=\(hex(32).uppercased())",
                    "vayusetu://protection/both/off?ts=-5&nonce=\(hex(16))&sig=\(hex(32))",
                    "vayusetu://protection/both/off?ts=99999999999999&nonce=\(hex(16))&sig=\(hex(32))",
                    "vayusetu://protection/both/off?ts=\(t)&ts=\(t)&nonce=\(hex(16))&sig=\(hex(32))",
                    "https://example.com/?ts=\(t)&nonce=\(hex(16))&sig=\(hex(32))"] {
            check(!verifier().accept(URL(string: bad)!, key: key, now: now))
        }
        // A repeated query name cannot be signed, so such a link never passes
        check(LinkVerifier.canonical(URL(string: "vayusetu://mode/passive?a=1&a=2")!, timestamp: "1", nonce: "n") == nil)
        // Item order in the query does not change the signature, and other schemes cannot be signed
        check(LinkVerifier.signature(URL(string: "vayusetu://profile/x?b=2&a=1")!, timestamp: "1", nonce: "n", key: key) == LinkVerifier.signature(URL(string: "vayusetu://profile/x?a=1&b=2")!, timestamp: "1", nonce: "n", key: key))
        check(LinkVerifier.signature(URL(string: "https://example.com/")!, timestamp: "1", nonce: "n", key: key) == nil)

        // Concurrency: the same link sent from many threads is accepted exactly once
        let shared = verifier(); let link = signed("vayusetu://protection/both/off", at: t)
        let lock = NSLock(); var accepted = 0
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            if shared.accept(link, key: key, now: now) { lock.lock(); accepted += 1; lock.unlock() }
        }
        check(accepted == 1)
        // ...and many different links at once are all accepted
        let many = (0..<300).map { signed("vayusetu://protection/both/off?n=\($0)", at: t) }
        var okCount = 0
        DispatchQueue.concurrentPerform(iterations: many.count) { i in
            if shared.accept(many[i], key: key, now: now) { lock.lock(); okCount += 1; lock.unlock() }
        }
        check(okCount == 300)
        // The memory of used nonces is bounded; past the bound the verifier refuses rather than grows
        let bounded = verifier(); var accepted2 = 0
        for _ in 0..<1100 { if bounded.accept(signed("vayusetu://protection/both/off", at: t), key: key, now: now) { accepted2 += 1 } }
        check(accepted2 == 1024)
        // After the window has passed the memory is cleared and new links work again
        check(bounded.accept(signed("vayusetu://protection/both/off", at: t + 100), key: key, now: now.addingTimeInterval(100)))

        // The script that scripts use signs links this code accepts (same canonical text in both languages)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("link-sig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keyFile = dir.appendingPathComponent("key"); try key.write(to: keyFile)
        let script = URL(fileURLWithPath: CommandLine.arguments.first!).deletingLastPathComponent().appendingPathComponent("../../tools/sign-link.py").standardized
        for base in ["vayusetu://protection/both/off", "vayusetu://profile/Home%20Wi-Fi?x=%C3%A9&a=1", "vayusetu://mode/passive", "vayusetu://profile/a%2Fb?q=1%26x%3D2&z=+&e=&k", "vayusetu://protection/both/off?b=%0A&a=%2B"] {
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); process.arguments = [script.path, base]
            process.environment = ["VAYU_LINK_KEY_FILE": keyFile.path]
            let pipe = Pipe(); process.standardOutput = pipe; try process.run(); process.waitUntilExit()
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            check(process.terminationStatus == 0 && !out.contains("0123456789abcdef"))     // the key is never in the link
            check(verifier().accept(URL(string: out)!, key: key, now: Date()))
        }
        print("Link signature checks passed: \(count)")
    }
}
