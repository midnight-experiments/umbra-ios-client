#!/usr/bin/env bash
# Builds the app "UmbraDB PIR Wallet" (App/project.yml) for an iPhone, installs it on a connected phone and launches it
# (plan 00067, phase 7). Nothing secret reaches the app from here: a wallet's words are pasted or typed on the phone.
#
#   DEVELOPMENT_TEAM=<team id> scripts/run-device.sh [build|install|launch|all]
#   scripts/run-device.sh build-unsigned      a phone's build with no signing: shows the project builds for a phone
#                                             (it cannot be installed)
#
# Environment:
#   DEVELOPMENT_TEAM  the team the app is signed with. Automatic signing makes the profile: it needs that team's account
#                     in Xcode, and registers the app's identifier (local.umbradb.pir-wallet) with the team.
#   SERVER            the UmbraDB server's address Config starts from on the phone; by default the public Preprod
#                     server, https://preprod-umbradb.zkdojo.com, over TLS (a phone cannot reach the Mac's 127.0.0.1;
#                     no relay is needed). Config's "This Mac" choice still offers the local server, for the simulator.
#   NODE              the same for the node; by default the public Preprod node, wss://preprod-rpc.zkdojo.com.
#   PROVER            the same for the proof server; empty by default, as the app does not send.
#   DEVICE            the phone, as `xcrun devicectl list devices` names it; by default the first iPhone listed as
#                     available or connected.
#   CONFIGURATION     Release (default) or Debug.
# The build goes to build/DeviceDerivedData. Needs Frameworks/ (scripts/test.sh, or the Rust repository's
# scripts/build-ios.sh and the two copies it makes), XcodeGen, and for install and launch the phone connected, unlocked,
# trusted and in Developer Mode.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
STEP="${1:-all}"
CONFIGURATION="${CONFIGURATION:-Release}"
BUNDLE=local.umbradb.pir-wallet
DD="$HERE/build/DeviceDerivedData"
APP="$DD/Build/Products/$CONFIGURATION-iphoneos/UmbraWalletApp.app"

# The addresses Config starts from (build settings, not secrets): the public Preprod servers unless given others.
SERVER="${SERVER:-https://preprod-umbradb.zkdojo.com}"
NODE="${NODE:-wss://preprod-rpc.zkdojo.com}"
ADDRESSES=("UMBRA_DEFAULT_SERVER=$SERVER" "UMBRA_DEFAULT_NODE=$NODE")
[[ -n "${PROVER:-}" ]] && ADDRESSES+=("UMBRA_DEFAULT_PROVER=$PROVER")

build() {
  [[ -d "$HERE/Frameworks/ps_clientFFI.xcframework" ]] || { echo "no Frameworks/: run scripts/test.sh first" >&2; exit 1; }
  xcodegen generate --spec "$HERE/App/project.yml" --quiet
  # A generic destination: xcodebuild does not take devicectl's CoreDevice identifiers.
  nice -n 10 xcodebuild build -project "$HERE/App/UmbraWalletApp.xcodeproj" -scheme UmbraWalletApp -configuration "$CONFIGURATION" \
    -destination "generic/platform=iOS" -derivedDataPath "$DD" -jobs 4 -quiet "$@" ${ADDRESSES[@]+"${ADDRESSES[@]}"}
  echo "built: $APP"
}

device() {
  if [[ -n "${DEVICE:-}" ]]; then echo "$DEVICE"; return; fi
  # A phone reachable for an install is listed as `available (paired)` or, once a tunnel to it is open, `connected`;
  # `unavailable` is neither.
  xcrun devicectl list devices 2>/dev/null | grep -E 'iPhone' | grep -Ev 'unavailable' | grep -E 'available|connected' \
    | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}' | head -1
}

case "$STEP" in
  build-unsigned)
    build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
    exit 0
    ;;
  build | install | launch | all) ;;
  *) echo "build, install, launch, all or build-unsigned" >&2; exit 2 ;;
esac

if [[ "$STEP" == build || "$STEP" == all ]]; then
  : "${DEVELOPMENT_TEAM:?set DEVELOPMENT_TEAM to the identifier of the signing team}"
  build -allowProvisioningUpdates DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Automatic
fi
if [[ "$STEP" == install || "$STEP" == launch || "$STEP" == all ]]; then
  PHONE="$(device)"
  [[ -n "$PHONE" ]] || { echo "no available iPhone: xcrun devicectl list devices" >&2; exit 1; }
fi
if [[ "$STEP" == install || "$STEP" == all ]]; then
  [[ -d "$APP" ]] || { echo "no build at $APP: run the build step first" >&2; exit 1; }
  xcrun devicectl device install app --device "$PHONE" "$APP"
fi
if [[ "$STEP" == launch || "$STEP" == all ]]; then
  # No environment and no argument: the app reads nothing secret at launch, and its words come from its own screen.
  xcrun devicectl device process launch --device "$PHONE" --terminate-existing "$BUNDLE"
fi
