#!/bin/sh
# Logic tests, push plugin tests and the style check. Prints only problems and totals, and fails if any of them failed.
cd "$(dirname "$0")/.."
bad=0
out=$(DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} nice -n 15 swift test --package-path HermsightKit 2>&1) || bad=1
printf '%s\n' "$out" | grep -E "error:|✘|recorded an issue|Test run|Expectation" | grep -v "Compile normal" | sed "s#$PWD/##g" | cut -c1-300 | head -40
for t in bridge/tests/test_*.py; do
    o=$(python3 bridge/tests/run.py "$t" 2>&1) || bad=1
    printf '%s\n' "$o" | grep -E "^(FAIL|ERROR|AssertionError|OK|Ran|FAILED)"
done
# The same style check GitHub runs, so it can't fail there first.
lint=$(xcrun swift-format lint --strict -r --configuration .swift-format App Notify Share Shared HermsightKit UITests Widgets 2>&1) || bad=1
printf '%s\n' "$lint" | sed "s#$PWD/##" | head -20
[ $bad = 0 ] || echo "FAILED: something above did not pass."
exit $bad
