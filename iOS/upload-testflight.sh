#!/bin/bash
# Archives Bird Camera (iPhone and iPad) and uploads it to App Store Connect for TestFlight.
# The build number is the date and time, so each upload is new. Atelier's "Upload…" runs it and
# then sets the "What to Test" text from WHATSNEW.md.
#
#   ./upload-testflight.sh          archives and uploads
#   ./upload-testflight.sh check    archives and signs as for the store, without sending anything
#
# Signs with the "Apple Distribution" certificate kept in this Mac's keychain: Apple's cloud signing
# writes the accent of the team name in a way App Store Connect then rejects as "Invalid Signature".
# The profile "Bird Camera App Store iOS" was made through the API; it runs out on 9 December 2027,
# and changing the App ID's capabilities cancels it.
set -euo pipefail
cd "$(dirname "$0")"
source ../../DeveloperID/asc-key.sh 2>/dev/null || XCODE_AUTH=()  # App Store Connect API key, not Xcode's account
case "${1:-upload}" in
  upload) DESTINATION=upload ;;
  check) DESTINATION=export ;;
  *) echo "usage: $0 [check]"; exit 1 ;;
esac
WORK="${TMPDIR:-/tmp}/birdcamera-testflight"
BUILD=$(date +%Y%m%d%H%M)
rm -rf "$WORK"; mkdir -p "$WORK"
xcodegen generate > /dev/null
cat > "$WORK/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>$DESTINATION</string>
<key>teamID</key><string>ADA74ZS6AG</string>
<key>signingStyle</key><string>manual</string>
<key>provisioningProfiles</key><dict><key>be.fgilbert.birdcamera</key><string>Bird Camera App Store iOS</string></dict>
<key>signingCertificate</key><string>Apple Distribution</string>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
echo "▸ Archiving build ${BUILD}…"
xcodebuild -project BirdCameraMobile.xcodeproj -scheme BirdCameraMobile -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$WORK/dd" -archivePath "$WORK/app.xcarchive" \
  -allowProvisioningUpdates ${XCODE_AUTH[@]+"${XCODE_AUTH[@]}"} CURRENT_PROJECT_VERSION="$BUILD" archive | grep -E "error:|ARCHIVE"
if [ "$DESTINATION" = upload ]; then echo "▸ Uploading…"; else echo "▸ Signing for the store…"; fi
xcodebuild -exportArchive -archivePath "$WORK/app.xcarchive" -exportOptionsPlist "$WORK/export.plist" \
  -exportPath "$WORK/upload" -allowProvisioningUpdates ${XCODE_AUTH[@]+"${XCODE_AUTH[@]}"} | grep -E "error|EXPORT"
if [ "$DESTINATION" = upload ]; then
  echo "▸ Build $BUILD sent. App Store Connect processes it in 5 to 30 minutes, then it appears in TestFlight."
else
  echo "▸ Checked, nothing sent: $(ls "$WORK"/upload/*.ipa)"
fi
