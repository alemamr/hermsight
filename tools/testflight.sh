#!/bin/sh
# Builds Hermsight for TestFlight (Apple push on, for your own testers) and uploads it.
#   tools/testflight.sh            build and upload
#   tools/testflight.sh --wait     the same, but if this Mac is locked, wait until it is unlocked
#   tools/testflight.sh --check    build only, unsigned, to see that everything is in order
#   tools/testflight.sh --internal for your own testers only. Such a build can never be sent to App Review, so leave it
#                                  off for anything that may ship: by default every upload can go to the App Store.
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
CHECK=0; WAIT=0; INTERNAL=false
for a in "$@"; do
  case "$a" in --check) CHECK=1 ;; --wait) WAIT=1 ;; --internal) INTERNAL=true ;; esac
done
[ "$CHECK" = 1 ] && SIGN="CODE_SIGNING_ALLOWED=NO"
if [ "$CHECK" = 0 ]; then
  [ -n "$TEAM" ] || { echo "Run this once first: tools/set-id.sh TEAMID (developer.apple.com/account, Membership details)"; exit 1; }
fi

# Xcode keeps the Apple Account sign-in in a keychain that macOS locks together with the screen. A signed build that
# starts while the Mac is locked can't read it ("keychain is locked", -25308), and Xcode answers by dropping the
# account from its saved list. From then on every upload fails with "Failed to Use Accounts", locked or not, until
# someone signs in again, while Xcode's settings window still shows the account. So without a key this never runs
# while the Mac is locked, and it keeps a copy of the saved list to put back if the list is ever found empty.
LIST="$HOME/.config/hermsight/xcode-accounts.txt"
locked() { ioreg -n Root -d1 -a 2>/dev/null | plutil -extract IOConsoleLocked raw - 2>/dev/null | grep -q true; }
accounts() { defaults read com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists 2>/dev/null | grep -c "identifier =" || true; }
unlocked() {
  locked || return 0
  [ "$WAIT" = 1 ] || { echo "This Mac is locked, and uploading now would sign Xcode out. Unlock it and run this again, or run it with --wait."; exit 3; }
  echo "This Mac is locked. Waiting for it to be unlocked…"
  while locked; do sleep 5; done
  sleep 3
}
keep() {
  [ "$(accounts)" -gt 0 ] || return 0
  mkdir -p "$(dirname "$LIST")"
  (umask 077; defaults read com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists > "$LIST")
}
putback() {
  [ "$(accounts)" -eq 0 ] && [ -s "$LIST" ] || return 0
  defaults write com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists "$(cat "$LIST")"
  echo "Xcode had dropped the Apple Account from its saved list. Put it back."
}
NEEDS=0
[ "$CHECK" = 0 ] && [ -z "$KEY" ] && NEEDS=1
if [ "$NEEDS" = 1 ]; then unlocked; putback; keep; fi
rm -rf "$OUT"; mkdir -p "$OUT"
echo "Building $ID, build $BUILD…"
xcodebuild archive -project Hermsight.xcodeproj -scheme "Hermsight TestFlight" -destination 'generic/platform=iOS' -archivePath "$OUT/Hermsight.xcarchive" -derivedDataPath build/tf CURRENT_PROJECT_VERSION="$BUILD" $SIGN > "$OUT/build.log" 2>&1 || { grep -E "error:|error " "$OUT/build.log" | sort -u | head; echo "The build failed. Details: $OUT/build.log"; exit 1; }
echo "Built."
[ "$CHECK" = 1 ] && exit 0
cat > "$OUT/options.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>method</key><string>app-store-connect</string><key>destination</key><string>upload</string><key>teamID</key><string>$TEAM</string><key>signingStyle</key><string>automatic</string><key>uploadSymbols</key><true/><key>testFlightInternalTestingOnly</key><$INTERNAL/></dict></plist>
P
[ "$NEEDS" = 1 ] && unlocked
echo "Uploading to Apple…"
xcodebuild -exportArchive -archivePath "$OUT/Hermsight.xcarchive" -exportOptionsPlist "$OUT/options.plist" -exportPath "$OUT/export" -allowProvisioningUpdates $KEY > "$OUT/upload.log" 2>&1 || {
  grep -E "error:" "$OUT/upload.log" | sort -u | head
  grep -q "Failed to Use Accounts" "$OUT/upload.log" && echo "Xcode has lost the Apple Account. In Xcode, Settings, Apple Accounts, press Sign In… again, then run this again. A key (see the top of this file) ends this for good."
  echo "The upload failed. Details: $OUT/upload.log"; exit 1; }
# With a key the build may have run while locked. The upload didn't need the account, but Xcode itself still does.
putback
echo "Uploaded. It shows up in TestFlight after Apple processes it."
