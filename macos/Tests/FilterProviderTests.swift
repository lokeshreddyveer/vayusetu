import Foundation
import NetworkExtension

/// A flow built by hand has no system identifier, so give it one.
final class TestFlow: NEFilterFlow {
    private let own = UUID()
    override var identifier: UUID { own }
}

@main enum FilterProviderTests {
    static var count = 0
    static func check(_ value: Bool, _ line: Int = #line) { precondition(value, "Provider check failed at \(line)"); count += 1 }
    static func main() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        func store(_ name: String, connected: Bool = true) -> FilterStore {
            let folder = base.appendingPathComponent(name)       // one folder per store: it keeps its lists and usage beside its rules
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return FilterStore(storageURL: folder.appendingPathComponent("filter.json"), clientAvailable: { connected })
        }
        let info = FlowInfo(app: "test.application", appName: "Test", host: "example.com", port: "443", proto: "TCP", outbound: true)
        let s = store("balanced")
        for _ in 0..<331 { _ = s.decide(NEFilterFlow(), info) }
        check(s.pendingQuestions().count == 1)
        check(s.resolve(s.pendingQuestions()[0].id, settings: false, remember: true))
        check(s.pendingQuestions().isEmpty)
        check(s.currentRules().count == 1 && s.currentRules()[0].action == .block)
        _ = s.decide(NEFilterFlow(), info)
        check(s.pendingQuestions().isEmpty && s.recent(after: 0).last?.verdict == .block)
        // Explicit blocks override the trusted-system baseline.
        var apple = info; apple.app = "com.apple.test"; apple.appleSigned = true
        s.setRules([NetRule(app: apple.app, host: "*", port: "*", action: .block)])
        _ = s.decide(NEFilterFlow(), apple)
        check(s.recent(after: 0).last?.verdict == .block)
        // An identifier that looks like a system app conveys no trust.
        let spoof = store("spoof")
        apple.appleSigned = false
        _ = spoof.decide(NEFilterFlow(), apple)
        check(spoof.pendingQuestions().count == 1)
        // GUI unavailable: no orphaned paused flows.
        let unattended = store("unattended", connected: false)
        _ = unattended.decide(NEFilterFlow(), info)
        check(unattended.pendingQuestions().isEmpty && unattended.recent(after: 0).last?.verdict == .allow)
        // The unattended choice is explicit. Allow is the default and says so; Block stops the flow; both are listed with the reason and counted.
        check(FilterSettings().unavailableAction == .allow)
        check(unattended.recent(after: 0).last?.reason == "VayuSetu could not ask")
        let unattendedAllowed = (try? JSONDecoder().decode(FilterUsage.self, from: JSONEncoder().encode(FilterUsage())))
        check(unattendedAllowed != nil)
        let closed = store("closed", connected: false)
        var failClosed = FilterSettings(); failClosed.unavailableAction = .block
        closed.setSettings(failClosed)
        _ = closed.decide(NEFilterFlow(), info)
        let blockedFlow = closed.recent(after: 0).last
        check(blockedFlow?.verdict == .block && blockedFlow?.reason == "VayuSetu could not ask" && closed.pendingQuestions().isEmpty)
        _ = closed.decide(NEFilterFlow(), info)
        check(closed.currentUsage().unattendedBlocked == 2 && (closed.currentUsage().unattendedAllowed ?? 0) == 0 && closed.currentUsage().unattendedLast != nil)
        check(unattended.currentUsage().unattendedAllowed == 1 && (unattended.currentUsage().unattendedBlocked ?? 0) == 0)
        // Explicit rules and block lists still decide first, whichever way the unattended choice goes: the choice covers only what nothing else covers.
        closed.setRules([NetRule(app: info.app, host: "*", port: "*", action: .allow)])
        _ = closed.decide(NEFilterFlow(), info)
        check(closed.recent(after: 0).last?.verdict == .allow && closed.recent(after: 0).last?.reason == nil && closed.currentUsage().unattendedBlocked == 2)
        // An ordinary question is untouched when someone can answer, and settings saved before this existed read back as Allow.
        let attended = store("attended", connected: true)
        failClosed.unavailableAction = .block; attended.setSettings(failClosed)
        _ = attended.decide(NEFilterFlow(), info)
        check(attended.pendingQuestions().count == 1 && (attended.currentUsage().unattendedBlocked ?? 0) == 0)
        // Apple-signed shells and interpreters are not trusted for being Apple's, whatever version suffix or capitalisation their name carries
        for tool in ["curl", "Python", "python3", "python3.12", "perl5.38", "ssh", "scp", "rsync", "zsh", "tclsh8.5", "nscurl"] { check(!AppleSignedTrust.isTrustedByDefault(appName: tool)) }
        check(!AppleSignedTrust.isTrustedByDefault(appName: "tool", identifier: "com.apple.python3"))
        check(!AppleSignedTrust.isTrustedByDefault(appName: "x", identifier: "com.apple.curl"))
        check(AppleSignedTrust.isTrustedByDefault(appName: "Safari", identifier: "com.apple.Safari"))
        check(!AppleSignedTrust.isTrustedByDefault(appName: "helper", identifier: "helper"))                  // Apple-signed but outside Apple's identifier namespace
        check(!AppleSignedTrust.isTrustedByDefault(appName: "tclsh8.5", identifier: "com.tcltk.tclsh"))
        for tool in ["ipptool", "ldapmodify", "snmpset", "xsltproc", "gh", "pip3", "gem", "irb", "xcodebuild", "lldb"] { check(!AppleSignedTrust.isTrustedByDefault(appName: tool, identifier: "com.apple." + tool)) }
        // Where the running program lives decides before its name does: copying or renaming a tool changes neither the path it runs from nor its signing identifier
        let safari = "/System/Applications/Safari.app/Contents/MacOS/Safari"
        check(AppleSignedTrust.isTrustedByDefault(appName: "Safari", identifier: "com.apple.Safari", path: safari))
        check(AppleSignedTrust.isTrustedByDefault(appName: "trustd", identifier: "com.apple.trustd", path: "/usr/libexec/trustd"))
        check(AppleSignedTrust.isTrustedByDefault(appName: "nsurlsessiond", identifier: "com.apple.nsurlsessiond", path: "/usr/libexec/nsurlsessiond"))
        check(AppleSignedTrust.isTrustedByDefault(appName: "mDNSResponder", identifier: "com.apple.mDNSResponder", path: "/usr/sbin/mDNSResponder"))
        check(AppleSignedTrust.isTrustedByDefault(appName: "softwareupdated", identifier: "com.apple.softwareupdated", path: "/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/XPCServices/softwareupdated.xpc/Contents/MacOS/softwareupdated"))
        for path in ["/usr/bin/ping", "/usr/bin/curl", "/bin/sh", "/sbin/ping6", "/usr/sbin/tcpdump", "/usr/sbin/sshd", "/Library/Developer/CommandLineTools/usr/bin/git",
                     "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild", "/System/Library/Frameworks/Ruby.framework/Versions/2.6/usr/bin/ruby",
                     "/System/Library/Filesystems/ftp.fs/Contents/Resources/mount_ftp", "/usr/libexec/cups/backend/socket", "/System/Volumes/Data/tmp/Safari.app/Contents/MacOS/Safari", "/tmp/X.app/Contents/MacOS/whois", "/tmp/X.app/Contents/MacOS/ping", "/Applications/Evil.app/Contents/MacOS/whois", "/tmp/Safari.app/Contents/MacOS/Helper", "/tmp/curl", "/tmp/Safari.app/Contents/Resources/curl", "/Users/x/foo", "", "relative/path",
                     "/System/Library/CoreServices/../../../tmp/evil"] {
            check(!AppleSignedTrust.isTrustedByDefault(appName: "Safari", identifier: "com.apple.Safari", path: path))
        }
        check(AppleSignedTrust.isTrustedByDefault(appName: "Xcode", identifier: "com.apple.dt.Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode", bundled: true))   // an app outside /System is trusted for its own main executable
        check(!AppleSignedTrust.isTrustedByDefault(appName: "Xcode", identifier: "com.apple.dt.Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode"))   // ...but only when its signature seals a bundle Info.plist
        check(!AppleSignedTrust.isTrustedByDefault(appName: "whois", identifier: "com.apple.whois", path: "/tmp/whois.app/Contents/MacOS/whois", bundled: false))   // a tool copied into a folder named after it
        check(AppleSignedTrust.isTrustedByDefault(appName: "Safari", identifier: "com.apple.Safari", path: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari"))
        check(!AppleSignedTrust.isTrustedByDefault(appName: "ping", identifier: "com.apple.ping", path: "/System/Volumes/Preboot/Cryptexes/OS/usr/bin/ping"))
        check(!AppleSignedTrust.isTrustedByDefault(appName: "x", identifier: "com.apple.x", path: "/System/Volumes/Preboot/Cryptexes/OS/../../../../tmp/x"))
        check(AppleSignedTrust.isTrustedByDefault(appName: "Installer", identifier: "com.apple.installer", path: "/System/Library/CoreServices/Installer.app/Contents/MacOS/Installer"))
        check(!AppleSignedTrust.isTrustedByDefault(appName: "tool", identifier: "com.apple.python3.12", path: "/usr/libexec/x"))   // a dotted version number is not the tool's name
        for daemon in ["smbd", "netbiosd", "cupsd"] { check(AppleSignedTrust.isTrustedByDefault(appName: daemon, identifier: "com.apple." + daemon, path: "/usr/sbin/" + daemon)) }
        for name in ["curl", "renamed", "Safari"] { check(!AppleSignedTrust.isTrustedByDefault(appName: name, identifier: "com.apple.curl", path: "/usr/libexec/" + name)) }   // a renamed copy keeps its signing identifier
        for name in ["ldapsearch", "ldapmodify", "snmpset", "snmpbulkwalk", "sshd-session", "sftp-server", "ssh-keysign", "mount_url", "mount_ftp", "ftp-proxy", "tftpd", "javac", "java_home", "PlistBuddy", "MiniTerm"] {
            check(!AppleSignedTrust.isTrustedByDefault(appName: name, identifier: "com.apple." + name, path: "/usr/libexec/" + name))
        }
        for name in ["Safari", "Mail", "Finder", "Dock", "Siri", "Software Update", "SystemUIServer", "Captive Network Assistant"] {   // names that begin like a denied family or sit next to one
            check(AppleSignedTrust.isTrustedByDefault(appName: name, identifier: "com.apple." + name.replacingOccurrences(of: " ", with: ""), path: "/System/Library/CoreServices/" + name + ".app/Contents/MacOS/" + name))
        }
        for app in ["Safari", "mDNSResponder", "softwareupdated", "Mail"] { check(AppleSignedTrust.isTrustedByDefault(appName: app)) }
        // When nobody is left to answer, the waiting connection gets the configured unattended action (here Block), and is listed with the reason
        attended.releaseAll()
        check(attended.pendingQuestions().isEmpty && attended.recent(after: 0).last?.verdict == .block && attended.recent(after: 0).last?.reason == "VayuSetu could not ask" && attended.currentUsage().unattendedBlocked == 1)
        let legacy = try JSONDecoder().decode(FilterSettings.self, from: Data("{\"askMode\":true}".utf8))
        check(legacy.unavailableAction == .allow)
        let legacyFlow = try JSONDecoder().decode(FlowRecord.self, from: Data("{\"id\":1,\"time\":0,\"app\":\"a\",\"appName\":\"A\",\"host\":\"h\",\"port\":\"1\",\"proto\":\"TCP\",\"outbound\":true,\"verdict\":\"allow\"}".utf8))
        check(legacyFlow.reason == nil)
        // Switching approval off resolves all existing questions.
        var settings = FilterSettings(); settings.askMode = false
        spoof.setSettings(settings)
        check(spoof.pendingQuestions().isEmpty)
        // Changing a rule invalidates an earlier session-only response.
        let session = store("session")
        _ = session.decide(NEFilterFlow(), info)
        _ = session.resolve(session.pendingQuestions()[0].id, settings: true, remember: false)
        session.setRules([])
        _ = session.decide(NEFilterFlow(), info)
        check(session.pendingQuestions().count == 1)
        // Block lists beat an ordinary allow rule; a rule that names the app and allows it wins.
        let lists = store("lists")
        lists.setSettings({ var x = FilterSettings(); x.askMode = false; return x }())
        lists.setLists([NetList(name: "Ads", kind: .block, entries: ["ads.example.com"]), NetList(name: "Mine", kind: .allow, entries: ["fine.example.com"])])
        var adHost = info; adHost.host = "cdn.ads.example.com"
        _ = lists.decide(NEFilterFlow(), adHost)
        check(lists.recent(after: 0).last?.verdict == .block && lists.recent(after: 0).last?.list == "Ads")
        lists.setRules([NetRule(app: "*", host: "ads.example.com", port: "*", action: .allow)])
        _ = lists.decide(NEFilterFlow(), adHost)
        check(lists.recent(after: 0).last?.verdict == .block)
        lists.setRules([NetRule(app: info.app, host: "ads.example.com", port: "*", action: .allow)])
        _ = lists.decide(NEFilterFlow(), adHost)
        check(lists.recent(after: 0).last?.verdict == .allow)
        check(lists.currentUsage().lists["Ads"]?.count == 2)
        // An allow list lets a connection through without a question, and records which list did.
        let asking = store("asking")
        asking.setLists([NetList(name: "Mine", kind: .allow, entries: ["fine.example.com"])])
        var fine = info; fine.host = "fine.example.com"
        _ = asking.decide(NEFilterFlow(), fine)
        check(asking.pendingQuestions().isEmpty && asking.recent(after: 0).last?.list == "Mine")
        // Block-all: everything blocked except an allow list or an allow rule.
        let lockdown = store("lockdown")
        lockdown.setSettings({ var x = FilterSettings(); x.mode = .blockAll; return x }())
        lockdown.setLists([NetList(name: "Mine", kind: .allow, entries: ["fine.example.com"])])
        lockdown.setRules([NetRule(app: info.app, host: "ruled.example.com", port: "*", action: .allow)])
        var ruled = info; ruled.host = "ruled.example.com"
        _ = lockdown.decide(NEFilterFlow(), info); check(lockdown.recent(after: 0).last?.verdict == .block)
        _ = lockdown.decide(NEFilterFlow(), fine); check(lockdown.recent(after: 0).last?.verdict == .allow)
        _ = lockdown.decide(NEFilterFlow(), ruled); check(lockdown.recent(after: 0).last?.verdict == .allow)
        var appleApp = info; appleApp.appleSigned = true
        _ = lockdown.decide(NEFilterFlow(), appleApp); check(lockdown.recent(after: 0).last?.verdict == .block)
        check(lockdown.pendingQuestions().isEmpty)
        // Passive: no questions; the choice is saved as a rule once per app, and rules still win.
        let quiet = store("quiet")
        quiet.setSettings({ var x = FilterSettings(); x.mode = .passive; x.passiveAction = .block; return x }())
        _ = quiet.decide(NEFilterFlow(), info)
        check(quiet.pendingQuestions().isEmpty && quiet.recent(after: 0).last?.verdict == .block && quiet.currentRules().count == 1 && quiet.currentRules()[0].group == "Passive")
        _ = quiet.decide(NEFilterFlow(), info)
        check(quiet.currentRules().count == 1 && quiet.currentUsage().rules[quiet.currentRules()[0].id.uuidString]?.count == 2)
        quiet.setRules([NetRule(app: info.app, host: "*", port: "*", action: .allow)])
        _ = quiet.decide(NEFilterFlow(), info); check(quiet.recent(after: 0).last?.verdict == .allow)
        // Passive without saved rules; and the Apple-signed switch.
        let forgetful = store("forgetful")
        forgetful.setSettings({ var x = FilterSettings(); x.mode = .passive; x.passiveCreatesRules = false; return x }())
        _ = forgetful.decide(NEFilterFlow(), info); check(forgetful.currentRules().isEmpty)
        let strict = store("strict")
        strict.setSettings({ var x = FilterSettings(); x.allowAppleSigned = false; return x }())
        _ = strict.decide(NEFilterFlow(), appleApp)
        check(strict.pendingQuestions().count == 1)
        // Incoming connections follow their own setting and are never asked about.
        let inbound = store("inbound")
        var incoming = info; incoming.outbound = false
        _ = inbound.decide(NEFilterFlow(), incoming); check(inbound.recent(after: 0).last?.verdict == .allow && inbound.pendingQuestions().isEmpty)
        inbound.setSettings({ var x = FilterSettings(); x.inboundAction = .block; return x }())
        _ = inbound.decide(NEFilterFlow(), incoming); check(inbound.recent(after: 0).last?.verdict == .block)
        _ = inbound.decide(NEFilterFlow(), info); check(inbound.pendingQuestions().count == 1)
        // Byte counting adds to the right history entry, and only when switched on.
        let counting = store("counting")
        counting.setSettings({ var x = FilterSettings(); x.askMode = false; x.countTraffic = true; return x }())
        let flowA = TestFlow(), flowB = TestFlow()
        _ = counting.decide(flowA, info); _ = counting.decide(flowB, info)
        counting.addBytes(flowA, inbound: true, count: 1000); counting.addBytes(flowA, inbound: false, count: 50); counting.addBytes(flowB, inbound: true, count: 7)
        let seen = counting.recent(after: 0)
        check(seen[0].bytesIn == 1000 && seen[0].bytesOut == 50 && seen[1].bytesIn == 7 && seen[1].bytesOut == nil)
        let uncounted = store("uncounted"); uncounted.setSettings({ var x = FilterSettings(); x.askMode = false; return x }())
        let flowC = TestFlow(); _ = uncounted.decide(flowC, info); uncounted.addBytes(flowC, inbound: true, count: 9)
        check(uncounted.recent(after: 0).last?.bytesIn == nil)
        // Lists and usage survive a restart.
        let reloaded = store("lists"); reloaded.load()
        check(reloaded.currentLists().count == 2)
        // A scoped answer keeps the chosen rule; a session rule does not survive a restart.
        let scoped = store("scoped")
        _ = scoped.decide(NEFilterFlow(), info)
        let ask = scoped.pendingQuestions()[0]
        check(scoped.resolve(ask.id, settings: false, remember: false, rule: AlertRule.make(for: ask, allow: false, scope: .domain, lifetime: .forever)))
        check(scoped.currentRules().count == 1 && scoped.currentRules()[0].host == "example.com" && scoped.currentRules()[0].app == info.app)
        let sessioned = store("sessioned")
        _ = sessioned.decide(NEFilterFlow(), info)
        let ask2 = sessioned.pendingQuestions()[0]
        check(sessioned.resolve(ask2.id, settings: true, remember: false, rule: AlertRule.make(for: ask2, allow: true, scope: .app, lifetime: .restart)))
        check(sessioned.currentRules().count == 1)
        let afterRestart = store("sessioned"); afterRestart.load()
        check(afterRestart.currentRules().isEmpty)
        // If the filter is stopped (or the app goes away), every paused connection is let through and nothing stays waiting.
        let stopping = store("stopping")
        for k in 0..<5 { var i = info; i.app = "app.\(k)"; _ = stopping.decide(TestFlow(), i) }
        check(stopping.pendingQuestions().count == 5)
        stopping.releaseAll()
        check(stopping.pendingQuestions().isEmpty)
        // The audit trail is written shortly after an event, off the decision path, and is complete once flushed.
        let audited = store("audited")
        audited.setRules([NetRule(app: "*", host: "example.com", port: "*", action: .block)]); audited.setSettings(FilterSettings())
        audited.writeAudit()
        let auditFile = base.appendingPathComponent("audited").appendingPathComponent("audit.json")
        check((try? Data(contentsOf: auditFile)).map { $0.count > 10 } == true)
        // Large rule sets are decided quickly (the old code took several milliseconds per connection with 5,000 rules).
        let crowded = store("crowded")
        crowded.setSettings({ var x = FilterSettings(); x.askMode = false; return x }())
        crowded.setRules((0..<5000).map { NetRule(app: "*", host: $0 % 2 == 0 ? "t\($0).example" : "*.w\($0).example", port: "*", action: .block) })
        let started = Date()
        for k in 0..<2000 { var i = info; i.host = "h\(k).site.net"; _ = crowded.decide(TestFlow(), i) }
        check(Date().timeIntervalSince(started) < 2.0)
        print("Filter provider checks passed: \(count)")
    }
}
