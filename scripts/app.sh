#!/usr/bin/env bash
# Builds the app "UmbraDB PIR Wallet" (App/project.yml) for the iOS simulator, installs it on a booted simulator and
# launches it. Needs Frameworks/ (scripts/test.sh, or the Rust repository's scripts/build-ios.sh and the two copies it
# makes) and XcodeGen.
#
#   scripts/app.sh [build|install|launch|all] [launch arguments…]
#
# Environment: SIMULATOR (a simulator's name or UDID, default "iPhone 17", which must be booted for install and launch),
# CONFIGURATION (Debug or Release, default Debug). Nothing secret is passed: the app takes a wallet's words on its own
# screens only. The build is written to build/AppDerivedData.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
STEP="${1:-all}"
shift || true
SIMULATOR="${SIMULATOR:-iPhone 17}"
CONFIGURATION="${CONFIGURATION:-Debug}"
BUNDLE=local.umbradb.pir-wallet
DD="$HERE/build/AppDerivedData"
APP="$DD/Build/Products/$CONFIGURATION-iphonesimulator/UmbraWalletApp.app"
if [[ "$SIMULATOR" =~ ^[0-9A-F-]{36}$ ]]; then DESTINATION="id=$SIMULATOR"; else DESTINATION="name=$SIMULATOR"; fi

if [[ "$STEP" == build || "$STEP" == all ]]; then
  [[ -d "$HERE/Frameworks/ps_clientFFI.xcframework" ]] || { echo "no Frameworks/: run scripts/test.sh first" >&2; exit 1; }
  xcodegen generate --spec "$HERE/App/project.yml" --quiet
  nice -n 10 xcodebuild build -project "$HERE/App/UmbraWalletApp.xcodeproj" -scheme UmbraWalletApp -configuration "$CONFIGURATION" \
    -destination "platform=iOS Simulator,$DESTINATION" -derivedDataPath "$DD" -jobs 4 -quiet
fi
if [[ "$STEP" == install || "$STEP" == all ]]; then
  xcrun simctl install "$SIMULATOR" "$APP"
fi
if [[ "$STEP" == launch || "$STEP" == all ]]; then
  xcrun simctl launch --terminate-running-process "$SIMULATOR" "$BUNDLE" "$@"
fi
