#!/usr/bin/env bash
# The iOS round trip from a clean checkout: builds the XCFramework, the Swift bindings and the test server in the Rust
# repository (RUST_CLIENT, default ../universal-gpu-reinspire-client), copies them into this package, starts the
# server, and runs every test of the package on an iOS simulator (SIMULATOR, default "iPhone 17"). The scheme is the
# package's own (PsClient-Package): with two libraries, a library's scheme has no test action.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
RUST="$(cd "${RUST_CLIENT:-$HERE/../universal-gpu-reinspire-client}" && pwd)"
PORT="${PORT:-8787}"
BASE="http://127.0.0.1:$PORT"
SIMULATOR="${SIMULATOR:-iPhone 17}"

"$RUST/scripts/build-ios.sh"
"$RUST/scripts/build-server.sh"
rm -rf "$HERE/Frameworks" && mkdir -p "$HERE/Frameworks" "$HERE/Sources/PsClient"
cp -R "$RUST/dist/ios/ps_clientFFI.xcframework" "$HERE/Frameworks/"
cp "$RUST/dist/ios/ps_client.swift" "$HERE/Sources/PsClient/"

mkdir -p "$HERE/results"
REPORTS="$HERE/results/reports.jsonl"
: > "$REPORTS"
if curl -s -o /dev/null "$BASE/tables"; then echo "port $PORT is already in use" >&2; exit 1; fi
"$RUST/target/release/ps-server" --port "$PORT" --reports "$REPORTS" \
  --table 2048x2048 --table 8192x4096 --table 32768x2048 > "$HERE/results/server.log" 2>&1 &
SERVER=$!
cleanup() { kill "$SERVER" 2>/dev/null || true; wait "$SERVER" 2>/dev/null || true; }
trap cleanup EXIT
for _ in $(seq 1 120); do curl -s -o /dev/null "$BASE/tables" && break; sleep 0.5; done

cd "$HERE"
# TEST_RUNNER_<name> reaches the test process as <name>.
TEST_RUNNER_PS_SERVER="$BASE" nice -n 10 xcodebuild test -scheme PsClient-Package \
  -destination "platform=iOS Simulator,name=$SIMULATOR" -derivedDataPath build/DerivedData -jobs 4 \
  > results/xcodebuild.log 2>&1 || { tail -40 results/xcodebuild.log >&2; exit 1; }
grep -E "^REPORT|Executed|TEST SUCCEEDED" results/xcodebuild.log
[[ "$(grep -c '"ios-simulator"' "$REPORTS")" -eq 3 ]] || { echo "expected 3 reports" >&2; exit 1; }
if grep -q '"match":false' "$REPORTS"; then echo "FAIL: a decoded row differs" >&2; exit 1; fi
echo "PASS: every decoded row equals the table's row"
