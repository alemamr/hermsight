#!/bin/sh
# The app on a simulated iPhone: whole journeys, careless tapping, Apple's accessibility audit, launch time and scrolling.
# One class or test: tools/uitest.sh FlowTests/testReportsAProblem. DEVICE names another simulator.
cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
# A running simulator holds several gigabytes. One that this run starts is shut down again; one already open stays open.
SIM="${DEVICE:-iPhone 17 Pro Max}"
xcrun simctl list devices booted | grep -qF "    $SIM (" || trap 'xcrun simctl shutdown "$SIM" > /dev/null 2>&1' EXIT
set -- ${1:+-only-testing:HermsightUITests/$1}
perl -e 'alarm 2400; exec @ARGV' nice -n 15 xcodebuild test -project Hermsight.xcodeproj -scheme "Hermsight UI" \
    -destination 'platform=iOS Simulator,name='"$SIM" -derivedDataPath build/dd "$@" \
    > build/uitest.log 2>&1 || true
grep -E "error:|Test Case.*(passed|failed|skipped)|TEST (SUCC|FAIL)|measured" build/uitest.log | sed "s#$PWD/##" | cut -c1-260
# The run counts as passed only if Xcode says so. Cut short, or with one test failing, it does not.
grep -q "TEST SUCCEEDED" build/uitest.log || { echo "FAILED: the simulator tests did not all pass."; exit 1; }
