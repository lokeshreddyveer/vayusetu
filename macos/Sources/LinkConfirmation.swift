import AppKit
import Security

/// A vayusetu:// link can come from a web page, a mail or any program on this Mac. Anything that weakens protection waits for a click,
/// unless the link carries the local automation token: a random value in a file only this user can read, so a web page or a mail cannot supply it.
@MainActor enum LinkConfirmation {
    private static var tokenURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VayuSetuVPN", isDirectory: true).appendingPathComponent("link-token")
    }
    /// Creates the token file on first use. Test scripts read it and add `?token=<value>` to their links.
    @discardableResult static func ensureToken() -> String? {
        if let existing = try? String(contentsOf: tokenURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), existing.count >= 32 {
            // Someone may have loosened the file; only this user may read it.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let value = bytes.map { String(format: "%02x", $0) }.joined()
        let folder = tokenURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: tokenURL.path, contents: Data(value.utf8), attributes: [.posixPermissions: 0o600]) else { return nil }
        return value
    }
    private static func carriesToken(_ url: URL) -> Bool {
        guard let supplied = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "token" })?.value,
              let expected = ensureToken(), supplied.utf8.count == expected.utf8.count else { return false }
        // Compare every byte so the time taken does not say how much of a guess was right.
        return zip(supplied.utf8, expected.utf8).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
    private static var asking = false
    /// "Cancel" is the default button and answers Escape, so a stray Return or Escape never approves a request.
    static func approve(_ request: String, for url: URL) -> Bool {
        if carriesToken(url) { return true }
        // Links that arrive while one question is open are dropped, so a page cannot stack prompts or change what the open one is about.
        guard !asking else { return false }
        asking = true
        defer { asking = false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "A link wants VayuSetu to \(request)"
        alert.informativeText = "This came through a vayusetu:// link, from outside the app. Allow it only if you just asked for it."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Allow")
        NSApplication.shared.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }
}
