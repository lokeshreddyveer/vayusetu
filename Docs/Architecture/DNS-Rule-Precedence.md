# Domain rule precedence

One contract decides which rule wins, for the DNS filter (iPhone and Mac tunnels), for the Safari content blockers and for the "why was this blocked" explanations in the app.

## The rule

1. **The user's own rules beat rules from downloaded lists.** This includes Website Exceptions, which are allow rules the user created. A user allow for `news.site` therefore lets `ads.news.site` through even when a list blocks it, and a user block holds against a list exception.
2. **Within a tier, the most specific domain wins.** Specificity is the number of labels in the rule's domain: `ads.cdn.example.com` beats `cdn.example.com`, which beats `example.com`. A rule applies to its name and, unless it is an exact rule, to every subdomain. A suffix matches whole labels only, so `example.com` does not cover `notexample.com`.
3. **Equally specific rules that disagree resolve to allow.** An exact rule and a subdomain rule for the same name are equally specific, so a hosts-file block and an exception for the same host resolve to allow.
4. **A name that no rule matches is left alone.**

Exact rules (hosts-file lines, "exact" user rules) cover only their own name.

## Where it is implemented

| Place | How |
| --- | --- |
| `DomainPrecedence` and `RuleEngine` (core package) | `specificity` counts labels; `ordered` sorts by tier, then specificity, then block before allow, so the last matching rule is the winner. This order is also the Safari rule order. |
| `DNSRuleSnapshot.decide` (app and iPhone/Mac Swift tunnel) | Checks the user sets, then the list sets; inside a set group it walks from the full name towards the parent and the first label count with a match decides, allow first. |
| `ruleSet.decide` in `dnsfilter.go` (Go tunnel) | The same walk. |
| `SafariRuleCompiler` | A user rule is compiled after the lists' rules and after the lists' page exceptions, so it overrides them; ordering inside each part follows `RuleEngine.ordered`. A block already covered by a blocked parent is dropped only when no allow sits at or between the two names. |

The DNS snapshot file has three versions. Version 1 and 2 files (list rules only, with or without security-list tags) are still read and are treated as list rules. Version 3 adds four sets for the user's rules and is written only when a user rule exists, so a tunnel from before this change keeps reading files that have none. The app rewrites the file when rules are published, on every tunnel start, and once at launch when user rules exist and the file is in an older format. If a file with the security-list tags would exceed the readers' cap of 700,000 stored entries, the tags are dropped (blocks stay; the threat counter then counts them as ads) rather than writing a file the tunnel refuses. A Mac tunnel older than the version that reads version 3 files cannot read them; the tunnel build number was raised so macOS replaces the extension.

## Differences that remain

- **Upstream list semantics.** In AdGuard and uBlock syntax an exception rule cancels any matching block regardless of specificity. Here a list's `@@||example.com^` does not unblock a more specific `||ads.example.com^` from a list; the more specific rule wins. List exceptions that name the blocked host itself behave as before. `$important` is not modelled (a plain `||host^$important` is read as `||host^`).
- **Website Exceptions in Safari.** A Website Exception also ignores every earlier Safari rule on that site's own pages (`if-domain`), including the user's own more specific blocks for hosts those pages load. DNS has no page context, so it still applies the user's block to that host.
- **Page rules and allows.** Every Safari extension that holds any rule, including one that holds only page-element or URL-pattern rules, also carries the domain allows. An allow for a host therefore cancels earlier page-element hiding on that host's pages in that extension.
- **Safari sees URLs.** The content blocker matches `https://host/...`; it cannot tell "allowed" from "no rule matched", only blocked or not. Page-element rules, URL-pattern rules and a list's page exceptions are Safari-only and sit outside this contract; the user's domain rules are still placed after them.
- **The network filter (Mac) and DNS profile settings** have their own rules for applications and connections and do not use this contract.

## Tests

- `ios/Tests/Fixtures/precedence.json` holds identical domain-level fixtures: the specific allow, deeper block under an allow, ties, exact versus subdomain, user over list, nested exceptions, label boundaries and punycode names.
- `ios/Tests/PrecedenceTests.swift` runs every fixture through the rule engine, the DNS snapshot (including an encode and decode round trip) and the compiled Safari rules, evaluated in WebKit order. `dnsfilter_test.go` runs the same fixture through the Go decision code. `ios/Tests/DNSOnlyTests.swift` also writes version 1, 2 and 3 snapshot files that the Go reader must read identically.
