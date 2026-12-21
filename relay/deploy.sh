#!/bin/sh
# Deploys the relay with your Apple Team ID and push key id, which wrangler.toml leaves blank so they are never
# committed. A plain `npx wrangler deploy` would send those blanks and every alert would fail until the next deploy.
#   sh relay/deploy.sh [path/to/your-push-key.p8]
# The Team ID is read from Config/Team.xcconfig and the key id from the key's file name. The key itself is not read.
set -e
cd "$(dirname "$0")"
TEAM=$(sed -n 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*\([A-Z0-9]*\).*/\1/p' ../Config/Team.xcconfig 2>/dev/null | head -1)
KEY=${1:-$(ls "$HOME"/.config/hermsight/AuthKey_*.p8 2>/dev/null | head -1)}
KID=$(basename "$KEY" .p8 | sed 's/^AuthKey_//')
[ ${#TEAM} -eq 10 ] || { echo "No Team ID in Config/Team.xcconfig."; exit 1; }
[ ${#KID} -eq 10 ] || { echo "No push key found. Pass the path to your AuthKey_<key id>.p8 file."; exit 1; }
# The store for answers a phone relays when it can't reach its computer, if you made one
# (npx wrangler kv namespace create ANSWERS, its id in relay/.kv-answers). Its id stays out of the repository.
CONFIG=wrangler.toml
if [ -s .kv-answers ]; then
  CONFIG=.wrangler.deploy.toml
  { cat wrangler.toml; printf '\n[[kv_namespaces]]\nbinding = "ANSWERS"\nid = "%s"\n' "$(tr -d ' \n' < .kv-answers)"; } > $CONFIG
fi
npx --yes wrangler@latest deploy -c $CONFIG --var "APNS_TEAM_ID:$TEAM" --var "APNS_KEY_ID:$KID"
[ "$CONFIG" = wrangler.toml ] || rm -f $CONFIG
