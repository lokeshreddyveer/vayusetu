#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p build/module-cache
SDK="$(xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache Sources/Core.swift Sources/DNSOverTLS.swift Tests/CoreTests.swift -o build/core-tests
build/core-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache Sources/Core.swift Sources/DNSOverTLS.swift Sources/Secrets.swift Sources/RoutePolicy.swift Tests/RouteTests.swift -o build/route-tests -framework Security -framework NetworkExtension
build/route-tests
for config in DEBUG RELEASE; do
    xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache $( [ "$config" = DEBUG ] && echo "-D DEBUG" ) -parse-as-library Sources/Core.swift Sources/DNSOverTLS.swift Sources/Secrets.swift Tests/StorageContextTests.swift -o "build/storage-context-tests-$config" -framework Security
    "build/storage-context-tests-$config"
done
# A release binary must not carry the test switches at all: build just the app sources, without DEBUG, and read its strings
printf '@main enum Probe { static func main() { print(Vault.service, StorageContext.directory("x"), StorageContext.defaults) } }\n' > build/storage-probe.swift
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache -parse-as-library Sources/Core.swift Sources/DNSOverTLS.swift Sources/Secrets.swift build/storage-probe.swift -o build/storage-probe-release -framework Security
# Written to files first: a pipe into `grep -q` ends early under pipefail and would read as "no match". Swift keeps literals of 15 bytes or
# fewer inline, so strings can only see the long ones; the symbol names of the test-only types are checked as well.
strings build/storage-probe-release > build/storage-probe-strings.txt
nm -a build/storage-probe-release > build/storage-probe-symbols.txt 2>/dev/null || true
if grep -E -q 'uitest|UITest|VAYU_UI_TEST_CONTEXT|--ui-testing' build/storage-probe-strings.txt; then echo "release build still contains UI-test strings" >&2; exit 1; fi
if grep -E -q 'TestDataCleanup|StoreFingerprint' build/storage-probe-symbols.txt; then echo "release build still contains the test-only types" >&2; exit 1; fi
bash scripts/check-storage-isolation.sh
base=Vendor/wireguard-apple/Sources
for file in key x25519; do xcrun clang -isysroot "$SDK" -I "$base/WireGuardKitC" -c "$base/WireGuardKitC/$file.c" -o "build/$file.o"; done
models=()
for file in "$base"/WireGuardKit/*.swift; do
    case "$file" in */WireGuardAdapter.swift|*/PacketTunnelSettingsGenerator.swift|*/DNSResolver.swift|*/Array+ConcurrentMap.swift) continue;; esac
    models+=("$file")
done
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache -import-objc-header Tunnel/Bridge.h -I "$base/WireGuardKitC" -I "$base/WireGuardKitGo" Sources/Core.swift Sources/DNSOverTLS.swift Tunnel/WireGuardConfigPolicy.swift "${models[@]}" "$base/Shared/Model/TunnelConfiguration+WgQuickConfig.swift" "$base/Shared/Model/String+ArrayConversion.swift" Tests/WireGuardPolicyTests.swift build/key.o build/x25519.o -o build/wireguard-policy-tests
build/wireguard-policy-tests

xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache ../Packages/VayuSetuCore/Sources/VayuSetuCore/Runtime.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/Protection.swift Tests/RuntimeTests.swift -o build/runtime-tests
build/runtime-tests

xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache Sources/Core.swift Sources/DNSOverTLS.swift Sources/Secrets.swift Sources/RoutePolicy.swift Sources/Backup.swift Sources/PublicIPProbe.swift Sources/NetworkDiagnostics.swift Tests/FeatureTests.swift -o build/feature-tests -framework CryptoKit -framework Security -framework Network -framework NetworkExtension
build/feature-tests

xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache Sources/Core.swift Sources/DNSOverTLS.swift Sources/PublicIPProbe.swift Sources/Secrets.swift Sources/NetworkDiagnostics.swift Sources/ConnectionVerification.swift Sources/FilteringDiagnostics.swift Tests/VerificationTests.swift -o build/verification-tests -framework Network
build/verification-tests

xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache Sources/Core.swift Sources/DNSOverTLS.swift Sources/PublicIPProbe.swift Tests/IPProbeTests.swift -o build/ip-probe-tests -framework Network
build/ip-probe-tests

xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache Sources/Core.swift Sources/DNSOverTLS.swift Tests/ManualProtocolTests.swift -o build/manual-protocol-tests
build/manual-protocol-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache Sources/Core.swift Sources/DNSOverTLS.swift Sources/Secrets.swift Sources/RoutePolicy.swift Tests/QRAndIKETests.swift -o build/qr-ike-tests -framework Security -framework NetworkExtension
build/qr-ike-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache Sources/Core.swift Sources/DNSOverTLS.swift Sources/Secrets.swift Sources/RoutePolicy.swift Sources/Backup.swift Sources/PublicIPProbe.swift Sources/NetworkDiagnostics.swift Tests/ProfileManagementTests.swift -o build/profile-management-tests -framework CryptoKit -framework Security -framework Network -framework NetworkExtension
build/profile-management-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache Sources/Core.swift Sources/DNSOverTLS.swift Sources/Secrets.swift Sources/RoutePolicy.swift Tunnel/DNSOnlyRuntime.swift Tests/DNSOnlyTests.swift -o build/dns-only-tests -framework Security -framework Network -framework NetworkExtension
build/dns-only-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache ../Packages/VayuSetuCore/Sources/VayuSetuCore/Coordinator.swift Tests/CoordinatorTests.swift -o build/coordinator-tests
build/coordinator-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache ../Packages/VayuSetuCore/Sources/VayuSetuCore/DNSDashboard.swift Tests/DNSDashboardTests.swift -o build/dns-dashboard-tests
build/dns-dashboard-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache ../Packages/VayuSetuCore/Sources/VayuSetuCore/Coordinator.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/DNSDashboard.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/ProfilesDashboard.swift Tests/ProfilesDashboardTests.swift -o build/profiles-dashboard-tests
build/profiles-dashboard-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache ../Packages/VayuSetuCore/Sources/VayuSetuCore/Filtering.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/ABPContentParser.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/PublicSuffixData.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/FilterCatalog.swift Tests/FilterCatalogTests.swift -o build/filter-catalog-tests
build/filter-catalog-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache ../Packages/VayuSetuCore/Sources/VayuSetuCore/ActivityModel.swift Tests/ActivityTests.swift -o build/activity-tests
build/activity-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache ../Packages/VayuSetuCore/Sources/VayuSetuCore/Filtering.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/ABPContentParser.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/PublicSuffixData.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/FilterCatalog.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/SafariPlanner.swift Tests/SafariPlannerTests.swift -o build/safari-planner-tests
build/safari-planner-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache ../Packages/VayuSetuCore/Sources/VayuSetuCore/ABPContentParser.swift Tests/ContentParserTests.swift -o build/content-parser-tests
build/content-parser-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache ../Packages/VayuSetuCore/Sources/VayuSetuCore/FilterHealth.swift Tests/FilterHealthTests.swift -o build/filter-health-tests
build/filter-health-tests
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache -parse-as-library Sources/Core.swift Sources/DNSOverTLS.swift Sources/Secrets.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/Filtering.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/ABPContentParser.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/PublicSuffixData.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/FilterCatalog.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/SafariPlanner.swift Tests/PrecedenceTests.swift -o build/precedence-tests
build/precedence-tests Tests/Fixtures/precedence.json
xcrun swiftc -swift-version 5 -sdk "$SDK" -module-cache-path build/module-cache -parse-as-library ../Extensions/LiveActivity/ProtectionShared.swift ../Extensions/SafariContentBlocker/ContentBlockerRequestHandler.swift Tests/ExtensionLogicTests.swift -o build/extension-logic-tests
build/extension-logic-tests
