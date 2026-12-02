#!/usr/bin/env bash
# One wallet's transfers drafted by umbra-sync (the Swift side and the Rust library) and by the web wallet's own code,
# at the same height and time, and the two compared (scripts/compare-transfer.mjs). Both sync through a stand-in
# server pinned at the height H it read when it started (scripts/stand-in-server.mjs --pin): the server's height is H,
# every file and manifest is answered as of H on the routes by height, and the ledger parameters are H's. Both wallets
# read every file as of the server's height (project 00072), so both sync at H. umbra-sync then drafts its cases
# (`--draft`, `auto` by default: picked from the coins that can be spent now), and the web wallet drafts the same
# requests at the same time (scripts/draft-web-wallet.mts). WEB_WALLET must be a clone of the web wallet that reads by
# height (umbra-web-client from 24d3685, pull request 4): an older one fails its file check on the servers' new etag.
#
#   NAME=PSS_MNEMONIC_A TO=<a shielded address> OUT=<folder> PORT=<free port above 10000> WEB_WALLET=<web wallet clone> \
#     SERVER=http://127.0.0.1:10540 [PADDING=pow2] [DRAFTS="auto"|"TYPE:AMOUNT …"] scripts/compare-transfer.sh
#
# The mnemonic is in the environment variable NAME, set by the caller; nothing here prints it. Nothing is proved or
# sent: of each unproved transaction (a secret), only its length is written. The web wallet's clone is only read; its
# run writes its JSON into OUT and Node's temporary files into OUT/tmp, removed at the end. umbra-sync is built in
# release.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
: "${NAME:?the environment variable that holds the mnemonic}" "${OUT:?a folder for the drafts}" "${PORT:?a free port above 10000}"
: "${WEB_WALLET:?the clone of the web wallet}" "${TO:?the shielded address to send to}"
PADDING="${PADDING:-pow2}"
SERVER="${SERVER:-http://127.0.0.1:10540}"
read -r -a SPECS <<< "${DRAFTS:-auto}"
DRAFT_ARGS=()
for spec in "${SPECS[@]}"; do DRAFT_ARGS+=(--draft "$spec"); done
LABEL="${LABEL:-$(echo "$NAME" | tr 'A-Z_' 'a-z-')-transfer}"
mkdir -p "$OUT/tmp"
if curl -s -o /dev/null "http://127.0.0.1:$PORT/"; then echo "port $PORT is already in use" >&2; exit 1; fi

nice -n 10 swift build -c release -j 4 --product umbra-sync --package-path "$HERE" > "$OUT/$LABEL-build.log" 2>&1
BIN="$(swift build -c release --show-bin-path --package-path "$HERE")/umbra-sync"

node "$HERE/scripts/stand-in-server.mjs" --upstream "$SERVER" --port "$PORT" --log "$OUT/$LABEL-server.jsonl" --pin \
  --save-pinned "$OUT/$LABEL-pinned" > "$OUT/$LABEL-stand-in.log" 2>&1 &
STAND_IN=$!
cleanup() { kill "$STAND_IN" 2>/dev/null || true; wait "$STAND_IN" 2>/dev/null || true; rm -rf "$OUT/tmp"; }
trap cleanup EXIT
for _ in $(seq 1 100); do grep -q "stand-in on" "$OUT/$LABEL-stand-in.log" 2>/dev/null && break; sleep 0.1; done
cat "$OUT/$LABEL-stand-in.log"

NOW=$(date +%s)
"$BIN" --server "http://127.0.0.1:$PORT" --env "$NAME" --padding "$PADDING" "${DRAFT_ARGS[@]}" --to "$TO" --now "$NOW" \
  --draft-out "$OUT/$LABEL-umbra-sync.json" > "$OUT/$LABEL-umbra-sync.log" 2>&1
(cd "$WEB_WALLET" && TMPDIR="$OUT/tmp" nice -n 10 node --import tsx "$HERE/scripts/draft-web-wallet.mts" "$WEB_WALLET" \
  --server "http://127.0.0.1:$PORT" --env "$NAME" --padding "$PADDING" --cases "$OUT/$LABEL-umbra-sync.json" \
  --out "$OUT/$LABEL-web-wallet.json") > "$OUT/$LABEL-web-wallet.log" 2>&1
sed -n '/^drafts at/,$p' "$OUT/$LABEL-umbra-sync.log"
cat "$OUT/$LABEL-web-wallet.log"
node "$HERE/scripts/compare-transfer.mjs" "$OUT/$LABEL-umbra-sync.json" "$OUT/$LABEL-web-wallet.json"
