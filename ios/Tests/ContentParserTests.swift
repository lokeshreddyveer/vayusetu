import Foundation

@main struct ContentParserTests {
    static var count = 0
    static func check(_ condition: Bool, _ line: Int = #line) { if !condition { fatalError("ContentParserTests failed at line \(line)") }; count += 1 }
    static func parse(_ text: String) -> ContentRuleSet { ABPContentParser.parse(Data(text.utf8)) }
    static func object(_ json: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any] }
    static func main() {
        // Generic hiding is grouped into one rule
        let hides = parse("##.ad-banner\n##div#sponsor\n##.ad-banner\n")
        check(hides.hides.count == 1 && hides.blocks.isEmpty)
        let hide = object(hides.hides[0])
        check((hide["action"] as! [String: Any])["type"] as? String == "css-display-none")
        check(((hide["action"] as! [String: Any])["selector"] as! String) == ".ad-banner, div#sponsor")      // deduped, sorted
        check((hide["trigger"] as! [String: Any])["if-domain"] == nil)
        // Domain-specific hiding uses if-domain with a wildcard prefix; negation uses unless-domain
        let scoped = parse("news.example.com,other.org##.promo\n~good.com##.sticky\n")
        check(scoped.hides.count == 2)
        let triggers = scoped.hides.map { object($0)["trigger"] as! [String: Any] }
        check(triggers.contains { ($0["if-domain"] as? [String]) == ["*news.example.com", "*other.org"] })
        check(triggers.contains { ($0["unless-domain"] as? [String]) == ["*good.com"] })
        // Selectors Safari cannot do are counted, not converted
        let bad = parse("example.com##.a:-abp-has(.b)\n##.x:xpath(//div)\n##a:hover\n##.y::before\nexample.com#?#.z\nexample.com#@#.q\n##+js(set, a, b)\n")
        check(bad.hides.isEmpty && bad.unsupported >= 5)
        check(ABPContentParser.safeSelector("div.ad > a[href*=\"track\"]:not(.keep)") && !ABPContentParser.safeSelector("div[") && !ABPContentParser.safeSelector("a:hover"))

        // URL-pattern rules
        let net = parse("||ads.example.com/banners/*$third-party,image\n/ads/frame.\n|https://x.example.org/p.js|\n||tracker.net^$script,domain=a.com|b.com\n")
        check(net.blocks.count == 4 && net.allows.isEmpty)
        let first = object(net.blocks[0])
        let t1 = first["trigger"] as! [String: Any]
        check(t1["url-filter"] as? String == "^https?://([^/]+\\.)?ads\\.example\\.com/banners/.*")
        check(t1["load-type"] as? [String] == ["third-party"] && t1["resource-type"] as? [String] == ["image"])
        let regexes = net.blocks.map { (object($0)["trigger"] as! [String: Any])["url-filter"] as! String }
        check(regexes.contains("/ads/frame\\."))                       // unanchored substring
        check(regexes.contains("^https://x\\.example\\.org/p\\.js$"))   // | start and end anchors
        let scripted = net.blocks.map { object($0)["trigger"] as! [String: Any] }.first { ($0["url-filter"] as! String).contains("tracker") }!
        check(scripted["if-domain"] as? [String] == ["*a.com", "*b.com"] && scripted["resource-type"] as? [String] == ["script"])
        // Exceptions become ignore-previous-rules
        let allow = parse("@@||cdn.example.com/lib/*$script\n")
        check(allow.allows.count == 1 && (object(allow.allows[0])["action"] as! [String: Any])["type"] as? String == "ignore-previous-rules" && allow.blocks.isEmpty)
        // A plain ||domain^ belongs to the domain parser; regex rules and unsupported options are counted
        let skipped = parse("||plain.example.com^\n/banner\\d+/\n||a.example.com/x$redirect=noop.js\n||b.example.com/y$removeparam=utm\n||c.example.com/z$important\n! comment\n[Adblock Plus 2.0]\n")
        check(skipped.count == 0 && skipped.unsupported == 4)
        // Too-short patterns would match far too much
        check(parse("/a/\n").count == 0 && parse("*^\n").count == 0)
        // Every generated rule is valid JSON with a trigger and an action
        for json in hides.hides + scoped.hides + net.blocks + allow.allows { let o = object(json); check(o["trigger"] != nil && o["action"] != nil) }
        // Plain-domain lists and hosts files are domain rules only: no unanchored URL match, no hide rule from a comment banner
        let plain = parse("example.com\n1q.com\n0.0.0.0 ads.example.net\n127.0.0.1 tracker.example.org\n##########\n### Version Information #\n#\n")
        check(plain.count == 0 && plain.hides.isEmpty && plain.blocks.isEmpty)
        // File names stay URL rules, and hosts lines for other loopback addresses are skipped
        check(parse("adsbygoogle.js\nbanner.gif\n").blocks.count == 2)
        check(parse("127.0.1.1 ads.example.com\n").blocks.isEmpty)
        check(parse("Ads.Example.COM\nads.example.org.\n-ad-banner.\n").blocks.count == 1)
        // An id selector still hides, and a real path pattern is still a URL rule
        check(parse("###sponsor-box\n").hides.count == 1 && parse("/ads/frame.\n").blocks.count == 1)
        // AdGuard's "||host^|" is the same whole-domain rule as "||host^", so it is the domain parser's, not a URL rule
        check(parse("||a.example.com^|\n").count == 0 && parse("@@||a.example.com^|\n").count == 0)
        // Substring patterns that merely look like names stay URL rules; "#" comments never become rules; "^|" after a path keeps its end anchor
        check(parse("-ad-banner.\n").blocks.count == 1 && parse(".adserver.\n").blocks.count == 1)
        check(parse("#comment\n#=====\n").count == 0)
        let anchored = parse("||example.com/ads^|\n")
        check(anchored.blocks.count == 1 && (object(anchored.blocks[0])["trigger"] as! [String: Any])["url-filter"] as? String == "^https?://([^/]+\\.)?example\\.com/ads[/:?&=]$")
        // Limit
        let many = (0..<50).map { "||site\($0).example.com/ads/*$script" }.joined(separator: "\n")
        check(ABPContentParser.parse(Data(many.utf8), limit: 10).blocks.count == 10)
        // A plain host rule with only $important is a domain rule elsewhere: not counted as unsupported, not a URL rule
        let imp = parse("||ads.example.com^$important\n@@||ok.example.com^$important\n||x.example.com/path^$important\n")
        check(imp.unsupported == 1 && imp.blocks.isEmpty && imp.allows.isEmpty)
        print("Content parser checks passed: \(count)")
    }
}
