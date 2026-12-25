import Foundation

// The domain-precedence contract, checked on identical fixtures through every Swift decision path: the rule engine (explanations), the
// compiled DNS snapshot (including a round trip through its file format) and the compiled Safari rules (evaluated the way WebKit
// orders them: later rules override earlier ones, "ignore-previous-rules" cancels earlier blocks). The Go tunnel reads the same fixture.
// Safari limits: it sees whole URLs, so the check uses "https://<host>/" and cannot show allow versus no match, only blocked or not.

@main enum PrecedenceTests {
    static var checks = 0
    static func check(_ condition: Bool, _ message: @autoclosure () -> String, _ line: Int = #line) {
        if !condition { print("PrecedenceTests failed at line \(line): \(message())"); exit(1) }; checks += 1
    }
    static func main() throws {
        let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tests/Fixtures/precedence.json"
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any]
        for item in root["normalize"] as! [[String: String]] { check((try? FilterDomain.normalize(item["input"]!)) == item["host"]!, "normalize \(item["input"]!)") }
        for fixture in root["cases"] as! [[String: Any]] {
            let name = fixture["name"] as! String
            let rules: [FilterRule] = try (fixture["rules"] as! [[String: String]]).enumerated().map { index, spec in
                let user = spec["tier"] == "user"
                return try FilterRule(id: "r\(index)", domain: spec["domain"]!, action: spec["action"] == "allow" ? .allow : .block,
                                      scope: spec["scope"] == "exact" ? .exact : .domainAndSubdomains, tier: user ? .user : .subscription, source: user ? "User" : "List")
            }
            func entries(_ rules: [FilterRule]) -> [DNSRuleSnapshot.Entry] {
                rules.filter { $0.enabled != false }.map { DNSRuleSnapshot.Entry(domain: $0.domain, user: $0.tier == .user, block: $0.action == .block, exact: $0.scope == .exact, source: $0.source) }
            }
            let snapshot = DNSRuleSnapshot.build(from: entries(rules), securityLists: [])
            let reread = try DNSRuleSnapshot.decode(snapshot.encoded())
            check(reread == snapshot, "\(name): snapshot round trip")
            // The whole Safari path: plan, balance and compile into the six packages; a host is blocked if any package blocks it.
            let source = SafariRulesetPlanner.Source(url: "https://example.invalid/list.txt", rules: rules.filter { $0.tier == .subscription })
            let packages = try SafariRulesetPlanner.compileAll(SafariRulesetPlanner.plan(sources: [source], userRules: rules.filter { $0.tier == .user }), resourceBlocks: [])
            let compiledPackages = try packages.values.map { try JSONSerialization.jsonObject(with: $0.data) as! [[String: Any]] }
            func safariBlocks(_ host: String) -> Bool {
                compiledPackages.contains { compiled in
                    var blocked = false
                    for rule in compiled {
                        let trigger = rule["trigger"] as! [String: Any], action = (rule["action"] as! [String: Any])["type"] as! String
                        let expression = try! NSRegularExpression(pattern: trigger["url-filter"] as! String, options: [.caseInsensitive])
                        let url = "https://" + host + "/"
                        guard expression.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil else { continue }
                        if action == "block" { blocked = true } else if action == "ignore-previous-rules" { blocked = false }
                    }
                    return blocked
                }
            }
            for (host, want) in fixture["expect"] as! [String: String] {
                let dns = snapshot.decide(host), again = reread.decide(host)
                let expectedDNS: DNSRuleSnapshot.Decision = want == "block" ? .block : want == "allow" ? .allow : .noMatch
                check(dns == expectedDNS && again == expectedDNS, "\(name): DNS \(host) wanted \(want), got \(dns)")
                // Rule engine: the winning rule's action, nil for no match (hosts the engine cannot normalize, such as bare TLDs, are skipped)
                if let engine = try? RuleEngine.match(host, rules: rules) { check(want != "none" && (engine.rule.action == .block) == (want == "block"), "\(name): engine \(host)") }
                else { check(want == "none" || (try? FilterDomain.normalize(host)) == nil, "\(name): engine found nothing for \(host)") }
                check(safariBlocks(host) == (want == "block"), "\(name): Safari \(host) wanted \(want)")
            }
        }
        // A snapshot with no user rules keeps the older file formats, and an old file still reads as list-only rules
        let listOnly = DNSRuleSnapshot.build(from: [.init(domain: "example.com", user: false, block: true, exact: false, source: "L")], securityLists: [])
        check(listOnly.encoded().prefix(8) == DNSRuleSnapshot.magic, "list-only snapshot keeps the version 1 format")
        let withUser = DNSRuleSnapshot.build(from: [.init(domain: "example.com", user: true, block: true, exact: false, source: "User")], securityLists: [])
        check(withUser.encoded().prefix(8) == DNSRuleSnapshot.magicV3, "user rules use the version 3 format")
        print("Precedence checks passed: \(checks)")
    }
}
