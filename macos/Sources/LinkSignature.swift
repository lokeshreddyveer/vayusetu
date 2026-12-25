import CryptoKit
import Foundation

/// Checks that a vayusetu:// link was made by a program that can read the local link key, without the key ever travelling in the link.
/// The key itself must not be passed to `open`, because every user on the Mac can read a running program's arguments.
/// A link carries `ts` (seconds since 1970), `nonce` (16 random bytes as hex) and `sig`, an HMAC-SHA256 of the request:
///
///     vayusetu-link-v1 \n host \n path \n ts \n nonce \n name=value&name=value   (the other query items, sorted by name)
///
/// A signature only counts once: the nonce is consumed when it is accepted, so the same link cannot be used twice, a link older than
/// 30 seconds is refused, and the consumed nonces are kept in a small 0600 file so a restart does not forget them. A link that
/// cold-launches the app is therefore fine: it only needs to be fresh and unused.
final class LinkVerifier: @unchecked Sendable {
    static let maximumAge: Int64 = 30
    static let maximumAhead: Int64 = 5
    private static let maximumRemembered = 1024
    private let lock = NSLock()
    private var used: [String: Int64] = [:]
    private let file: URL?
    /// `file` keeps consumed nonces across restarts; without one (tests) they live in memory only.
    init(file: URL? = nil) {
        self.file = file
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            let pair = line.split(separator: " ")
            if pair.count == 2, pair[0].count == 32, let when = Int64(pair[1]) { used[String(pair[0])] = when }
        }
    }
    private func persist() {
        guard let file else { return }
        let text = used.map { "\($0.key) \($0.value)" }.sorted().joined(separator: "\n")
        let temporary = file.appendingPathExtension("tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return }
        _ = try? FileManager.default.replaceItemAt(file, withItemAt: temporary)
    }

    /// The text that is signed, or nil when the link is not shaped like a request this scheme can sign.
    static func canonical(_ url: URL, timestamp: String, nonce: String) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme?.lowercased() == "vayusetu" else { return nil }
        // The text is built from the raw, still percent-encoded pieces, so "a=1%26b" and "a=1&b" cannot read the same way.
        var rest: [(name: String, text: String)] = []
        for item in (parts.percentEncodedQuery ?? "").split(separator: "&", omittingEmptySubsequences: true) {
            let name = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0]
            if !["sig", "ts", "nonce"].contains(String(name)) { rest.append((String(name), String(item))) }
        }
        if Set(rest.map(\.name)).count != rest.count { return nil }          // a repeated name is ambiguous, so it is not signable
        let query = rest.sorted { Array($0.name.utf8).lexicographicallyPrecedes(Array($1.name.utf8)) }.map(\.text).joined(separator: "&")
        return ["vayusetu-link-v1", (parts.percentEncodedHost ?? "").lowercased(), parts.percentEncodedPath, timestamp, nonce, query].joined(separator: "\n")
    }
    static func signature(_ url: URL, timestamp: String, nonce: String, key: Data) -> String? {
        guard let text = canonical(url, timestamp: timestamp, nonce: nonce) else { return nil }
        let mac = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key))
        return mac.map { String(format: "%02x", $0) }.joined()
    }
    private static func bytes(hex: String) -> Data? {
        guard hex.count % 2 == 0, hex.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }) else { return nil }
        var out = Data(); var index = hex.startIndex
        while index < hex.endIndex { let next = hex.index(index, offsetBy: 2); out.append(UInt8(hex[index..<next], radix: 16)!); index = next }
        return out
    }

    /// True once, for a link whose signature, age and nonce are all good. Never logs or returns anything about why a link failed.
    func accept(_ url: URL, key: Data, now: Date = Date()) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = parts.queryItems else { return false }
        func value(_ name: String) -> String? { let all = items.filter { $0.name == name }; return all.count == 1 ? all[0].value : nil }
        guard let stamp = value("ts"), let nonce = value("nonce"), let sig = value("sig"),
              nonce.count == 32, sig.count == 64, stamp.count <= 12, let when = Int64(stamp), when > 0,
              let nonceBytes = Self.bytes(hex: nonce), nonceBytes.count == 16, let sigBytes = Self.bytes(hex: sig),
              let text = Self.canonical(url, timestamp: stamp, nonce: nonce) else { return false }
        let current = Int64(now.timeIntervalSince1970)
        guard current - when <= Self.maximumAge, when - current <= Self.maximumAhead else { return false }
        // HMAC's own check compares in constant time.
        guard HMAC<SHA256>.isValidAuthenticationCode(sigBytes, authenticating: Data(text.utf8), using: SymmetricKey(data: key)) else { return false }
        lock.lock(); defer { lock.unlock() }
        used = used.filter { current - $0.value <= Self.maximumAge + Self.maximumAhead + 5 }
        guard used[nonce] == nil, used.count < Self.maximumRemembered else { return false }
        used[nonce] = when
        persist()
        return true
    }
}
