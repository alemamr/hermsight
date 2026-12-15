#!/bin/sh
# Sets the app's id and your Apple team. Either can come alone: tools/set-id.sh com.yourname.hermsight TEAMID
set -eu
cd "$(dirname "$0")/.."
[ $# -ge 1 ] || { sed -n '2s/^# //p' "$0"; exit 1; }
NEW=""
TEAM=""
for arg in "$@"; do
    if echo "$arg" | grep -Eq '^[A-Z0-9]{10}$'; then TEAM="$arg"
    elif echo "$arg" | grep -Eq '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$'; then NEW="$arg"
    else echo "$arg is neither an app id (com.yourname.hermsight) nor a Team ID (ten letters and numbers)."; exit 1; fi
done
if [ -n "$NEW" ]; then
    OLD=$(sed -n 's/^APP_ID = "\(.*\)".*/\1/p' tools/genproj.py)
    PATTERN=$(printf %s "$OLD" | sed 's/\./\\./g')
    for f in tools/genproj.py Config/App-Info.plist Config/*.entitlements Shared/Shared.swift; do
        sed -i '' "s/$PATTERN/$NEW/g" "$f"
    done
    echo "App id is now $NEW"
fi
# Kept out of git, so the project never carries anyone's account.
[ -z "$TEAM" ] || { echo "DEVELOPMENT_TEAM = $TEAM" > Config/Team.xcconfig; echo "Team set on this Mac only"; }
python3 tools/genproj.py
