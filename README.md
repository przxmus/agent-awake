# agent-awake

Keep your Mac awake while AI coding agents work, even with the lid closed in a
backpack. Once every agent is done and waiting for you, sleep comes back on so the
laptop doesn't cook itself.

It works across several agents at once. Run three Claude Code sessions, two Codex
threads and a Cursor agent, and sleep stays disabled until the last one finishes.

Supported agents:

| Agent | Covers | Integration |
|---|---|---|
| Claude Code | CLI, Code tab in the Claude desktop app | hooks in `~/.claude/settings.json` |
| Codex | CLI, Codex / ChatGPT desktop app | hooks in `~/.codex/hooks.json` |
| Antigravity | `agy` CLI, desktop app, IDE | hooks in `~/.gemini/config/hooks.json` |
| Cursor | IDE agent, `cursor-agent` CLI | hooks in `~/.cursor/hooks.json` |
| Windsurf | Cascade | hooks in `~/.codeium/windsurf/hooks.json` |
| Devin Local / Devin CLI | the Windsurf successor in Devin Desktop | hooks in `~/.config/devin/config.json` |
| Cline | VS Code extension (also in Cursor, Windsurf, Antigravity) | hook scripts in `~/Documents/Cline/Hooks/` |
| Cline CLI | `cline` v3 | plugin in `~/.cline/plugins/` |
| pi | `pi` coding agent | extension in `~/.pi/agent/extensions/` |
| OpenCode | CLI/TUI and desktop app, V1 and V2 | plugin in `~/.config/opencode/plugins/` |
| T3 Code | Claude, Codex and Antigravity threads | see [T3 Code](#t3-code) |
| Warp | Warp's own agent | no hooks exist; see [Warp](#warp) |

macOS only.

## How it works

Each working agent session holds a lock file in `~/.agent-awake/locks/`. Agent hooks
and plugins create and remove the locks:

| Agent | Takes the lock (heartbeat) | Releases the lock |
|---|---|---|
| Claude Code | `UserPromptSubmit`, `PreToolUse` | `Stop`, `StopFailure`, `SessionEnd` |
| Codex | `UserPromptSubmit`, `PreToolUse` | `Stop`, `Interrupt`, `SessionEnd` |
| Antigravity | `PreInvocation` (before every model call) | `Stop` |
| Cursor | `beforeSubmitPrompt`, `postToolUse` | `stop`, `sessionEnd` |
| Windsurf | `pre_user_prompt`, `post_read_code`, `post_write_code`, `post_run_command`, `post_mcp_tool_use` | `post_cascade_response` |
| Devin | `UserPromptSubmit`, `PreToolUse` | `Stop`, `SessionEnd` |
| Cline | `TaskStart`, `TaskResume`, `UserPromptSubmit`, `PreToolUse` | `TaskComplete`, `TaskCancel` |
| Cline CLI | `beforeRun`, `beforeTool` | `afterRun`, session dispose |
| pi | `agent_start`, `tool_call` | `agent_settled`, `session_shutdown` |
| OpenCode | prompt, before each tool, session busy | session idle, failed, interrupted, deleted; plugin unload |

Hooks that could gate an action (Cursor's `preToolUse`, Antigravity's
`PreToolUse`) are left out on purpose, so awake can never approve or block a tool
call. It only answers with the no-op reply each agent expects.

Claude Code fires `StopFailure` instead of `Stop` when an API error (lost connection,
rate limit, overload) ends the turn, so the lock goes away then too. Codex has no
such hook, so the sweep below reads the Codex session log instead.

After every change, `awake` counts the locks:

- One or more locks: it runs `pmset disablesleep 1`.
- No locks left: it runs `pmset disablesleep 0`, but only if awake disabled sleep
  itself. If sleep was already disabled before the first lock (by you or another
  tool), awake leaves it alone.

A launchd job runs `awake sweep` every minute. It drops locks whose agent process
has exited (crash, closed window), locks of Codex turns that ended without a `Stop`
hook (lost connection, API error; seen in the session log in `~/.codex/sessions`),
and locks with no heartbeat for 45 minutes, so a crashed or failed session can't keep
your laptop awake forever. It also adds the hook to Antigravity profiles that
[T3 Code](#t3-code) created since the install.

### Why `pmset disablesleep` and not `caffeinate`

`caffeinate` keeps the Mac awake while the lid is open. Close the lid and the Mac
sleeps anyway. `pmset disablesleep 1` also prevents lid-close sleep, which is the
whole point here. The catch is that it needs root, so the installer adds a narrow
sudoers rule (see below).

## Requirements

- macOS (tested on macOS 26)
- At least one supported agent with hooks support (for example Codex CLI 0.160 or
  newer, Cursor 1.7 or newer, Windsurf 1.12 or newer, Cline extension 3.36 or newer)
- An admin account, to install the sudoers rule once

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/przxmus/agent-awake/main/install.sh | bash
```

This clones the repo to `~/.local/share/agent-awake` and runs `install.sh` from
there. Want to read the script first? Clone the repo yourself and run the installer
from your clone. The hooks then point into that clone, so run `./install.sh` again if
you move it.

```bash
git clone https://github.com/przxmus/agent-awake.git
cd agent-awake
./install.sh
```

The installer is safe to run again and does the following:

1. Links `~/.local/bin/awake` to `bin/awake`. Make sure `~/.local/bin` is on your
   `PATH`.
2. Installs `/etc/sudoers.d/agent-awake` if `sudo pmset disablesleep` still asks for
   a password. sudo asks for your password once here.
3. Installs and starts the launchd job `local.agent-awake`.
4. Adds hooks or a plugin for every supported agent it finds (see the table above),
   keeping your other settings and hooks. It skips an agent that isn't installed,
   and never overwrites a hook script or plugin file that it didn't write.

Then finish the setup by hand:

1. Restart running agents so they load the hooks: Claude Code, Antigravity, Cursor,
   Windsurf, Devin, VS Code (or another editor) with Cline, pi, OpenCode and the
   Cline CLI. Cursor usually picks up `hooks.json` changes on its own.
2. In Codex CLI, run `/hooks` once and trust the new hooks. Codex ignores untrusted
   hooks. The Codex desktop app reads the same `~/.codex`, so this covers it too.
3. Quit the Codex / ChatGPT app with Cmd+Q and open it again, so its built-in
   `codex app-server` loads the hooks.
4. Cline: hooks are on by default. If you turned them off, turn on "Enable Hooks"
   in Cline's settings.
5. Send a prompt to any agent and run `awake status` while it works. You should see
   a lock named after the agent, like `claude-...`, `cursor-...` or `pi-...`.

Installed an agent later? Run `awake update` (or `./install.sh`) again and it gets
hooked up too.

### The sudoers rule

`pmset disablesleep` needs root, and hooks can't type a password. The installer
writes this rule (with your username):

```
you ALL=(root) NOPASSWD: /usr/bin/pmset disablesleep 0, /usr/bin/pmset disablesleep 1
```

It allows exactly these two commands without a password. No other `pmset` option and
no other program. The installer checks the file with `visudo -c` before installing
it, so a broken rule can't lock you out of sudo.

To add it by hand instead:

```bash
sudo visudo -f /etc/sudoers.d/agent-awake
```

Paste the line above with your username (`whoami`), save, and quit. Check it with:

```bash
sudo -n /usr/bin/pmset disablesleep 0 && echo ok
```

## Usage

You don't need to do anything day to day. The hooks handle it. A few commands help
when you want to look or step in:

```bash
awake status    # sleep state, whether awake set it, and the current locks
awake on        # take a manual lock (never swept)
awake off       # release the manual lock
awake pause     # stop keeping the Mac awake until `awake resume`
awake pause 2h  # ...or for a set time (30, 30m, 2h)
awake resume    # end the pause
awake reset     # drop all locks and restore the previous sleep state
awake help      # all commands
```

While paused, sleep behaves normally and awake restores it. Agent locks are still
tracked, so `awake resume` (or the timer running out) disables sleep again right
away if an agent is still working.

`awake on` is handy for a long job you start yourself, like a render or a download.
`awake run -- <command>` does the same for exactly as long as the command runs:

```bash
awake run -- ./long-build.sh
awake run --id render -- blender -b scene.blend -a
```

### T3 Code

T3 Code starts each provider itself, and awake follows every thread the way it
follows that agent on its own: a thread holds a lock while its turn runs, and T3 Code
being open doesn't count.

| Provider | How T3 Code runs it | Covered by |
|---|---|---|
| Claude | the `claude` CLI | the Claude Code hooks in `~/.claude/settings.json` |
| Codex | `codex app-server` | the Codex hooks in `~/.codex/hooks.json` (trust them once with `/hooks`) |
| Antigravity | `agy acp` with its own profile per Antigravity instance | hooks in `~/.t3/userdata/providers/antigravity/*/config/hooks.json` |

Antigravity in T3 Code doesn't read `~/.gemini/config/hooks.json`. T3 Code gives
`agy` a separate profile directory for every Antigravity instance, so the installer
adds awake's hook to each profile, next to any hooks you keep there. The sweep hooks
profiles of instances you add later within a minute. No restart is needed: `agy`
reads the hooks at the start of each turn. With `T3CODE_HOME` set when you install,
awake looks there instead of `~/.t3`, and remembers it in `~/.agent-awake/t3code-home`
for the sweep and `awake uninstall`. A profile sync that takes more than 20
seconds (`AWAKE_SYNC_TIMEOUT`) is stopped, so it can't hold up the next sweep.

awake only edits a profile's `hooks.json` when it is a regular file. A symlinked
`hooks.json` or `config` directory, or anything that isn't a plain file, is skipped
with a warning; add the hooks to the file it points to by hand. If a profile's
`hooks.json` can't be parsed, the installer still hooks the other profiles, lists
the file that failed and exits non-zero.

T3 Code's other providers that wrap a supported agent (Cursor's agent, OpenCode)
should be covered by that agent's own integration, but haven't been tested.

### Warp

Warp's built-in agent has no hooks, scripts or other lifecycle events, so awake
can't tell when it's working. Two ways around it:

- Run Claude Code, Codex, Cursor's CLI, pi, OpenCode or another supported agent in a
  Warp tab. Their own hooks keep the Mac awake.
- Wrap Warp's agent CLI in `awake run`, for example `awake run -- oz agent run ...`.
  The lock is held for the whole command, not just while the agent is working.
- Leaving a long Warp agent task in the app? Run `awake on` before and `awake off`
  after.

### Agents that read Claude Code's hooks

Devin and Cursor can also run the hooks in `~/.claude/settings.json`. awake notices
when its Claude Code hook runs under another agent and skips it, so the session is
counted once, by that agent's own hook.

The log is in `~/.agent-awake/awake.log`.

## Configuration

Settings go in `~/.agent-awake/config`, a shell file:

```bash
# Minutes without a heartbeat before a lock is dropped (default 45).
AWAKE_TTL_MIN=90
```

## Update

```bash
awake update
```

This pulls the latest version with `git pull --ff-only` and runs the installer
again. `awake version` shows what you have.

## Uninstall

```bash
awake uninstall
```

This removes the hooks and plugins from every agent, the launchd job and the `awake` link, then restores the
sleep state awake changed. It also deletes `~/.local/share/agent-awake` if the curl
installer created it. A clone you made yourself stays. The sudoers rule stays too,
and the command prints how to remove it.

## Limitations

- The plain chat in the Claude desktop app has no hooks or shell, so it isn't
  covered. The Code tab is.
- Interrupting Claude Code with Esc may not fire `Stop`. The lock then stays until
  the session closes or the TTL runs out.
- One tool call that runs longer than the TTL (an hour-long build with no other tool
  calls) loses its lock. Raise `AWAKE_TTL_MIN` if you work like that.
- If an agent ends its turn while a background task still runs, the lock goes away.
  It comes back as soon as the agent uses a tool again.
- Windsurf Cascade has no cancel or session-end hook. If you stop Cascade
  mid-turn, the lock stays until the TTL runs out.
- The Cline extension fires no hook when a task fails (API error, rate limit). The
  lock then stays until the TTL runs out, because the editor keeps running.
- Antigravity fires no `Stop` hook when a turn ends because a permission request
  was denied or cancelled. The lock then stays until the TTL runs out, or until
  `agy` exits.
- Warp's own agent can't be detected; see [Warp](#warp).
- A custom `CLAUDE_CONFIG_DIR` or `CODEX_HOME` (for example the home path of a Claude
  or Codex instance in T3 Code) has its own hooks file that awake doesn't touch. Add
  the hooks there by hand, or leave the home path empty.
- awake rewrites an existing hooks file in place, so it keeps its owner, group,
  mode, ACL and extended attributes; a new one is created with mode 0600. A file
  that changes while awake merges it is merged again, and awake's own writes to T3
  Code's hooks files take turns under a kernel lock (`~/.agent-awake/hooks.lock`).
  Agents don't take that lock: if one rewrites its `hooks.json` in the instant
  between awake's last check and its write, one of the two changes can be lost.
  The write itself isn't atomic either: awake first copies the file to
  `<file>.agent-awake-bak` (mode 0600) and writes the original back if the write
  fails (a full disk, say). Should even that fail, the error names the backup,
  and awake won't write that file again until you've checked and deleted it.
- If you disable sleep by hand while awake already holds it disabled, awake can't
  tell, and turns sleep back on after the last lock. Run `awake on` instead.

## Troubleshooting

**No locks appear.** Check `~/.agent-awake/awake.log`. With nothing logged, the
hooks aren't running. Restart the agent, and for Codex make sure you trusted the
hooks with `/hooks`. For Cline, check that hooks are enabled in its settings and
that `~/Documents/Cline/Hooks/PreToolUse` exists and is executable. For pi run
`/reload`, and for OpenCode restart the app or `opencode` so it loads the plugin.

**`ERROR: sudo pmset disablesleep ... failed` in the log.** The sudoers rule is
missing or doesn't match. Run the `sudo -n` check above.

**Sleep stays disabled.** Run `awake status`. If it lists no locks and says
"Set by awake: no", sleep was disabled outside awake. Run
`sudo pmset disablesleep 0` to turn it back on.

## Development

```bash
tests/run.sh                              # tests, with a fake pmset
shellcheck -x bin/awake install.sh uninstall.sh scripts/agents.sh tests/run.sh
```

The tests never touch your real sleep setting. See [CONTRIBUTING.md](CONTRIBUTING.md)
before opening a pull request.

## License

[MIT](LICENSE)
