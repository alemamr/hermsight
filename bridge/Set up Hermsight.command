#!/bin/zsh
# Double-click this on the Mac that runs Hermes. It adds the Hermsight plugin, then shows a code to scan.
cd "$(dirname "$0")" || exit 1
for d in "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin; do case ":$PATH:" in *":$d:"*) ;; *) PATH="$d:$PATH";; esac; done
if ! command -v hermes >/dev/null; then
  echo "Hermes isn't on this Mac yet. Install it first: https://hermes-agent.nousresearch.com"; open https://hermes-agent.nousresearch.com
else
  ./install.sh && hermes hermsight
fi
echo; echo "You can close this window."
