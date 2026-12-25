#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export GOPATH="$PWD/Tools/gopath"
export GOCACHE="$PWD/build/security-go-cache"
export GOROOT="$PWD/build/patched-go"
export GOTOOLCHAIN=local
export GOBIN="$PWD/build/security-tools"
export PATH="$GOROOT/bin:$PATH"
mkdir -p build/security-reports "$GOBIN"
# These are module integrity and known-vulnerability checks, not a cryptographic audit.
"$GOROOT/bin/go" -C Vendor/wireguard-apple/Sources/WireGuardKitGo mod verify > build/security-reports/module-integrity.txt
"$GOROOT/bin/go" -C Vendor/wireguard-apple/Sources/WireGuardKitGo list -m -json all > build/security-reports/dependency-inventory.json
"$GOROOT/bin/go" install golang.org/x/vuln/cmd/govulncheck@v1.8.0
cd Vendor/wireguard-apple/Sources/WireGuardKitGo
# Retain broad module findings, then gate on analysis of the actual iOS build.
set +e
"$GOBIN/govulncheck" -scan=module -json > ../../../../build/security-reports/go-module-vulnerabilities.json
module_status=$?
set -e
if [ "$module_status" -ne 0 ] && [ "$module_status" -ne 3 ]; then exit "$module_status"; fi
export GOOS=ios GOARCH=arm64 CGO_ENABLED=1
export CC="$(xcrun --find clang)"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
export CGO_CFLAGS="-target arm64-apple-ios18.0 -isysroot $sdk"
export CGO_LDFLAGS="$CGO_CFLAGS"
reports=../../../../build/security-reports
"$GOROOT/bin/go" list -deps ./... > $reports/ios-package-inventory.txt
# -json always exits 0 whatever it finds, so it is only the report; the plain run is the gate (exit 3 means a reachable vulnerability).
"$GOBIN/govulncheck" -json ./... > $reports/go-vulnerabilities.json
set +e
"$GOBIN/govulncheck" ./... > $reports/go-vulnerabilities.txt 2>&1
gate_status=$?
set -e
if [ "$gate_status" -ne 0 ]; then echo "govulncheck exit $gate_status: see build/security-reports/go-vulnerabilities.txt" >&2; exit "$gate_status"; fi
# The Mac tunnel is the same Go library built for macOS 14 on both architectures (macos/scripts/build-vpn.sh), so the same gate runs
# against exactly that configuration: GOOS=darwin, cgo on, the macOS SDK and deployment target, one run per architecture.
mac_sdk="$(xcrun --sdk macosx --show-sdk-path)"
export GOOS=darwin
for arch in arm64 x86_64; do
    if [ "$arch" = arm64 ]; then export GOARCH=arm64; else export GOARCH=amd64; fi
    export CGO_CFLAGS="-target $arch-apple-macos14.0 -isysroot $mac_sdk"
    export CGO_LDFLAGS="$CGO_CFLAGS"
    "$GOROOT/bin/go" list -deps ./... > $reports/darwin-$arch-package-inventory.txt
    "$GOBIN/govulncheck" -json ./... > $reports/go-vulnerabilities-darwin-$arch.json
    set +e
    "$GOBIN/govulncheck" ./... > $reports/go-vulnerabilities-darwin-$arch.txt 2>&1
    gate_status=$?
    set -e
    if [ "$gate_status" -ne 0 ]; then echo "govulncheck (darwin/$arch) exit $gate_status: see build/security-reports/go-vulnerabilities-darwin-$arch.txt" >&2; exit "$gate_status"; fi
done
