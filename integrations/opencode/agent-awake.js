// agent-awake:managed. Plugin for OpenCode (V1 and V2 in one file, no imports besides node builtins).
//
// Keeps the Mac awake while an OpenCode session is working by calling
//   awake on  opencode-<sessionID> <pid>   when a session starts working and before every tool call
//   awake off opencode-<sessionID>         when it goes idle, finishes, fails, is interrupted or deleted
// One OpenCode server hosts many sessions, so <pid> is the server's own process.pid.
//
// The installer copies this file to ~/.config/opencode/plugins/agent-awake.js and replaces the
// placeholder below with the absolute path of bin/awake.
//
// V1 (opencode-ai 1.x):  the default export's `server()` returns hooks (chat.message, tool.execute.before, event).
// V2 (@opencode/cli 2.x): the default export's `id` + `setup(ctx)` registers session/tool hooks and an event subscription.
// Each runtime ignores the other entry point; V1 also calls setup() with a reduced context, which is detected and skipped.
import { spawnSync } from "node:child_process"

const AWAKE_BIN = process.env.AGENT_AWAKE_BIN || "__AWAKE_BIN__"

// Tool calls can come in bursts; one heartbeat per session per interval is plenty (the lock TTL is minutes).
const HEARTBEAT_MS = 10_000

// Synchronous, like an agent hook: calls run in order (an `off` can never be
// overtaken by an earlier `on`), and the last `off` finishes even when the server
// exits right after, including from the process "exit" handler below. One call
// takes a few tens of milliseconds, and heartbeats are throttled.
function run(args) {
  try {
    spawnSync(AWAKE_BIN, args, { stdio: "ignore", timeout: 5_000, windowsHide: true })
  } catch {}
}

function createTracker() {
  const held = new Map() // sessionID -> time of the last `on` call

  const on = (sessionID, force) => {
    if (typeof sessionID !== "string" || !sessionID) return
    const now = Date.now()
    const last = held.get(sessionID)
    if (!force && last !== undefined && now - last < HEARTBEAT_MS) return
    held.set(sessionID, now)
    run(["on", `opencode-${sessionID}`, String(process.pid)])
  }
  const off = (sessionID) => {
    if (typeof sessionID !== "string" || !sessionID) return
    if (!held.delete(sessionID)) return
    run(["off", `opencode-${sessionID}`])
  }
  const release = () => {
    for (const sessionID of [...held.keys()]) off(sessionID)
  }
  const isHeld = (sessionID) => held.has(sessionID)

  // Last resort if the server exits without unloading the plugin.
  const onExit = () => release()
  process.once("exit", onExit)
  const dispose = () => {
    process.removeListener("exit", onExit)
    release()
  }
  return { on, off, release, isHeld, dispose }
}

const guard = (fn) => {
  try {
    const r = fn()
    if (r && typeof r.catch === "function") r.catch(() => {})
  } catch {}
}

// ---- V1 ------------------------------------------------------------------------------------------------------------
async function server() {
  const t = createTracker()
  return {
    // User prompt submitted.
    "chat.message": async (input) => guard(() => t.on(input?.sessionID, true)),
    // Heartbeat before each tool call (also covers sub-agent sessions).
    "tool.execute.before": async (input) => guard(() => t.on(input?.sessionID, false)),
    event: async ({ event }) =>
      guard(() => {
        const p = event?.properties ?? {}
        switch (event?.type) {
          case "session.status":
            if (p.status?.type === "busy" || p.status?.type === "retry") {
              if (t.isHeld(p.sessionID)) t.on(p.sessionID, false) // heartbeat only; never re-acquire after idle
            } else if (p.status?.type === "idle") t.off(p.sessionID)
            break
          case "session.idle":
          case "session.error":
            t.off(p.sessionID)
            break
          case "session.deleted":
            t.off(p.sessionID ?? p.info?.id)
            break
        }
      }),
    // Not part of the V1 hook list in every release, harmless when unused.
    dispose: async () => guard(() => t.dispose()),
  }
}

// ---- V2 ------------------------------------------------------------------------------------------------------------
async function setup(ctx) {
  // V1 (1.19.x) also calls setup() with a reduced context that has no session/tool/event domains.
  if (!ctx?.session?.hook || !ctx?.tool?.hook || !ctx?.event?.subscribe) return
  const t = createTracker()
  const controller = new AbortController()
  let active = true
  const stop = () => {
    active = false
    controller.abort()
    t.dispose()
  }
  const hold = (sessionID, force) => active && t.on(sessionID, force)

  try {
    await ctx.session.hook("prompt", (e) => guard(() => hold(e?.sessionID, true)))
    await ctx.tool.hook("execute.before", (e) => guard(() => hold(e?.sessionID, false)))
  } catch {
    stop()
    return
  }

  // Without the event stream nothing would release a lock, so when it ends for any
  // reason other than unload, release everything and stop taking locks.
  void (async () => {
    try {
      for await (const event of ctx.event.subscribe({
        signal: controller.signal,
        types: [
          "session.execution.started",
          "session.execution.succeeded",
          "session.execution.failed",
          "session.execution.interrupted",
          "session.status",
          "session.deleted",
        ],
      })) {
        guard(() => {
          const d = event?.data ?? {}
          switch (event?.type) {
            case "session.execution.started":
              hold(d.sessionID, false) // the prompt hook just acquired it; don't double up
              break
            case "session.execution.succeeded":
            case "session.execution.failed":
            case "session.execution.interrupted":
            case "session.deleted":
              t.off(d.sessionID)
              break
            case "session.status":
              if (d.status?.type === "idle") t.off(d.sessionID)
              else if (t.isHeld(d.sessionID)) hold(d.sessionID, false)
              break
          }
        })
      }
    } catch {}
    if (active) stop()
  })()

  return stop
}

export default { id: "agent-awake", setup, server }
