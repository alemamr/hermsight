#!/bin/sh
# Builds for the Simulator and prints only errors and warnings.
cd "$(dirname "$0")/.." && DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} nice -n 15 xcodebuild -project Hermsight.xcodeproj -scheme "${2:-Hermsight}" -configuration "${1:-Debug}" -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' -derivedDataPath build/dd build 2>&1 | grep -E "^/.*(error|warning):|^error:|BUILD|: error" | sed "s#$PWD/##" | sort -u | head -60 | cut -c1-240
