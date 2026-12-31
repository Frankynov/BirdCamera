#!/bin/bash
# Builds the app with this Mac's development signing and installs it on a paired iPhone or iPad.
# Atelier's "Install on…" runs it; by hand: xcrun devicectl list devices, then
#
#   iOS/install-device.sh <device-udid>
set -euo pipefail
cd "$(dirname "$0")"
source ../../DeveloperID/asc-key.sh 2>/dev/null || XCODE_AUTH=()  # App Store Connect API key, not Xcode's account
DEVICE=${1:?"usage: $0 <device-udid>"}
WORK="${TMPDIR:-/tmp}/birdcamera-device"
if [ -f project.yml ] && command -v xcodegen >/dev/null; then xcodegen generate >/dev/null; fi
echo "▸ Building BirdCameraMobile for the device…"
xcodebuild -project BirdCameraMobile.xcodeproj -scheme BirdCameraMobile -configuration Release -destination "id=$DEVICE" \
  -derivedDataPath "$WORK" -allowProvisioningUpdates ${XCODE_AUTH[@]+"${XCODE_AUTH[@]}"} DEVELOPMENT_TEAM=ADA74ZS6AG build | { grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true; }
APP=$(ls -d "$WORK"/Build/Products/Release-iphoneos/*.app | head -1)
echo "▸ Installing $(basename "$APP")…"
xcrun devicectl device install app --device "$DEVICE" "$APP" | { grep -E "App installed|bundleID|ERROR|error" || true; }
echo "▸ Done: installed on $DEVICE"
