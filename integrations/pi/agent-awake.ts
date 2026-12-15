// agent-awake:managed. Extension for pi that keeps the Mac awake while a pi session works.
// Installed by agent-awake's install.sh into ~/.pi/agent/extensions/; the installer
// replaces __AWAKE_BIN__ with the absolute path of bin/awake.
import { spawnSync } from "node:child_process";

const AWAKE = "__AWAKE_BIN__";

// Synchronous, like an agent hook: calls run in order (an `off` can never be
// overtaken by an earlier `on`), and the last `off` finishes even when the host
// exits right after. One call takes a few tens of milliseconds.
function awake(...args: string[]): void {
  try {
    spawnSync(AWAKE, args, { stdio: "ignore", timeout: 5_000 });
  } catch {
    // awake missing or not executable: nothing to do
  }
}

export default function (pi: any) {
  const held = new Map<string, number>(); // lock id -> time of the last `on`
  const pid = String(process.pid);

  const lockId = (ctx: any): string | undefined => {
    try {
      const sid = ctx?.sessionManager?.getSessionId?.();
      return sid ? `pi-${sid}` : undefined;
    } catch {
      return undefined;
    }
  };

  // A prompt always takes the lock; tool heartbeats at most every 10 s (the
  // lock's TTL is minutes).
  const hold = (ctx: any, force: boolean) => {
    const id = lockId(ctx);
    if (!id) return;
    const now = Date.now();
    const last = held.get(id);
    if (!force && last !== undefined && now - last < 10_000) return;
    held.set(id, now);
    awake("on", id, pid);
  };

  const release = (_event: unknown, ctx: any) => {
    const id = lockId(ctx);
    if (!id || !held.delete(id)) return;
    awake("off", id);
  };

  // Prompt submitted, then a heartbeat on every tool call.
  pi.on("agent_start", (_event: unknown, ctx: any) => hold(ctx, true));
  pi.on("tool_call", (_event: unknown, ctx: any) => hold(ctx, false));
  // agent_settled fires once pi won't continue on its own (after retries,
  // compaction and queued follow-ups), including after an abort.
  pi.on("agent_settled", release);
  pi.on("session_shutdown", (event: unknown, ctx: any) => {
    release(event, ctx);
    for (const id of held.keys()) awake("off", id);
    held.clear();
  });
}
