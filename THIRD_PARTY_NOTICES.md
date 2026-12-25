# Third-party notices

VayuSetu is proprietary software, copyright (c) 2026 Lokesh Reddy Veerabhadra (see [LICENSE](LICENSE)). It includes the third-party
components listed here, each under its own licence. The full notices ship inside the application (Settings, About, Acknowledgements) as
`ThirdPartyNotices.txt`, generated from the same text as the sections below.

## Components that are part of the distributed application

| Component | Version | Licence | Copyright holder | Used in | Where it lives |
|---|---|---|---|---|---|
| WireGuard for Apple (WireGuardKit, shared model code) | commit 2fec12a6e1f6e3460b6ee483aa00ad29cddadab1, locally modified | MIT | WireGuard LLC (2018-2023) | iPhone and Mac tunnel extensions | `ios/Vendor/wireguard-apple` |
| WireGuardKitC (`key.c`, `x25519.c`) | same commit | MIT | Jason A. Donenfeld (2015-2019) | tunnel extensions | `ios/Vendor/wireguard-apple/Sources/WireGuardKitC` |
| wireguard-go | v0.0.0-20261006164505-2631ce99a06f | MIT | WireGuard LLC (2017-2025) | tunnel extensions (compiled into the Go library) | Go module cache, not copied into the repository |
| golang.org/x/crypto | v0.58.0 | BSD 3-Clause, plus patent grant | The Go Authors | same | Go module cache |
| golang.org/x/net | v0.61.0 | BSD 3-Clause, plus patent grant | The Go Authors | same | Go module cache |
| golang.org/x/sys | v0.49.0 | BSD 3-Clause, plus patent grant | The Go Authors | same | Go module cache |
| Go runtime and standard library | go1.27.2, runtime patched for the continuous clock | BSD 3-Clause, plus patent grant | The Go Authors | statically linked into the Go library | `ios/Tools/go` (not committed) |
| Public Suffix List | pinned 2026-10-11 | MPL 2.0 | Mozilla Foundation and contributors | rule-scope protection (iPhone and Mac) | `Packages/VayuSetuCore/Sources/VayuSetuCore/PublicSuffixData.swift` |
| DB-IP Lite country database | compiled 2026-10-18 | CC BY 4.0 | DB-IP.com | Mac country lookups (Network Map) | `macos/Resources/Geo` (the two `.bin` tables are generated, not committed) |
| Natural Earth country label coordinates | 2026-10-18 | public domain | Natural Earth contributors | Mac Network Map | `macos/Resources/Geo/Countries.json` |

Apple's operating-system frameworks and SF Symbols are used under the Apple Developer Program licence and are not redistributed.

## Not part of the distributed application

- `ios/Vendor/wireguard-apple/Sources/WireGuardApp` (upstream's own app, including its `minizip` copy under a zlib-style licence and its logo) is in the
  source tree but is not compiled into any VayuSetu target. If it is ever built, its notices must be added here.
- Filter lists named in the in-app catalogue are downloaded by the user's device from their publishers on request. VayuSetu does not
  bundle or redistribute them. If any list is ever bundled, check its licence first (several are GPL 3.0, MIT, CC BY-NC or custom terms).
- The Go module `golang.zx2c4.com/wintun` is in the module graph but is for Windows and is not linked.

## Obligations and how they are met

- **MIT and BSD 3-Clause:** the copyright notice and licence text must accompany copies and binary distributions. They are in the notices file in
  each app and extension bundle.
- **MPL 2.0 (Public Suffix List):** the file holding the data stays under the MPL 2.0 and its source must be available. It is in this repository
  and at the upstream address above. MPL applies per file, so the rest of VayuSetu is unaffected.
- **CC BY 4.0 (DB-IP):** attribution, a link to the licence and a statement of changes are required. They are in the notices, in `Geo/Attribution.txt`
  inside the Mac app, and on the Network Map screen.

## Licence texts

The complete texts are in `ios/Configuration/ThirdPartyNotices.txt`.
