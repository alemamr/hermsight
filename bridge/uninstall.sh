#!/bin/sh
# Removes the push plugin and board skill. Your boards and their history stay in ~/.hermes/hermsight.
set -eu
H="${HERMES_HOME:-$HOME/.hermes}"
hermes plugins disable hermsight-push || true
rm -rf "$H/plugins/hermsight-push" "$H/skills/productivity/hermsight-boards"
echo "Removed."
