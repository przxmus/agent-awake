# Changelog

All notable changes are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and versions follow
[semver](https://semver.org/).

## Unreleased

- Support for Antigravity (CLI, app, IDE), Cursor (IDE and CLI), Windsurf Cascade,
  Devin Local / Devin CLI, Cline (VS Code extension and CLI), pi and OpenCode (V1
  and V2)
- `awake run -- <command>` holds a lock while a command runs, for agents without
  hooks such as Warp
- A Claude Code hook that runs inside Devin or Cursor is skipped, so the session
  isn't counted twice
- Antigravity threads in T3 Code keep the Mac awake: awake hooks the separate
  Antigravity profiles T3 Code creates, including ones added later (run
  `awake update`)
- Hooks files are rewritten in place, keeping their owner, group, mode, ACL and
  extended attributes; a write that fails partway is undone from a backup
  (`<file>.agent-awake-bak`), so the file is never left half-written. They are
  left untouched when they already hold awake's hooks. New ones are created
  with mode 0600. A symlinked settings file (dotfiles) is updated in its target,
  and stays when awake's hooks were all it held; in T3 Code profiles, symlinks and special files are skipped
- awake only recognizes hooks it wrote itself: the exact command, for that agent,
  from this install's `awake` path or an earlier one (a moved checkout). Earlier
  paths are kept in `~/.agent-awake/bin-path` until an install has replaced all
  their hooks or an uninstall has removed them, so a failed install can be retried.
  Handlers of other programs, even ones named `awake`, are never touched
- `awake uninstall` keeps settings it didn't write, even under the
  `agent-awake` hook name (such as `"enabled": false`), and install and uninstall
  exit non-zero when a hooks file fails
- Hook commands end in `|| true`, so a broken or missing `awake` can never block an
  agent (run `awake update` to get the new commands)

## 0.1.2

- Release the Claude Code lock when an API error (lost connection, rate limit) ends the turn
- `awake sweep` drops the Codex lock when the session log shows the turn ended without a `Stop` hook

## 0.1.1

- `awake pause [duration]` and `awake resume` to temporarily stop keeping the Mac awake

## 0.1.0

First release.

- Lock-based `pmset disablesleep` control shared by all agent sessions
- Hooks for Claude Code (CLI and desktop Code tab) and Codex (CLI and desktop app)
- launchd sweep that drops locks of dead sessions and sessions without a heartbeat
- Keeps sleep disabled if it was already disabled before awake
- One-line installer, `awake update`, `awake uninstall`, `awake status`
