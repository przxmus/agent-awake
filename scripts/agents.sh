#!/bin/bash
# Agent integrations: detect each agent and add or remove awake's hooks, hook files
# or plugins. Sourced by install.sh and uninstall.sh, which set ROOT and BIN.
# Plain bash 3.2, no dependencies beyond macOS.

# Every integration, in install order. Used by install.sh and uninstall.sh.
# shellcheck disable=SC2034
AGENTS="claude codex antigravity t3-antigravity cursor windsurf devin cline cline-cli pi opencode"

# Files awake writes carry this marker, so they can be told apart from the user's.
MARKER="agent-awake:managed"

CLINE_HOOKS_DIR="$HOME/Documents/Cline/Hooks"
# Cline extension event -> lock action.
CLINE_EVENTS="TaskStart:on TaskResume:on UserPromptSubmit:on PreToolUse:on TaskComplete:off TaskCancel:off"

agent_label() {
  case "$1" in
    claude) echo "Claude Code" ;;
    codex) echo "Codex" ;;
    antigravity) echo "Antigravity" ;;
    t3-antigravity) echo "Antigravity in T3 Code" ;;
    cursor) echo "Cursor" ;;
    windsurf) echo "Windsurf" ;;
    devin) echo "Devin Local / Devin CLI" ;;
    cline) echo "Cline (VS Code extension)" ;;
    cline-cli) echo "Cline CLI" ;;
    pi) echo "pi" ;;
    opencode) echo "OpenCode" ;;
  esac
}

# Where the integration lives (shown to the user).
agent_target() {
  case "$1" in
    claude) echo "$HOME/.claude/settings.json" ;;
    codex) echo "$HOME/.codex/hooks.json" ;;
    antigravity) echo "$HOME/.gemini/config/hooks.json" ;;
    t3-antigravity) echo "$(t3_home)/userdata/providers/antigravity/*/config/hooks.json" ;;
    cursor) echo "$HOME/.cursor/hooks.json" ;;
    windsurf) echo "$HOME/.codeium/windsurf/hooks.json" ;;
    devin) echo "${XDG_CONFIG_HOME:-$HOME/.config}/devin/config.json" ;;
    cline) echo "$CLINE_HOOKS_DIR" ;;
    cline-cli) echo "$HOME/.cline/plugins/agent-awake.js" ;;
    pi) echo "$HOME/.pi/agent/extensions/agent-awake.ts" ;;
    opencode) echo "${XDG_CONFIG_HOME:-$HOME/.config}/opencode/plugins/agent-awake.js" ;;
  esac
}

has_app() {
  [ -d "/Applications/$1.app" ] || [ -d "$HOME/Applications/$1.app" ]
}

# True if the agent looks installed.
agent_present() {
  case "$1" in
    claude) [ -d "$HOME/.claude" ] || command -v claude >/dev/null ;;
    codex) [ -d "$HOME/.codex" ] || command -v codex >/dev/null ;;
    antigravity) [ -d "$HOME/.gemini/config" ] || [ -d "$HOME/.gemini/antigravity-cli" ] ||
      command -v agy >/dev/null || has_app Antigravity ;;
    t3-antigravity) [ -n "$(t3_antigravity_profiles)" ] ;;
    cursor) [ -d "$HOME/.cursor" ] || command -v cursor-agent >/dev/null || has_app Cursor ;;
    windsurf) [ -d "$HOME/.codeium/windsurf" ] || has_app Windsurf ;;
    devin) [ -d "${XDG_CONFIG_HOME:-$HOME/.config}/devin" ] || command -v devin >/dev/null || has_app Devin ;;
    cline) [ -d "$HOME/Documents/Cline" ] || cline_extension_installed ;;
    cline-cli) [ -d "$HOME/.cline" ] || command -v cline >/dev/null ;;
    pi) [ -d "$HOME/.pi/agent" ] || command -v pi >/dev/null ;;
    opencode) [ -d "${XDG_CONFIG_HOME:-$HOME/.config}/opencode" ] || command -v opencode >/dev/null ;;
    *) return 1 ;;
  esac
}

# The Cline extension in any VS Code-based editor.
cline_extension_installed() {
  local d
  for d in "$HOME"/.vscode/extensions "$HOME"/.vscode-insiders/extensions "$HOME"/.cursor/extensions \
    "$HOME"/.windsurf/extensions "$HOME"/.antigravity/extensions "$HOME"/.vscodium/extensions; do
    ls -d "$d"/saoudrizwan.claude-dev-* >/dev/null 2>&1 && return 0
  done
  return 1
}

# hooks_js add|remove TOOL FILE follow|strict: awake's paths go last, the current
# one first, then the one the last install recorded if it differs (a moved
# checkout), so its handlers are recognized and replaced.
hooks_js() {
  local old
  old=$(head -n 1 "$(bin_state_file)" 2>/dev/null)
  if [ -n "$old" ] && [ "$old" != "$BIN" ]; then
    osascript -l JavaScript "$ROOT/scripts/hooks.js" "$@" "$BIN" "$old"
  else
    osascript -l JavaScript "$ROOT/scripts/hooks.js" "$@" "$BIN"
  fi
}

# awake's state directory (bin/awake uses the same default).
awake_home() {
  echo "${AWAKE_HOME:-$HOME/.agent-awake}"
}

# The awake path the hooks call, recorded by install.sh.
bin_state_file() {
  echo "$(awake_home)/bin-path"
}

# The T3 Code data directory the install found, kept for the sweep and the
# uninstall (launchd and a fresh shell don't carry T3CODE_HOME). While this file
# exists, the sweep hooks new T3 Code profiles. The uninstall renames it to
# <file>.removed, which stops the sweep but still tells a retry where to look.
t3_state_file() {
  echo "$(awake_home)/t3code-home"
}

# T3 Code's data directory: T3CODE_HOME (T3 Code reads the same variable), else
# the one saved at install, else ~/.t3.
t3_home() {
  local saved="" f
  if [ -n "${T3CODE_HOME:-}" ]; then
    echo "$T3CODE_HOME"
    return
  fi
  for f in "$(t3_state_file)" "$(t3_state_file).removed"; do
    [ -f "$f" ] && saved=$(head -n 1 "$f" 2>/dev/null) && [ -n "$saved" ] && break
  done
  echo "${saved:-$HOME/.t3}"
}

# Serializes awake's own writes to T3 Code's hooks files (install, uninstall,
# sweep). A directory, created atomically like bin/awake's mutex, holding the
# owner's pid; a lock whose owner is gone is taken over.
# hooks_lock [TRIES]: tries every 0.1s, 100 times by default; 1 means don't wait.
hooks_lock() {
  local lock tries=${1:-100} i=0 owner
  lock="$(awake_home)/.hooks-lock"
  mkdir -p "$(awake_home)"
  until mkdir "$lock" 2>/dev/null; do
    owner=$(cat "$lock/pid" 2>/dev/null)
    # Owner gone, or died before writing its pid (lock older than 30s).
    if { [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; } ||
      { [ -z "$owner" ] && [ -d "$lock" ] && [ $(($(date +%s) - $(stat -f %m "$lock" 2>/dev/null || date +%s))) -gt 30 ]; }; then
      rm -rf "$lock"
      continue
    fi
    i=$((i + 1))
    [ "$i" -ge "$tries" ] && return 1
    sleep 0.1
  done
  # The pid of this (sub)shell; $$ would be the parent script's. bash 3.2 has no
  # $BASHPID.
  sh -c 'echo $PPID' >"$lock/pid"
}

hooks_unlock() {
  rm -rf "$(awake_home)/.hooks-lock"
}

# T3 Code runs Antigravity as `agy acp --gemini-dir <profile>`, with one profile per
# provider instance. agy then reads <profile>/config/hooks.json instead of
# ~/.gemini/config/hooks.json, and T3 Code doesn't link that file into the profile.
# Prints each profile whose config dir exists. (A profile without one hasn't run agy
# yet; creating it early could skip agy's own setup.)
t3_antigravity_profiles() {
  local base d
  base=$(t3_home)
  for d in "$base"/userdata/providers/antigravity/*/config "$base"/dev/providers/antigravity/*/config; do
    [ -d "$d" ] && dirname "$d"
  done
  return 0
}

# t3_antigravity_each add|remove: run hooks.js on every profile. Symlinks and
# special files are skipped with a warning: awake writes only regular files it
# owns the path of, and never reads a FIFO (it would block). Every profile is
# tried; returns 1 and lists the paths if any failed.
t3_antigravity_each() {
  local mode=$1 p f failed="" profiles
  profiles=$(t3_antigravity_profiles)
  local IFS='
'
  for p in $profiles; do
    f="$p/config/hooks.json"
    if [ -L "$p" ] || [ -L "$p/config" ] || [ -L "$f" ]; then
      echo "    skipped: $f (symlink; awake only edits regular files)"
      continue
    fi
    if [ -e "$f" ] && [ ! -f "$f" ]; then
      echo "    skipped: $f (not a regular file)"
      continue
    fi
    hooks_js "$mode" antigravity "$f" strict || failed="$failed$f$IFS"
  done
  [ -z "$failed" ] && return 0
  for f in $failed; do echo "    failed: $f"; done
  return 1
}

# Save the T3 Code home and turn on the sweep's sync, also before T3 Code (or its
# first Antigravity profile) exists. Run by install.sh.
t3_save_home() {
  mkdir -p "$(awake_home)" && t3_home >"$(t3_state_file).tmp" && mv "$(t3_state_file).tmp" "$(t3_state_file)" &&
    rm -f "$(t3_state_file).removed"
}

install_t3_antigravity() {
  local status=0
  hooks_lock || { echo "    failed: another awake process holds $(awake_home)/.hooks-lock"; return 1; }
  t3_save_home
  t3_antigravity_each add || status=1
  hooks_unlock
  return "$status"
}

# Called by uninstall.sh after the sweep is stopped. Under the lock, so a sweep
# that was already running finishes first; removing the state file then keeps a
# late one from adding the hooks back.
remove_t3_antigravity() {
  local status=0
  hooks_lock || { echo "    failed: another awake process holds $(awake_home)/.hooks-lock"; return 1; }
  [ -f "$(t3_state_file)" ] && mv -f "$(t3_state_file)" "$(t3_state_file).removed"
  t3_antigravity_each remove || status=1
  hooks_unlock
  return "$status"
}

# Hook T3 Code Antigravity profiles added since the install. Run by `awake sweep`,
# so a new Antigravity instance in T3 Code is covered within a minute. hooks.js
# leaves a file that already has exactly awake's hooks untouched. Skips this round
# if another awake process is writing, and does nothing unless installed.
sync_t3_antigravity() {
  [ -f "$(t3_state_file)" ] || return 0
  hooks_lock 1 || return 0
  # The sweep kills a sync that takes too long; free the lock then too.
  trap hooks_unlock EXIT
  trap 'exit 143' TERM
  # Re-checked under the lock: an uninstall may have finished meanwhile.
  if [ -f "$(t3_state_file)" ]; then
    t3_antigravity_each add
  fi
  hooks_unlock
  trap - EXIT TERM
}

# Copy a plugin template into place with the awake path filled in. Leaves a file
# that isn't ours alone.
install_plugin() {
  local src=$1 dest=$2
  if [ -e "$dest" ] && ! grep -q "$MARKER" "$dest" 2>/dev/null; then
    echo "    skipped: $dest exists and isn't ours"
    return
  fi
  mkdir -p "$(dirname "$dest")"
  # The path goes into a JS string literal: escape backslashes and double quotes.
  local lit content
  lit=${BIN//\\/\\\\}
  lit=${lit//\"/\\\"}
  content=$(cat "$src") || return 1
  printf '%s\n' "${content//__AWAKE_BIN__/$lit}" >"$dest.tmp" && mv "$dest.tmp" "$dest"
}

remove_managed() {
  [ -f "$1" ] && grep -q "$MARKER" "$1" 2>/dev/null && rm -f "$1"
  return 0
}

install_cline_hooks() {
  local pair event action file
  mkdir -p "$CLINE_HOOKS_DIR"
  for pair in $CLINE_EVENTS; do
    event=${pair%%:*}
    action=${pair#*:}
    file="$CLINE_HOOKS_DIR/$event"
    if [ -e "$file" ] && ! grep -q "$MARKER" "$file" 2>/dev/null; then
      echo "    skipped $event: $file exists and isn't ours (call '$BIN hook cline $action' from it)"
      continue
    fi
    # No exec, and always exit 0: a broken awake must never stop Cline.
    printf '#!/bin/bash\n# %s: awake hook for Cline, removed by awake uninstall.\n%q hook cline %s || true\n' \
      "$MARKER" "$BIN" "$action" >"$file"
    chmod +x "$file"
  done
}

remove_cline_hooks() {
  local pair
  for pair in $CLINE_EVENTS; do
    remove_managed "$CLINE_HOOKS_DIR/${pair%%:*}"
  done
}

# agent_install NAME: add awake's integration for one agent.
agent_install() {
  local target
  target=$(agent_target "$1")
  case "$1" in
    claude | codex | antigravity | cursor | windsurf | devin) hooks_js add "$1" "$target" follow ;;
    t3-antigravity) install_t3_antigravity ;;
    cline) install_cline_hooks ;;
    cline-cli) install_plugin "$ROOT/integrations/cline/agent-awake.js" "$target" ;;
    pi) install_plugin "$ROOT/integrations/pi/agent-awake.ts" "$target" ;;
    opencode) install_plugin "$ROOT/integrations/opencode/agent-awake.js" "$target" ;;
  esac
}

# agent_uninstall NAME: remove it again, leaving everything else as it was.
agent_uninstall() {
  local target
  target=$(agent_target "$1")
  case "$1" in
    claude | codex | antigravity | cursor | windsurf | devin) hooks_js remove "$1" "$target" follow ;;
    t3-antigravity) remove_t3_antigravity ;;
    cline) remove_cline_hooks ;;
    cline-cli | pi | opencode) remove_managed "$target" ;;
  esac
}
