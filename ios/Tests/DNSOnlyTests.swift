import Foundation
import Network

@main struct DNSOnlyTests {
    static var count = 0
    static func check(_ condition: Bool, _ line: Int = #line) { if !condition { fatalError("DNSOnlyTests failed at line \(line)") }; count += 1 }

    /// IPv4/UDP datagram from 198.18.0.1:`port` to `destination`:`destinationPort` carrying `payload`.
    static func datagram(payload: [UInt8], port: UInt16 = 51_000, destination: [UInt8] = DNSTunnelAddress.serverBytes, destinationPort: UInt16 = 53, proto: UInt8 = 17, flagsFragment: [UInt8] = [0x40, 0]) -> Data {
        let udp = 8 + payload.count, total = 20 + udp
        var p = [UInt8](repeating: 0, count: total)
        p[0] = 0x45; p[2] = UInt8(total >> 8); p[3] = UInt8(total & 255); p[6] = flagsFragment[0]; p[7] = flagsFragment[1]; p[8] = 64; p[9] = proto
        p.replaceSubrange(12..<16, with: [198, 18, 0, 1]); p.replaceSubrange(16..<20, with: destination)
        p[20] = UInt8(port >> 8); p[21] = UInt8(port & 255); p[22] = UInt8(destinationPort >> 8); p[23] = UInt8(destinationPort & 255)
        p[24] = UInt8(udp >> 8); p[25] = UInt8(udp & 255)
        p.replaceSubrange(28..<total, with: payload)
        return Data(p)
    }
    static let query: [UInt8] = [0xab, 0xcd, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0, 7, 101, 120, 97, 109, 112, 108, 101, 3, 99, 111, 109, 0, 0, 1, 0, 1]

    static func main() async throws {
        // Query parsing
        let parsed = DNSPacketCodec.parseQuery(datagram(payload: query))
        check(parsed?.payload == Data(query) && parsed?.sourcePort == 51_000 && parsed?.source == [198, 18, 0, 1])
        check(DNSPacketCodec.parseQuery(datagram(payload: query, destination: [8, 8, 8, 8])) == nil)
        check(DNSPacketCodec.parseQuery(datagram(payload: query, destinationPort: 853)) == nil)
        check(DNSPacketCodec.parseQuery(datagram(payload: query, proto: 6)) == nil)
        check(DNSPacketCodec.parseQuery(datagram(payload: query, flagsFragment: [0x20, 0])) == nil)   // more fragments
        check(DNSPacketCodec.parseQuery(datagram(payload: query, flagsFragment: [0x00, 1])) == nil)   // fragment offset
        check(DNSPacketCodec.parseQuery(datagram(payload: Array(query.prefix(8)))) == nil)             // shorter than a DNS header
        check(DNSPacketCodec.parseQuery(Data([0x60, 0, 0, 0])) == nil && DNSPacketCodec.parseQuery(Data()) == nil)
        var truncated = datagram(payload: query); truncated.removeLast(5)
        check(DNSPacketCodec.parseQuery(truncated) == nil)

        // Response construction and checksums
        let answer: [UInt8] = [0xab, 0xcd, 0x81, 0x80] + [UInt8](repeating: 0, count: 8)
        let reply = DNSPacketCodec.response(for: parsed!, payload: Data(answer))!
        let r = [UInt8](reply)
        check(r.count == 28 + answer.count && r[0] == 0x45 && r[9] == 17)
        check(Array(r[12..<16]) == DNSTunnelAddress.serverBytes && Array(r[16..<20]) == [198, 18, 0, 1])
        check(DNSPacketCodec.checksum(Array(r[0..<20])) == 0)  // a valid header checksums to zero
        check(r[20] == 0 && r[21] == 53 && Int(r[22]) << 8 | Int(r[23]) == 51_000)
        let udp = Int(r[24]) << 8 | Int(r[25])
        check(udp == 8 + answer.count)
        let pseudo = Array(r[12..<20]) + [0, 17, UInt8(udp >> 8), UInt8(udp & 255)] + Array(r[20...])
        check(DNSPacketCodec.checksum(pseudo) == 0)
        check(Array(r[28...]) == answer)
        check(DNSPacketCodec.response(for: parsed!, payload: Data(repeating: 0, count: DNSPacketCodec.maximumPayload + 1)) == nil)
        check(DNSPacketCodec.response(for: parsed!, payload: Data(repeating: 0, count: 5)) == nil)
        // Odd-length payloads still checksum correctly
        let odd = DNSPacketCodec.response(for: parsed!, payload: Data(answer + [9]))!
        let o = [UInt8](odd); let oddUDP = Int(o[24]) << 8 | Int(o[25])
        check(DNSPacketCodec.checksum(Array(o[12..<20]) + [0, 17, UInt8(oddUDP >> 8), UInt8(oddUDP & 255)] + Array(o[20...])) == 0)

        // Fail-closed answer and reply validation
        let servfail = DNSPacketCodec.servfail(for: Data(query))!
        check(servfail.count == 12 && servfail[0] == 0xab && servfail[1] == 0xcd && servfail[2] & 0x80 != 0 && servfail[3] & 0x0f == 2)
        check(DNSPacketCodec.servfail(for: Data([1, 2])) == nil)
        check((try? DNSPacketCodec.validateReply(Data(answer), query: Data(query))) != nil)
        check((try? DNSPacketCodec.validateReply(Data([0, 0, 0x81, 0x80] + [UInt8](repeating: 0, count: 8)), query: Data(query))) == nil)  // wrong id
        check((try? DNSPacketCodec.validateReply(Data([0xab, 0xcd, 0x01, 0x00] + [UInt8](repeating: 0, count: 8)), query: Data(query))) == nil) // not a response

        // DoT framing
        let framed = DNSUpstreamWire.dotFrame(Data(query))
        check(framed.count == query.count + 2 && Int(framed[0]) << 8 | Int(framed[1]) == query.count)
        check(DNSUpstreamWire.parseDoT(Data()) == .incomplete && DNSUpstreamWire.parseDoT(framed.prefix(10)) == .incomplete)
        check(DNSUpstreamWire.parseDoT(framed) == .complete(Data(query)))
        check(DNSUpstreamWire.parseDoT(framed + Data([1, 2, 3])) == .complete(Data(query)))
        check(DNSUpstreamWire.parseDoT(Data([0, 4, 1, 2, 3, 4])) == .invalid)

        // DoH request and reply
        let request = String(decoding: DNSUpstreamWire.dohRequest(host: "dns.example", path: "/dns-query/abc", query: Data(query)), as: UTF8.self)
        check(request.hasPrefix("POST /dns-query/abc HTTP/1.1\r\nHost: dns.example\r\n") && request.contains("Content-Length: \(query.count)\r\n") && request.contains("Connection: close"))
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: \(answer.count)\r\n\r\n"
        let body = Data(answer)
        check(DNSUpstreamWire.parseDoH(Data(head.utf8)) == .incomplete)
        check(DNSUpstreamWire.parseDoH(Data(head.utf8) + body.prefix(5)) == .incomplete)
        check(DNSUpstreamWire.parseDoH(Data(head.utf8) + body) == .complete(body))
        check(DNSUpstreamWire.parseDoH(Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n".utf8)) == .invalid)
        check(DNSUpstreamWire.parseDoH(Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 20\r\n\r\n".utf8) + Data(repeating: 0, count: 20)) == .invalid)
        check(DNSUpstreamWire.parseDoH(Data("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) == .invalid)
        check(DNSUpstreamWire.parseDoH(Data("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\n\r\n".utf8)) == .invalid)
        check(DNSUpstreamWire.parseDoH(Data(repeating: 65, count: 20_000)) == .invalid)

        // Upstream configuration: bootstrap addresses are mandatory and validated
        let doh = try DNSUpstreamConfiguration(endpoint: URL(string: "https://dns.example/dns-query/abc")!, addresses: ["9.9.9.9", "2620:fe::fe"])
        check(doh.kind == .doh(path: "/dns-query/abc") && doh.host == "dns.example" && doh.addresses.count == 2)
        let dot = try DNSUpstreamConfiguration(endpoint: URL(string: "tls://dns.example")!, addresses: ["9.9.9.9"])
        check(dot.kind == .dot)
        check((try? DNSUpstreamConfiguration(endpoint: URL(string: "https://dns.example/q")!, addresses: [])) == nil)
        check((try? DNSUpstreamConfiguration(endpoint: URL(string: "https://dns.example/q")!, addresses: ["127.0.0.1"])) == nil)
        check((try? DNSUpstreamConfiguration(endpoint: URL(string: "http://dns.example/q")!, addresses: ["9.9.9.9"])) == nil)

        // Runtime: the in-flight bound drops excess queries and counts every event
        let runtime = DNSOnlyRuntime(upstream: DNSUpstreamClient(doh)) { _ in }
        runtime.stop()
        runtime.handle(datagram(payload: query))
        check(runtime.snapshot == DNSOnlyCounters())  // a stopped runtime observes nothing

        // Question parsing and the NXDOMAIN block response
        let q = DNSPacketCodec.question(of: Data(query))!
        check(q.name == "example.com" && q.type == 1 && q.end == query.count)
        let upper: [UInt8] = [0xab, 0xcd, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 3, 65, 68, 83, 3, 67, 79, 77, 0, 0, 28, 0, 1]
        check(DNSPacketCodec.question(of: Data(upper))?.name == "ads.com" && DNSPacketCodec.question(of: Data(upper))?.type == 28)
        check(DNSPacketCodec.question(of: Data([UInt8](query.prefix(14)))) == nil)                       // truncated name
        check(DNSPacketCodec.question(of: Data([0xab, 0xcd, 0x81, 0, 0, 1] + [UInt8](repeating: 0, count: 12))) == nil) // a response, not a query
        var pointer = query; pointer[12] = 0xc0
        check(DNSPacketCodec.question(of: Data(pointer)) == nil)                                          // compression is never valid here
        let blocked = [UInt8](DNSPacketCodec.blockedResponse(for: Data(query), questionEnd: q.end)!)
        check(blocked[0] == 0xab && blocked[1] == 0xcd && blocked[2] & 0x80 != 0 && blocked[3] & 0x0f == 3)   // QR, NXDOMAIN
        check(blocked[5] == 1 && blocked[7] == 0 && Array(blocked[12...]) == Array(query[12...]))             // question echoed, no answers
        check((try? DNSPacketCodec.validateReply(Data(blocked), query: Data(query))) != nil)
        // CNAME uncloaking: parse alias targets from a compressed reply
        func labels(_ name: String) -> [UInt8] { name.split(separator: ".").flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } + [0] }
        var alias: [UInt8] = [0x12, 0x34, 0x81, 0x80, 0, 1, 0, 2, 0, 0, 0, 0] + labels("metrics.example.com") + [0, 1, 0, 1]
        alias += [0xC0, 12, 0, 5, 0, 1, 0, 0, 0, 60]
        let target = labels("Collector.Tracker-CDN.net")
        alias += [UInt8(target.count >> 8), UInt8(target.count & 255)]
        let targetOffset = alias.count
        alias += target + [0xC0 | UInt8(targetOffset >> 8), UInt8(targetOffset & 255), 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 1, 2, 3, 4]
        check(DNSPacketCodec.cnameTargets(of: Data(alias)) == ["collector.tracker-cdn.net"])
        check(DNSPacketCodec.cnameTargets(of: Data([1, 2, 3])).isEmpty)
        for n in 0..<alias.count { _ = DNSPacketCodec.cnameTargets(of: Data(alias.prefix(n))) }       // no truncation may crash
        // DNS rebinding protection: a public name answered with a home-network address is replaced; local names and "blocked" answers are not
        func aReply(_ asked: String, _ ip: [UInt8]) -> Data { Data([0x12, 0x34, 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0] + labels(asked) + [0, 1, 0, 1, 0xC0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, UInt8(ip.count)] + ip) }
        check(DNSPacketCodec.addresses(of: aReply("evil.example.com", [192, 168, 1, 1])) == [[192, 168, 1, 1]])
        check(DNSRebinding.shouldBlock(name: "evil.example.com", reply: aReply("evil.example.com", [192, 168, 1, 1])))
        check(DNSRebinding.shouldBlock(name: "evil.example.com", reply: aReply("evil.example.com", [10, 0, 0, 5])))
        check(DNSRebinding.shouldBlock(name: "evil.example.com", reply: aReply("evil.example.com", [127, 0, 0, 1])))
        check(DNSRebinding.shouldBlock(name: "evil.example.com", reply: aReply("evil.example.com", [172, 20, 0, 1])))
        check(!DNSRebinding.shouldBlock(name: "example.com", reply: aReply("example.com", [93, 184, 216, 34])))
        check(!DNSRebinding.shouldBlock(name: "example.com", reply: aReply("example.com", [172, 32, 0, 1])))          // just outside 172.16/12
        check(!DNSRebinding.shouldBlock(name: "ads.example.com", reply: aReply("ads.example.com", [0, 0, 0, 0])))     // a resolver's own "blocked"
        check(!DNSRebinding.shouldBlock(name: "mac.tail1.ts.net", reply: aReply("mac.tail1.ts.net", [100, 64, 0, 3])))
        for local in ["printer", "nas.local", "router.lan", "x.home.arpa", "abc.plex.direct", "mac.tail1.ts.net", "Host.Internal."] {
            check(DNSRebinding.isExempt(local))
            check(!DNSRebinding.shouldBlock(name: local, reply: aReply(local, [192, 168, 1, 9])))
        }
        check(!DNSRebinding.isExempt("evil.example.com") && !DNSRebinding.isExempt("notlocal.com"))
        var v6 = [UInt8](repeating: 0, count: 16); v6[0] = 0xfd; v6[15] = 7
        check(DNSRebinding.isPrivate(v6) && !DNSRebinding.isPrivate([UInt8](repeating: 0, count: 16)) && !DNSRebinding.isPrivate([0x20, 0x01] + [UInt8](repeating: 0, count: 14)))
        check(DNSRebinding.isPrivate([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 192, 168, 0, 5]))
        let rebindReply = aReply("evil.example.com", [10, 1, 1, 1])
        for n in 0..<rebindReply.count { _ = DNSRebinding.shouldBlock(name: "evil.example.com", reply: rebindReply.prefix(n)) }   // no truncation may crash
        let cut = [UInt8](DNSPacketCodec.truncated(for: Data(query))!)
        check(cut[0] == 0xab && cut[2] & 0x80 != 0 && cut[2] & 0x02 != 0 && cut[3] & 0x0f == 0)           // oversize answer: QR + TC, NOERROR
        check(cut[5] == 1 && cut[7] == 0 && Array(cut[12...]) == Array(query[12...]))                       // question echoed, no answers

        // Rule snapshot: suffix, exact, allow-wins, encoding round trip
        func h(_ s: String) -> UInt64 { DNSRuleSnapshot.hash(s) }
        var rules = DNSRuleSnapshot()
        rules.blockSuffix = [h("ads.example"), h("tracker.net")]; rules.blockExact = [h("exact.org")]; rules.allowSuffix = [h("ok.tracker.net")]; rules.allowExact = [h("www.ads.example")]
        check(rules.decide("ads.example") == .block && rules.decide("x.y.ads.example") == .block)
        check(rules.decide("notads.example") == .noMatch && rules.decide("example") == .noMatch)
        check(rules.decide("exact.org") == .block && rules.decide("sub.exact.org") == .noMatch)           // exact entries do not cover subdomains
        check(rules.decide("www.ads.example") == .allow && rules.decide("ok.tracker.net") == .allow && rules.decide("a.ok.tracker.net") == .allow)
        check(rules.decide("tracker.net") == .block && rules.decide("other.tracker.net") == .block)
        check(DNSRuleSnapshot().decide("ads.example") == .noMatch && rules.decide("") == .noMatch)
        // Precedence contract (see Docs/Architecture/DNS-Rule-Precedence.md): the user's rules beat list rules; within a tier the rule with the
        // most labels wins; equally specific conflicts allow. ios/Tests/Fixtures/precedence.json covers the same ground for every engine.
        func snapshot(blockSuffix: [String] = [], blockExact: [String] = [], allowSuffix: [String] = [], allowExact: [String] = [],
                      userBlockSuffix: [String] = [], userAllowSuffix: [String] = []) -> DNSRuleSnapshot {
            var r = DNSRuleSnapshot()
            r.blockSuffix = Set(blockSuffix.map(h)); r.blockExact = Set(blockExact.map(h)); r.allowSuffix = Set(allowSuffix.map(h)); r.allowExact = Set(allowExact.map(h))
            r.userBlockSuffix = Set(userBlockSuffix.map(h)); r.userAllowSuffix = Set(userAllowSuffix.map(h))
            return r
        }
        let parentAllow = snapshot(blockSuffix: ["ads.example.com"], allowSuffix: ["example.com"])                       // the more specific list block wins
        check(parentAllow.decide("ads.example.com") == .block && parentAllow.decide("x.ads.example.com") == .block && parentAllow.decide("example.com") == .allow)
        let childAllow = snapshot(blockSuffix: ["example.com"], allowSuffix: ["ok.example.com"])                          // blocked parent, allowed subdomain
        check(childAllow.decide("ok.example.com") == .allow && childAllow.decide("a.ok.example.com") == .allow)
        check(childAllow.decide("example.com") == .block && childAllow.decide("other.example.com") == .block && childAllow.decide("x.other.example.com") == .block)
        let exactAllow = snapshot(blockSuffix: ["example.com"], allowExact: ["example.com"])                              // an exact allow covers only that name
        check(exactAllow.decide("example.com") == .allow && exactAllow.decide("www.example.com") == .block)
        let exactBlock = snapshot(blockExact: ["a.example.com"], allowSuffix: ["example.com"])                            // the exact block is more specific
        check(exactBlock.decide("a.example.com") == .block && exactBlock.decide("b.example.com") == .allow)
        let both = snapshot(blockSuffix: ["example.com"], blockExact: ["example.com"], allowSuffix: ["example.com"], allowExact: ["example.com"])
        check(both.decide("example.com") == .allow && both.decide("deep.sub.example.com") == .allow)                      // equally specific conflict: allow
        let mixedTie = snapshot(blockSuffix: ["a.example.com"], allowExact: ["a.example.com"])                            // exact allow ties with a suffix block on the name
        check(mixedTie.decide("a.example.com") == .allow && mixedTie.decide("x.a.example.com") == .block)
        let site = snapshot(blockSuffix: ["site", "ads.news.site", "tracker.news.site"], userAllowSuffix: ["news.site"])   // a Website Exception on news.site is a user rule
        check(site.decide("news.site") == .allow && site.decide("ads.news.site") == .allow && site.decide("cdn.tracker.news.site") == .allow)
        check(site.decide("other.site") == .block && site.decide("notnews.site") == .block)                               // other sites are untouched
        let userBlock = snapshot(allowSuffix: ["example.com"], userBlockSuffix: ["ads.example.com"])                       // a user block beats a list allow, however general
        check(userBlock.decide("ads.example.com") == .block && userBlock.decide("www.example.com") == .allow)
        let boundary = snapshot(blockSuffix: ["notexample.com"], allowSuffix: ["example.com"])                            // label boundaries, not substrings
        check(boundary.decide("notexample.com") == .block && boundary.decide("xexample.com") == .noMatch)
        for original in [parentAllow, childAllow, exactAllow, exactBlock, both, mixedTie, site, userBlock, boundary] {                           // the decisions survive the stored format
            let restored = try DNSRuleSnapshot.decode(original.encoded())
            for name in ["example.com", "ads.example.com", "ok.example.com", "a.ok.example.com", "www.example.com", "news.site", "ads.news.site", "other.site", "notexample.com"] {
                check(restored.decide(name) == original.decide(name))
            }
        }
        // Cross-language fixture: the Go DNS filter must read exactly what the app writes (see dnsfilter_test.go).
        if let path = ProcessInfo.processInfo.environment["VS_RULE_FIXTURE"] { try rules.encoded().write(to: URL(fileURLWithPath: path)) }
        if let path = ProcessInfo.processInfo.environment["VS_RULE_FIXTURE"] { try rules.identity.write(toFile: path + ".digest", atomically: true, encoding: .utf8) }
        // The identity separates snapshots the rule count cannot: same number of rules, different rules; and it is stable.
        var sameCount = rules; sameCount.blockSuffix = Set(rules.blockSuffix.map { $0 &+ 1 })
        check(sameCount.count == rules.count && sameCount.identity != rules.identity && rules.identity == rules.identity && rules.identity.count == 16)
        check((try DNSRuleSnapshot.decode(rules.encoded())).identity == rules.identity)
        // What the app concludes from the tunnel's report: same count with another snapshot, or no identity at all, is not delivery.
        var held = DNSOnlyCounters(); held.rules = UInt64(rules.count); held.rulesDigest = rules.identity
        check(held.holdsSentRules(count: rules.count, identity: rules.identity))
        held.rulesDigest = sameCount.identity
        check(!held.holdsSentRules(count: rules.count, identity: rules.identity))
        held.rulesDigest = nil
        check(held.holdsSentRules(count: rules.count, identity: rules.identity))   // identity unknown: no resend loop, one notice instead
        held.rulesDigest = rules.identity; held.rules = 0
        check(!held.holdsSentRules(count: rules.count, identity: rules.identity))
        held.rules = 7
        check(held.holdsSentRules(count: 0, identity: "", sentAny: false))   // nothing sent yet, so any non-empty tunnel is fine
        check(held.rulesDelivery(count: 0, identity: "", sentAny: true) == .different)   // an empty set was sent, the tunnel still holds old rules
        held.rules = 0
        check(held.rulesDelivery(count: 0, identity: "", sentAny: true) == .held)
        check(held.rulesDelivery(count: 0, identity: "", sentAny: false) == .missing)
        held.rules = UInt64(rules.count); held.rulesDigest = nil
        check(held.rulesDelivery(count: rules.count, identity: rules.identity, sentAny: true) == .identityUnknown)   // older tunnel: noted once, not resent
        held.rulesDigest = sameCount.identity
        check(held.rulesDelivery(count: rules.count, identity: rules.identity, sentAny: true) == .different)
        held.rules = UInt64(rules.count + 1); held.rulesDigest = rules.identity
        check(held.rulesDelivery(count: rules.count, identity: rules.identity, sentAny: true) == .different)
        let restored = try DNSRuleSnapshot.decode(rules.encoded())
        check(restored == rules && restored.count == 5)
        check((try? DNSRuleSnapshot.decode(Data("junk".utf8))) == nil)
        check((try? DNSRuleSnapshot.decode(rules.encoded().dropLast(3))) == nil)                          // truncated file is rejected
        var bad = rules.encoded(); bad[8] = 0xff; bad[9] = 0xff; bad[10] = 0xff                           // inflated count
        check((try? DNSRuleSnapshot.decode(bad)) == nil)
        // Version 2 adds the security-list sets. The Go reader must read exactly what the app writes (dnsfilter_test.go, VS_RULE_FIXTURE_V2),
        // and a file without threats must still be written as version 1, so a tunnel from before version 2 can read it.
        var withThreats = DNSRuleSnapshot()
        withThreats.blockSuffix = [h("ads.example"), h("malware.test")]; withThreats.blockExact = [h("exact-threat.org")]
        withThreats.allowSuffix = [h("ok.malware.test")]; withThreats.threatSuffix = [h("malware.test")]; withThreats.threatExact = [h("exact-threat.org")]
        let v2Bytes = withThreats.encoded()
        check(v2Bytes.prefix(8) == DNSRuleSnapshot.magicV2 && rules.encoded().prefix(8) == DNSRuleSnapshot.magic)
        if let path = ProcessInfo.processInfo.environment["VS_RULE_FIXTURE_V2"] { try v2Bytes.write(to: URL(fileURLWithPath: path)) }
        if let path = ProcessInfo.processInfo.environment["VS_RULE_FIXTURE_V2"] { try withThreats.identity.write(toFile: path + ".digest", atomically: true, encoding: .utf8) }
        let decodedV2 = try DNSRuleSnapshot.decode(v2Bytes)
        check(decodedV2 == withThreats && decodedV2.isThreat("malware.test") && decodedV2.isThreat("x.malware.test") && decodedV2.isThreat("exact-threat.org"))
        check(!decodedV2.isThreat("sub.exact-threat.org") && !decodedV2.isThreat("ads.example") && !decodedV2.isThreat("notmalware.test"))
        check(decodedV2.decide("malware.test") == .block && decodedV2.decide("ok.malware.test") == .allow)
        // Version 3 adds the user's own rules, consulted before the lists; the Go reader must agree (VS_RULE_FIXTURE_V3).
        var withUser = withThreats
        withUser.userAllowSuffix = [h("ads.example")]; withUser.userBlockSuffix = [h("ok.malware.test")]; withUser.userBlockExact = [h("fresh.org")]
        let v3Bytes = withUser.encoded()
        check(v3Bytes.prefix(8) == DNSRuleSnapshot.magicV3)
        if let path = ProcessInfo.processInfo.environment["VS_RULE_FIXTURE_V3"] { try v3Bytes.write(to: URL(fileURLWithPath: path)) }
        if let path = ProcessInfo.processInfo.environment["VS_RULE_FIXTURE_V3"] { try withUser.identity.write(toFile: path + ".digest", atomically: true, encoding: .utf8) }
        let decodedV3 = try DNSRuleSnapshot.decode(v3Bytes)
        check(decodedV3 == withUser && decodedV3.count == withUser.count && decodedV3.isThreat("malware.test"))
        check(decodedV3.decide("ads.example") == .allow && decodedV3.decide("x.ads.example") == .allow)       // a user allow beats the list block
        check(decodedV3.decide("ok.malware.test") == .block && decodedV3.decide("fresh.org") == .block && decodedV3.decide("a.fresh.org") == .noMatch)
        check((try? DNSRuleSnapshot.decode(v3Bytes.dropLast(5))) == nil)
        check(withUser.storedCount == withUser.count + 2 && withUser.storedCount == 9)                                    // the readers' cap counts the threat tags too
        let decodedV1 = try DNSRuleSnapshot.decode(rules.encoded())
        check(decodedV1.threatSuffix.isEmpty && decodedV1.threatExact.isEmpty && !decodedV1.isThreat("ads.example"))     // an older file has no threats
        check((try? DNSRuleSnapshot.decode(v2Bytes.dropLast(8))) == nil)                                                // a truncated version 2 file is refused
        var v2Inflated = v2Bytes; v2Inflated[8 + 4 * 4] = 0xff; v2Inflated[8 + 4 * 4 + 1] = 0xff; v2Inflated[8 + 4 * 4 + 2] = 0xff
        check((try? DNSRuleSnapshot.decode(v2Inflated)) == nil)                                                         // an inflated threat count too

        // Runtime with rules: a blocked query is answered locally and counted; nothing is sent upstream
        var written: [Data] = []; let writeLock = NSLock()
        let filtering = DNSOnlyRuntime(upstream: DNSUpstreamClient(doh), rules: { var r = DNSRuleSnapshot(); r.blockSuffix = [h("example.com")]; return r }()) { packet in writeLock.lock(); written.append(packet); writeLock.unlock() }
        filtering.handle(datagram(payload: query))
        let counters = filtering.snapshot
        check(counters.queries == 1 && counters.blocked == 1 && counters.answered == 0 && counters.failed == 0 && counters.rules == 1)
        writeLock.lock(); check(written.count == 1); let echoed = DNSPacketCodec.parseQuery(Data()); _ = echoed
        let out = [UInt8](written[0]); writeLock.unlock()
        check(out[28 + 3] & 0x0f == 3 && Int(out[22]) << 8 | Int(out[23]) == 51_000)                    // NXDOMAIN to the asking port
        filtering.replaceRules(DNSRuleSnapshot())
        check(filtering.snapshot.rules == 0)

        // The tunnel's own cost: a share of one core from two samples, never from samples that cannot be compared.
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let a = TunnelResources(cpuSeconds: 10, memoryBytes: 50_000_000, sampledAt: t0), b = TunnelResources(cpuSeconds: 11, memoryBytes: 52_000_000, sampledAt: t0.addingTimeInterval(10))
        check(TunnelResources.cpuShare(from: a, to: b).map { abs($0 - 0.1) < 0.0001 } == true)
        check(TunnelResources.cpuShare(from: b, to: a) == nil && TunnelResources.cpuShare(from: a, to: TunnelResources(cpuSeconds: 11, memoryBytes: 1, sampledAt: t0.addingTimeInterval(0.2))) == nil)
        check((TunnelResources.ofThisProcess()?.memoryBytes ?? 0) > 1_000_000)
        check((try? JSONDecoder().decode(TunnelStats.self, from: Data("{}".utf8)))?.resources == nil)     // an older tunnel sends no resources
        // The lookup list is off until asked for, records names and results while on, and is dropped when switched off.
        let logged = DNSOnlyRuntime(upstream: DNSUpstreamClient(doh), rules: { var r = DNSRuleSnapshot(); r.blockSuffix = [h("example.com")]; return r }()) { _ in }
        logged.handle(datagram(payload: query))
        check(logged.recentQueries(after: 0).isEmpty)
        logged.setLogging(true)
        logged.handle(datagram(payload: query))
        let entries = logged.recentQueries(after: 0)
        check(entries.count == 1 && entries[0].name == "example.com" && entries[0].result == "blocked" && entries[0].type == "A")
        check(logged.recentQueries(after: entries[0].id).isEmpty)
        logged.setLogging(false)
        check(logged.recentQueries(after: 0).isEmpty)
        check(TunnelDiagnosticRequest.lookupsRequest(TunnelDiagnosticRequest.lookups(on: true))?.on == true && TunnelDiagnosticRequest.lookupsRequest(TunnelDiagnosticRequest.lookups(on: false))?.on == false)
        check(TunnelDiagnosticRequest.lookupsRequest(TunnelDiagnosticRequest.lookupsAfter(42))?.after == 42 && TunnelDiagnosticRequest.lookupsRequest(TunnelDiagnosticRequest.statistics) == nil)

        // The optional domain history: counts only, off until asked, emptied by every take, dropped when switched off, bounded in size.
        let counted = DNSOnlyRuntime(upstream: DNSUpstreamClient(doh), rules: { var r = DNSRuleSnapshot(); r.blockSuffix = [h("example.com")]; return r }()) { _ in }
        counted.handle(datagram(payload: query))
        check(counted.takeDomains().isEmpty)                                                                // nothing is counted until it is switched on
        counted.setDomainCounting(true)
        counted.handle(datagram(payload: query)); counted.handle(datagram(payload: query))
        let taken = counted.takeDomains()
        check(taken.count == 1 && taken[0].n == "example.com" && taken[0].b == 2 && taken[0].a == 0)      // two blocked lookups, by name, no times
        check(counted.takeDomains().isEmpty)                                                                // a take empties the tally
        counted.handle(datagram(payload: query)); counted.setDomainCounting(false)
        check(counted.takeDomains().isEmpty)                                                                // switching off discards what was counted
        counted.setDomainCounting(true)
        for i in 0..<(DNSOnlyRuntime.maximumDomains + 30) { counted.noteDomainForTest("n\(i).test", blocked: i % 2 == 0) }
        let big = counted.takeDomains()
        check(big.count == DNSOnlyRuntime.maximumTaken + 1 && big.last?.n == "")                           // the most active are kept, the rest sit under "other"
        check(big.reduce(0) { $0 + Int($1.a) + Int($1.b) } == DNSOnlyRuntime.maximumDomains + 30)         // and no lookup is lost from the total
        check(TunnelDiagnosticRequest.domainsRequest(TunnelDiagnosticRequest.domains(on: true))?.on == true && TunnelDiagnosticRequest.domainsRequest(TunnelDiagnosticRequest.domains(on: false))?.on == false)
        check(TunnelDiagnosticRequest.domainsRequest(TunnelDiagnosticRequest.domainsTake)?.take == true && TunnelDiagnosticRequest.domainsRequest(TunnelDiagnosticRequest.statistics) == nil)

        // LocalDNSProbe against a local UDP responder: a blocked name must read as NXDOMAIN, a normal name as a real answer.
        let answerQueue = DispatchQueue(label: "test.udp")
        let listener = try NWListener(using: .udp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: answerQueue)
            connection.receiveMessage { data, _, _, _ in
                guard let data, let q = DNSPacketCodec.question(of: data) else { return }
                let b = [UInt8](data)
                let reply: Data
                if q.name == "blocked.example" { reply = DNSPacketCodec.blockedResponse(for: data, questionEnd: q.end)! }
                else { reply = Data([b[0], b[1], 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0] + b[12..<q.end] + [0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 93, 184, 216, 34]) }
                connection.send(content: reply, completion: .idempotent)
            }
        }
        let port: UInt16 = await withCheckedContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                if case .ready = state, !resumed, let value = listener.port?.rawValue { resumed = true; continuation.resume(returning: value) }
            }
            listener.start(queue: answerQueue)
        }
        let (blockedID, blockedReply) = try await LocalDNSProbe.exchange(domain: "blocked.example", server: "127.0.0.1", port: port)
        check([UInt8](blockedReply)[3] & 0x0f == 3 && UInt16([UInt8](blockedReply)[0]) << 8 | UInt16([UInt8](blockedReply)[1]) == blockedID)
        let (okID, okReply) = try await LocalDNSProbe.exchange(domain: "example.com", server: "127.0.0.1", port: port)
        check(try DNSService.validateReply(okReply, id: okID, domain: "example.com") == 1)
        var unreachable = false
        do { _ = try await LocalDNSProbe.exchange(domain: "example.com", server: "127.0.0.1", port: 9, timeout: 1) } catch { unreachable = true }
        check(unreachable)    // nothing listening: an honest failure, never a pass
        listener.cancel()

        // Shared stats stay backward compatible
        let legacy = try JSONDecoder().decode(TunnelStats.self, from: JSONEncoder().encode(TunnelStats()))
        check(legacy.dnsCounters == nil)
        check(try JSONDecoder().decode(TunnelSecret.self, from: Data("{\"wireguard\":\"\",\"resolver\":\"tls://dns.example\",\"mode\":\"vpnFirst\"}".utf8)).runtime == nil)
        // Backup resolver: used only when the main one fails; cancellation never reaches it
        final class Stub: DNSUpstreaming, @unchecked Sendable {
            let reply: Data?; var calls = 0
            init(_ reply: Data?) { self.reply = reply }
            func exchange(_ query: Data) async throws -> Data { calls += 1; if let reply { return reply }; throw URLError(.cannotConnectToHost) }
        }
        let good = Stub(Data([1, 2, 3])), dead = Stub(nil), spare = Stub(Data([9]))
        check(try await FallbackUpstream(primary: good, backup: spare).exchange(Data()) == Data([1, 2, 3]) && spare.calls == 0)
        check(try await FallbackUpstream(primary: dead, backup: spare).exchange(Data()) == Data([9]) && dead.calls == 1)
        var bothFailed = false
        do { _ = try await FallbackUpstream(primary: dead, backup: Stub(nil)).exchange(Data()) } catch { bothFailed = true }
        check(bothFailed)
        // Rebinding protection end to end: a public name answered with a router address comes back as "does not exist"; switched off, it passes
        func rebindQuery(_ name: String) -> [UInt8] { [0x55, 0x66, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0] + labels(name) + [0, 1, 0, 1] }
        func run(rebinding: Bool, name: String, ip: [UInt8]) async -> (reply: [UInt8]?, counters: DNSOnlyCounters) {
            let lock = NSLock(); var out: [Data] = []
            let reply = aReply(name, ip); var fixed = [UInt8](reply); fixed[0] = 0x55; fixed[1] = 0x66
            let runtime = DNSOnlyRuntime(upstream: Stub(Data(fixed)), rebinding: rebinding) { packet in lock.lock(); out.append(packet); lock.unlock() }
            runtime.handle(datagram(payload: rebindQuery(name)))
            for _ in 0..<40 { lock.lock(); let n = out.count; lock.unlock(); if n > 0 { break }; try? await Task.sleep(for: .milliseconds(50)) }
            lock.lock(); let first = out.first; lock.unlock()
            return (first.map { [UInt8]($0.dropFirst(28)) }, runtime.snapshot)
        }
        let guarded = await run(rebinding: true, name: "evil.example.com", ip: [192, 168, 1, 1])
        check(guarded.reply != nil && guarded.reply![3] & 0x0f == 3 && guarded.reply![7] == 0)      // NXDOMAIN, no answers
        check(guarded.counters.rebinding == 1 && guarded.counters.blocked == 1 && guarded.counters.answered == 0)
        let unguarded = await run(rebinding: false, name: "evil.example.com", ip: [192, 168, 1, 1])
        check(unguarded.reply != nil && unguarded.reply![3] & 0x0f == 0 && unguarded.reply![7] == 1 && unguarded.counters.rebinding == 0)
        let normal = await run(rebinding: true, name: "example.com", ip: [93, 184, 216, 34])
        check(normal.reply != nil && normal.reply![7] == 1 && normal.counters.rebinding == 0 && normal.counters.answered == 1)
        // An allow rule for that exact name wins over rebinding protection
        do {
            let lock = NSLock(); var out: [Data] = []
            var allow = DNSRuleSnapshot(); allow.allowExact = [DNSRuleSnapshot.hash("evil.example.com")]
            var fixed = [UInt8](aReply("evil.example.com", [192, 168, 1, 1])); fixed[0] = 0x55; fixed[1] = 0x66
            let rt = DNSOnlyRuntime(upstream: Stub(Data(fixed)), rules: allow, rebinding: true) { packet in lock.lock(); out.append(packet); lock.unlock() }
            rt.handle(datagram(payload: rebindQuery("evil.example.com")))
            for _ in 0..<40 { lock.lock(); let n = out.count; lock.unlock(); if n > 0 { break }; try? await Task.sleep(for: .milliseconds(50)) }
            lock.lock(); let reply = out.first.map { [UInt8]($0.dropFirst(28)) }; lock.unlock()
            check(reply != nil && reply![7] == 1 && rt.snapshot.rebinding == 0)
        }
        let localName = await run(rebinding: true, name: "nas.local", ip: [192, 168, 1, 20])
        check(localName.reply != nil && localName.reply![7] == 1 && localName.counters.rebinding == 0)
        // An older secret carries no setting: it decodes as nil, which the tunnel reads as on.
        check(try JSONDecoder().decode(TunnelSecret.self, from: Data("{\"wireguard\":\"\",\"resolver\":\"tls://dns.example\",\"mode\":\"vpnFirst\"}".utf8)).rebindingProtection == nil)
        // Resolver statistics: absent from older tunnels, carried when present, and the backup never speaks for the main resolver
        check(try JSONDecoder().decode(DNSOnlyCounters.self, from: Data("{\"queries\":5}".utf8)).upstream == nil)
        let wire = try JSONDecoder().decode(DNSOnlyCounters.self, from: Data("{\"queries\":5,\"upstream\":{\"answered\":9,\"timeouts\":2,\"errors\":1,\"cacheHits\":4,\"rtt\":[1,2,3,0,0,0,0,0],\"generation\":3,\"windowStart\":1700000000}}".utf8))
        check(wire.upstream?.answered == 9 && wire.upstream?.timeouts == 2 && wire.upstream?.rtt.count == 8 && wire.upstream?.generation == 3)
        final class Spoke: DNSUpstreaming, @unchecked Sendable {
            let wire: ResolverWire?; init(_ w: ResolverWire?) { wire = w }
            func exchange(_ query: Data) async throws -> Data { query }
            func statistics() -> ResolverWire? { wire }
        }
        check(FallbackUpstream(primary: Spoke(ResolverWire(answered: 7)), backup: Spoke(ResolverWire(answered: 99))).statistics()?.answered == 7)
        check(Stub(nil).statistics() == nil)
        check(DNSOnlyRuntime(upstream: Spoke(ResolverWire(answered: 3)), rebinding: true) { _ in }.snapshot.upstream?.answered == 3)
        // Tunnel health verdicts
        var wg = TunnelStats(); wg.received = 5_000; wg.sent = 2_000; wg.latestHandshake = Date().addingTimeInterval(-30)
        check(TunnelHealth.assess(running: false, connected: false, kind: "WireGuard", stats: nil, statsAge: nil, uptime: nil).verdict == .off)
        check(TunnelHealth.assess(running: true, connected: false, kind: "WireGuard", stats: nil, statsAge: nil, uptime: nil).verdict == .starting)
        check(TunnelHealth.assess(running: true, connected: true, kind: "IKEv2", stats: nil, statsAge: nil, uptime: 60).verdict == .limited)
        check(TunnelHealth.assess(running: true, connected: true, kind: "WireGuard", stats: wg, statsAge: 60, uptime: 60).verdict == .starting)   // stale numbers are not evidence
        check(TunnelHealth.assess(running: true, connected: true, kind: "WireGuard", stats: wg, statsAge: 2, uptime: 60).verdict == .healthy)
        wg.latestHandshake = nil
        check(TunnelHealth.assess(running: true, connected: true, kind: "WireGuard", stats: wg, statsAge: 2, uptime: 60).verdict == .down)
        check(TunnelHealth.assess(running: true, connected: true, kind: "WireGuard", stats: wg, statsAge: 2, uptime: 5).verdict != .down)
        wg.latestHandshake = Date().addingTimeInterval(-600)
        check(TunnelHealth.assess(running: true, connected: true, kind: "WireGuard", stats: wg, statsAge: 2, uptime: 900).verdict == .degraded)
        var dns = TunnelStats(); dns.dnsCounters = DNSOnlyCounters()
        check(TunnelHealth.assess(running: true, connected: true, kind: "Local DNS", stats: dns, statsAge: 2, uptime: 60).verdict == .limited)
        dns.dnsCounters?.queries = 10; dns.dnsCounters?.answered = 10
        check(TunnelHealth.assess(running: true, connected: true, kind: "Local DNS", stats: dns, statsAge: 2, uptime: 60).verdict == .healthy)
        dns.dnsCounters?.answered = 0; dns.dnsCounters?.failed = 10
        check(TunnelHealth.assess(running: true, connected: true, kind: "Local DNS", stats: dns, statsAge: 2, uptime: 60).verdict == .down)
        print("DNS-only runtime checks passed: \(count)")
    }
}
