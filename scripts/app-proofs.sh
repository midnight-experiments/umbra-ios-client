#!/usr/bin/env bash
# The test transactions the app proved on a simulator (Details, Prover, "Prove the test transactions"), read from the
# app's Documents folder (`prover-tests/`: each proved transaction, `<kind>-<time>-<id>.proved.bin`, and a line of its
# figures in `proofs.jsonl`). They are the two synthetic transactions of made-up keys, public by design; the app writes
# nothing else there, and never a transfer's transaction.
#
#   SIMULATOR=<UDID> scripts/app-proofs.sh clear              deletes them (before a run)
#   SIMULATOR=<UDID> OUT=<folder> scripts/app-proofs.sh fetch copies them to OUT (for a verifier outside the app)
set -euo pipefail
MODE="${1:?clear or fetch}"
: "${SIMULATOR:?the UDID of the simulator the app runs on}"
BUNDLE=local.umbradb.pir-wallet
CONTAINER="$(xcrun simctl get_app_container "$SIMULATOR" "$BUNDLE" data)"
FOLDER="$CONTAINER/Documents/prover-tests"
case "$MODE" in
  clear)
    rm -rf "$FOLDER"
    echo "cleared $FOLDER"
    ;;
  fetch)
    : "${OUT:?a folder for the proved transactions}"
    mkdir -p "$OUT"
    [[ -d "$FOLDER" ]] || { echo "no proved test transaction in $FOLDER" >&2; exit 1; }
    cp "$FOLDER"/*.proved.bin "$FOLDER"/proofs.jsonl "$OUT"/
    ls -l "$OUT"
    ;;
  *) echo "clear or fetch" >&2; exit 2 ;;
esac
