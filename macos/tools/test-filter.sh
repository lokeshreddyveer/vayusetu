#!/bin/bash
# Compiles and runs the filter rule-engine tests on this Mac. No network and no extension needed.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p build/filter-tests
xcrun swiftc -swift-version 5 -parse-as-library Sources/FilterModel.swift Tests/FilterRuleTests.swift -o build/filter-tests/run
build/filter-tests/run

xcrun swiftc -swift-version 5 -parse-as-library Sources/FilterModel.swift Filter/FilterProvider.swift Tests/FilterProviderTests.swift -framework NetworkExtension -framework Network -framework Security -o build/filter-tests/provider
build/filter-tests/provider

xcrun swiftc -swift-version 5 -parse-as-library Sources/LinkSignature.swift Tests/LinkSignatureTests.swift -o build/filter-tests/links
build/filter-tests/links

xcrun swiftc -swift-version 5 -parse-as-library ../Packages/VayuSetuCore/Sources/VayuSetuCore/ActivityModel.swift ../Packages/VayuSetuCore/Sources/VayuSetuCore/DomainHistory.swift Sources/DomainHistoryTable.swift Tests/DomainHistoryTableTests.swift -lsqlite3 -o build/filter-tests/history
build/filter-tests/history
