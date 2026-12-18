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

hooks_js() {
  osascript -l JavaScript "$ROOT/scripts/hooks.js" "$@"
}

# T3 Code's data directory (T3 Code reads the same variable).
t3_home() {
  echo "${T3CODE_HOME:-$HOME/.t3}"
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

install_t3_antigravity() {
  local p
  t3_antigravity_profiles | while IFS= read -r p; do
    hooks_js add antigravity "$p/config/hooks.json" "$BIN"
  done
}

remove_t3_antigravity() {
  local p
  t3_antigravity_profiles | while IFS= read -r p; do
    hooks_js remove antigravity "$p/config/hooks.json" ""
  done
}

# Hook T3 Code Antigravity profiles added since the install. Run by `awake sweep`,
# so a new Antigravity instance in T3 Code is covered within a minute. Only touches
# profiles that have no awake hook yet.
sync_t3_antigravity() {
  local p
  t3_antigravity_profiles | while IFS= read -r p; do
    grep -q "hook antigravity on" "$p/config/hooks.json" 2>/dev/null && continue
    hooks_js add antigravity "$p/config/hooks.json" "$BIN"
  done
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
    claude | codex | antigravity | cursor | windsurf | devin) hooks_js add "$1" "$target" "$BIN" ;;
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
    claude | codex | antigravity | cursor | windsurf | devin) hooks_js remove "$1" "$target" "" ;;
    t3-antigravity) remove_t3_antigravity ;;
    cline) remove_cline_hooks ;;
    cline-cli | pi | opencode) remove_managed "$target" ;;
  esac
}
