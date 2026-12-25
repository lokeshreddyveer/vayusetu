import Foundation

@main struct FilterCatalogTests {
    static var count = 0
    static func check(_ condition: Bool, _ line: Int = #line) { if !condition { fatalError("FilterCatalogTests failed at line \(line)") }; count += 1 }
    static func main() {
        let all = FilterCatalog.all
        check(all.count >= 30)    // a broad, popular catalogue across four categories
        check(Set(all.map(\.url)).count == all.count && Set(all.map(\.name)).count == all.count)           // no duplicates
        check(all.allSatisfy { URL(string: $0.url)?.scheme == "https" && URL(string: $0.url)?.host != nil })  // HTTPS only
        check(all.allSatisfy { $0.approximateRules > 0 && $0.approximateRules <= FilterParser.domainLimit })    // each fits the per-list limit
        check(!all.contains { $0.url.contains("tif.txt") || $0.url.contains("gambling.txt") || $0.url.contains("pro.plus") })
        check(Set(FilterCatalog.defaults.map(\.name)) == ["HaGeZi Pro", "Anti-Malware (DandelionSprout)", "Peter Lowe’s ad servers", "uBlock badware risks"])
        check(FilterCatalog.entry(forURL: "https://small.oisd.nl/")?.name == "OISD Small" && FilterCatalog.entry(forURL: "https://example.invalid/") == nil)
        let groups = FilterCatalog.grouped()
        check(groups.map { $0.0 } == FilterCategory.allCases && groups.allSatisfy { !$0.1.isEmpty })
        check(groups.flatMap { $0.1 }.count == all.count)
        check(all.first { $0.name == "URLhaus malware" }?.sizeLabel == "~400 rules" && all.first { $0.name == "HaGeZi Light" }?.sizeLabel == "~56k rules")
        // Safari fitting: children of a blocked parent are dropped, user and allow rules always stay.
        func rule(_ d: String, _ a: FilterAction = .block, _ t: FilterTier = .subscription) -> FilterRule { try! FilterRule(domain: d, action: a, scope: .domainAndSubdomains, tier: t, source: "t") }
        let fit1 = try! SafariRuleCompiler.fit([rule("ads.example.com"), rule("example.com"), rule("other.org"), rule("a.b.other.org")])
        check(fit1.applied == 2 && fit1.candidates == 4)
        // An allow rule between a blocked parent and a deeper block keeps the deeper block (the most specific rule wins, in DNS and in Safari)
        let between = try! SafariRuleCompiler.fit([rule("example.com"), rule("cdn.example.com", .allow), rule("ads.cdn.example.com")])
        check(between.applied == 3)
        let siblings = try! SafariRuleCompiler.fit([rule("example.com"), rule("cdn.example.com", .allow), rule("ads.other.example.com")])
        check(siblings.applied == 2)                                                  // not under the allowed name, so the parent still covers it
        // A user rule comes after the page exceptions of a list, so such an exception cannot override it
        var pageRules = ContentRuleSet(); pageRules.allows = ["{\"trigger\":{\"url-filter\":\"EXCEPTION\"},\"action\":{\"type\":\"ignore-previous-rules\"}}"]
        pageRules.siteAllows = ["{\"trigger\":{\"url-filter\":\"SITEOFF\"},\"action\":{\"type\":\"ignore-previous-rules\"}}"]
        let ordered = String(data: try! SafariRuleCompiler.fit([rule("list.example"), rule("mine.example", .block, .user)], content: pageRules).data, encoding: .utf8)!
        let exception = ordered.range(of: "EXCEPTION")!.lowerBound
        check(ordered.range(of: "list\\\\.example")!.lowerBound < exception && exception < ordered.range(of: "mine\\\\.example")!.lowerBound)
        // "Turn blocking off for this site" still cancels the user's own rules: it is the very last
        check(ordered.range(of: "mine\\\\.example")!.lowerBound < ordered.range(of: "SITEOFF")!.lowerBound)
        let many = (0..<(SafariRuleCompiler.fitBudget + 500)).map { rule("host\($0).test.com".replacingOccurrences(of: "test.com", with: "site\($0).org")) } + [rule("keep.net", .allow), rule("mine.net", .block, .user)]
        let fit2 = try! SafariRuleCompiler.fit(many)
        check(fit2.applied == SafariRuleCompiler.fitBudget && fit2.candidates == many.count)
        check(String(data: fit2.data, encoding: .utf8)!.contains("keep\\\\.net") && String(data: fit2.data, encoding: .utf8)!.contains("mine\\\\.net"))
        // Page-element rules must never become whole-site blocks (this once blocked github.com, reddit.com and google.com)
        let mixed = "||ads.example.com^\ngithub.com##.sidebar-ad\nreddit.com#@#.promo\ngoogle.com#?#div:has(.x)\n##.banner\nwww.bbc.com#$#abort-on-property-read x\nwikipedia.org#%#//scriptlet('x')\n0.0.0.0 tracker.example.net\n"
        // AdGuard's "||host^|" means the same as "||host^": its exception must reach the engine
        let adguard = try! FilterParser.parse(Data("||a.example.com^\n@@||a.example.com^|\n||b.example.com^|\n".utf8), source: "ag")
        check(adguard.rules.count == 3 && adguard.rules.contains { $0.domain == "a.example.com" && $0.action == .allow } && adguard.rules.contains { $0.domain == "b.example.com" && $0.action == .block })
        // "$important" alone keeps a host rule; any other option still means a rule a domain filter cannot express
        let important = try! FilterParser.parse(Data("||c.example.com^$important\n@@||d.example.com^$important\n||e.example.com^$third-party\n||f.example.com^$important,third-party\n".utf8), source: "imp")
        check(Set(important.rules.map(\.domain)) == ["c.example.com", "d.example.com"] && important.rejected == 2)
        let parsedMixed = try! FilterParser.parse(Data(mixed.utf8), source: "t")
        check(Set(parsedMixed.rules.map(\.domain)) == ["ads.example.com", "tracker.example.net"] && parsedMixed.rejected >= 5)
        check((try? FilterDomain.normalize("github.com##.ad")) == nil && (try? FilterDomain.normalize("example.com#fragment")) == nil && (try? FilterDomain.normalize("example.com?x=1")) == nil)
        check((try? FilterDomain.normalize("ads.example.com")) == "ads.example.com")
        print("Filter catalogue checks passed: \(count)")
    }
}
