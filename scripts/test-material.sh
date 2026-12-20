#!/usr/bin/env bash
# The proving material's store and the prover, on the Mac, against a stand-in source: starts
# scripts/stand-in-material.mjs on 127.0.0.1 (a free port above 10000, or PORT) serving MATERIAL, a folder holding the
# 12 files under the data provider's names, then runs MaterialStoreLiveTests (a full download, a second launch that
# downloads nothing, a file missing, cut short, shorter, with another hash, changed on the device), ProverLiveTests
# (the two synthetic test transactions proved by the Rust library's prover, written to OUT/proved/ for a verifier
# outside this package) and UnshieldedTransferLiveTests (unshielded transfers proved, then checked as the app checks
# them before the node), and stops the stand-in. Needs Frameworks/ built with the feature `prover`
# (scripts/build-library.sh). The data provider itself is not asked.
#
#   MATERIAL=<folder of the material> OUT=<folder> [PORT=<free port above 10000>] scripts/test-material.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
: "${MATERIAL:?a folder holding the proving material}" "${OUT:?a folder for the logs and the proved transactions}"
mkdir -p "$OUT/tmp" "$OUT/proved"
if [[ -z "${PORT:-}" ]]; then
  for _ in $(seq 1 50); do
    candidate=$((10000 + RANDOM % 50000))
    if ! nc -z 127.0.0.1 "$candidate" 2>/dev/null; then PORT="$candidate"; break; fi
  done
fi
[[ -n "${PORT:-}" ]] || { echo "no free port" >&2; exit 1; }
if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN > /dev/null 2>&1; then echo "port $PORT is in use" >&2; exit 1; fi

node "$HERE/scripts/stand-in-material.mjs" --material "$MATERIAL" --port "$PORT" --log "$OUT/stand-in-material.jsonl" \
  > "$OUT/stand-in-material.log" 2>&1 &
STAND_IN=$!
cleanup() { kill "$STAND_IN" 2>/dev/null || true; wait "$STAND_IN" 2>/dev/null || true; rm -rf "$OUT/tmp"; }
trap cleanup EXIT
for _ in $(seq 1 100); do grep -q "stand-in material on" "$OUT/stand-in-material.log" 2>/dev/null && break; sleep 0.1; done
cat "$OUT/stand-in-material.log"

cd "$HERE"
UMBRA_MATERIAL_STAND_IN="http://127.0.0.1:$PORT" UMBRA_PROVED_OUT="$OUT/proved" TMPDIR="$OUT/tmp/" \
  nice -n 10 swift test -j 4 --filter 'MaterialStoreLiveTests|ProverLiveTests|UnshieldedTransferLiveTests' > "$OUT/material-tests.log" 2>&1 \
  || { tail -40 "$OUT/material-tests.log" >&2; exit 1; }
grep -E "PROVED|UNSHIELDED|Test Case .*(passed|failed|skipped)|Executed" "$OUT/material-tests.log" | sort -u
ls -l "$OUT/proved"
