#!/bin/sh
# Gives the deployed relay its two secrets. Run it yourself, after the first `npx wrangler deploy`:
# the push key goes from your disk to Cloudflare and nothing else reads it.
#   sh relay/secrets.sh [path/to/AuthKey_XXXXXXXXXX.p8]
set -e
cd "$(dirname "$0")"
KEY=${1:-$(ls "$HOME"/.config/hermsight/AuthKey_*.p8 2>/dev/null | head -1)}
[ -f "$KEY" ] || { echo "No push key found. Pass the path to your .p8 file."; exit 1; }
HAVE=$(npx --yes wrangler@latest secret list 2>/dev/null || true)
# Every phone that registered is sealed with this one, so it is made once and never replaced.
if echo "$HAVE" | grep -q '"RELAY_SECRET"'; then
  echo "RELAY_SECRET is already set. Leaving it as it is."
else
  openssl rand -base64 48 | tr -d '\n' | npx --yes wrangler@latest secret put RELAY_SECRET
fi
npx --yes wrangler@latest secret put APNS_KEY < "$KEY"
echo "Done. The relay has both secrets."
