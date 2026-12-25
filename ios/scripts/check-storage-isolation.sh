#!/bin/bash
# Fails when app code reaches a persistent store without going through StorageContext, which is what keeps a UI-test run away from the
# installed app's Keychain items, files, preferences and VPN entries. Reading the code is not proof; the fingerprint comparison around a
# real UI run is (see scripts/store-fingerprint-compare.py). This check stops a new store from being added without isolation.
set -euo pipefail
cd "$(dirname "$0")/.."
fail=0
bad() { echo "storage isolation: $1" >&2; fail=1; }

# 1. Preferences: only StorageContext itself may name the standard domain or a suite
hits=$(grep -rn "UserDefaults.standard\|UserDefaults(suiteName" Sources Tunnel ../Extensions 2>/dev/null | grep -v "^Sources/Secrets.swift" | grep -v "Extensions/LiveActivity/ProtectionShared.swift" || true)
[ -z "$hits" ] || bad "preferences opened outside StorageContext:
$hits"
hits=$(grep -rn "@AppStorage(" Sources | grep -v "store: StorageContext.defaults" || true)
[ -z "$hits" ] || bad "@AppStorage without StorageContext.defaults:
$hits"

# 2. Files: Application Support and Caches only with a StorageContext name on the same line
# Sources/App.swift is exempt from the file rules below: its --store-fingerprint hook reads the installed app's real stores on purpose, to prove
# a run left them alone. That hook must be Debug-only and must refuse to run inside a test context.
grep -q "guard arguments.contains(\"--store-fingerprint\"), !StorageContext.isActive" Sources/App.swift || bad "the fingerprint hook may run inside a test context"
awk '/--store-fingerprint/ && !seen { seen = 1; if (!debug) exit 1 } /#if DEBUG/ { debug = 1 } /#endif/ { debug = 0 } END { }' Sources/App.swift || bad "the fingerprint hook is not inside #if DEBUG"
hits=$(for f in $(grep -rl "applicationSupportDirectory\|cachesDirectory" Sources Tunnel | grep -v "^Sources/App.swift\|^Sources/Secrets.swift"); do
    awk -v f="$f" '/applicationSupportDirectory|cachesDirectory/ && $0 !~ /StorageContext/ && prev !~ /StorageContext/ { print f ":" NR ": " $0 } { prev = $0 }' "$f"
done)
[ -z "$hits" ] || bad "file location without StorageContext:
$hits"
hits=$(grep -rn "documentDirectory" Sources Tunnel | grep -v "^Sources/App.swift" || true)
[ -z "$hits" ] || bad "documents folder used (not isolated):
$hits"

# 3. App Group container: every use goes through StorageContext.container in the same file
for f in $(grep -rl "containerURL(forSecurityApplicationGroupIdentifier" Sources Tunnel | grep -v "^Sources/App.swift"); do
    grep -q "StorageContext.container(" "$f" || bad "$f reads the App Group container without StorageContext.container"
done

# 4. Keychain: SecItem only in the Vault (service from StorageContext) and in the one other file that also uses StorageContext.name
for f in $(grep -rl "SecItem" Sources Tunnel); do
    case "$f" in Sources/Secrets.swift) ;; *) grep -q "StorageContext.name(" "$f" || bad "$f uses the Keychain without StorageContext.name";; esac
done
grep -n "static var service" Sources/Secrets.swift | grep -q StorageContext || bad "Vault.service does not use StorageContext"

# 5. System VPN entries: one place decides what belongs to this run; entries are tagged when made; IKEv2 (one system-wide entry) is refused in tests
t=Sources/TunnelController.swift
[ "$(grep -c "providerBundleIdentifier == providerID" $t)" = 1 ] || bad "TunnelController selects VPN entries outside ours()"
grep -c "NETunnelProviderManager.loadAllFromPreferences" $t | grep -q . || true
for line in $(grep -n "NETunnelProviderManager.loadAllFromPreferences" $t | cut -d: -f1); do
    sed -n "${line}p" $t | grep -q "ours(\|ours" || sed -n "${line},$((line+3))p" $t | grep -q "ours(" || sed -n "${line}p" $t | grep -q "proto.providerBundleIdentifier != self.providerID" || \
    sed -n "$((line-1)),$((line+4))p" $t | grep -q "activeForeign\|ours(" || bad "$t:$line loads VPN entries without ours()"
done
[ "$(grep -c "StorageContext.tagged(" $t)" -ge 2 ] || bad "VPN entries are not tagged with the context"
grep -q 'guard !StorageContext.isActive else { message = "IKEv2' $t || bad "IKEv2 connect is not refused in a UI-test run"
grep -q "adopt(from" Tunnel/PacketTunnelProvider.swift || bad "the tunnel does not adopt the storage context"

grep -q 'arguments.contains("--ui-testing"), !StorageContext.isActive' Sources/App.swift || bad "a test launch without a context can start on the real stores"

# 6. Other system-wide effects
grep -q "guard !StorageContext.isActive" Sources/ProtectionIntents.swift || bad "widget status is written during a UI-test run"
[ "$(grep -c "guard !StorageContext.isActive" Sources/ConnectionActivity.swift)" -ge 2 ] || bad "Live Activity can start or end during a UI-test run"
[ "$(grep -c 'guard !StorageContext.isActive else { message = "Encrypted DNS' Sources/PrivacyFeatures.swift)" -ge 2 ] || bad "the system encrypted-DNS entry can be changed during a UI-test run"
awk '/func reloadSafari/{f=1} f&&/SFContentBlockerManager/{exit 1} f&&/StorageContext.isActive/{exit 0}' Sources/PrivacyFeatures.swift || bad "Safari extensions can be reloaded during a UI-test run"
awk '/enum FilterBackgroundRefresh/{f=1} f&&/submit\(/{exit 1} f&&/StorageContext.isActive/{exit 0}' Sources/PrivacyFeatures.swift || bad "the background refresh can be scheduled during a UI-test run"
grep -q "isEnabled || item.isOnDemandEnabled" $t || bad "a test connection can switch off the installed app's VPN"
# Every place that saves and starts a tunnel entry asks first: one per connect path (WireGuard and DNS-only)
[ "$(grep -c "if await displacesInstalledTunnel(all)" $t)" -ge 2 ] || bad "a connect path does not check for the installed app's VPN"
grep -q "NEVPNManager.shared(); try? await native.loadFromPreferences()" $t || bad "a test connection does not check the installed app's IKEv2 entry"
awk '/func emergencyReset/{f=1} f&&/if !StorageContext.isActive, native.localizedDescription/{ok=1} f&&/if !StorageContext.isActive \{ try await native.loadFromPreferences/{ok2=1} f&&/func removeNativeConfiguration/{exit} END{exit !(ok&&ok2)}' $t || bad "the emergency reset can remove the installed app's IKEv2 entry during a UI-test run"
# Test strings in the VPN controller exist only in Debug builds
awk '/VayuSetu UITest/{ if (!d) exit 1 } /#if DEBUG/{d=1} /#else|#endif/{d=0}' $t || bad "a test-only string is compiled into release builds of TunnelController"
# Every UI test class removes its context's data afterwards
[ "$(grep -c "IsolatedContext.cleanUp(self)" UITests/LaunchTests.swift)" = "$(grep -c "IsolatedLaunch {" UITests/LaunchTests.swift | awk '{print $1-1}')" ] || bad "a UI test class does not clean up its context"

# Nothing in a release build: the switch lives only inside #if DEBUG; test.sh builds a release probe and fails on test strings or test-only symbols.
[ "$fail" = 0 ] && echo "Storage isolation check passed" || exit 1
