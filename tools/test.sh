#!/bin/sh
# Logic tests and push plugin tests, printing only problems and totals.
cd "$(dirname "$0")/.."
DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} nice -n 15 swift test --package-path HermsightKit 2>&1 | grep -E "error:|✘|recorded an issue|Test run|Expectation" | grep -v "Compile normal" | sed "s#$PWD/##g" | cut -c1-300 | head -40
for t in bridge/tests/test_*.py; do python3 "$t" 2>&1 | grep -E "^(FAIL|ERROR|AssertionError|OK|Ran|FAILED)"; done
# The same style check GitHub runs, so it can't fail there first.
xcrun swift-format lint --strict -r --configuration .swift-format App Notify Share Shared HermsightKit UITests Widgets 2>&1 | sed "s#$PWD/##" | head -20
