#!/bin/sh
# A throwaway Hermes for testing the app, in a folder of its own and confined to it. See docs/LAB.md.
#   tools/lab.sh up   --home <empty folder> [--port 9300] [--scenario day.json] [--hold]
#   tools/lab.sh play --home <that folder>
#   tools/lab.sh down --home <that folder>
exec python3 -B "$(cd "$(dirname "$0")/.." && pwd)/bridge/tests/labctl.py" "$@"
