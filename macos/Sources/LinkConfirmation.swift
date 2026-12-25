import AppKit
import Security

/// A vayusetu:// link can come from a web page, a mail or any program on this Mac. Anything that weakens protection waits for a click,
/// unless the link is signed with the local link key: a random value in a file only this user can read, so a web page or a mail cannot sign one.
/// The key is never put in a link (see LinkSignature.swift); scripts sign each link with tools/sign-link.py.
@MainActor enum LinkConfirmation {
    private static var tokenURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VayuSetuVPN", isDirectory: true).appendingPathComponent("link-token")
    }
    /// Creates the token file on first use. It is the key for signed links; scripts read it inside tools/sign-link.py and never pass it to another program.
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
    private static let verifier = LinkVerifier(file: tokenURL.deletingLastPathComponent().appendingPathComponent("link-nonces"))
    private static func carriesValidSignature(_ url: URL) -> Bool {
        guard let key = ensureToken() else { return false }
        return verifier.accept(url, key: Data(key.utf8))
    }
    private static var asking = false
    /// "Cancel" is the default button and answers Escape, so a stray Return or Escape never approves a request.
    static func approve(_ request: String, for url: URL) -> Bool {
        if carriesValidSignature(url) { return true }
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
