#!/bin/sh
# Everything GitHub checks on a Mac, on this one: run it before a push. It takes a few minutes.
# If the plugin changed since the last push, it also runs a throwaway Hermes with a stand-in model
# (bridge/tests/live.py), with a home folder of its own, and never the Hermes you use.
# DEVICE names another simulator, as in tools/uitest.sh.
cd "$(dirname "$0")/.." || exit 1
bad=""
step() { echo "== $1"; shift; "$@" || bad="$bad
  $*"; }
project() { python3 tools/genproj.py > /dev/null && git diff --exit-code --stat Hermsight.xcodeproj; }
relay() { o=$(node --test relay/*.test.mjs 2>&1) || { echo "$o" | tail -40; return 1; }; }
live() { (unset LIVE_HOME HERMES LIVE_GATEWAY LIVE_STOP HERMES_HOME; python3 bridge/tests/live.py); }
step "Nothing can track, log or phone home" tools/privacy-check.sh
step "The Xcode project lists every file" project
step "Logic, plugin and style" tools/test.sh
step "Relay" relay
step "The app builds for a phone" tools/testflight.sh --check
step "One more of everything opens" tools/uitest.sh FlowTests/testNothingIsHeldBack
if [ -n "$(git diff --name-only origin/main -- bridge; git ls-files --others --exclude-standard bridge)" ]; then
  step "Every kind of alert, from a real Hermes" live
fi
[ -z "$bad" ] && echo "Ready to push." || { echo "FAILED:$bad"; exit 1; }
