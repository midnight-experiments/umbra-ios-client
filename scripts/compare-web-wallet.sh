#!/usr/bin/env bash
# One wallet synced by umbra-sync and by the web wallet's headless sync, one after the other, at the same height, and
# their readings and requests compared (scripts/compare-web-wallet.mjs). Both go through a stand-in server that pins the
# latest manifests at the height it read when it started (scripts/stand-in-server.mjs --pin) and records the requests
# it received.
#
#   NAME=PSS_MNEMONIC_A PADDING=pow2 OUT=<folder> PORT=<free port above 10000> WEB_WALLET=<web wallet clone> \
#     SERVER=http://127.0.0.1:10540 [SYNCS=2] [STAND_IN="--hold-back-nullifiers 60 --alternate"] scripts/compare-web-wallet.sh
#
# SYNCS: syncs each wallet runs one after the other, from what the first stored (memory). STAND_IN: more options of the
# stand-in server, after --pin.
#
# The mnemonic is in the environment variable NAME, set by the caller; nothing here prints it. The web wallet's clone is
# only read: its run writes its JSON into OUT, and Node's temporary files into OUT/tmp. umbra-sync is built in release.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
: "${NAME:?the environment variable that holds the mnemonic}" "${OUT:?a folder for the readings}" "${PORT:?a free port above 10000}"
: "${WEB_WALLET:?the clone of the web wallet}"
PADDING="${PADDING:-pow2}"
SERVER="${SERVER:-http://127.0.0.1:10540}"
SYNCS="${SYNCS:-1}"
read -r -a STAND_IN_ARGS <<< "${STAND_IN:-}"
LABEL="${LABEL:-$(echo "$NAME" | tr 'A-Z_' 'a-z-')-$PADDING}"
mkdir -p "$OUT/tmp"
if curl -s -o /dev/null "http://127.0.0.1:$PORT/"; then echo "port $PORT is already in use" >&2; exit 1; fi

nice -n 10 swift build -c release -j 4 --product umbra-sync --package-path "$HERE" > "$OUT/$LABEL-build.log" 2>&1
BIN="$(swift build -c release --show-bin-path --package-path "$HERE")/umbra-sync"

node "$HERE/scripts/stand-in-server.mjs" --upstream "$SERVER" --port "$PORT" --log "$OUT/$LABEL-server.jsonl" --pin ${STAND_IN_ARGS[@]+"${STAND_IN_ARGS[@]}"} > "$OUT/$LABEL-stand-in.log" 2>&1 &
STAND_IN=$!
cleanup() { kill "$STAND_IN" 2>/dev/null || true; wait "$STAND_IN" 2>/dev/null || true; }
trap cleanup EXIT
for _ in $(seq 1 50); do grep -q "stand-in on" "$OUT/$LABEL-stand-in.log" 2>/dev/null && break; sleep 0.1; done
cat "$OUT/$LABEL-stand-in.log"

"$BIN" --no-dust --server "http://127.0.0.1:$PORT" --env "$NAME" --padding "$PADDING" --syncs "$SYNCS" --out "$OUT/$LABEL-umbra-sync.json" > "$OUT/$LABEL-umbra-sync.log" 2>&1
SWIFT_REQUESTS=$(wc -l < "$OUT/$LABEL-server.jsonl" | tr -d ' ')
(cd "$WEB_WALLET" && TMPDIR="$OUT/tmp" nice -n 10 node --import tsx scripts/headless-sync.ts --no-dust --server "http://127.0.0.1:$PORT" \
  --env "$NAME" --padding "$PADDING" --syncs "$SYNCS" --out "$OUT/$LABEL-web-wallet.json") > "$OUT/$LABEL-web-wallet.log" 2>&1
ALL_REQUESTS=$(wc -l < "$OUT/$LABEL-server.jsonl" | tr -d ' ')
echo "the stand-in received $SWIFT_REQUESTS requests from umbra-sync and $((ALL_REQUESTS - SWIFT_REQUESTS)) from the web wallet"
node "$HERE/scripts/compare-web-wallet.mjs" "$OUT/$LABEL-umbra-sync.json" "$OUT/$LABEL-web-wallet.json" "$OUT/$LABEL-server.jsonl" "$SWIFT_REQUESTS"
