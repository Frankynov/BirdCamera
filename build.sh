#!/bin/bash
# Builds Bird Camera and assembles a double-clickable .app bundle.
#
#   ./build.sh          release, into build/Bird Camera.app
#   ./build.sh universal  the same for Apple and Intel chips, for a release on GitHub
#   ./build.sh debug    "Bird Camera Dev", with its own settings, for tests against Tools/mock-camera.py
set -euo pipefail
cd "$(dirname "$0")"

MODE=${1:-release}
APP_VERSION="0.10.0"
DEPLOYMENT=14.0
NAME="Bird Camera"; BUNDLE_ID="be.fgilbert.birdcamera"; CONFIG=release
if [ "$MODE" = debug ]; then NAME="Bird Camera Dev"; BUNDLE_ID="$BUNDLE_ID.dev"; CONFIG=debug; fi
FINAL="build/$NAME.app"
# Automatic updates (Sparkle). Only release.sh sets the feed: that copy is kept apart from the one built here for this Mac.
# The public key matches the signing key in the login keychain: never change it.
UPDATE_KEYS=""
if [ -n "${UPDATE_FEED_URL:-}" ]; then
  FINAL="build/release/$NAME.app"
  UPDATE_KEYS="<key>SUFeedURL</key><string>$UPDATE_FEED_URL</string>
  <key>SUPublicEDKey</key><string>m/L6tPS7BhmlSdqiPNFFWtpDJ4tHtggrl4bPiC/UHbk=</string>
  <key>SUVerifyUpdateBeforeExtraction</key><true/><key>SURequireSignedFeed</key><true/><key>SUEnableInstallerLauncherService</key><true/>
  <key>SUEnableAutomaticChecks</key><true/><key>SUAutomaticallyUpdate</key><true/>
  <key>SUScheduledCheckInterval</key><integer>21600</integer>"
fi
# Built aside and swapped in at the end: a build that fails leaves the working app alone.
APP="build/new/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Without this SwiftPM records an old SDK, and macOS then draws the window in its old look.
LOOK=(-Xlinker -platform_version -Xlinker macos -Xlinker "$DEPLOYMENT" -Xlinker "$(xcrun --sdk macosx --show-sdk-version)")
if [ "$MODE" = universal ]; then
  # A build folder per architecture: SwiftPM puts every triple's product at the same path.
  SLICES=()
  for arch in arm64 x86_64; do
    echo "▸ Compiling (release, $arch)…"
    BUILD=(swift build -c release --force-resolved-versions --triple "$arch-apple-macosx$DEPLOYMENT" --scratch-path ".build/universal-$arch")
    "${BUILD[@]}" "${LOOK[@]}" --product BirdCamera
    SLICES+=("$("${BUILD[@]}" --show-bin-path)/BirdCamera")
  done
  SPARKLE="$("${BUILD[@]}" --show-bin-path)/Sparkle.framework"
  lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/BirdCamera"
else
  echo "▸ Compiling ($CONFIG)…"
  swift build -c "$CONFIG" "${LOOK[@]}" --product BirdCamera
  cp "$(swift build -c "$CONFIG" --show-bin-path)/BirdCamera" "$APP/Contents/MacOS/BirdCamera"
  SPARKLE="$(swift build -c "$CONFIG" --show-bin-path)/Sparkle.framework"
fi
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
# Libraries come from the app and the system only, not from the build tools' folders that SwiftPM adds.
otool -l "$APP/Contents/MacOS/BirdCamera" | awk '/cmd LC_RPATH/ {r=1} r && /^ *path / {sub(/^ *path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print; r=0}' | sort -u | while read -r path; do
  [ "$path" = /usr/lib/swift ] || install_name_tool -delete_rpath "$path" "$APP/Contents/MacOS/BirdCamera"
done
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/BirdCamera"
[ "$MODE" = debug ] || strip -S "$APP/Contents/MacOS/BirdCamera"

# The camera only speaks plain HTTP, on the home network: local addresses are the one exception to https.
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>BirdCamera</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string></array>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$APP_VERSION</string>
  <key>CFBundleVersion</key><string>$APP_VERSION</string>
  <key>LSMinimumSystemVersion</key><string>$DEPLOYMENT</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  $UPDATE_KEYS
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Bird Camera talks to your camera over your home network.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>Bird Camera saves the pictures in the folder you chose on your NAS.</string>
  <key>NSPhotoLibraryAddUsageDescription</key><string>Bird Camera adds the pictures you choose to your Photos library.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"

ACTOOL=$(xcrun --find actool)
ICONTMP=$(mktemp -d); trap 'rm -rf "$ICONTMP"' EXIT
"$ACTOOL" --app-icon AppIcon --output-partial-info-plist "$ICONTMP/partial.plist" --platform macosx \
  --minimum-deployment-target "$DEPLOYMENT" --compile "$ICONTMP" "$PWD/Resources/AppIcon.icon" >/dev/null
cp "$ICONTMP/Assets.car" "$ICONTMP/AppIcon.icns" "$APP/Contents/Resources/"

SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application/ && !found++ {print $2}')
STAMP=--timestamp; [ "$MODE" = debug ] && STAMP=--timestamp=none
[ -n "$SIGN_ID" ] || [ -z "${UPDATE_FEED_URL:-}" ] || { echo "✗ no Developer ID certificate: this can't be released"; exit 1; }
SIGN=(--force --options runtime "$STAMP" --sign "$SIGN_ID")
[ -n "$SIGN_ID" ] || SIGN=(--force --sign -)
# Sparkle's helpers first, inside out, then the app.
B="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
for part in "$B"/XPCServices/*.xpc "$B/Autoupdate" "$B/Updater.app" "$APP/Contents/Frameworks/Sparkle.framework"; do
  codesign "${SIGN[@]}" --preserve-metadata=entitlements "$part"
done
sed "s/BUNDLE_ID/$BUNDLE_ID/g" Resources/BirdCamera.entitlements > "$ICONTMP/entitlements"
codesign "${SIGN[@]}" --entitlements "$ICONTMP/entitlements" "$APP"
codesign --verify --deep --strict "$APP"
mkdir -p "$(dirname "$FINAL")"
rm -rf "$FINAL"
mv "$APP" "$FINAL"
rmdir build/new 2>/dev/null || true
touch "$FINAL"
echo "▸ Done: $FINAL"
