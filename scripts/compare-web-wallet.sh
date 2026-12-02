#!/usr/bin/env bash
# One wallet synced by umbra-sync and by the web wallet's headless sync, one after the other, at the same height, and
# their readings and requests compared (scripts/compare-web-wallet.mjs). Both go through a stand-in server that pins the
# latest manifests at the height it read when it started (scripts/stand-in-server.mjs --pin) and records the requests
# it received.
#
#   NAME=PSS_MNEMONIC_A PADDING=pow2 OUT=<folder> PORT=<free port above 10000> WEB_WALLET=<web wallet clone> \
#     SERVER=http://127.0.0.1:10540 [SYNCS=2] [STAND_IN="--hold-back-nullifiers 60 --alternate"] [NO_DUST=1] \
#     scripts/compare-web-wallet.sh
#
# SYNCS: syncs each wallet runs one after the other, from what the first stored. STAND_IN: more options of the stand-in
# server, after --pin: `--hold-back-nullifiers 60 --alternate` gives each wallet's second sync 60 new nullifier entries
# at the same height; `--second-pin 36` gives it a later real height (about 6 blocks), both modules' files grown as the
# chain grew. NO_DUST=1: both leave Dust out.
#
# The Dust's value depends on the time it is valued at, and the web wallet's script values it when it writes its view:
# the web wallet's chains are valued again with its own functions at umbra-sync's time (scripts/dust-value-at.mts), and
# at a second time, 2 seconds after the newest chain's last coin was made (when a chain still gains), at which
# umbra-sync's wallet is viewed again from what it stored (`--syncs 0 --at`). umbra-sync stores into OUT/<label>-storage
# for that, removed at the end (public data only).
#
# The mnemonic is in the environment variable NAME, set by the caller; nothing here prints it. The web wallet's clone is
# only read: its run writes its JSON into OUT, and Node's temporary files into OUT/tmp, removed at the end. umbra-sync is
# built in release.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
: "${NAME:?the environment variable that holds the mnemonic}" "${OUT:?a folder for the readings}" "${PORT:?a free port above 10000}"
: "${WEB_WALLET:?the clone of the web wallet}"
PADDING="${PADDING:-pow2}"
SERVER="${SERVER:-http://127.0.0.1:10540}"
SYNCS="${SYNCS:-1}"
read -r -a STAND_IN_ARGS <<< "${STAND_IN:-}"
DUST_ARGS=()
if [[ -n "${NO_DUST:-}" ]]; then DUST_ARGS=(--no-dust); fi
LABEL="${LABEL:-$(echo "$NAME" | tr 'A-Z_' 'a-z-')-$PADDING}"
STORE="$OUT/$LABEL-storage"
mkdir -p "$OUT/tmp"
rm -rf "$STORE"
if curl -s -o /dev/null "http://127.0.0.1:$PORT/"; then echo "port $PORT is already in use" >&2; exit 1; fi

nice -n 10 swift build -c release -j 4 --product umbra-sync --package-path "$HERE" > "$OUT/$LABEL-build.log" 2>&1
BIN="$(swift build -c release --show-bin-path --package-path "$HERE")/umbra-sync"

node "$HERE/scripts/stand-in-server.mjs" --upstream "$SERVER" --port "$PORT" --log "$OUT/$LABEL-server.jsonl" --pin \
  --save-pinned "$OUT/$LABEL-pinned" ${STAND_IN_ARGS[@]+"${STAND_IN_ARGS[@]}"} > "$OUT/$LABEL-stand-in.log" 2>&1 &
STAND_IN=$!
cleanup() { kill "$STAND_IN" 2>/dev/null || true; wait "$STAND_IN" 2>/dev/null || true; rm -rf "$STORE" "$OUT/tmp"; }
trap cleanup EXIT
for _ in $(seq 1 100); do grep -q "stand-in on" "$OUT/$LABEL-stand-in.log" 2>/dev/null && break; sleep 0.1; done
# With --second-pin, the wallets start once the second height is pinned too.
if [[ " ${STAND_IN_ARGS[*]-} " == *" --second-pin "* ]]; then
  for _ in $(seq 1 3000); do grep -q "pinned again" "$OUT/$LABEL-stand-in.log" 2>/dev/null && break; sleep 0.1; done
  grep -q "pinned again" "$OUT/$LABEL-stand-in.log" || { echo "the stand-in pinned no second height" >&2; exit 1; }
fi
cat "$OUT/$LABEL-stand-in.log"

"$BIN" ${DUST_ARGS[@]+"${DUST_ARGS[@]}"} --server "http://127.0.0.1:$PORT" --env "$NAME" --padding "$PADDING" --syncs "$SYNCS" \
  --storage "$STORE" --out "$OUT/$LABEL-umbra-sync.json" > "$OUT/$LABEL-umbra-sync.log" 2>&1
SWIFT_REQUESTS=$(wc -l < "$OUT/$LABEL-server.jsonl" | tr -d ' ')
(cd "$WEB_WALLET" && TMPDIR="$OUT/tmp" nice -n 10 node --import tsx scripts/headless-sync.ts ${DUST_ARGS[@]+"${DUST_ARGS[@]}"} \
  --server "http://127.0.0.1:$PORT" --env "$NAME" --padding "$PADDING" --syncs "$SYNCS" --out "$OUT/$LABEL-web-wallet.json") > "$OUT/$LABEL-web-wallet.log" 2>&1
ALL_REQUESTS=$(wc -l < "$OUT/$LABEL-server.jsonl" | tr -d ' ')
echo "the stand-in received $SWIFT_REQUESTS requests from umbra-sync and $((ALL_REQUESTS - SWIFT_REQUESTS)) from the web wallet"

COMPARE_ARGS=()
if [[ -z "${NO_DUST:-}" ]]; then
  # The two times: umbra-sync's own, and 2 seconds after the newest chain's last coin (none without a chain).
  read -r AT1 AT2 < <(node -e '
    const d = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).view.dust;
    const newest = Math.max(...d.chains.map((c) => Date.parse(c.ctime)));
    console.log(d.at, d.chains.length > 0 ? new Date(newest + 2000).toISOString() : "-");' "$OUT/$LABEL-umbra-sync.json")
  TIMES=("$AT1")
  if [[ "$AT2" != "-" ]]; then
    "$BIN" --server "http://127.0.0.1:$PORT" --env "$NAME" --padding "$PADDING" --syncs 0 --storage "$STORE" --at "$AT2" \
      --out "$OUT/$LABEL-umbra-sync-at.json" > "$OUT/$LABEL-umbra-sync-at.log" 2>&1
    TIMES+=("$AT2")
    COMPARE_ARGS+=(--at-view "$OUT/$LABEL-umbra-sync-at.json")
  fi
  # The pinned Dust manifest of the reading's height (the second one's with --second-pin).
  MANIFEST=$(node -e '
    const fs = require("fs"), [reading, dir] = process.argv.slice(1);
    const height = JSON.parse(fs.readFileSync(reading, "utf8")).view.dust.height;
    const name = fs.readdirSync(dir).filter((f) => f.startsWith("mod-dust-manifest")).find((f) => JSON.parse(fs.readFileSync(`${dir}/${f}`, "utf8")).height === height);
    console.log(name === undefined ? "" : `${dir}/${name}`);' "$OUT/$LABEL-web-wallet.json" "$OUT/$LABEL-pinned")
  [[ -n "$MANIFEST" ]] || { echo "no pinned Dust manifest of the reading's height" >&2; exit 1; }
  (cd "$WEB_WALLET" && TMPDIR="$OUT/tmp" nice -n 10 node --import tsx "$HERE/scripts/dust-value-at.mts" "$WEB_WALLET" "$OUT/$LABEL-web-wallet.json" \
    "$MANIFEST" "${TIMES[@]}") > "$OUT/$LABEL-valuation.json" 2> "$OUT/$LABEL-valuation.log"
  COMPARE_ARGS+=(--valuation "$OUT/$LABEL-valuation.json")
fi
node "$HERE/scripts/compare-web-wallet.mjs" ${COMPARE_ARGS[@]+"${COMPARE_ARGS[@]}"} "$OUT/$LABEL-umbra-sync.json" "$OUT/$LABEL-web-wallet.json" \
  "$OUT/$LABEL-server.jsonl" "$SWIFT_REQUESTS"
