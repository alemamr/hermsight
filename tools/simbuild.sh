#!/bin/sh
# Builds the app for the Simulator and prints where the .app is, ready for the simulator tool's `launch` or
# `xcrun simctl install`. It has a build folder of its own, so it never disturbs tools/build.sh or a test run, and
# only one of these builds at a time: a second caller waits and gets the same app.
cd "$(dirname "$0")/.." || exit 1
out=build/sim
lock=build/.simbuild.lock
mkdir -p build
n=0
while ! mkdir "$lock" 2>/dev/null; do
    n=$((n + 1))
    # A build that was killed leaves its lock behind. Twenty minutes is longer than any build takes.
    [ "$n" -gt 600 ] && rmdir "$lock" 2>/dev/null
    sleep 2
done
trap 'rmdir "$lock" 2>/dev/null' EXIT INT TERM
log=$(DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} nice -n 15 xcodebuild \
    -project Hermsight.xcodeproj -scheme Hermsight -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$out" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build 2>&1)
if [ $? -ne 0 ] || [ ! -d "$out/Build/Products/Debug-iphonesimulator/Hermsight.app" ]; then
    printf '%s\n' "$log" | grep -E "error:|BUILD FAILED" | sed "s#$PWD/##" | sort -u | head -30 >&2
    echo "simbuild: the app did not build" >&2
    exit 1
fi
echo "$PWD/$out/Build/Products/Debug-iphonesimulator/Hermsight.app"
