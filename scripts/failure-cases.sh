#!/usr/bin/env bash
# The sync's failure cases, shielded and Dust, against a stand-in server (scripts/stand-in-server.mjs) in front of a real
# one: a wallet synced once into a storage folder, then synced again while the stand-in changes one thing. For each
# case: the report names the reason, and what the wallet holds, both halves, is unchanged, in memory (the view written
# right after the failed sync) and in storage (the folder's bytes, and the view a new process reads from it). Every
# view values the Dust at one time (`--at`, the time the script started), so two views of one state are equal. Among
# the cases, the Dust routes alone gone: the shielded half syncs and saves, then the Dust sync fails, and both halves
# go back. Also the 412 met once, which the sync gets past by reading the manifest again.
#
#   NAME=PSS_MNEMONIC_A OUT=<folder> PORT=<free port above 10000> SERVER=http://127.0.0.1:10540 scripts/failure-cases.sh
#
# The mnemonic is in the environment variable NAME, set by the caller; nothing here prints it. Every run reaches the
# stand-in at the same address, since a wallet's stored state is kept per server address. The height-out-of-the-window
# case waits until the pinned height has left the real server's window (WINDOW_WAIT seconds, 150 by default).
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
: "${NAME:?the environment variable that holds the mnemonic}" "${OUT:?a folder for the results}" "${PORT:?a free port above 10000}"
SERVER="${SERVER:-http://127.0.0.1:10540}"
STORE="$OUT/storage"
URL="http://127.0.0.1:$PORT"
mkdir -p "$OUT"
rm -rf "$STORE" "$OUT"/*.json "$OUT"/*.jsonl "$OUT"/*.log
if curl -s -o /dev/null "$URL/"; then echo "port $PORT is already in use" >&2; exit 1; fi
nice -n 10 swift build -c release -j 4 --product umbra-sync --package-path "$HERE" > "$OUT/build.log" 2>&1 || { tail -20 "$OUT/build.log"; exit 1; }
BIN="$(swift build -c release --show-bin-path --package-path "$HERE")/umbra-sync"
STAND_IN=""
start() { # label stand-in-options…
  local label=$1; shift
  node "$HERE/scripts/stand-in-server.mjs" --upstream "$SERVER" --port "$PORT" --log "$OUT/$label-server.jsonl" "$@" > "$OUT/$label-stand-in.log" 2>&1 &
  STAND_IN=$!
  for _ in $(seq 1 50); do grep -q "stand-in on" "$OUT/$label-stand-in.log" 2>/dev/null && break; sleep 0.1; done
}
stop() { [[ -n "$STAND_IN" ]] && { kill "$STAND_IN" 2>/dev/null; wait "$STAND_IN" 2>/dev/null; }; STAND_IN=""; }
trap stop EXIT
digest() { (cd "$STORE" && find . -type f | sort | xargs shasum -a 256 | shasum -a 256 | cut -c1-16); }
AT="$(node -e 'console.log(new Date().toISOString())')"
sync() { "$BIN" --server "$URL" --env "$NAME" --storage "$STORE" --at "$AT" "$@"; }
FAILED=0

# The wallet's state before the cases: one sync through a stand-in that pins the latest manifests and holds back the
# last 60 nullifier entries, so that every later sync has a file range to read.
start initial --pin --hold-back-nullifiers 60
sync --out "$OUT/initial.json" > "$OUT/initial.log" 2>&1 || { echo "the initial sync failed"; cat "$OUT/initial.log"; exit 1; }
stop
echo "initial sync: $(grep -E '^shielded at height' "$OUT/initial.log"); $(grep -E '^dust at height' "$OUT/initial.log")"

# One case: the stand-in's options, then whether the sync must fail (fails) or get past it (passes).
case_run() { # label expect stand-in-options…
  local label=$1 expect=$2; shift 2
  sync --syncs 0 --out "$OUT/$label-before.json" > /dev/null 2>&1
  local before; before=$(digest)
  [[ "$label" == gone-port ]] || start "$label" "$@"
  sync --out "$OUT/$label-after.json" > "$OUT/$label.log" 2>&1
  local status=$?
  stop
  sync --syncs 0 --out "$OUT/$label-stored.json" > /dev/null 2>&1
  local after; after=$(digest)
  local error; error=$(node -e 'const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).reports; console.log(r.length ? (r[r.length - 1].error ?? "none") : "no report")' "$OUT/$label-after.json")
  local memory stored
  memory=$(node "$HERE/scripts/compare-web-wallet.mjs" --view-only "$OUT/$label-after.json" "$OUT/$label-before.json" | tail -1)
  stored=$(node "$HERE/scripts/compare-web-wallet.mjs" --view-only "$OUT/$label-stored.json" "$OUT/$label-before.json" | tail -1)
  local verdict=PASS
  if [[ "$expect" == fails ]]; then
    [[ $status -eq 1 && "$error" != none && "$before" == "$after" && "$memory" == EQUAL && "$stored" == EQUAL ]] || verdict=FAIL
    echo "$verdict $label: exit $status; reason: $error; storage $before → $after; view in memory $memory, stored $stored"
  else
    [[ $status -eq 0 && "$error" == none ]] || verdict=FAIL
    echo "$verdict $label: exit $status; reason: $error; requests: $(grep -cE '"status"' "$OUT/$label-server.jsonl") received, of which $(grep -c '"status":412' "$OUT/$label-server.jsonl") answered 412"
  fi
  [[ "$verdict" == PASS ]] || FAILED=1
}

case_run wrong-genesis fails --manifest-genesis 1111111111111111111111111111111111111111111111111111111111111111
case_run 412-always fails --fail-file nullifiers --fail-times 1000
case_run gone-mid-sync fails --gone-after 1
case_run gone-port fails
case_run dust-gone fails --gone-path /mod-dust/

# A height out of the window: the stand-in pins the latest manifest, the wallet waits until that height has left the
# real server's window of 20 heights, then syncs: the server refuses the pinned height.
start window-pin --pin
sync --syncs 0 --out "$OUT/height-gone-before.json" > /dev/null 2>&1
before=$(digest)
pinned=$(grep -oE 'mod-shielded at [0-9]+' "$OUT/window-pin-stand-in.log")
sleep "${WINDOW_WAIT:-150}"
oldest=$(curl -s "$SERVER/mod-shielded/manifest" | node -e 'let t = ""; process.stdin.on("data", (d) => (t += d)).on("end", () => console.log(JSON.parse(t).oldestHeight))')
sync --out "$OUT/height-gone-after.json" > "$OUT/height-gone.log" 2>&1
status=$?
stop
sync --syncs 0 --out "$OUT/height-gone-stored.json" > /dev/null 2>&1
after=$(digest)
error=$(node -e 'const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).reports; console.log(r[r.length - 1].error ?? "none")' "$OUT/height-gone-after.json")
memory=$(node "$HERE/scripts/compare-web-wallet.mjs" --view-only "$OUT/height-gone-after.json" "$OUT/height-gone-before.json" | tail -1)
stored=$(node "$HERE/scripts/compare-web-wallet.mjs" --view-only "$OUT/height-gone-stored.json" "$OUT/height-gone-before.json" | tail -1)
verdict=PASS
[[ $status -eq 1 && "$error" == *height-gone* && "$before" == "$after" && "$memory" == EQUAL && "$stored" == EQUAL ]] || verdict=FAIL
[[ "$verdict" == PASS ]] || FAILED=1
echo "$verdict height-gone: $pinned, the server's oldest $oldest; exit $status; reason: $error; storage $before → $after; view in memory $memory, stored $stored; $(grep -c '"status":410' "$OUT/window-pin-server.jsonl") refusals received"

# Last, as it changes the wallet: a 412 met once, in the middle of the files (after the manifest, at the nullifier file):
# the sync reads the manifest again and goes on.
case_run 412-once passes --fail-file nullifiers --fail-times 1
exit $FAILED
