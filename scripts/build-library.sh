#!/usr/bin/env bash
# Builds the Rust library the app links, in the Rust repository (RUST_CLIENT, default ../universal-gpu-reinspire-client;
# its scripts/build-ios.sh), with the feature `prover`: the ledger's own prover called natively (`provingMaterialFiles`,
# `ProvingMaterial`, `prove`), which the app's prover (`Sources/UmbraWallet/Prover/`) needs. Then copies the XCFramework
# and the Swift bindings into this package, `Frameworks/ps_clientFFI.xcframework` and
# `Sources/PsClient/ps_client.swift`, build outputs that are not committed.
#
#   [RUST_CLIENT=<Rust repository>] [JOBS=4] scripts/build-library.sh
#
# FEATURES names the library's features (default `prover`; the app does not build without it). The build uses
# `nice -n 10` and JOBS jobs (4 by default). scripts/test.sh calls this first.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
RUST="$(cd "${RUST_CLIENT:-$HERE/../universal-gpu-reinspire-client}" && pwd)"
FEATURES="${FEATURES-prover}"

(cd "$RUST" && FEATURES="$FEATURES" JOBS="${JOBS:-4}" DIST=dist/ios scripts/build-ios.sh)
if [[ ",$FEATURES," == *",prover,"* ]] && ! grep -q 'public func prove(unproven: Data' "$RUST/dist/ios/ps_client.swift"; then
  echo "the bindings have no prove(unproven:material:threads:): the library was not built with the feature prover" >&2
  exit 1
fi
rm -rf "$HERE/Frameworks" && mkdir -p "$HERE/Frameworks" "$HERE/Sources/PsClient"
cp -R "$RUST/dist/ios/ps_clientFFI.xcframework" "$HERE/Frameworks/"
cp "$RUST/dist/ios/ps_client.swift" "$HERE/Sources/PsClient/"
echo "Frameworks/ps_clientFFI.xcframework and Sources/PsClient/ps_client.swift from $RUST at $(git -C "$RUST" rev-parse --short HEAD)${FEATURES:+ (features: $FEATURES)}"
