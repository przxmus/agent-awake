// agent-awake:managed. Plugin for the Cline CLI (v3): keeps the Mac awake while a Cline run works.
// Installed by agent-awake's install.sh into ~/.cline/plugins/; the installer replaces
// __AWAKE_BIN__ with the absolute path of bin/awake.
import { spawnSync } from "node:child_process";

const AWAKE = "__AWAKE_BIN__";

// Synchronous, like an agent hook: calls run in order (an `off` can never be
// overtaken by an earlier `on`), and the last `off` finishes even when the host
// exits right after. One call takes a few tens of milliseconds.
function awake(...args) {
  try {
    spawnSync(AWAKE, args, { stdio: "ignore", timeout: 2_500 });
  } catch {
    // awake missing or not executable: nothing to do
  }
}

// Each session loads its own copy of the plugin (one worker per session), so
// module state belongs to exactly one session. Workers share the host's pid.
let lockId;
let held = false;
let lastBeat = 0;

// A run start always takes the lock; tool heartbeats at most every 10 s (the
// lock's TTL is minutes).
const hold = (force) => {
  if (!lockId) return;
  const now = Date.now();
  if (held && !force && now - lastBeat < 10_000) return;
  held = true;
  lastBeat = now;
  awake("on", lockId, String(process.pid));
};

const release = () => {
  if (!lockId || !held) return;
  held = false;
  awake("off", lockId);
};

export default {
  name: "agent-awake",
  manifest: { capabilities: ["hooks"] },
  setup(_api, ctx) {
    try {
      const sid = ctx?.session?.sessionId;
      if (sid) lockId = `cline-${sid}`;
      ctx?.onDispose?.(release);
    } catch {
      // never break plugin setup
    }
  },
  hooks: {
    // A run starts, then a heartbeat before every tool call.
    beforeRun() {
      hold(true);
    },
    beforeTool() {
      hold(false);
    },
    // afterRun fires on success, error and abort alike.
    afterRun() {
      release();
    },
  },
};
