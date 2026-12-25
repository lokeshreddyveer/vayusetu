import Foundation
import Security

// Checks the UI-test isolation layer. The same file runs twice: built with -D DEBUG (isolation available) and without (a release build,
// where nothing may switch it on). A child run of this binary reports what StorageContext decided from its own launch arguments.

@main enum StorageContextTests {
    static var checks = 0
    // Everything this run put into the keychain or the temporary folder, so a failed check can remove it before exiting
    static var addedServices: [String] = []
    static var addedFolders: [URL] = []
    static func leaveNothingBehind() {
        for service in addedServices { SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary) }
        for folder in addedFolders { try? FileManager.default.removeItem(at: folder) }
    }
    static func check(_ condition: Bool, _ line: Int = #line) { if !condition { print("StorageContextTests failed at line \(line)"); leaveNothingBehind(); exit(1) }; checks += 1 }
    static func child(_ arguments: [String], environment: [String: String]) -> String {
        let process = Process(); process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--child"] + arguments; process.environment = environment
        let pipe = Pipe(); process.standardOutput = pipe
        try! process.run(); process.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func main() {
        if CommandLine.arguments.contains("--child") { print(StorageContext.id ?? "nil"); exit(0) }
        let good = "abcdef0123456789"
        let key = "VAYU_UI_TEST_CONTEXT"

#if DEBUG
        // Activation needs both the launch argument and a well-formed id
        check(child(["--ui-testing"], environment: [key: good]) == good)
        check(child([], environment: [key: good]) == "nil")                                  // the id alone does nothing
        check(child(["--ui-testing"], environment: [:]) == "nil")
        for bad in ["short", "ABCDEFGH12345678", "../../etc/passwd-aaaaaaaa", "has space in it 123", String(repeating: "a", count: 41), "abc/def/ghi/jkl", ""] {
            check(child(["--ui-testing"], environment: [key: bad]) == "nil")                  // an id that could escape a folder or a name is refused
        }
        check(StorageContext.id == nil)                                                       // this process was started without them
        check(StorageContext.name("app.vayusetu.ios") == "app.vayusetu.ios" && StorageContext.directory("VayuSetu") == "VayuSetu")
        check(StorageContext.defaults === UserDefaults.standard || StorageContext.defaults.dictionaryRepresentation().count == UserDefaults.standard.dictionaryRepresentation().count)
        check(StorageContext.owns(nil) && StorageContext.owns(["profileID": "x"]) && !StorageContext.owns([StorageContext.providerKey: good]))
        check(StorageContext.tagged(["a": 1]).count == 1)

        // An explicit activation (what the tunnel does with its saved configuration) changes every name, and only inside the context
        StorageContext.activate(good)
        check(StorageContext.id == good && StorageContext.isActive)
        check(StorageContext.name("app.vayusetu.ios") == "app.vayusetu.ios.uitest." + good)
        check(StorageContext.name("app.vayusetu.controld") != "app.vayusetu.controld")
        check(Vault.service.hasSuffix(".uitest." + good))                              // Keychain items move with it
        check(StorageContext.directory("VayuSetu") == "VayuSetu-UITest-" + good)
        let root = URL(fileURLWithPath: "/tmp/group", isDirectory: true)
        check(StorageContext.container(root).path == "/tmp/group/uitest-" + good && StorageContext.container(root).deletingLastPathComponent().path == root.path)
        check(StorageContext.owns([StorageContext.providerKey: good]) && !StorageContext.owns(nil) && !StorageContext.owns(["profileID": "x"]) && !StorageContext.owns([StorageContext.providerKey: "otherrun12345678"]))
        check(StorageContext.tagged(["a": 1])[StorageContext.providerKey] as? String == good)
        StorageContext.adopt(from: [StorageContext.providerKey: "otherrun12345678"]); check(StorageContext.id == "otherrun12345678")
        StorageContext.adopt(from: ["profileID": "x"]); check(StorageContext.id == nil)       // an entry without the key returns to the normal names

        // Preferences written in a run never reach the standard domain
        StorageContext.activate(good)
        let marker = "uitest-isolation-marker"
        StorageContext.defaults.set("run", forKey: marker)
        check(StorageContext.defaults.string(forKey: marker) == "run")
        check(UserDefaults.standard.object(forKey: marker) == nil)
        StorageContext.activate("otherrun12345678")
        check(StorageContext.defaults.object(forKey: marker) == nil)                           // and another run does not see it
        StorageContext.activate(good); UserDefaults.standard.removePersistentDomain(forName: "app.vayusetu.uitest." + good)
        StorageContext.activate("otherrun12345678"); UserDefaults.standard.removePersistentDomain(forName: "app.vayusetu.uitest.otherrun12345678")

        // The fingerprint sees real entries, ignores every test run's, and changes when a real one changes
        let prefix = "app.vayusetu.fingerprint-test\(UUID().uuidString.prefix(8).lowercased())"
        func addItem(_ service: String, _ value: String) { addedServices.append(service); SecItemAdd([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "a", kSecValueData as String: Data(value.utf8)] as CFDictionary, nil) }
        func removeItem(_ service: String) { SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary) }
        removeItem(prefix); removeItem(prefix + ".uitest." + good)
        addItem(prefix, "real"); addItem(prefix + ".uitest." + good, "test")
        let keychainLines = StoreFingerprint.keychain(servicePrefix: prefix)
        check(keychainLines.count == 1 && keychainLines[0].hasPrefix("keychain|" + prefix + "|a|") && !keychainLines[0].contains("real"))   // no secret value
        removeItem(prefix); removeItem(prefix + ".uitest." + good)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fp-" + UUID().uuidString, isDirectory: true); addedFolders.append(dir)
        let fpRoot = dir.appendingPathComponent("VayuSetu", isDirectory: true)
        try! FileManager.default.createDirectory(at: fpRoot.appendingPathComponent("VayuSetu-UITest-" + good), withIntermediateDirectories: true)
        try! "one".write(to: fpRoot.appendingPathComponent("profiles.json"), atomically: true, encoding: .utf8)
        try! "test".write(to: fpRoot.appendingPathComponent("VayuSetu-UITest-" + good + "/profiles.json"), atomically: true, encoding: .utf8)
        let domain = prefix
        func report(_ extra: String) -> StoreFingerprint.Report { StoreFingerprint.report(keychainPrefix: prefix, roots: [fpRoot], defaultsDomain: domain, extra: [extra]) }
        let before = report("vpn|x")
        check(before.lines.filter { $0.hasPrefix("file|") }.count == 1)                           // the test run's folder is ignored
        try! "two".write(to: fpRoot.appendingPathComponent("VayuSetu-UITest-" + good + "/profiles.json"), atomically: true, encoding: .utf8)
        check(report("vpn|x").digest == before.digest)                                           // test data may change freely
        try! "changed".write(to: fpRoot.appendingPathComponent("profiles.json"), atomically: true, encoding: .utf8)
        check(report("vpn|x").digest != before.digest)                                           // a real file changing is seen
        check(report("vpn|y").digest != report("vpn|x").digest)                                  // so is a changed VPN entry
        UserDefaults.standard.setPersistentDomain(["k": "v1"], forName: domain)
        let d1 = StoreFingerprint.defaults(domain: domain); UserDefaults.standard.setPersistentDomain(["k": "v2"], forName: domain)
        check(d1 != StoreFingerprint.defaults(domain: domain)); UserDefaults.standard.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: dir)
        // Cleanup removes one run's data (or every run's) and never a name without the marker
        check(TestDataCleanup.matches("app.vayusetu.ios.uitest." + good, id: good) && !TestDataCleanup.matches("app.vayusetu.ios.uitest.otherrun12345678", id: good))
        check(!TestDataCleanup.matches("app.vayusetu.ios", id: nil) && !TestDataCleanup.matches("app.vayusetu.ios", id: good) && TestDataCleanup.matches("VayuSetu-UITest-" + good, id: nil))
        check(!TestDataCleanup.matches("uitest-" + good + "-extra", id: good) && TestDataCleanup.matches("uitest-" + good, id: good))
        // Everything here lives under a unique prefix and temporary folders, so this test can never reach another app's data
        let unique = "app.vayusetu.cleanuptest\(UUID().uuidString.prefix(8).lowercased())"
        let mine = unique + ".uitest." + good, theirs = unique + ".uitest.otherrun12345678", real = unique, stranger = "com.example.stranger\(UUID().uuidString.prefix(8).lowercased()).uitest." + good
        for service in [mine, theirs, real, stranger] { removeItem(service); addItem(service, "x") }
        func present(_ service: String) -> Bool { SecItemCopyMatching([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary, nil) == errSecSuccess }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-" + UUID().uuidString, isDirectory: true); addedFolders.append(temp)
        let support = temp.appendingPathComponent("support"), container = temp.appendingPathComponent("group"), prefs = temp.appendingPathComponent("prefs")
        for folder in [support, container, prefs] { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for name in ["VayuSetu-UITest-" + good, "VayuSetu-UITest-otherrun12345678", "VayuSetu", "Other-UITest-" + good, "resolver-bootstrap.uitest." + good + ".json"] { try? FileManager.default.createDirectory(at: support.appendingPathComponent(name), withIntermediateDirectories: true) }
        for name in ["uitest-" + good, "uitest-otherrun12345678", "real"] { try? FileManager.default.createDirectory(at: container.appendingPathComponent(name), withIntermediateDirectories: true) }
        func names(_ url: URL) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []) }
        check(present(mine) && present(theirs) && present(real) && present(stranger))
        _ = TestDataCleanup.run(id: good, servicePrefix: unique, supportRoots: [support], containerRoots: [container], preferenceFolders: [prefs])
        check(!present(mine) && present(theirs) && present(real) && present(stranger))              // only this run's item went; another app's stayed
        check(names(support) == ["VayuSetu-UITest-otherrun12345678", "VayuSetu", "Other-UITest-" + good] && names(container) == ["uitest-otherrun12345678", "real"])
        _ = TestDataCleanup.run(id: nil, servicePrefix: unique, supportRoots: [support], containerRoots: [container], preferenceFolders: [prefs])
        check(!present(theirs) && present(real) && present(stranger))                                // every test run's went, the real one and the stranger stayed
        check(names(support) == ["VayuSetu", "Other-UITest-" + good] && names(container) == ["real"])
        removeItem(real); removeItem(stranger); try? FileManager.default.removeItem(at: temp)
#else
        // A release build: nothing switches it on, whatever the arguments, environment or saved entries say
        check(child(["--ui-testing"], environment: [key: good]) == "nil")
        StorageContext.activate(good)
        check(StorageContext.id == nil && !StorageContext.isActive)
        check(StorageContext.name("app.vayusetu.ios") == "app.vayusetu.ios" && !Vault.service.contains("uitest"))
        check(StorageContext.directory("VayuSetu") == "VayuSetu" && StorageContext.defaults === UserDefaults.standard)
        check(StorageContext.container(URL(fileURLWithPath: "/tmp/g")).path == "/tmp/g")
        check(StorageContext.tagged(["a": 1]).count == 1)
        // An entry made by a test run is never taken for the installed app's
        check(StorageContext.owns(["profileID": "x"]) && !StorageContext.owns([StorageContext.providerKey: good]))
#endif
        print("Storage context checks passed: \(checks)")
    }
}
