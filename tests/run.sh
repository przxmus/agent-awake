#!/bin/bash
# Test suite. Uses a fake pmset, so it never touches the real sleep setting.
# usage: tests/run.sh
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AWAKE="$ROOT/bin/awake"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

# Fake pmset: keeps SleepDisabled in a file, prints it like the real `pmset -g`.
cat >"$WORK/pmset" <<'EOF'
#!/bin/bash
state_file="$(dirname "$0")/state"
case "$1" in
  -g) printf ' SleepDisabled\t\t%s\n' "$(cat "$state_file")" ;;
  disablesleep) echo "$2" >"$state_file" ;;
esac
EOF
chmod +x "$WORK/pmset"

export AWAKE_PMSET="$WORK/pmset"
export AWAKE_SUDO=""
# The sweep hooks T3 Code's Antigravity profiles; keep it off the real ~/.t3.
export T3CODE_HOME="$WORK/t3"

setup() {
  export AWAKE_HOME="$WORK/home-$1"
  rm -rf "$AWAKE_HOME"
  echo "$2" >"$WORK/state"
}

sleep_state() { cat "$WORK/state"; }
lock_count() { find "$AWAKE_HOME/locks" -type f | wc -l | tr -d ' '; }

check() {
  local name=$1 want=$2 got=$3
  if [ "$want" = "$got" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $name (want '$want', got '$got')"
  fi
}

# hooks.js <add|remove> <tool> <file> <follow|strict> <awake>...
hj() { osascript -l JavaScript "$ROOT/scripts/hooks.js" "$@"; }
hooked() { grep -c 'hook antigravity' "$1" 2>/dev/null; }

# --- tests ----------------------------------------------------------------

setup on-off 0
"$AWAKE" on a
check "on disables sleep" 1 "$(sleep_state)"
"$AWAKE" off a
check "last off re-enables sleep" 0 "$(sleep_state)"

setup pause 0
"$AWAKE" on a
"$AWAKE" pause >/dev/null
check "pause restores sleep" 0 "$(sleep_state)"
"$AWAKE" on b
check "lock while paused keeps sleep enabled" 0 "$(sleep_state)"
check "locks tracked while paused" 2 "$(lock_count)"
"$AWAKE" resume >/dev/null
check "resume disables sleep again" 1 "$(sleep_state)"
"$AWAKE" pause 1m >/dev/null
echo $(($(date +%s) - 1)) >"$AWAKE_HOME/paused"
"$AWAKE" sweep
check "expired pause ends on sweep" 1 "$(sleep_state)"
"$AWAKE" pause bogus 2>/dev/null
check "bad duration rejected" 1 "$(sleep_state)"

setup multi 0
"$AWAKE" on a
"$AWAKE" on b
"$AWAKE" off a
check "sleep stays disabled while a lock remains" 1 "$(sleep_state)"
"$AWAKE" off b
check "sleep re-enabled after the last lock" 0 "$(sleep_state)"

setup preexisting 1
"$AWAKE" on a
"$AWAKE" off a
check "pre-existing disablesleep 1 is kept" 1 "$(sleep_state)"

setup user-reenabled 0
"$AWAKE" on a
echo 0 >"$WORK/state"
"$AWAKE" off a
check "sleep re-enabled by the user stays enabled" 0 "$(sleep_state)"
"$AWAKE" on b
"$AWAKE" off b
check "ownership is tracked again on the next lock" 0 "$(sleep_state)"

setup sweep-dead 0
"$AWAKE" on gone 99999999
"$AWAKE" sweep
check "sweep drops locks of dead processes" 0 "$(lock_count)"
check "sweep restores sleep" 0 "$(sleep_state)"

setup sweep-alive 0
"$AWAKE" on alive $$
"$AWAKE" sweep
check "sweep keeps locks of live processes" 1 "$(lock_count)"

setup sweep-ttl 0
"$AWAKE" on old $$
"$AWAKE" on
touch -t 202001010000 "$AWAKE_HOME/locks/old" "$AWAKE_HOME/locks/manual"
"$AWAKE" sweep
check "sweep drops locks without a heartbeat" 0 "$([ -f "$AWAKE_HOME/locks/old" ] && echo 1 || echo 0)"
check "sweep never drops the manual lock" 1 "$([ -f "$AWAKE_HOME/locks/manual" ] && echo 1 || echo 0)"

# Codex session log line, like ~/.codex/sessions/.../rollout-*.jsonl.
rollout_event() {
  printf '{"timestamp":"%s","ordinal":1,"type":"event_msg","payload":{"type":"%s","turn_id":"t"}}\n' \
    "$(date -u -r "$1" '+%Y-%m-%dT%H:%M:%S.123Z')" "$2"
}

setup sweep-turn-ended 0
log="$WORK/rollout.jsonl"
now=$(date +%s)
rollout_event $((now - 60)) task_complete >"$log"
rollout_event "$now" task_started >>"$log"
printf '{"session_id":"s-2","transcript_path":"%s"}' "$log" | "$AWAKE" hook codex on
"$AWAKE" sweep
check "sweep keeps the lock of a running turn" 1 "$(lock_count)"
: >"$log"
rollout_event $((now - 60)) task_complete >"$log"
"$AWAKE" sweep
check "sweep ignores a turn that ended before the heartbeat" 1 "$(lock_count)"
rollout_event $((now + 1)) task_complete >>"$log"
"$AWAKE" sweep
check "sweep drops the lock of a turn that ended with an error" 0 "$(lock_count)"
check "sweep restores sleep after a failed turn" 0 "$(sleep_state)"

setup sweep-turn-aborted 0
rollout_event $(($(date +%s) + 1)) turn_aborted >"$log"
printf '{"session_id":"s-3","transcript_path":"%s"}' "$log" | "$AWAKE" hook codex on
"$AWAKE" sweep
check "sweep drops the lock of an aborted turn" 0 "$(lock_count)"

setup hook 0
out=$(echo '{"session_id": "s-1", "hook_event_name": "UserPromptSubmit"}' | "$AWAKE" hook claude on)
check "hook prints nothing" "" "$out"
check "hook creates a lock per session" 1 "$([ -f "$AWAKE_HOME/locks/claude-s-1" ] && echo 1 || echo 0)"
echo '{"session_id":"s-1"}' | "$AWAKE" hook claude off
check "hook off removes the lock" 0 "$(lock_count)"

setup hook-garbage 0
echo 'not json' | "$AWAKE" hook codex on
check "hook exits 0 on bad input" 0 "$?"
check "hook falls back to an 'unknown' session" 1 "$([ -f "$AWAKE_HOME/locks/codex-unknown" ] && echo 1 || echo 0)"

setup sanitize 0
"$AWAKE" on '../../evil id'
check "lock ids cannot escape the locks dir" 1 "$(lock_count)"

setup concurrent 0
for i in $(seq 1 20); do "$AWAKE" on "c$i" & done
wait
check "concurrent on keeps every lock" 20 "$(lock_count)"
for i in $(seq 1 20); do "$AWAKE" off "c$i" & done
wait
check "concurrent off releases every lock" 0 "$(lock_count)"
check "concurrent off restores sleep" 0 "$(sleep_state)"

setup reset 0
"$AWAKE" on a
"$AWAKE" on b
"$AWAKE" reset
check "reset drops all locks" 0 "$(lock_count)"
check "reset restores sleep" 0 "$(sleep_state)"

# hooks.js: merging into agent configs (needs macOS osascript).
cfg="$WORK/settings.json"
echo '{"theme":"dark","hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo keep"}]}]}}' >"$cfg"
hj add claude "$cfg" follow "$AWAKE"
hj add claude "$cfg" follow "$AWAKE"
check "hooks add is idempotent" 5 "$(grep -c 'hook claude' "$cfg")"
check "hooks add keeps foreign hooks" 1 "$(grep -c 'echo keep' "$cfg")"
hj remove claude "$cfg" follow "$AWAKE"
check "hooks remove drops only ours" 0 "$(grep -c 'hook claude' "$cfg")"
check "hooks remove keeps other settings" 1 "$(grep -c '"theme"' "$cfg")"

# --- multi-agent hooks -----------------------------------------------------

has_lock() { [ -f "$AWAKE_HOME/locks/$1" ] && echo 1 || echo 0; }

setup session-keys 0
echo '{"conversationId":"ag-1","hookEventName":"PreInvocation"}' | "$AWAKE" hook antigravity on >/dev/null
check "antigravity uses conversationId" 1 "$(has_lock antigravity-ag-1)"
echo '{"conversation_id":"cu-1","hook_event_name":"beforeSubmitPrompt"}' | "$AWAKE" hook cursor on >/dev/null
check "cursor uses conversation_id" 1 "$(has_lock cursor-cu-1)"
echo '{"session_id":"cu-1","hook_event_name":"sessionEnd"}' | "$AWAKE" hook cursor off >/dev/null
check "cursor sessionEnd falls back to session_id" 0 "$(has_lock cursor-cu-1)"
echo '{"agent_action_name":"pre_user_prompt","trajectory_id":"ws-1"}' | "$AWAKE" hook windsurf on
check "windsurf uses trajectory_id" 1 "$(has_lock windsurf-ws-1)"
echo '{"hookName":"PreToolUse","taskId":"171","clineVersion":"4.1"}' | "$AWAKE" hook cline on >/dev/null
check "cline uses taskId" 1 "$(has_lock cline-171)"
echo '{"session_id":"dv-1","prompt_id":"p"}' | "$AWAKE" hook devin on
check "devin uses session_id" 1 "$(has_lock devin-dv-1)"
"$AWAKE" reset

setup replies 0
check "antigravity reply is {}" '{}' "$(echo '{}' | "$AWAKE" hook antigravity on)"
check "cline reply does not cancel" '{"cancel":false}' "$(echo '{}' | "$AWAKE" hook cline on)"
check "cursor prompt reply continues" '{"continue":true}' \
  "$(echo '{"hook_event_name":"beforeSubmitPrompt"}' | "$AWAKE" hook cursor on)"
check "cursor stop reply is {}" '{}' "$(echo '{"hook_event_name":"stop"}' | "$AWAKE" hook cursor off)"
check "claude reply is empty" '' "$(echo '{}' | "$AWAKE" hook claude on)"
check "bad tool name stays in the locks dir" '' "$(echo '{}' | "$AWAKE" hook '../x' on)"
check "bad tool name lock is sanitized" 1 "$(has_lock .._x-unknown)"

setup foreign-host 0
cp /bin/bash "$WORK/devin" && codesign -s - -f "$WORK/devin" 2>/dev/null
"$WORK/devin" -c "echo '{\"session_id\":\"f-1\"}' | '$AWAKE' hook claude on"
check "claude hook run by Devin is skipped" 0 "$(lock_count)"
"$WORK/devin" -c "echo '{\"session_id\":\"f-1\"}' | '$AWAKE' hook devin on"
check "devin hook records Devin's pid" 1 "$(grep -c '^pid=[1-9]' "$AWAKE_HOME/locks/devin-f-1")"

setup run 0
# shellcheck disable=SC2016 # expands in the child shell
"$AWAKE" run --id job -- bash -c 'find "$AWAKE_HOME/locks" -type f | wc -l | tr -d " " >"$AWAKE_HOME/seen"; exit 7'
check "run passes the exit status" 7 "$?"
check "run holds a lock while the command runs" 1 "$(cat "$AWAKE_HOME/seen")"
check "run releases the lock" 0 "$(lock_count)"
check "run restores sleep" 0 "$(sleep_state)"

# hooks.js: every config format.
cfg="$WORK/ag.json"
echo '{"mine":{"Stop":[{"command":"echo keep"}]}}' >"$cfg"
hj add antigravity "$cfg" follow "$AWAKE"
hj add antigravity "$cfg" follow "$AWAKE"
check "antigravity hooks added once" 2 "$(grep -c 'hook antigravity' "$cfg")"
check "antigravity keeps foreign hooks" 1 "$(grep -c 'echo keep' "$cfg")"
check "antigravity never hooks PreToolUse" 0 "$(grep -c PreToolUse "$cfg")"
hj remove antigravity "$cfg" follow "$AWAKE"
check "antigravity remove drops only ours" "0 1" "$(grep -c 'hook antigravity' "$cfg") $(grep -c 'echo keep' "$cfg")"

cfg="$WORK/cursor.json"
hj add cursor "$cfg" follow "$AWAKE"
check "cursor config gets version 1" 1 "$(grep -c '"version": 1' "$cfg")"
check "cursor hooks added" 4 "$(grep -c 'hook cursor' "$cfg")"
check "cursor never hooks preToolUse" 0 "$(grep -c '"preToolUse"' "$cfg")"
hj remove cursor "$cfg" follow "$AWAKE"
check "cursor file holding only ours is removed" 0 "$([ -e "$cfg" ] && echo 1 || echo 0)"

cfg="$WORK/windsurf.json"
echo '{"hooks":{"post_cascade_response":[{"command":"echo keep"}]}}' >"$cfg"
hj add windsurf "$cfg" follow "$AWAKE"
check "windsurf hooks added" 6 "$(grep -c 'hook windsurf' "$cfg")"
check "windsurf hooks hide output" 6 "$(grep -c '"show_output": false' "$cfg")"
hj remove windsurf "$cfg" follow "$AWAKE"
check "windsurf remove keeps foreign hooks" "0 1" "$(grep -c 'hook windsurf' "$cfg") $(grep -c 'echo keep' "$cfg")"

cfg="$WORK/devin.json"
echo '{"read_config_from":{"claude":true}}' >"$cfg"
hj add devin "$cfg" follow "$AWAKE"
check "devin hooks added" 4 "$(grep -c 'hook devin' "$cfg")"
hj remove devin "$cfg" follow "$AWAKE"
check "devin remove keeps settings" "0 1" "$(grep -c 'hook devin' "$cfg") $(grep -c read_config_from "$cfg")"

# agents.sh: file-based integrations in a fake home.
fake_home="$WORK/fakehome"
mkdir -p "$fake_home/Documents/Cline/Hooks" "$fake_home/.pi/agent" "$fake_home/.config/opencode" "$fake_home/.cline"
printf '#!/bin/bash\necho mine\n' >"$fake_home/Documents/Cline/Hooks/TaskCancel"
(
  HOME=$fake_home XDG_CONFIG_HOME="" BIN=$AWAKE
  . "$ROOT/scripts/agents.sh"
  for a in cline cline-cli pi opencode; do agent_install "$a"; done
) >/dev/null
hooks_dir="$fake_home/Documents/Cline/Hooks"
check "cline hook files are executable" 1 "$([ -x "$hooks_dir/PreToolUse" ] && echo 1 || echo 0)"
check "cline hook calls awake" 1 "$(grep -c "hook cline on" "$hooks_dir/PreToolUse")"
check "cline user hook is left alone" 1 "$(grep -c 'echo mine' "$hooks_dir/TaskCancel")"
check "pi extension has the awake path" 1 "$(grep -c "\"$AWAKE\"" "$fake_home/.pi/agent/extensions/agent-awake.ts")"
check "opencode plugin is installed" 1 "$([ -f "$fake_home/.config/opencode/plugins/agent-awake.js" ] && echo 1 || echo 0)"
check "cline cli plugin is installed" 1 "$([ -f "$fake_home/.cline/plugins/agent-awake.js" ] && echo 1 || echo 0)"
check "no placeholder left" 0 "$(grep -rl __AWAKE_BIN__ "$fake_home" | wc -l | tr -d ' ')"
(
  HOME=$fake_home XDG_CONFIG_HOME="" BIN=$AWAKE
  . "$ROOT/scripts/agents.sh"
  for a in cline cline-cli pi opencode; do agent_uninstall "$a"; done
)
check "uninstall removes our cline hooks" 0 "$([ -e "$hooks_dir/PreToolUse" ] && echo 1 || echo 0)"
check "uninstall keeps the user's cline hook" 1 "$([ -e "$hooks_dir/TaskCancel" ] && echo 1 || echo 0)"
check "uninstall removes plugins" 0 "$(find "$fake_home" -name 'agent-awake.*' | wc -l | tr -d ' ')"

# --- T3 Code ---------------------------------------------------------------

# T3 Code runs `agy acp --gemini-dir <profile>`, and agy reads
# <profile>/config/hooks.json. One profile per Antigravity instance.
t3_profiles="$T3CODE_HOME/userdata/providers/antigravity"
t3_agents() {
  (
    HOME="$WORK/t3home" XDG_CONFIG_HOME="" BIN=$AWAKE
    . "$ROOT/scripts/agents.sh"
    "$@"
  )
}
present() { t3_agents agent_present t3-antigravity && echo 1 || echo 0; }

check "t3 antigravity absent without profiles" 0 "$(present)"
mkdir -p "$t3_profiles/new-instance"
check "t3 profile without a config dir is not counted" 0 "$(present)"
mkdir -p "$t3_profiles/aaa/config" "$t3_profiles/bbb/config"
echo '{"mine":{"Stop":[{"command":"echo keep"}]}}' >"$t3_profiles/bbb/config/hooks.json"
check "t3 antigravity present with a profile" 1 "$(present)"
t3_agents agent_install t3-antigravity
check "t3 install hooks every profile" "2 2" \
  "$(grep -c 'hook antigravity' "$t3_profiles/aaa/config/hooks.json") $(grep -c 'hook antigravity' "$t3_profiles/bbb/config/hooks.json")"
check "t3 install keeps foreign hooks" 1 "$(grep -c 'echo keep' "$t3_profiles/bbb/config/hooks.json")"
check "t3 install leaves a profile without config alone" 0 \
  "$([ -e "$t3_profiles/new-instance/config" ] && echo 1 || echo 0)"

setup t3-sweep 0
mkdir -p "$t3_profiles/ccc/config"
"$AWAKE" sweep
check "sweep doesn't sync T3 profiles before the install" 0 "$([ -e "$t3_profiles/ccc/config/hooks.json" ] && echo 1 || echo 0)"
t3_agents t3_enable_sync
"$AWAKE" sweep
check "sweep hooks a T3 profile added after the install" 2 "$(grep -c 'hook antigravity' "$t3_profiles/ccc/config/hooks.json")"
"$AWAKE" sweep
check "sweep doesn't add the hooks twice" 2 "$(grep -c 'hook antigravity' "$t3_profiles/ccc/config/hooks.json")"
check "sweep leaves a profile without config alone" 0 \
  "$([ -e "$t3_profiles/new-instance/config" ] && echo 1 || echo 0)"

# The hook as T3 Code's agy runs it: a child of the `agy acp` process.
setup t3-hook 0
cp /bin/bash "$WORK/agy" && codesign -s - -f "$WORK/agy" 2>/dev/null
cmd=$(/usr/bin/plutil -extract agent-awake.PreInvocation.0.command raw -o - "$t3_profiles/aaa/config/hooks.json")
out=$(echo '{"conversationId":"t3-1","hookEventName":"PreInvocation"}' | "$WORK/agy" -c "$cmd")
check "t3 antigravity hook replies {}" '{}' "$out"
check "t3 antigravity hook takes the lock" 1 "$(has_lock antigravity-t3-1)"
check "t3 antigravity lock records agy's pid" 1 "$(grep -c '^pid=[1-9]' "$AWAKE_HOME/locks/antigravity-t3-1")"
cmd=$(/usr/bin/plutil -extract agent-awake.Stop.0.command raw -o - "$t3_profiles/aaa/config/hooks.json")
echo '{"conversationId":"t3-1","hookEventName":"Stop"}' | "$WORK/agy" -c "$cmd" >/dev/null
check "t3 antigravity Stop releases the lock" 0 "$(lock_count)"
check "t3 antigravity Stop restores sleep" 0 "$(sleep_state)"

t3_agents agent_uninstall t3-antigravity
check "t3 uninstall removes a hooks file holding only ours" 0 "$([ -e "$t3_profiles/aaa/config/hooks.json" ] && echo 1 || echo 0)"
check "t3 uninstall keeps foreign hooks" "0 1" \
  "$(grep -c 'hook antigravity' "$t3_profiles/bbb/config/hooks.json") $(grep -c 'echo keep' "$t3_profiles/bbb/config/hooks.json")"
check "t3 uninstall covers profiles hooked by the sweep" 0 "$([ -e "$t3_profiles/ccc/config/hooks.json" ] && echo 1 || echo 0)"

setup mutex-freed 0
echo '{"session_id":"m-1"}' | "$AWAKE" hook claude on
check "hook frees the mutex" 0 "$([ -d "$AWAKE_HOME/.mutex" ] && echo 1 || echo 0)"
start=$(date +%s)
echo '{"session_id":"m-1"}' | "$AWAKE" hook claude off
check "next hook doesn't wait for the mutex" 1 "$([ $(($(date +%s) - start)) -lt 3 ] && echo 1 || echo 0)"

# --- review regressions ----------------------------------------------------

setup run-mutex 0
"$AWAKE" run -- true
check "run frees the mutex" 0 "$([ -d "$AWAKE_HOME/.mutex" ] && echo 1 || echo 0)"

setup run-ttl 0
# shellcheck disable=SC2016 # expands in the child shell
"$AWAKE" run --id long -- bash -c 'touch -t 202001010000 "$AWAKE_HOME"/locks/*; "$0" sweep; find "$AWAKE_HOME/locks" -type f | wc -l | tr -d " " >"$AWAKE_HOME/seen"' "$AWAKE"
check "sweep keeps a running awake run lock past the TTL" 1 "$(cat "$AWAKE_HOME/seen")"

setup nested-id 0
echo '{"tool_input":{"conversation_id":"inner"},"conversation_id":"outer"}' | "$AWAKE" hook cursor on >/dev/null
check "session id comes from the top level" 1 "$(has_lock cursor-outer)"
check "cursor reply ignores nested event names" '{}' \
  "$(echo '{"hook_event_name":"stop","x":{"hook_event_name":"beforeSubmitPrompt"}}' | "$AWAKE" hook cursor off)"

setup glob-cwd 0
mkdir -p "$WORK/cwd" && touch "$WORK/cwd/devin.md"
(cd "$WORK/cwd" && "$WORK/devin" -c "echo '{\"session_id\":\"g-1\"}' | '$AWAKE' hook claude on")
check "process matching ignores files in the working directory" 0 "$(lock_count)"

cfg="$WORK/bad.json"
printf '{"hooks": nope' >"$cfg"
status=0
hj add cursor "$cfg" follow "$AWAKE" 2>/dev/null || status=$?
check "invalid JSON makes hooks.js fail" 1 "$([ "$status" -ne 0 ] && echo 1 || echo 0)"
check "invalid JSON is left untouched" '{"hooks": nope' "$(cat "$cfg")"
hj remove cursor "$cfg" follow "$AWAKE" 2>/dev/null
check "invalid JSON is never deleted" 1 "$([ -f "$cfg" ] && echo 1 || echo 0)"

cfg="$WORK/foreign.json"
cat >"$cfg" <<'JSON'
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/local/bin/stay-awake hook notify"}]},{"custom":true}],"Weird":{"x":1}}}
JSON
hj add devin "$cfg" follow "$AWAKE"
hj remove devin "$cfg" follow "$AWAKE"
check "similar foreign commands are kept" 1 "$(grep -c 'stay-awake hook notify' "$cfg")"
check "unknown hook groups are kept" 1 "$(grep -c '"custom"' "$cfg")"
check "unknown hook shapes are kept" 1 "$(grep -c '"Weird"' "$cfg")"

cfg="$WORK/ag2.json"
echo '{"agent-awake":{"Stop":[{"command":"echo mine"}]}}' >"$cfg"
hj add antigravity "$cfg" follow "$AWAKE"
hj remove antigravity "$cfg" follow "$AWAKE"
check "antigravity keeps handlers added to our named hook" 1 "$(grep -c 'echo mine' "$cfg")"

odd="$WORK/it's & #odd\\dir"
mkdir -p "$odd/bin" && cp "$AWAKE" "$odd/bin/awake"
cfg="$WORK/quote.json"
hj add cursor "$cfg" follow "$odd/bin/awake"
cmd=$(/usr/bin/plutil -extract hooks.beforeSubmitPrompt.0.command raw -o - "$cfg")
out=$(echo '{"conversation_id":"q-1"}' | (AWAKE_HOME="$WORK/home-quote" sh -c "$cmd"))
check "hook command survives quotes in the path" '{}' "$out"
check "hook command with odd path takes the lock" 1 "$(find "$WORK/home-quote/locks" -type f | wc -l | tr -d ' ')"
hj remove cursor "$cfg" follow "$odd/bin/awake"
check "hook command with odd path is recognized as ours" 0 "$([ -e "$cfg" ] && echo 1 || echo 0)"
(
  HOME="$WORK/oddhome" XDG_CONFIG_HOME="" BIN="$odd/bin/awake"
  . "$ROOT/scripts/agents.sh"
  agent_install pi
)
lit=$(sed -n 's/^const AWAKE = \(".*"\);$/\1/p' "$WORK/oddhome/.pi/agent/extensions/agent-awake.ts")
check "plugin path literal is escaped" "$odd/bin/awake" \
  "$(osascript -l JavaScript -e "function run(argv) { return JSON.parse(argv[0]) }" "$lit")"

cfg="$WORK/broken.json"
hj add claude "$cfg" follow "$WORK/missing/awake"
cmd=$(/usr/bin/plutil -extract hooks.PreToolUse.0.hooks.0.command raw -o - "$cfg")
status=0
echo '{}' | sh -c "$cmd" >/dev/null 2>&1 || status=$?
check "a missing awake never blocks the agent" 0 "$status"
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"%s"}]}]}}' "'$AWAKE' hook claude off" >"$cfg"
hj remove claude "$cfg" follow "$AWAKE"
check "hooks from older installs are recognized" 0 "$(grep -c 'hook claude' "$cfg")"

# --- hooks.js file handling ------------------------------------------------

is_link() { [ -L "$1" ] && echo 1 || echo 0; }
exists() { [ -e "$1" ] && echo 1 || echo 0; }

# A symlinked config (a dotfiles setup) is updated in its target, never replaced.
secret="$WORK/secret.json"
echo '{"secret":true}' >"$secret" && chmod 600 "$secret"
target="$WORK/dotfiles-settings.json"
echo '{"theme":"dark"}' >"$target" && chmod 600 "$target"
ln -sf "$target" "$WORK/linked-settings.json"
hj add claude "$WORK/linked-settings.json" follow "$AWAKE"
check "symlinked settings stay a symlink" 1 "$(is_link "$WORK/linked-settings.json")"
check "symlinked settings target gets the hooks" 5 "$(grep -c 'hook claude' "$target")"
check "symlinked settings target keeps its mode" 600 "$(stat -f %Lp "$target")"
ln -sf "$WORK/gone.json" "$WORK/dangling-settings.json"
hj add claude "$WORK/dangling-settings.json" follow "$AWAKE" 2>/dev/null
check "dangling settings symlink is left alone" "1 0" "$(is_link "$WORK/dangling-settings.json") $(exists "$WORK/gone.json")"
cfg="$WORK/strict-link.json"
ln -sf "$secret" "$cfg"
status=0
hj add antigravity "$cfg" strict "$AWAKE" 2>/dev/null || status=$?
check "strict mode rejects a symlink" "1 1 {\"secret\":true}" "$([ "$status" -ne 0 ] && echo 1) $(is_link "$cfg") $(cat "$secret")"

# Modes, special files, and files that need no change.
cfg="$WORK/private.json"
echo '{}' >"$cfg" && chmod 600 "$cfg"
hj add windsurf "$cfg" follow "$AWAKE"
check "a rewritten file keeps its mode" 600 "$(stat -f %Lp "$cfg")"
touch -t 202001010000 "$cfg"
before=$(stat -f '%i %m' "$cfg")
hj add windsurf "$cfg" follow "$AWAKE"
check "a file that already has the hooks is not rewritten" "$before" "$(stat -f '%i %m' "$cfg")"
mkfifo "$WORK/fifo.json"
status=0
hj add claude "$WORK/fifo.json" follow "$AWAKE" 2>/dev/null || status=$?
check "a FIFO is refused, not read" "1 1" "$([ "$status" -ne 0 ] && echo 1) $([ -p "$WORK/fifo.json" ] && echo 1)"

# Another writer between hooks.js's read and its write. A test-only copy of
# hooks.js runs a shell command once, right after the merge.
hj_race() {
  local race=$1
  shift
  {
    cat "$ROOT/scripts/hooks.js"
    printf '\nObjC.import("stdlib");\nconst realMerge = merge;\nlet raced = false;\n'
    printf 'merge = function (...a) { realMerge(...a); if (!raced) { raced = true; $.system(%s); } };\n' \
      "$(osascript -l JavaScript -e 'function run(argv) { return JSON.stringify(argv[0]) }' "$race")"
  } >"$WORK/hooks-race.js"
  osascript -l JavaScript "$WORK/hooks-race.js" "$@"
}
# Lost updates: a file another program writes while hooks.js merges is merged again.
cfg="$WORK/race.json"
echo '{"first":1}' >"$cfg"
hj_race "echo '{\"first\":1,\"second\":2}' >'$cfg'" add antigravity "$cfg" strict "$AWAKE"
check "a write during the merge is kept" "1 1 2" \
  "$(grep -c '"first"' "$cfg") $(grep -c '"second"' "$cfg") $(grep -c 'hook antigravity' "$cfg")"
check "no temp file is left behind" 0 "$(find "$WORK" -maxdepth 1 -name '.race.json.*' | wc -l | tr -d ' ')"
# In-place rewrite: same inode, so mode, ACL, extended attributes and a chmod made
# meanwhile all stay.
cfg="$WORK/inplace.json"
echo '{}' >"$cfg" && chmod 640 "$cfg"
chmod +a "everyone deny delete" "$cfg"
xattr -w com.example.agent-awake-test kept "$cfg"
inode=$(stat -f %i "$cfg")
hj_race "chmod 604 '$cfg'" add cursor "$cfg" follow "$AWAKE"
check "a rewritten file keeps its inode" "$inode 4" "$(stat -f %i "$cfg") $(grep -c 'hook cursor' "$cfg")"
check "a chmod during the merge isn't undone" 604 "$(stat -f %Lp "$cfg")"
# shellcheck disable=SC2010 # ls -le is the way to read an ACL
check "a rewritten file keeps its ACL" 1 "$(ls -led "$cfg" | grep -c 'everyone deny delete')"
check "a rewritten file keeps its extended attributes" kept "$(xattr -p com.example.agent-awake-test "$cfg")"
other_group=$(id -Gn | tr ' ' '\n' | grep -vx "$(id -gn)" | head -n 1)
if [ -n "$other_group" ] && chgrp "$other_group" "$cfg" 2>/dev/null; then
  echo '{"x":1}' >"$cfg"
  hj add cursor "$cfg" follow "$AWAKE"
  check "a rewritten file keeps its group" "$other_group" "$(stat -f %Sg "$cfg")"
fi
chmod -a "everyone deny delete" "$cfg"
# A file that is replaced (renamed over) during the merge is merged again, by inode.
cfg="$WORK/replaced.json"
echo '{"a":1}' >"$cfg"
hj_race "echo '{\"a\":1}' >'$cfg.new' && mv '$cfg.new' '$cfg'" add antigravity "$cfg" strict "$AWAKE"
check "a file replaced during the merge is merged again" "1 2" "$(grep -c '"a"' "$cfg") $(hooked "$cfg")"
# A new file is created exclusively, with mode 0600; one that appears meanwhile is kept.
cfg="$WORK/new-dir/hooks.json"
hj add cursor "$cfg" follow "$AWAKE"
check "a new hooks file is private" 600 "$(stat -f %Lp "$cfg")"
cfg="$WORK/appears.json"
hj_race "echo '{\"theirs\":1}' >'$cfg'" add antigravity "$cfg" strict "$AWAKE"
check "a file created during the merge is merged, not overwritten" "1 2" "$(grep -c theirs "$cfg") $(hooked "$cfg")"

# Exact handlers: only commands awake wrote, from a known awake path, for this tool.
cfg="$WORK/lookalike.json"
echo '{"mine":{"PreInvocation":[{"command":"echo hook antigravity on"}]}}' >"$cfg"
hj add antigravity "$cfg" follow "$AWAKE"
check "a lookalike foreign command doesn't count as ours" "3 1" \
  "$(grep -c 'hook antigravity' "$cfg") $(grep -c 'echo hook antigravity on' "$cfg")"
cfg="$WORK/partial.json"
printf '{"agent-awake":{"PreInvocation":[{"type":"command","command":"%s","timeout":5}]}}\n' \
  "'$AWAKE' hook antigravity on || true" >"$cfg"
hj add antigravity "$cfg" follow "$AWAKE"
check "a missing handler is added, the present one kept once" "1 1" \
  "$(grep -c 'hook antigravity on' "$cfg") $(grep -c 'hook antigravity off' "$cfg")"
cfg="$WORK/other-awake.json"
cat >"$cfg" <<'JSON'
{"agent-awake":{"Stop":[{"command":"'/opt/another/awake' hook antigravity off"},{"command":"'/opt/another/awake' hook custom-tool on"}]}}
JSON
hj add antigravity "$cfg" follow "$AWAKE"
hj remove antigravity "$cfg" follow "$AWAKE"
check "another program's awake handlers are never touched" 2 "$(grep -c '/opt/another/awake' "$cfg")"
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"%s"}]}]}}\n' "'$AWAKE' hook codex off" >"$cfg"
hj remove claude "$cfg" follow "$AWAKE"
check "another integration's handler is never touched" 1 "$(grep -c 'hook codex off' "$cfg")"
# A moved checkout: handlers from the old path are replaced, not duplicated.
printf '{"agent-awake":{"Stop":[{"command":"%s"}]}}\n' "'/old/place/bin/awake' hook antigravity off || true" >"$cfg"
hj add antigravity "$cfg" follow "$AWAKE" /old/place/bin/awake
check "handlers from an older awake path are replaced" "0 2" "$(grep -c /old/place "$cfg") $(hooked "$cfg")"

# Remove keeps settings it didn't write, even under our hook's name.
cfg="$WORK/enabled.json"
echo '{"agent-awake":{"enabled":false}}' >"$cfg"
hj remove antigravity "$cfg" follow "$AWAKE"
check "remove keeps a file with only our hook's enabled flag" '{"agent-awake":{"enabled":false}}' "$(cat "$cfg")"
echo '{"agent-awake":{"Stop":[]}}' >"$cfg"
hj remove antigravity "$cfg" follow "$AWAKE"
check "remove keeps an empty list it didn't empty" '{"agent-awake":{"Stop":[]}}' "$(cat "$cfg")"
echo '{"hooks":{}}' >"$cfg"
hj remove cursor "$cfg" follow "$AWAKE"
check "remove keeps an empty hooks map it didn't empty" '{"hooks":{}}' "$(cat "$cfg")"
hj add antigravity "$cfg" follow "$AWAKE"
hj remove antigravity "$cfg" follow "$AWAKE"
check "remove still drops what it emptied" '{"hooks":{}}' "$(tr -d ' \n' <"$cfg")"

echo '{"agent-awake":{"enabled":false}}' >"$cfg"
hj add antigravity "$cfg" follow "$AWAKE"
hj remove antigravity "$cfg" follow "$AWAKE"
check "removing our handlers keeps the user's enabled flag" '{"agent-awake":{"enabled":false}}' "$(tr -d ' \n' <"$cfg")"
# A symlinked hooks-only file isn't deleted from under its link.
target="$WORK/dotfiles-cursor.json"
echo '{}' >"$target"
ln -sf "$target" "$WORK/linked-cursor.json"
hj add cursor "$WORK/linked-cursor.json" follow "$AWAKE"
hj remove cursor "$WORK/linked-cursor.json" follow "$AWAKE"
check "removing the last hooks keeps a symlinked file's target" "1 1 0" \
  "$(is_link "$WORK/linked-cursor.json") $(exists "$target") $(grep -c 'hook cursor' "$target")"

# --- T3 Code review regressions --------------------------------------------

# A fresh T3 Code home with profiles p1..pN, each with a config dir.
t3_fresh() {
  export T3CODE_HOME="$WORK/t3-$1"
  t3_profiles="$T3CODE_HOME/userdata/providers/antigravity"
  rm -rf "$T3CODE_HOME"
  shift
  for p in "$@"; do mkdir -p "$t3_profiles/$p/config"; done
}

# Symlinks: never followed or replaced in T3 Code profiles.
setup t3-symlink 0
t3_fresh symlink link dangling linkdir plain
secret="$WORK/secret.json"
echo '{"secret":true}' >"$secret" && chmod 600 "$secret"
ln -s "$secret" "$t3_profiles/link/config/hooks.json"
ln -s "$WORK/nowhere.json" "$t3_profiles/dangling/config/hooks.json"
rm -rf "$t3_profiles/linkdir/config" && mkdir -p "$WORK/elsewhere" && ln -s "$WORK/elsewhere" "$t3_profiles/linkdir/config"
echo '{}' >"$t3_profiles/plain/config/hooks.json" && chmod 600 "$t3_profiles/plain/config/hooks.json"
out=$(t3_agents agent_install t3-antigravity)
check "t3 symlinked hooks.json stays a symlink" 1 "$(is_link "$t3_profiles/link/config/hooks.json")"
check "t3 symlink target is untouched" '{"secret":true}' "$(cat "$secret")"
check "t3 symlink target keeps its mode" 600 "$(stat -f %Lp "$secret")"
check "t3 dangling symlink stays dangling" "1 0" \
  "$(is_link "$t3_profiles/dangling/config/hooks.json") $(exists "$WORK/nowhere.json")"
check "t3 symlinked config dir is skipped" 0 "$(exists "$WORK/elsewhere/hooks.json")"
check "t3 symlinks are reported as skipped" 3 "$(printf '%s\n' "$out" | grep -c 'skipped:.*symlink')"
check "t3 regular file is hooked" 2 "$(hooked "$t3_profiles/plain/config/hooks.json")"
check "t3 regular file keeps its mode" 600 "$(stat -f %Lp "$t3_profiles/plain/config/hooks.json")"
t3_agents agent_uninstall t3-antigravity >/dev/null
check "t3 uninstall leaves symlinks alone" "1 1 $(cat "$secret")" \
  "$(is_link "$t3_profiles/link/config/hooks.json") $(is_link "$t3_profiles/dangling/config/hooks.json") {\"secret\":true}"
# Special files: a FIFO is never opened, and the sweep handles locks first.
setup t3-fifo 0
t3_fresh fifo fifo ok
mkfifo "$t3_profiles/fifo/config/hooks.json"
t3_agents t3_enable_sync
"$AWAKE" on gone 99999999
start=$(date +%s)
AWAKE_SYNC_TIMEOUT=5 "$AWAKE" sweep
check "sweep with a FIFO hooks.json doesn't hang" 1 "$([ $(($(date +%s) - start)) -lt 4 ] && echo 1 || echo 0)"
check "sweep with a FIFO still drops stale locks" 0 "$(lock_count)"
check "sweep with a FIFO still restores sleep" 0 "$(sleep_state)"
check "sweep with a FIFO hooks the other profiles" 2 "$(hooked "$t3_profiles/ok/config/hooks.json")"
check "FIFO stays a FIFO" 1 "$([ -p "$t3_profiles/fifo/config/hooks.json" ] && echo 1 || echo 0)"

# A stuck hooks sync is cut off and never delays lock cleanup or pmset. The fake
# osascript ignores TERM, so the whole worker group has to be killed.
mkdir -p "$WORK/slowbin"
printf '#!/bin/bash\ntrap "" TERM\nsleep 31\n' >"$WORK/slowbin/osascript" && chmod +x "$WORK/slowbin/osascript"
setup t3-hang 0
t3_agents t3_enable_sync
"$AWAKE" on gone 99999999
start=$(date +%s)
PATH="$WORK/slowbin:$PATH" AWAKE_SYNC_TIMEOUT=1 "$AWAKE" sweep
check "a stuck hooks sync is cut off" 1 "$([ $(($(date +%s) - start)) -lt 5 ] && echo 1 || echo 0)"
check "a stuck hooks sync doesn't keep stale locks" "0 0" "$(lock_count) $(sleep_state)"
check "a stuck hooks sync leaves no process behind" 0 "$(pgrep -f 'sleep 31' | wc -l | tr -d ' ')"
check "a stuck hooks sync frees the hooks lock" 0 "$(lockf -k -s -t 0 "$AWAKE_HOME/hooks.lock" true; echo $?)"
# A sync that finishes leaves no timer process behind.
AWAKE_SYNC_TIMEOUT=37 "$AWAKE" sweep
check "a finished hooks sync leaves no timer behind" 0 "$(pgrep -fx 'sleep 37' | wc -l | tr -d ' ')"

# Hooks lock: a kernel lock. awake's writers take turns, the sweep skips a round
# instead of waiting, and a holder that dies frees it.
hold_lock() {
  # shellcheck disable=SC2016 # expands in the child shell
  bash -c 'exec 9>>"$1" && lockf -s -t 0 9 && exec sleep "$2"' _ "$AWAKE_HOME/hooks.lock" "$1" &
  holder=$!
  sleep 0.3
}
setup t3-lock 0
t3_fresh lock a
t3_agents t3_enable_sync
hold_lock 30
"$AWAKE" sweep
check "sweep skips profiles while another writer holds the lock" 0 "$(exists "$t3_profiles/a/config/hooks.json")"
status=0
t3_agents t3_enable_sync >/dev/null 2>&1 &
waiter=$!
sleep 1
check "install waits while another writer holds the lock" 1 "$(kill -0 "$waiter" 2>/dev/null && echo 1 || echo 0)"
kill -9 "$holder"
wait "$holder" 2>/dev/null
wait "$waiter" || status=$?
check "a killed holder's lock is freed by the kernel" 0 "$status"
"$AWAKE" sweep
check "sweep hooks the profile once the lock is free" 2 "$(hooked "$t3_profiles/a/config/hooks.json")"
# Uninstall waits for a writer that holds the lock, then removes the hooks.
hold_lock 1
t3_agents agent_uninstall t3-antigravity >/dev/null
check "uninstall waits for the lock, then removes the hooks" 0 "$(exists "$t3_profiles/a/config/hooks.json")"
wait
# A sweep after the uninstall (launchd job not stopped yet) adds nothing back.
"$AWAKE" sweep
check "sweep after uninstall doesn't add the hooks back" 0 "$(exists "$t3_profiles/a/config/hooks.json")"
# Uninstall fails if it can't turn off the sweep's sync.
t3_agents t3_enable_sync
chmod a-w "$AWAKE_HOME"
status=0
out=$(t3_agents agent_uninstall t3-antigravity 2>&1) || status=$?
chmod u+w "$AWAKE_HOME"
check "uninstall fails if the sync stays on" "1 1 1" \
  "$([ "$status" -ne 0 ] && echo 1) $(exists "$AWAKE_HOME/t3code-home") $(printf '%s\n' "$out" | grep -c "can't rename")"

# A custom T3CODE_HOME is saved, so launchd's sweep and a later uninstall find it.
setup t3-custom-home 0
t3_fresh custom one
custom="$T3CODE_HOME"
t3_agents t3_enable_sync
t3_agents agent_install t3-antigravity >/dev/null
check "install saves the T3 Code home" "$custom" "$(cat "$AWAKE_HOME/t3code-home")"
mkdir -p "$t3_profiles/two/config"
(unset T3CODE_HOME; HOME="$WORK/t3home" "$AWAKE" sweep)
check "sweep without T3CODE_HOME uses the saved home" 2 "$(hooked "$t3_profiles/two/config/hooks.json")"
(unset T3CODE_HOME; t3_agents agent_uninstall t3-antigravity >/dev/null)
check "uninstall without T3CODE_HOME uses the saved home" "0 0" \
  "$(exists "$t3_profiles/one/config/hooks.json") $(exists "$t3_profiles/two/config/hooks.json")"
check "uninstall stops the sweep's sync" "0 $custom" \
  "$(exists "$AWAKE_HOME/t3code-home") $(cat "$AWAKE_HOME/t3code-home.removed")"
check "the T3 Code home stays known for a retry" "$custom" "$(unset T3CODE_HOME; t3_agents t3_home)"

# "Already hooked" means both exact handlers, not a matching substring.
setup t3-exact 0
t3_fresh exact foreign stale hooked
t3_agents t3_enable_sync
cat >"$t3_profiles/foreign/config/hooks.json" <<'JSON'
{"mine":{"PreInvocation":[{"command":"echo hook antigravity on"}]}}
JSON
printf '{"agent-awake":{"PreInvocation":[{"type":"command","command":"%s","timeout":5}]}}\n' \
  "'$AWAKE' hook antigravity on || true" >"$t3_profiles/stale/config/hooks.json"
"$AWAKE" sweep
check "sweep hooks a file with a lookalike foreign command" "3 1" \
  "$(hooked "$t3_profiles/foreign/config/hooks.json") $(grep -c 'echo hook antigravity on' "$t3_profiles/foreign/config/hooks.json")"
check "sweep adds the missing Stop handler" 1 "$(grep -c "hook antigravity off" "$t3_profiles/stale/config/hooks.json")"
check "sweep keeps one PreInvocation handler" 1 "$(grep -c "hook antigravity on" "$t3_profiles/stale/config/hooks.json")"
f="$t3_profiles/hooked/config/hooks.json"
touch -t 202001010000 "$f"
before=$(stat -f '%i %m' "$f")
"$AWAKE" sweep
t3_agents agent_install t3-antigravity >/dev/null
check "a hooked file is not rewritten" "$before" "$(stat -f '%i %m' "$f")"

# Failures: every profile is tried, failed paths are listed, the status is non-zero.
setup t3-failures 0
t3_fresh failures bad good
printf '{"broken": ' >"$t3_profiles/bad/config/hooks.json"
status=0
out=$(t3_agents agent_install t3-antigravity 2>/dev/null) || status=$?
check "t3 install fails if a profile fails" 1 "$([ "$status" -ne 0 ] && echo 1 || echo 0)"
check "t3 install lists the failed path" 1 "$(printf '%s\n' "$out" | grep -c "failed: $t3_profiles/bad/config/hooks.json")"
check "t3 install still hooks the other profiles" 2 "$(hooked "$t3_profiles/good/config/hooks.json")"
check "t3 install leaves the bad file as it was" '{"broken": ' "$(cat "$t3_profiles/bad/config/hooks.json")"
"$AWAKE" sweep
check "sweep with a bad profile still exits 0" 0 "$?"
status=0
out=$(t3_agents agent_uninstall t3-antigravity 2>/dev/null) || status=$?
check "t3 uninstall fails if a profile fails" 1 "$([ "$status" -ne 0 ] && echo 1 || echo 0)"
check "t3 uninstall still cleans the other profiles" 0 "$(exists "$t3_profiles/good/config/hooks.json")"

# Uninstall keeps settings it didn't write, even under our hook's name.
setup t3-foreign-settings 0
t3_fresh settings enabled emptystop
echo '{"agent-awake":{"enabled":false}}' >"$t3_profiles/enabled/config/hooks.json"
echo '{"agent-awake":{"Stop":[]}}' >"$t3_profiles/emptystop/config/hooks.json"
t3_agents agent_uninstall t3-antigravity >/dev/null
check "uninstall keeps a file with only our hook's enabled flag" '{"agent-awake":{"enabled":false}}' \
  "$(cat "$t3_profiles/enabled/config/hooks.json")"
check "uninstall keeps an empty list it didn't empty" '{"agent-awake":{"Stop":[]}}' \
  "$(cat "$t3_profiles/emptystop/config/hooks.json")"

# --- failed writes and failed installs ------------------------------------

# A write that fails partway (here: over a 1 KiB file-size limit) leaves the
# file as it was, keeps its inode, and leaves no backup behind.
cfg="$WORK/fsize/settings.json"
mkdir -p "$WORK/fsize"
{
  printf '{"keep":"'
  head -c 900 /dev/zero | tr '\0' x
  printf '"}\n'
} >"$cfg"
before=$(cat "$cfg")
inode=$(stat -f %i "$cfg")
status=0
(
  HOME="$WORK/fsize-home" XDG_CONFIG_HOME="" BIN=$AWAKE AWAKE_HOME="$WORK/fsize-state"
  . "$ROOT/scripts/agents.sh"
  ulimit -f 1
  hooks_js add claude "$cfg" follow
) 2>/dev/null || status=$?
check "a write over the file-size limit fails" 1 "$([ "$status" -ne 0 ] && echo 1 || echo 0)"
check "a failed write leaves the file as it was" "$before" "$(cat "$cfg")"
check "a failed write keeps the inode" "$inode" "$(stat -f %i "$cfg")"
check "a failed write leaves no backup" 0 "$(exists "$cfg.agent-awake-bak")"
hj add claude "$cfg" follow "$AWAKE"
check "the write succeeds without the limit" "5 1 0" \
  "$(grep -c 'hook claude' "$cfg") $(grep -c '"keep"' "$cfg") $(exists "$cfg.agent-awake-bak")"
# A backup left by an earlier write that couldn't be undone is never overwritten.
echo saved >"$cfg.agent-awake-bak"
hj remove claude "$cfg" follow "$AWAKE" 2>/dev/null
check "a leftover backup blocks the write" "5 saved" "$(grep -c 'hook claude' "$cfg") $(cat "$cfg.agent-awake-bak")"
rm -f "$cfg.agent-awake-bak"
# A writable file in a read-only directory (no room for a backup) is still
# updated in place.
chmod 555 "$WORK/fsize"
status=0
hj remove claude "$cfg" follow "$AWAKE" 2>/dev/null || status=$?
chmod 755 "$WORK/fsize"
check "a writable file in a read-only directory is updated" "0 0 1 0" \
  "$status $(grep -c 'hook claude' "$cfg") $(grep -c '"keep"' "$cfg") $(exists "$cfg.agent-awake-bak")"

# The real install.sh / uninstall.sh in a fake home (sudo and launchctl
# stubbed). Moving the checkout, then failing the install, must keep the old
# path known, so a retry replaces its hooks and an uninstall removes them all.
mkdir -p "$WORK/stubs"
printf '#!/bin/sh\nexit 0\n' >"$WORK/stubs/sudo"
# shellcheck disable=SC2016 # $1 belongs to the stub
printf '#!/bin/sh\n[ "$1" != print ]\n' >"$WORK/stubs/launchctl"
chmod +x "$WORK/stubs/sudo" "$WORK/stubs/launchctl"
mv_home="$WORK/movehome"
mkdir -p "$mv_home/.claude" "$WORK/t3-move" "$WORK/co/old"
echo '{"theme":"dark"}' >"$mv_home/.claude/settings.json"
cp -R "$ROOT/bin" "$ROOT/scripts" "$ROOT/integrations" "$ROOT/install.sh" "$ROOT/uninstall.sh" "$ROOT/VERSION" "$WORK/co/old/"
in_fake_home() {
  HOME=$mv_home XDG_CONFIG_HOME="" AWAKE_HOME="$mv_home/.agent-awake" T3CODE_HOME="$WORK/t3-move" \
    PATH="$WORK/stubs:$PATH" "$@"
}
claude_cmds() { grep -c "$1/bin/awake' hook claude" "$mv_home/.claude/settings.json"; }
in_fake_home "$WORK/co/old/install.sh" >/dev/null 2>&1
check "install records its path" "$WORK/co/old/bin/awake" "$(cat "$mv_home/.agent-awake/bin-path")"
mv "$WORK/co/old" "$WORK/co/new"
chmod 444 "$mv_home/.claude/settings.json"
status=0
in_fake_home "$WORK/co/new/install.sh" >/dev/null 2>&1 || status=$?
check "install after a move fails on a read-only config" "1 5 0" \
  "$([ "$status" -ne 0 ] && echo 1 || echo 0) $(claude_cmds "$WORK/co/old") $(claude_cmds "$WORK/co/new")"
check "a failed install keeps the old path and adds the new one" "$WORK/co/old/bin/awake $WORK/co/new/bin/awake" \
  "$(tr '\n' ' ' <"$mv_home/.agent-awake/bin-path" | sed 's/ $//')"
chmod 644 "$mv_home/.claude/settings.json"
in_fake_home "$WORK/co/new/install.sh" >/dev/null 2>&1
check "a retried install replaces the old hooks" "0 5" "$(claude_cmds "$WORK/co/old") $(claude_cmds "$WORK/co/new")"
check "a successful install forgets old paths" "$WORK/co/new/bin/awake" "$(cat "$mv_home/.agent-awake/bin-path")"
# Failed again after another move: uninstall still knows both paths.
mv "$WORK/co/new" "$WORK/co/third"
chmod 444 "$mv_home/.claude/settings.json"
in_fake_home "$WORK/co/third/install.sh" >/dev/null 2>&1
chmod 644 "$mv_home/.claude/settings.json"
in_fake_home "$WORK/co/third/uninstall.sh" >/dev/null 2>&1
check "uninstall after a failed install removes every awake hook" "0 0 dark" \
  "$(claude_cmds "$WORK/co/new") $(claude_cmds "$WORK/co/third") $(grep -o dark "$mv_home/.claude/settings.json")"
check "a successful uninstall drops the recorded paths" 0 "$(exists "$mv_home/.agent-awake/bin-path")"
# An install that can't record its path writes no hooks.
in_fake_home "$WORK/co/third/install.sh" >/dev/null 2>&1
mv "$WORK/co/third" "$WORK/co/fourth"
chmod 555 "$mv_home/.agent-awake"
status=0
in_fake_home "$WORK/co/fourth/install.sh" >/dev/null 2>&1 || status=$?
chmod 755 "$mv_home/.agent-awake"
check "an install that can't record its path changes no hooks" "1 5 0" \
  "$([ "$status" -ne 0 ] && echo 1 || echo 0) $(claude_cmds "$WORK/co/third") $(claude_cmds "$WORK/co/fourth")"
# A newline in the checkout path is refused before anything is written.
nl_co="$WORK/co/new
line"
mkdir -p "$nl_co"
cp -R "$WORK/co/fourth/." "$nl_co/"
status=0
in_fake_home "$nl_co/install.sh" >/dev/null 2>&1 || status=$?
check "a checkout path with a newline is refused" "1 5" \
  "$([ "$status" -ne 0 ] && echo 1 || echo 0) $(claude_cmds "$WORK/co/third")"

echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
