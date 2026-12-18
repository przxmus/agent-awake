#!/bin/bash
# Install agent-awake: CLI symlink, passwordless pmset, launchd sweeper, agent hooks.
# Safe to run again (after an update or after moving the repo).
#
# Run it from a clone, or straight from GitHub:
#   curl -fsSL https://raw.githubusercontent.com/przxmus/agent-awake/main/install.sh | bash
set -euo pipefail

if [ "$(uname -s)" != Darwin ]; then
  echo "agent-awake only supports macOS." >&2
  exit 1
fi

SOURCE="${BASH_SOURCE[0]:-}"
if [ -z "$SOURCE" ] || [ ! -f "$(dirname "$SOURCE")/bin/awake" ]; then
  # Not inside a checkout (piped from curl): fetch the repo, then run its installer.
  REPO="${AGENT_AWAKE_REPO:-https://github.com/przxmus/agent-awake.git}"
  DIR="${AGENT_AWAKE_DIR:-$HOME/.local/share/agent-awake}"
  if ! command -v git >/dev/null; then
    echo "git is required. Install it with: xcode-select --install" >&2
    exit 1
  fi
  if [ -d "$DIR/.git" ]; then
    echo "==> Updating $DIR"
    git -C "$DIR" pull --ff-only --quiet
  else
    echo "==> Downloading agent-awake to $DIR"
    mkdir -p "$(dirname "$DIR")"
    git clone --quiet --depth 1 "$REPO" "$DIR"
  fi
  exec "$DIR/install.sh"
fi

ROOT="$(cd "$(dirname "$SOURCE")" && pwd)"
BIN="$ROOT/bin/awake"
# Awake's paths are recorded one per line (scripts/agents.sh), so a newline in
# the checkout path would read back as two paths.
case "$BIN" in
  *$'\n'*)
    echo "agent-awake: the checkout path contains a newline; move it somewhere else" >&2
    exit 1
    ;;
esac
LABEL="local.agent-awake"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SUDOERS="/etc/sudoers.d/agent-awake"

chmod +x "$BIN"
echo "==> Installing $("$BIN" version) from $ROOT"

echo "==> CLI: ~/.local/bin/awake"
mkdir -p "$HOME/.local/bin"
ln -sf "$BIN" "$HOME/.local/bin/awake"
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) echo "    note: ~/.local/bin is not on your PATH; add it to use 'awake' directly" ;;
esac

echo "==> sudoers: passwordless 'pmset disablesleep 0|1'"
# Setting the current value again is a no-op, so this is a safe probe.
state=$(/usr/bin/pmset -g | awk '/SleepDisabled/ { print $2 }')
if sudo -n /usr/bin/pmset disablesleep "${state:-0}" 2>/dev/null; then
  echo "    already allowed"
else
  rule="$(whoami) ALL=(root) NOPASSWD: /usr/bin/pmset disablesleep 0, /usr/bin/pmset disablesleep 1"
  tmp=$(mktemp)
  echo "$rule" >"$tmp"
  echo "    sudo will ask for your password once to install $SUDOERS"
  sudo visudo -cf "$tmp" >/dev/null
  sudo install -m 0440 -o root -g wheel "$tmp" "$SUDOERS"
  rm -f "$tmp"
  echo "    wrote $SUDOERS"
fi

# Stop the old sweep while the hooks are written: it edits T3 Code's hooks files too.
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true

# shellcheck source=scripts/agents.sh
. "$ROOT/scripts/agents.sh"
failed=0
# Every awake path the hooks may call: this one is added before any hook is
# written, and older ones (a moved checkout) stay until all their hooks have been
# replaced, so a failed or interrupted install can be retried or uninstalled.
# Without that record no hook is written: hooks calling an unrecorded path
# couldn't be recognized (and replaced or removed) later.
if bin_state_add "$BIN"; then
  for agent in $AGENTS; do
    if agent_present "$agent"; then
      echo "==> hooks: $(agent_label "$agent") ($(agent_target "$agent" | sed "s#^$HOME#~#"))"
      agent_install "$agent" || { echo "    failed; the rest of the install continues"; failed=1; }
    else
      echo "==> hooks: $(agent_label "$agent") not found, skipped"
    fi
  done
  # The sweep hooks T3 Code profiles added later, in this T3 Code home.
  t3_enable_sync || failed=1
else
  echo "==> hooks: can't record $BIN in $(bin_state_file); no hooks changed"
  failed=1
fi
# Every hook now calls this path: forget the older ones.
[ "$failed" != 0 ] || bin_state_save "$BIN" || failed=1

echo "==> launchd: sweep stale locks every minute"
xml_escape() {
  local s=${1//&/&amp;}
  s=${s//</&lt;}
  printf '%s' "${s//>/&gt;}"
}
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.agent-awake"
cat >"$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$(xml_escape "$BIN")</string><string>sweep</string></array>
  <key>StartInterval</key><integer>60</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardErrorPath</key><string>$(xml_escape "$HOME")/.agent-awake/launchd.err</string>
</dict>
</plist>
EOF
launchctl bootstrap "gui/$(id -u)" "$PLIST"

cat <<EOF

Done. Next steps:
  1. Restart running agents so they load the hooks (Claude Code, Antigravity,
     Cursor, Windsurf, Devin, VS Code with Cline, pi, OpenCode, Cline CLI).
  2. Codex: run /hooks in Codex CLI once and trust the new hooks,
     then quit (Cmd+Q) and reopen the Codex / ChatGPT app.
  3. Warp's own agent has no hooks. Run it as 'awake run -- <command>', or use
     Claude Code, Codex or another supported agent inside Warp.
  4. Check it works: start a prompt and run 'awake status'.

Update later with 'awake update', remove with 'awake uninstall'.
EOF

if [ "$failed" != 0 ]; then
  echo "Some hooks could not be installed; see 'failed' above." >&2
  exit 1
fi
