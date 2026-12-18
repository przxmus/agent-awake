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
# one first, then every other one recorded by earlier installs (a moved
# checkout), so their handlers are recognized and replaced. SIGXFSZ is ignored
# so a write over a file-size limit fails (and is undone) instead of killing
# osascript halfway through it.
hooks_js() {
  local old olds=()
  while IFS= read -r old; do
    [ -n "$old" ] && [ "$old" != "$BIN" ] && olds+=("$old")
  done < <(cat "$(bin_state_file)" 2>/dev/null)
  (
    trap '' XFSZ
    exec osascript -l JavaScript "$ROOT/scripts/hooks.js" "$@" "$BIN" ${olds[@]+"${olds[@]}"}
  )
}

# bin_state_save PATH...: records these awake paths, one per line, replacing
# the list (written to a temporary file, then renamed).
bin_state_save() {
  local f
  f=$(bin_state_file)
  mkdir -p "$(dirname "$f")" && printf '%s\n' "$@" >"$f.tmp" && mv -f "$f.tmp" "$f"
}

# bin_state_add PATH: adds this awake path to the recorded ones, keeping them.
bin_state_add() {
  local f old list=()
  f=$(bin_state_file)
  while IFS= read -r old; do
    [ -n "$old" ] && [ "$old" != "$1" ] && list+=("$old")
  done < <(cat "$f" 2>/dev/null)
  bin_state_save ${list[@]+"${list[@]}"} "$1"
}

# awake's state directory (bin/awake uses the same default).
awake_home() {
  echo "${AWAKE_HOME:-$HOME/.agent-awake}"
}

# Every awake path the hooks may call, one per line, recorded by install.sh. Old
# paths (a moved checkout) are dropped only once an install or uninstall has
# replaced or removed all their hooks.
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

# Serializes awake's own writes to T3 Code's hooks files and the sync state
# (install, uninstall, sweep). A kernel lock (flock, via /usr/bin/lockf) on file
# descriptor 9: held until the shell and every child that inherited the
# descriptor exit or hooks_unlock closes it, so a crashed or killed holder never
# leaves it behind.
# hooks_lock SECONDS: waits that long for it; 0 means don't wait.
hooks_lock() {
  mkdir -p "$(awake_home)" && exec 9>>"$(awake_home)/hooks.lock" && lockf -s -t "$1" 9 && return 0
  hooks_unlock
  return 1
}

hooks_unlock() {
  exec 9>&-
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

lock_busy() {
  echo "    failed: another awake process holds $(awake_home)/hooks.lock"
}

# Save the T3 Code home and turn on the sweep's sync, also before T3 Code (or its
# first Antigravity profile) exists. Run by install.sh, under the lock.
t3_enable_sync() {
  local status=0 state
  state=$(t3_state_file)
  hooks_lock 10 || { lock_busy; return 1; }
  { t3_home >"$state.tmp" && mv -f "$state.tmp" "$state" && rm -f "$state.removed"; } || status=1
  hooks_unlock
  return "$status"
}

install_t3_antigravity() {
  local status=0
  hooks_lock 10 || { lock_busy; return 1; }
  t3_antigravity_each add || status=1
  hooks_unlock
  return "$status"
}

# Called by uninstall.sh after the sweep is stopped. Under the lock, so a sweep
# that was already running finishes first; with the state file gone, a late one
# adds nothing back. Fails if the sync couldn't be turned off.
remove_t3_antigravity() {
  local status=0 state
  state=$(t3_state_file)
  hooks_lock 10 || { lock_busy; return 1; }
  if [ -e "$state" ] && ! mv -f "$state" "$state.removed"; then
    echo "    failed: can't rename $state; the sweep would add the hooks back"
    status=1
  fi
  t3_antigravity_each remove || status=1
  hooks_unlock
  return "$status"
}

# Hook T3 Code Antigravity profiles added since the install. Run by `awake sweep`,
# so a new Antigravity instance in T3 Code is covered within a minute. hooks.js
# leaves a file that already has exactly awake's hooks untouched. Skips this round
# if another awake process holds the lock, and does nothing unless installed.
sync_t3_antigravity() {
  [ -f "$(t3_state_file)" ] || return 0
  hooks_lock 0 || return 0
  # Checked again under the lock: an uninstall may have finished meanwhile.
  [ -f "$(t3_state_file)" ] && t3_antigravity_each add
  hooks_unlock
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
