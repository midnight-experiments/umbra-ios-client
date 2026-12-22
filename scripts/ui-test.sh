#!/usr/bin/env bash
# Runs the app's UI tests (App/UmbraWalletAppUITests) on an iOS simulator.
#
#   scripts/ui-test.sh tests                  the UI tests, with a stand-in server in front of UPSTREAM (its topics'
#                                             WebSocket relayed, made-up frames between the server's, and its control
#                                             routes, through which a test holds or fails requests and marks its log)
#   scripts/ui-test.sh tour                   a screenshot of each screen of the fixture wallet (ScreenTour.swift)
#
# The stand-in (scripts/stand-in-server.mjs) listens on 127.0.0.1 only, on a free port above 10000, records the
# requests it received in OUT/stand-in.jsonl, and is stopped at the end. It only reads from UPSTREAM. What the tests read
# on the screens for a comparison with umbra-sync goes to OUT/checks/ (scripts/compare-app-requests.mjs).
#
# Environment: SIMULATOR (a booted simulator's UDID, required), UPSTREAM (default http://127.0.0.1:10540), OUT (where
# the result bundle, the stand-in's record and the screenshots go; default results/ui-tests), NODE (the node the
# Config test reaches, default the Preprod node ws://192.168.100.82:9944), ONLY_TEST (one test of the UI tests, by its
# name), MATERIAL (a folder holding the proving material: the prover's tests download it from a second stand-in,
# scripts/stand-in-material.mjs, on 127.0.0.1 and a free port above 10000; without it they are skipped),
# MATERIAL_PUBLIC (1: the one test that downloads the material from Midnight's data provider runs too), SEND (1: the
# sending tests' stand-in node, scripts/stand-in-node.mjs, on 127.0.0.1 and a free port above 10000, answering for the
# transfer fixture's made-up chain: its genesis, its Zswap root at its height; it keeps the transactions it is sent in
# OUT/node-kept/ and its log in OUT/node.jsonl, and sends nothing anywhere; without it those tests are skipped),
# TEXT_SIZE (a content size category the sending tests run the app at, as UICTContentSizeCategoryAccessibilityL), DAPP
# (1: the dApp tests' stand-in page, scripts/stand-in-dapp.mjs, on 127.0.0.1 and a free port above 10000, holding the
# example dApp's counter on the transfer fixture's chain, its deploy carrying Dust toward its fee
# (Fixtures/dapp-carried.json) and its deploy with a registration of the wallet's NIGHT (Fixtures/dapp-allowance.json);
# its log goes to OUT/dapp.jsonl; without it those tests are skipped), DAPP_EXAMPLE (the address of the example dApp of spec 00102, served apart, for the one test that opens it
# on the fixture wallet; it reads UmbraDB from its own settings and is never handed a transaction to submit) and
# DAPP_COUNTER (a counter contract the example dApp attaches to in that test).
#
# The tests are built once (build-for-testing); each run edits a copy of the .xctestrun to hand the tests their
# variables. Nothing secret is passed here, and no test types a test wallet's words: XCUITest records the text a test
# types. The phrases the tests type are public (see UmbraWalletAppUITests.swift).
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:?tests or tour}"
: "${SIMULATOR:?SIMULATOR: the UDID of a booted simulator}"
UPSTREAM="${UPSTREAM:-http://127.0.0.1:10540}"
OUT="${OUT:-$HERE/results/ui-tests}"
DD="$HERE/build/AppDerivedData"
mkdir -p "$OUT"

if [[ "${SKIP_BUILD:-0}" != 1 ]]; then
  [[ -d "$HERE/Frameworks/ps_clientFFI.xcframework" ]] || { echo "no Frameworks/: run scripts/test.sh first" >&2; exit 1; }
  xcodegen generate --spec "$HERE/App/project.yml" --quiet
  nice -n 10 xcodebuild build-for-testing -project "$HERE/App/UmbraWalletApp.xcodeproj" -scheme UmbraWalletApp -configuration Debug \
    -destination "platform=iOS Simulator,id=$SIMULATOR" -derivedDataPath "$DD" -jobs 4 -quiet
fi
XCTESTRUN="$(ls -t "$DD"/Build/Products/UmbraWalletApp_*.xctestrun | head -1)"
# The copy stays beside the original: its paths are relative to its own folder (__TESTROOT__).
RUN="$(dirname "$XCTESTRUN")/run-$MODE.xctestrun"
cp "$XCTESTRUN" "$RUN"
PB=/usr/libexec/PlistBuddy
TARGET=":UmbraWalletAppUITests"
setenv() { "$PB" -c "Delete $TARGET:EnvironmentVariables:$1" "$RUN" 2>/dev/null || true; "$PB" -c "Add $TARGET:EnvironmentVariables:$1 string $2" "$RUN"; }

STAND_IN_PID=""
MATERIAL_PID=""
NODE_PID=""
DAPP_PID=""
cleanup() {
  for pid in $STAND_IN_PID $MATERIAL_PID $NODE_PID $DAPP_PID; do kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; done
}
trap cleanup EXIT

case "$MODE" in
  tests)
    PORT=""
    for _ in $(seq 1 50); do
      candidate=$((10000 + RANDOM % 50000))
      if ! nc -z 127.0.0.1 "$candidate" 2>/dev/null; then PORT="$candidate"; break; fi
    done
    [[ -n "$PORT" ]] || { echo "no free port" >&2; exit 1; }
    node "$HERE/scripts/stand-in-server.mjs" --upstream "$UPSTREAM" --port "$PORT" --log "$OUT/stand-in.jsonl" --topics --made-up-frames --control \
      > "$OUT/stand-in.log" 2>&1 &
    STAND_IN_PID=$!
    for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$PORT/shielded/manifest" && break; sleep 0.5; done
    setenv STAND_IN "http://127.0.0.1:$PORT"
    # A port where nothing listens, for the Config tests' wrong addresses, and the node the good one names.
    CLOSED=""
    for _ in $(seq 1 50); do
      candidate=$((10000 + RANDOM % 50000))
      if ! nc -z 127.0.0.1 "$candidate" 2>/dev/null; then CLOSED="$candidate"; break; fi
    done
    setenv CLOSED_PORT "$CLOSED"
    # The proving material's stand-in source, for the prover's tests.
    if [[ -n "${MATERIAL:-}" ]]; then
      MPORT=""
      for _ in $(seq 1 50); do
        candidate=$((10000 + RANDOM % 50000))
        if [[ "$candidate" != "$PORT" && "$candidate" != "$CLOSED" ]] && ! nc -z 127.0.0.1 "$candidate" 2>/dev/null; then MPORT="$candidate"; break; fi
      done
      [[ -n "$MPORT" ]] || { echo "no free port" >&2; exit 1; }
      node "$HERE/scripts/stand-in-material.mjs" --material "$MATERIAL" --port "$MPORT" --log "$OUT/stand-in-material.jsonl" \
        > "$OUT/stand-in-material.log" 2>&1 &
      MATERIAL_PID=$!
      for _ in $(seq 1 60); do grep -q "stand-in material on" "$OUT/stand-in-material.log" 2>/dev/null && break; sleep 0.5; done
      setenv MATERIAL_STAND_IN "http://127.0.0.1:$MPORT"
    fi
    if [[ "${MATERIAL_PUBLIC:-}" == 1 ]]; then setenv MATERIAL_PUBLIC 1; fi
    # The sending tests' stand-in node: the transfer fixture's chain.
    if [[ "${SEND:-}" == 1 ]]; then
      NPORT=""
      for _ in $(seq 1 50); do
        candidate=$((10000 + RANDOM % 50000))
        if [[ "$candidate" != "$PORT" && "$candidate" != "$CLOSED" && "$candidate" != "${MPORT:-}" ]] && ! nc -z 127.0.0.1 "$candidate" 2>/dev/null; then
          NPORT="$candidate"; break
        fi
      done
      [[ -n "$NPORT" ]] || { echo "no free port" >&2; exit 1; }
      FIXTURE="$HERE/Tests/UmbraWalletTests/Fixtures/transfer-web-wallet.json"
      CHAIN="$(node -e 'const m = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).sync.shielded.manifest;
        console.log(`${m.genesis} ${m.height} ${m.names.paths.root}`)' "$FIXTURE")"
      read -r GENESIS HEIGHT ROOT <<< "$CHAIN"
      node "$HERE/scripts/stand-in-node.mjs" --port "$NPORT" --metadata "$HERE/Tests/UmbraWalletTests/Fixtures/preprod-metadata.bin" \
        --log "$OUT/node.jsonl" --genesis "$GENESIS" --best "$HEIGHT" --root "$HEIGHT:$ROOT" --keep "$OUT/node-kept" > "$OUT/node.log" 2>&1 &
      NODE_PID=$!
      for _ in $(seq 1 60); do grep -q "stand-in node on" "$OUT/node.log" 2>/dev/null && break; sleep 0.5; done
      setenv NODE_STAND_IN "ws://127.0.0.1:$NPORT"
      setenv NODE_LOG "$OUT/node.jsonl"
    fi
    # The dApp tests' stand-in page.
    if [[ "${DAPP:-}" == 1 ]]; then
      DPORT=""
      for _ in $(seq 1 50); do
        candidate=$((10000 + RANDOM % 50000))
        if [[ "$candidate" != "$PORT" && "$candidate" != "$CLOSED" && "$candidate" != "${MPORT:-}" && "$candidate" != "${NPORT:-}" ]] \
          && ! nc -z 127.0.0.1 "$candidate" 2>/dev/null; then
          DPORT="$candidate"; break
        fi
      done
      [[ -n "$DPORT" ]] || { echo "no free port" >&2; exit 1; }
      node "$HERE/scripts/stand-in-dapp.mjs" --port "$DPORT" --fixture "$HERE/Tests/UmbraWalletTests/Fixtures/dapp-counter.json" \
        --carried "$HERE/Tests/UmbraWalletTests/Fixtures/dapp-carried.json" --allowance "$HERE/Tests/UmbraWalletTests/Fixtures/dapp-allowance.json" \
        --log "$OUT/dapp.jsonl" > "$OUT/dapp.log" 2>&1 &
      DAPP_PID=$!
      for _ in $(seq 1 60); do grep -q "stand-in dApp on" "$OUT/dapp.log" 2>/dev/null && break; sleep 0.5; done
      setenv DAPP_STAND_IN "http://127.0.0.1:$DPORT"
    fi
    if [[ -n "${DAPP_EXAMPLE:-}" ]]; then setenv DAPP_EXAMPLE "$DAPP_EXAMPLE"; fi
    if [[ -n "${DAPP_COUNTER:-}" ]]; then setenv DAPP_COUNTER "$DAPP_COUNTER"; fi
    if [[ -n "${TEXT_SIZE:-}" ]]; then setenv TEXT_SIZE "$TEXT_SIZE"; fi
    setenv NODE "${NODE:-ws://192.168.100.82:9944}"
    # The WebSocket card's test writes its screenshots here, and the open checks what they read.
    setenv SHOTS "$OUT/shots"
    setenv CHECKS "$OUT/checks"
    ONLY=(-only-testing:UmbraWalletAppUITests/UmbraWalletAppUITests${ONLY_TEST:+/$ONLY_TEST})
    DIAGNOSTICS=()
    ;;
  tour)
    setenv SHOTS "$OUT/shots"
    ONLY=(-only-testing:UmbraWalletAppUITests/ScreenTour)
    DIAGNOSTICS=()
    ;;
  *) echo "tests or tour" >&2; exit 2 ;;
esac

BUNDLE="$OUT/$MODE.xcresult"
rm -rf "$BUNDLE"
set +e
nice -n 10 xcodebuild test-without-building -xctestrun "$RUN" -destination "platform=iOS Simulator,id=$SIMULATOR" \
  -resultBundlePath "$BUNDLE" "${ONLY[@]}" ${DIAGNOSTICS[@]+"${DIAGNOSTICS[@]}"} > "$OUT/$MODE.log" 2>&1
STATUS=$?
set -e
grep -E "Test Case .*(passed|failed|skipped)|Executed|TEST (EXECUTE )?(SUCCEEDED|FAILED)|error:" "$OUT/$MODE.log" | tail -40
exit $STATUS
