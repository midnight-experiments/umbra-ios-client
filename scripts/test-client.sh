#!/usr/bin/env bash
# UmbraClient's tests on macOS, over UmbraDB's client vectors in vendor/umbradb/test/private-sync/vectors/: no simulator,
# no server. UMBRA_WITHOUT_PS_CLIENT=1 leaves PsClient out of the package while the XCFramework has no macOS slice (see
# Package.swift); remove it here once it has one.
set -euo pipefail
cd "$(dirname "$0")/.."
UMBRA_WITHOUT_PS_CLIENT=1 nice -n 10 swift test -j 4 "$@"
