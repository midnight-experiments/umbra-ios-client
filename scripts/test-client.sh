#!/usr/bin/env bash
# The tests that need no simulator and no server, on macOS: UmbraClient's, over UmbraDB's client vectors in
# vendor/umbradb/test/private-sync/vectors/, and, when Frameworks/ holds the XCFramework (scripts/test.sh or the Rust
# repository's scripts/build-ios.sh put it there), the bindings' test. The round trip is skipped: it needs the server.
# With no Frameworks/, UMBRA_WITHOUT_PS_CLIENT=1 leaves PsClient out of the package (see Package.swift).
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -d Frameworks/ps_clientFFI.xcframework ]]; then export UMBRA_WITHOUT_PS_CLIENT=1; fi
nice -n 10 swift test -j 4 "$@"
