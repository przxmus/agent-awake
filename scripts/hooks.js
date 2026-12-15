// Add or remove awake hooks in an agent's JSON hooks config.
// usage: osascript -l JavaScript hooks.js <add|remove> <tool> <config.json> <awake-bin>
// tools: claude, codex, devin, antigravity, cursor, windsurf
ObjC.import('Foundation');

// Event -> lock action, per tool.
const EVENTS = {
  // Claude Code format: { hooks: { Event: [ { matcher?, hooks: [handler] } ] } }
  claude: { UserPromptSubmit: 'on', PreToolUse: 'on', Stop: 'off', StopFailure: 'off', SessionEnd: 'off' },
  codex: { UserPromptSubmit: 'on', PreToolUse: 'on', Stop: 'off', Interrupt: 'off', SessionEnd: 'off' },
  // Devin Local / Devin CLI (formerly Windsurf), ~/.config/devin/config.json.
  devin: { UserPromptSubmit: 'on', PreToolUse: 'on', Stop: 'off', SessionEnd: 'off' },
  // Antigravity: { "<name>": { Event: [handler] } }. PreInvocation runs before every
  // model call, so it is both the prompt and the heartbeat. PreToolUse is left out
  // on purpose: an empty reply there counts as "allow" and could skip a permission
  // prompt.
  antigravity: { PreInvocation: 'on', Stop: 'off' },
  // Cursor: { version: 1, hooks: { event: [handler] } }. postToolUse is the
  // heartbeat; preToolUse is a permission hook that blocks on a bad reply.
  cursor: { beforeSubmitPrompt: 'on', postToolUse: 'on', stop: 'off', sessionEnd: 'off' },
  // Windsurf Cascade: { hooks: { event: [handler] } }. No cancel or session-end
  // event exists; the sweep's TTL covers an interrupted turn.
  windsurf: {
    pre_user_prompt: 'on',
    post_read_code: 'on',
    post_write_code: 'on',
    post_run_command: 'on',
    post_mcp_tool_use: 'on',
    post_cascade_response: 'off',
  },
};

const NAME = 'agent-awake';

function fail(message) {
  throw new Error(message);
}

// {} for a missing file. An existing file that can't be read or parsed is an
// error, so it is never overwritten or deleted.
function readJson(path) {
  if (!$.NSFileManager.defaultManager.fileExistsAtPath(path)) return {};
  const text = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
  if (text.isNil()) fail(`can't read ${path}; left unchanged`);
  const raw = ObjC.unwrap(text);
  if (!raw.trim()) return {};
  let data;
  try {
    data = JSON.parse(raw);
  } catch (e) {
    fail(`${path} is not valid JSON (${e.message}); left unchanged`);
  }
  if (!isObject(data)) fail(`${path} is not a JSON object; left unchanged`);
  return data;
}

function writeJson(path, data) {
  const dir = $(path).stringByDeletingLastPathComponent;
  $.NSFileManager.defaultManager.createDirectoryAtPathWithIntermediateDirectoriesAttributesError(dir, true, $(), null);
  const ok = $(JSON.stringify(data, null, 2) + '\n').writeToFileAtomicallyEncodingError(path, true, $.NSUTF8StringEncoding, null);
  if (!ok) fail(`can't write ${path}`);
}

const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);

// Only the exact commands awake generates: '<path>/awake' hook <tool> on|off,
// with or without the trailing `|| true` (older installs).
const OURS = /^'(?:[^']|'\\'')*\/awake' hook [a-z-]+ (?:on|off)(?: \|\| true)?$/;
const isOurs = (hook) => isObject(hook) && typeof hook.command === 'string' && OURS.test(hook.command);

const shellQuote = (s) => `'${s.replace(/'/g, "'\\''")}'`;
// `|| true`: a broken or missing awake must never block the agent. Claude Code,
// for one, treats exit code 2 (bash's syntax-error code) as "block this tool call".
const command = (bin, tool, action) => `${shellQuote(bin)} hook ${tool} ${action} || true`;

// The event map under config.hooks, created on add. Anything else is an error.
function hooksMap(config, mode, path) {
  if (config.hooks === undefined) return mode === 'add' ? {} : null;
  if (!isObject(config.hooks)) fail(`unexpected "hooks" in ${path}; left unchanged`);
  return config.hooks;
}

function setHooks(config, hooks) {
  if (Object.keys(hooks).length) config.hooks = hooks;
  else delete config.hooks;
}

// Claude Code style: grouped handlers under config.hooks.
function grouped(config, mode, tool, bin, path) {
  const hooks = hooksMap(config, mode, path);
  if (!hooks) return;
  for (const event of Object.keys(hooks)) {
    if (!Array.isArray(hooks[event])) continue;
    hooks[event] = hooks[event].filter((group) => {
      if (!isObject(group) || !Array.isArray(group.hooks) || !group.hooks.some(isOurs)) return true;
      group.hooks = group.hooks.filter((h) => !isOurs(h));
      return group.hooks.length > 0;
    });
    if (hooks[event].length === 0) delete hooks[event];
  }
  if (mode === 'add') {
    for (const [event, action] of Object.entries(EVENTS[tool])) {
      if (hooks[event] !== undefined && !Array.isArray(hooks[event])) fail(`unexpected hooks.${event} in ${path}; left unchanged`);
      (hooks[event] = hooks[event] || []).push({
        hooks: [{ type: 'command', command: command(bin, tool, action), timeout: 3 }],
      });
    }
  }
  setHooks(config, hooks);
}

// Cursor / Windsurf style: flat handler lists under config.hooks.
function flat(config, mode, tool, bin, path, extra) {
  const hooks = hooksMap(config, mode, path);
  if (!hooks) return;
  for (const event of Object.keys(hooks)) {
    if (!Array.isArray(hooks[event]) || !hooks[event].some(isOurs)) continue;
    hooks[event] = hooks[event].filter((h) => !isOurs(h));
    if (hooks[event].length === 0) delete hooks[event];
  }
  if (mode === 'add') {
    for (const [event, action] of Object.entries(EVENTS[tool])) {
      if (hooks[event] !== undefined && !Array.isArray(hooks[event])) fail(`unexpected hooks.${event} in ${path}; left unchanged`);
      (hooks[event] = hooks[event] || []).push({ command: command(bin, tool, action), ...extra });
    }
  }
  setHooks(config, hooks);
}

// Antigravity: our handlers live in a named hook, "agent-awake". Handlers someone
// else put there are kept.
function named(config, mode, tool, bin, path) {
  const spec = config[NAME] === undefined ? {} : config[NAME];
  if (!isObject(spec)) fail(`unexpected "${NAME}" in ${path}; left unchanged`);
  for (const event of Object.keys(spec)) {
    if (!Array.isArray(spec[event])) continue;
    spec[event] = spec[event].filter((h) => !isOurs(h));
    if (spec[event].length === 0) delete spec[event];
  }
  if (mode === 'add') {
    for (const [event, action] of Object.entries(EVENTS[tool])) {
      if (spec[event] !== undefined && !Array.isArray(spec[event])) fail(`unexpected ${NAME}.${event} in ${path}; left unchanged`);
      (spec[event] = spec[event] || []).push({ type: 'command', command: command(bin, tool, action), timeout: 5 });
    }
  }
  const left = Object.keys(spec).filter((k) => k !== 'enabled');
  if (left.length) config[NAME] = spec;
  else delete config[NAME];
}

function run(argv) {
  const [mode, tool, path, bin] = argv;
  if (!EVENTS[tool]) fail(`unknown tool: ${tool}`);
  if (mode === 'remove' && !$.NSFileManager.defaultManager.fileExistsAtPath(path)) return;
  const config = readJson(path);
  const before = JSON.stringify(config);

  switch (tool) {
    case 'antigravity':
      named(config, mode, tool, bin, path);
      break;
    case 'cursor':
      flat(config, mode, tool, bin, path, { timeout: 3 });
      if (config.hooks && config.version === undefined) config.version = 1;
      break;
    case 'windsurf':
      flat(config, mode, tool, bin, path, { show_output: false });
      break;
    default:
      grouped(config, mode, tool, bin, path);
  }

  if (mode === 'remove' && JSON.stringify(config) === before) return;

  // A hooks-only file (Antigravity, Cursor, Windsurf) that held nothing but ours
  // goes away. Settings files that hold other things (Claude, Codex, Devin) stay.
  const hooksOnly = ['antigravity', 'cursor', 'windsurf'].includes(tool);
  const keys = Object.keys(config).filter((k) => !(tool === 'cursor' && k === 'version' && !config.hooks));
  if (mode === 'remove' && hooksOnly && keys.length === 0) {
    $.NSFileManager.defaultManager.removeItemAtPathError(path, null);
    return;
  }
  writeJson(path, config);
}
