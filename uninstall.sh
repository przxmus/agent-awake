#!/bin/bash
# Remove agent-awake hooks, launchd sweeper and CLI symlink, and restore the sleep
# state from before awake disabled it. The sudoers entry is kept; the script prints
# how to remove it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
LABEL="local.agent-awake"

failed=0

# Stop the sweep first: it adds hooks to new T3 Code profiles. A sweep that is
# already running is waited for below (the T3 Code removal takes the same lock).
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
if launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then
  echo "Could not stop the launchd job $LABEL; run: launchctl bootout gui/$(id -u)/$LABEL" >&2
  failed=1
fi
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"

BIN="$ROOT/bin/awake"
# shellcheck source=scripts/agents.sh
. "$ROOT/scripts/agents.sh"
for agent in $AGENTS; do
  if ! agent_uninstall "$agent"; then
    echo "Could not remove the $(agent_label "$agent") hooks; remove them by hand." >&2
    failed=1
  fi
done

# Every hook is gone: no awake path needs recognizing any more.
[ "$failed" != 0 ] || rm -f "$(bin_state_file)"

"$ROOT/bin/awake" reset
rm -f "$HOME/.local/bin/awake"

cat <<EOF
Uninstalled. State and logs are kept in ~/.agent-awake (safe to delete).
To also remove the passwordless pmset rule:
  sudo rm /etc/sudoers.d/agent-awake
EOF

# Drop the checkout only if the curl installer created it; a clone you made is yours.
if [ "$failed" = 0 ] && [ "$ROOT" = "${AGENT_AWAKE_DIR:-$HOME/.local/share/agent-awake}" ]; then
  rm -rf "$ROOT"
fi
exit "$failed"
