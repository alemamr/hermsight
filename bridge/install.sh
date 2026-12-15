#!/bin/sh
# Adds Hermsight's plugin and board skill to Hermes. Hermes loads it straight away, so no restart is needed.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
H="${HERMES_HOME:-$HOME/.hermes}"
HERMES="${HERMSIGHT_HERMES:-hermes}"
[ -d "$H" ] || { echo "No Hermes folder at $H"; exit 1; }
for old in talaria-push handheld-push; do  # its earlier names
    if [ -d "$H/plugins/$old" ]; then "$HERMES" plugins disable "$old" || true; fi
done
mkdir -p "$H/plugins/hermsight-push" "$H/hermsight/boards"
chmod 700 "$H/hermsight"
cp "$HERE"/hermsight-push/*.py "$HERE"/hermsight-push/plugin.yaml "$HERE"/hermsight-push/page.html "$H/plugins/hermsight-push/"
cp -R "$HERE"/hermsight-push/skills "$H/plugins/hermsight-push/"
rm -rf "$H/skills/productivity/hermsight-boards"  # where earlier versions kept it; the plugin brings its own now
[ -f "$H/config.yaml" ] && cp "$H/config.yaml" "$H/config.yaml.before-hermsight-$(date +%Y%m%d-%H%M%S)"
"$HERMES" plugins enable hermsight-push
echo
echo "Installed. To connect an iPhone: hermes hermsight"
echo "To undo: $HERE/uninstall.sh"
