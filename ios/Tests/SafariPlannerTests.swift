import Foundation

@main struct SafariPlannerTests {
    static var count = 0
    static func check(_ condition: Bool, _ line: Int = #line) { if !condition { fatalError("SafariPlannerTests failed at line \(line)") }; count += 1 }
    static func rule(_ d: String, _ a: FilterAction = .block, _ t: FilterTier = .subscription) -> FilterRule { try! FilterRule(domain: d, action: a, scope: .domainAndSubdomains, tier: t, source: "t") }
    static func url(_ name: String) -> String { FilterCatalog.all.first { $0.name == name }!.url }
    static func main() {
        // Ownership comes from the catalogue category and a few named lists
        func owner(_ name: String) -> SafariExtensionID { let e = FilterCatalog.all.first { $0.name == name }!; return SafariRulesetPlanner.owner(ofListNamed: e.name, category: e.category) }
        check(owner("HaGeZi Pro") == .ads && owner("Peter Lowe’s ad servers") == .privacy && owner("Anti-Malware (DandelionSprout)") == .security)
        check(owner("NoCoin (cryptojacking)") == .security && owner("Social media (StevenBlack)") == .social && owner("Smart TV tracking") == .privacy)
        check(owner("Adult content (StevenBlack)") == .custom)
        check(SafariRulesetPlanner.owner(ofListNamed: nil, category: nil) == .custom)   // unknown / user-added list

        let plan = SafariRulesetPlanner.plan(sources: [
            .init(url: url("HaGeZi Pro"), rules: [rule("ads.example.com"), rule("keep.example.org", .allow)]),
            .init(url: url("NoCoin (cryptojacking)"), rules: [rule("coin.example.net")]),
            .init(url: "https://example.invalid/list.txt", rules: [rule("custom-list.example.io")])
        ], userRules: [rule("mine.example.dev", .block, .user), rule("allowed.example.com", .allow, .user)])
        func domains(_ id: SafariExtensionID, _ a: FilterAction = .block) -> Set<String> { Set((plan[id] ?? []).filter { $0.action == a }.map(\.domain)) }
        check(domains(.ads) == ["ads.example.com"] && domains(.security) == ["coin.example.net"])
        check(domains(.custom) == ["custom-list.example.io", "mine.example.dev"])
        check(owner("Crypto miners & scams (Blocklist Project)") == .security && owner("EasyPrivacy (domains)") == .privacy && owner("EasyList (domains)") == .ads && owner("Tracking (Blocklist Project)") == .privacy)
        check(owner("French · Liste FR") == .ads)
        check(domains(.privacy).isEmpty && domains(.social).isEmpty && domains(.annoyances).isEmpty)
        // Exceptions reach every extension
        for id in SafariExtensionID.allCases { check(domains(id, .allow) == ["keep.example.org", "allowed.example.com"]) }

        // Compile: an extension with only exceptions gets the empty placeholder and counts nothing
        let compiled = try! SafariRulesetPlanner.compileAll(plan, resourceBlocks: [.font])
        check(compiled[.ads]!.applied == 3 && compiled[.privacy]!.applied == 0 && compiled[.social]!.applied == 0)
        check(String(data: compiled[.privacy]!.data, encoding: .utf8)!.contains("vayusetu-no-rules"))
        check(!String(data: compiled[.privacy]!.data, encoding: .utf8)!.contains("\"^$\""))        // the old placeholder blocked every page
        // The placeholder is valid JSON whose filter is exactly the unmatchable one
        let parsed = try! JSONSerialization.jsonObject(with: SafariRuleCompiler.placeholder) as! [[String: Any]]
        check(((parsed[0]["trigger"] as! [String: Any])["url-filter"] as! String) == SafariRuleCompiler.placeholderFilter)
        check(compiled[.custom]!.applied == 2 + 2 + 1)      // two blocks, two exceptions, one font rule
        check(String(data: compiled[.custom]!.data, encoding: .utf8)!.contains("\"font\""))
        check(!String(data: compiled[.ads]!.data, encoding: .utf8)!.contains("\"font\""))

        // Overflow from a big Ads list moves into idle extensions instead of being cut off, duplicates are dropped, short domains win
        var bigAds: [FilterRule] = (0..<(SafariRuleCompiler.fitBudget + 300)).map { rule("host\($0).adsbig.org") }
        bigAds.append(rule("host0.adsbig.org"))                       // duplicate
        let bigPlan: [SafariExtensionID: [FilterRule]] = [.ads: bigAds]
        let balanced = SafariRulesetPlanner.balance(bigPlan)
        check(balanced[.ads]!.count == SafariRuleCompiler.fitBudget)
        check(balanced[.annoyances]!.count == 300)
        check(balanced.values.reduce(0) { $0 + $1.count } == SafariRuleCompiler.fitBudget + 300)
        let shortWins = SafariRulesetPlanner.balance([.ads: (0..<(SafariRuleCompiler.fitBudget + 5)).map { rule("longer-host-name\($0).example.org") } + [rule("a.io")]])
        check(shortWins[.ads]!.contains { $0.domain == "a.io" })
        // A domain several lists agree on outranks a shorter one only one list has, even when it is long and would otherwise be cut
        let agreed = rule("very-long-famous-ad-network-name.com")
        let crowd = (0..<(SafariRuleCompiler.fitBudget + 50)).map { rule("t\($0).io") }
        let ranking = SafariRulesetPlanner.balance([.ads: crowd + [agreed], .privacy: [agreed]])
        check(ranking.values.flatMap { $0 }.filter { $0.domain == agreed.domain }.count == 1)       // kept once
        check(ranking[.ads]!.contains { $0.domain == agreed.domain })                                // and in the extension that is full, not cut

        // A name that three or more enabled lists agree on (in either list format) stays in a full extension ahead of a crowd of short names
        // only one list has; the boost comes from the lists in the plan, so with two lists agreeing it does not apply
        func listRule(_ d: String, _ scope: FilterScope, _ list: String) -> FilterRule { try! FilterRule(domain: d, action: .block, scope: scope, tier: .subscription, source: list) }
        let famousWhole = listRule("famous-long-network-name.com", .domainAndSubdomains, "list A")
        let famousExactB = listRule("famous-long-network-name.com", .exact, "list B"), famousExactC = listRule("famous-long-network-name.com", .exact, "list C")
        let three = SafariRulesetPlanner.balance([.ads: crowd + [famousWhole], .privacy: [famousExactB], .security: [famousExactC]])
        check(three[.ads]!.contains { $0.domain == famousWhole.domain })      // three different lists, two list formats: kept in the full extension
        check(three.values.flatMap { $0 }.filter { $0.domain == famousWhole.domain }.count == 1)   // the exact copies add nothing beside the whole-domain block
        let two = SafariRulesetPlanner.balance([.ads: crowd + [famousWhole], .privacy: [famousExactB]])
        check(!two[.ads]!.contains { $0.domain == famousWhole.domain })       // only two lists: no boost, cut from it (spills to an idle extension)
        // One list that names a host twice (or the user's own rule) is not several lists agreeing
        let sameList = SafariRulesetPlanner.balance([.ads: crowd + [famousWhole, listRule("famous-long-network-name.com", .exact, "list A")], .privacy: [try! FilterRule(domain: "famous-long-network-name.com", action: .block, scope: .exact, tier: .user, source: "User")]])
        check(!sameList[.ads]!.contains { $0.domain == famousWhole.domain && $0.scope == .domainAndSubdomains })   // (the user's own exact rule does stay)

        // Page rules: routed by list, ordered resource blocks -> URL blocks -> hides -> domain rules -> exceptions, valid JSON, counted
        var easy = ContentRuleSet(); easy.blocks = ["{\"action\":{\"type\":\"block\"},\"trigger\":{\"url-filter\":\"^https?://x\\\\.example/ads/.*\"}}"]
        easy.hides = ["{\"action\":{\"selector\":\".ad\",\"type\":\"css-display-none\"},\"trigger\":{\"url-filter\":\".*\"}}"]
        easy.allows = ["{\"action\":{\"type\":\"ignore-previous-rules\"},\"trigger\":{\"url-filter\":\"^https?://ok\\\\.example/.*\"}}"]
        let sources = [SafariRulesetPlanner.Source(url: url("HaGeZi Pro"), rules: [rule("ads.example.com")], content: easy), SafariRulesetPlanner.Source(url: url("Fanboy Annoyances"), rules: [], content: easy)]
        let contentPlan = SafariRulesetPlanner.planContent(sources: sources, siteExceptions: ["broken.example.com"])
        check(contentPlan[.ads]!.blocks.count == 1 && contentPlan[.annoyances]!.hides.count == 1 && contentPlan[.privacy]!.siteAllows.count == 1 && contentPlan[.privacy]!.allows.count == 0)   // site exception reaches every extension, apart from the lists' own
        let withContent = try! SafariRulesetPlanner.compileAll(SafariRulesetPlanner.plan(sources: sources, userRules: []), resourceBlocks: [.script], content: contentPlan)
        let adsJSON = try! JSONSerialization.jsonObject(with: withContent[.ads]!.data) as! [[String: Any]]
        let kinds = adsJSON.map { (($0["action"] as! [String: Any])["type"] as! String) }
        check(kinds == ["block", "css-display-none", "block", "ignore-previous-rules", "ignore-previous-rules"])
        check(withContent[.ads]!.applied == 5)           // URL block + hide + domain rule + the list's exception + the site exception
        check(withContent[.annoyances]!.applied > 0 && withContent[.privacy]!.applied == 0)   // only exceptions: placeholder
        check(SafariRulesetPlanner.siteException("broken.example.com")!.contains("*broken.example.com"))

        // A name under an already blocked parent is dropped everywhere; an exact-scope parent does not cover children
        let nested = SafariRulesetPlanner.balance([.ads: [rule("example.com"), rule("deep.ads.example.com")], .privacy: [rule("other.org"), rule("x.other.org")]])
        check(Set(nested.values.flatMap { $0 }.map(\.domain)) == ["example.com", "other.org"])

        // An allow rule between a blocked parent and a deeper block keeps the deeper block, in whichever extension the allow is
        let withAllow: [SafariExtensionID: [FilterRule]] = [.ads: [rule("example.com"), rule("ads.cdn.example.com")], .privacy: [rule("cdn.example.com", .allow)]]
        check(SafariRulesetPlanner.balance(withAllow).values.flatMap { $0 }.contains { $0.domain == "ads.cdn.example.com" })
        let withoutAllow: [SafariExtensionID: [FilterRule]] = [.ads: [rule("example.com"), rule("ads.cdn.example.com")]]
        check(!SafariRulesetPlanner.balance(withoutAllow).values.flatMap { $0 }.contains { $0.domain == "ads.cdn.example.com" })

        // A user's block survives overlap with a list: it replaces the list's copy, and a blocked parent in a list does not cover it
        let overlap = SafariRulesetPlanner.balance([.ads: [rule("x.com")], .custom: [rule("x.com", .block, .user)]]).values.flatMap { $0 }.filter { $0.domain == "x.com" }
        check(overlap.count == 1 && overlap[0].tier == .user)
        let userUnderParent = SafariRulesetPlanner.balance([.ads: [rule("example.com")], .custom: [rule("sub.example.com", .block, .user)]]).values.flatMap { $0 }
        check(userUnderParent.contains { $0.domain == "sub.example.com" && $0.tier == .user })

        // An extension that holds only page rules still receives the allows, so a user allow can cancel a URL-pattern block there
        let pageOnly = SafariRulesetPlanner.balance([.ads: [rule("ads.example.org")], .annoyances: [], .custom: [rule("ok.example.com", .allow, .user)]], contentCounts: [.annoyances: 3])
        check(pageOnly[.annoyances]?.contains { $0.domain == "ok.example.com" && $0.action == .allow } == true)
        // When an extension is over budget, the user's blocks stay and list rules go first
        // Everything over budget: list rules that rank higher by name length fill the room first, but the user's blocks must still survive
        var crowded: [SafariExtensionID: [FilterRule]] = [.custom: (1...20).map { rule("a\($0).org") } + (1...3).map { rule("mine-user-rule\($0).org", .block, .user) }]
        crowded[.ads] = (1...20).map { rule("b\($0).org") }
        let trimmed = SafariRulesetPlanner.balance(crowded, budget: 2).values.flatMap { $0 }
        check((1...3).allSatisfy { n in trimmed.contains { $0.domain == "mine-user-rule\(n).org" } })
        check(trimmed.filter { $0.tier == .subscription }.count < 40)                                 // and list rules really were dropped

        // Identifiers and files are stable
        check(SafariExtensionID.allCases.map(\.rawValue) == ["ads", "privacy", "security", "social", "annoyances", "custom"])
        check(SafariExtensionID.ads.bundleSuffix == "safariads" && SafariExtensionID.custom.fileName == "safari-rules-custom.json")
        print("Safari planner checks passed: \(count)")
    }
}
