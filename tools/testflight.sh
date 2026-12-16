#!/bin/sh
# Builds Hermsight for TestFlight (Apple push on, for your own testers) and uploads it.
#   tools/testflight.sh            build and upload
#   tools/testflight.sh --check    build only, unsigned, to see that everything is in order
# With an App Store Connect key on this computer (~/.config/hermsight/upload-key.env naming ASC_KEY_PATH, ASC_KEY_ID and
# ASC_ISSUER_ID) the upload doesn't depend on Xcode staying signed in. Without one it
# needs the Apple Account added in Xcode's settings, an app made in App Store Connect, and your team set once: tools/set-id.sh TEAMID
set -eu
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
TEAM=$(sed -n 's/^DEVELOPMENT_TEAM = //p' Config/Team.xcconfig 2>/dev/null || true)
ID=$(sed -n 's/^APP_ID = "\(.*\)".*/\1/p' tools/genproj.py)
OUT=build/testflight
# Every upload needs a higher number than the last.
BUILD=$(date -u +%Y%m%d%H%M)
SIGN="-allowProvisioningUpdates"
KEY=""
if [ -f "$HOME/.config/hermsight/upload-key.env" ]; then
  . "$HOME/.config/hermsight/upload-key.env"
  if [ -f "${ASC_KEY_PATH:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ]; then
    KEY="-authenticationKeyPath $ASC_KEY_PATH -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
    SIGN="$SIGN $KEY"
  fi
fi
[ "${1:-}" = "--check" ] && SIGN="CODE_SIGNING_ALLOWED=NO"
if [ "${1:-}" != "--check" ]; then
  [ -n "$TEAM" ] || { echo "Run this once first: tools/set-id.sh TEAMID (developer.apple.com/account, Membership details)"; exit 1; }
fi
rm -rf "$OUT"; mkdir -p "$OUT"
echo "Building $ID, build $BUILD…"
xcodebuild archive -project Hermsight.xcodeproj -scheme "Hermsight TestFlight" -destination 'generic/platform=iOS' -archivePath "$OUT/Hermsight.xcarchive" -derivedDataPath build/tf CURRENT_PROJECT_VERSION="$BUILD" $SIGN > "$OUT/build.log" 2>&1 || { grep -E "error:|error " "$OUT/build.log" | sort -u | head; echo "The build failed. Details: $OUT/build.log"; exit 1; }
echo "Built."
[ "${1:-}" = "--check" ] && exit 0
cat > "$OUT/options.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>method</key><string>app-store-connect</string><key>destination</key><string>upload</string><key>teamID</key><string>$TEAM</string><key>signingStyle</key><string>automatic</string><key>uploadSymbols</key><true/><key>testFlightInternalTestingOnly</key><true/></dict></plist>
P
echo "Uploading to Apple…"
xcodebuild -exportArchive -archivePath "$OUT/Hermsight.xcarchive" -exportOptionsPlist "$OUT/options.plist" -exportPath "$OUT/export" -allowProvisioningUpdates $KEY > "$OUT/upload.log" 2>&1 || { grep -E "error:" "$OUT/upload.log" | sort -u | head; echo "The upload failed. Details: $OUT/upload.log"; exit 1; }
echo "Uploaded. It shows up in TestFlight after Apple processes it."
