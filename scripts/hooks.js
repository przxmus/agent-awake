// Add or remove awake hooks in an agent's JSON hooks config.
// usage: osascript -l JavaScript hooks.js <add|remove> <tool> <config.json> <follow|strict> <awake-bin> [<older-awake-bin>...]
// tools: claude, codex, devin, antigravity, cursor, windsurf
// follow: a symlinked config file (a dotfiles repo, say) is followed and its
// target updated; a missing directory is created.
// strict: the config file and its directory must not be symlinks (it is skipped
// with an error otherwise), and the directory must already exist.
// Handlers count as awake's only if they run one of the given awake paths with
// this tool's name; older paths come from earlier installs (a moved checkout).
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
const fm = $.NSFileManager.defaultManager;

function fail(message) {
  throw new Error(message);
}

// Thrown when the file changed between our read and our write.
class Changed extends Error {}

const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

// --- files ---------------------------------------------------------------
//
// An existing file is rewritten in place: same inode, so its owner, group, mode,
// ACL and extended attributes stay as they are, and a chmod made meanwhile isn't
// undone. The write isn't atomic, so the original bytes are first copied to a
// sibling backup (<file>.agent-awake-bak, created exclusively with mode 0600) and
// written back if the write fails (a full disk, a file-size limit); the backup is
// deleted once the file holds either the new or the old content. Only a missing
// file is created, exclusively, with mode 0600.

// lstat: the entry itself, not a symlink's target. null when missing.
function lstat(path) {
  const a = fm.attributesOfItemAtPathError(path, null);
  if (a.isNil()) return null;
  return { type: ObjC.unwrap(a.fileType), inode: Number(a.fileSystemFileNumber) };
}

const utf8 = (data) => ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding));
const bytes = (text) => $(text).dataUsingEncoding($.NSUTF8StringEncoding);

// The file as found: { stat, raw }. Only regular files are read: a FIFO or device
// would block or never end. In strict mode a symlink is an error.
function load(path, strict) {
  const dir = $(path).stringByDeletingLastPathComponent.js;
  if (strict) {
    const d = lstat(dir);
    if (!d || d.type !== 'NSFileTypeDirectory') fail(`${dir} is not a directory (or is a symlink); skipped`);
  }
  const stat = lstat(path);
  if (!stat) return { stat: null, raw: null };
  if (stat.type === 'NSFileTypeSymbolicLink') fail(`${path} is a symlink; skipped`);
  if (stat.type !== 'NSFileTypeRegular') fail(`${path} is not a regular file; left unchanged`);
  const raw = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
  if (raw.isNil()) fail(`can't read ${path}; left unchanged`);
  return { stat, raw: ObjC.unwrap(raw) };
}

// Outside strict mode a symlinked config is followed, and the file it points to is
// updated in place of the link. A dangling one is an error.
function resolve(path, strict) {
  const stat = lstat(path);
  if (strict || !stat || stat.type !== 'NSFileTypeSymbolicLink') return path;
  if (!fm.fileExistsAtPath(path)) fail(`${path} is a dangling symlink; left unchanged`);
  return $(path).stringByResolvingSymlinksInPath.js;
}

// {} for a missing or empty file. A file that can't be parsed is an error, so it
// is never overwritten or deleted.
function parse(path, raw) {
  if (raw === null || !raw.trim()) return {};
  let data;
  try {
    data = JSON.parse(raw);
  } catch (e) {
    fail(`${path} is not valid JSON (${e.message}); left unchanged`);
  }
  if (!isObject(data)) fail(`${path} is not a JSON object; left unchanged`);
  return data;
}

// Opens the file load() read, for update. Throws Changed if someone else wrote,
// replaced or removed it since. The path is checked again after opening, so the
// handle can't be a symlink or file that was swapped in.
function reopen(path, file) {
  const handle = $.NSFileHandle.fileHandleForUpdatingAtPath(path);
  if (handle.isNil()) throw new Changed();
  const now = lstat(path);
  const data = handle.readDataToEndOfFile;
  if (!now || now.type !== 'NSFileTypeRegular' || now.inode !== file.stat.inode || utf8(data) !== file.raw) {
    handle.closeFile;
    throw new Changed();
  }
  file.data = data;
  return handle;
}

// Replaces everything in the open file with `data`. Throws (an Objective-C
// exception) when the write fails; hooks_js (agents.sh) ignores SIGXFSZ for this, so going
// over a file-size limit throws too instead of killing the process mid-write.
function overwrite(handle, data) {
  handle.seekToFileOffset(0);
  handle.writeData(data);
  handle.truncateFileAtOffset(data.length);
  handle.synchronizeFile;
}

// A copy of `data` next to `path`, mode 0600, never over an existing file: one
// left there means an earlier write failed and couldn't be undone. Returns null
// when no copy can be made (e.g. a writable file in a read-only directory): the
// write then goes ahead, undone from memory only if it fails.
function backup(path, data) {
  const bak = `${path}.agent-awake-bak`;
  if (lstat(bak)) fail(`${bak} is left from an earlier failed write; check ${path} against it, then delete it`);
  // 2 = NSDataWritingWithoutOverwriting (O_CREAT | O_EXCL). Created empty and
  // restricted before the content goes in.
  if (!$.NSData.data.writeToFileOptionsError(bak, 2, null)) return null;
  fm.setAttributesOfItemAtPathError($({ NSFilePosixPermissions: 0o600 }), bak, null);
  const handle = $.NSFileHandle.fileHandleForUpdatingAtPath(bak);
  try {
    if (handle.isNil()) throw new Error();
    overwrite(handle, data);
  } catch (e) {
    fm.removeItemAtPathError(bak, null);
    return null;
  } finally {
    if (!handle.isNil()) handle.closeFile;
  }
  return bak;
}

function writeJson(path, data, file, strict) {
  const text = bytes(JSON.stringify(data, null, 2) + '\n');
  if (file.stat) {
    const handle = reopen(path, file);
    let bak = null;
    try {
      bak = backup(path, file.data);
      try {
        overwrite(handle, text);
      } catch (e) {
        // The original fits: the file held it a moment ago.
        try {
          overwrite(handle, file.data);
        } catch (_) {
          fail(`can't write ${path} (${e.message}), nor restore it` + (bak ? `; its original content is in ${bak}` : ''));
        }
        if (bak) fm.removeItemAtPathError(bak, null);
        fail(`can't write ${path} (${e.message}); left unchanged`);
      }
    } finally {
      handle.closeFile;
    }
    if (bak) fm.removeItemAtPathError(bak, null);
    return;
  }
  if (!strict) fm.createDirectoryAtPathWithIntermediateDirectoriesAttributesError($(path).stringByDeletingLastPathComponent, true, $(), null);
  // 2 = NSDataWritingWithoutOverwriting: O_CREAT | O_EXCL, so a file (or symlink)
  // that appeared meanwhile is never overwritten.
  if (!text.writeToFileOptionsError(path, 2, null)) {
    if (lstat(path)) throw new Changed();
    fail(`can't write ${path}`);
  }
  fm.setAttributesOfItemAtPathError($({ NSFilePosixPermissions: 0o600 }), path, null);
}

function removeFile(path, file) {
  reopen(path, file).closeFile;
  if (!fm.removeItemAtPathError(path, null)) fail(`can't delete ${path}`);
}

// --- merging -------------------------------------------------------------

const shellQuote = (s) => `'${s.replace(/'/g, "'\\''")}'`;
// `|| true`: a broken or missing awake must never block the agent. Claude Code,
// for one, treats exit code 2 (bash's syntax-error code) as "block this tool call".
const command = (bin, tool, action) => `${shellQuote(bin)} hook ${tool} ${action} || true`;

// The exact commands awake has written for this tool from the given awake paths,
// with and without the trailing `|| true` (older installs). Set by run(). Anything
// else, however similar, belongs to someone else and is never touched.
let OURS = new Set();
const isOurs = (hook) => isObject(hook) && typeof hook.command === 'string' && OURS.has(hook.command);

// The handler awake wants per event: { Event: handler }, empty when removing.
function wanted(mode, tool, bin, handler) {
  const want = {};
  if (mode === 'add') for (const [event, action] of Object.entries(EVENTS[tool])) want[event] = handler(command(bin, tool, action));
  return want;
}

// Brings each event list in `map` in line with `want`: awake's entries are dropped,
// except one exact copy of the wanted entry, which stays where it is; a missing one
// is appended. `prune(entry, wantedEntry)` returns 'keep', 'drop', or 'foreign'
// (left alone). A list is deleted only when dropping our entries emptied it, so
// foreign settings stay as they are. Returns how many entries were dropped.
function sync(map, want, prune, where) {
  let dropped = 0;
  for (const event of Object.keys(map)) {
    if (!Array.isArray(map[event])) continue;
    let kept = false;
    let removed = 0;
    map[event] = map[event].filter((entry) => {
      const verdict = prune(entry, kept ? undefined : want[event]);
      if (verdict === 'foreign') return true;
      if (verdict === 'keep') return (kept = true);
      removed++;
      return false;
    });
    if (kept) want = { ...want, [event]: undefined };
    if (removed && map[event].length === 0) delete map[event];
    dropped += removed;
  }
  for (const [event, entry] of Object.entries(want)) {
    if (entry === undefined) continue;
    if (map[event] !== undefined && !Array.isArray(map[event])) fail(`unexpected ${where}.${event}; left unchanged`);
    (map[event] = map[event] || []).push(entry);
  }
  return dropped;
}

// Flat handler lists: the entry is the handler.
function pruneHandler(h, want) {
  if (!isOurs(h)) return 'foreign';
  return want && same(h, want) ? 'keep' : 'drop';
}

// Claude Code groups: { matcher?, hooks: [handler] }. Our handlers are stripped
// from a group that also holds foreign ones.
function pruneGroup(group, want) {
  if (!isObject(group) || !Array.isArray(group.hooks) || !group.hooks.some(isOurs)) return 'foreign';
  if (want && same(group, want)) return 'keep';
  group.hooks = group.hooks.filter((h) => !isOurs(h));
  return group.hooks.length ? 'foreign' : 'drop';
}

// The event map under config.hooks, created on add. Anything else is an error.
function hooksMap(config, mode, path) {
  if (config.hooks === undefined) return mode === 'add' ? {} : null;
  if (!isObject(config.hooks)) fail(`unexpected "hooks" in ${path}; left unchanged`);
  return config.hooks;
}

// Claude Code style (grouped) and Cursor / Windsurf style (flat) under config.hooks.
function underHooks(config, mode, path, want, prune) {
  const hooks = hooksMap(config, mode, path);
  if (!hooks) return;
  const dropped = sync(hooks, want, prune, `hooks in ${path}`);
  if (Object.keys(hooks).length) config.hooks = hooks;
  else if (dropped) delete config.hooks;
}

// Antigravity: our handlers live in a named hook, "agent-awake". Anything else in
// it (someone's handler, an "enabled" flag) is kept, and so is the hook itself
// unless removing ours left it empty.
function named(config, mode, path, want) {
  if (config[NAME] === undefined && mode !== 'add') return;
  const spec = config[NAME] === undefined ? {} : config[NAME];
  if (!isObject(spec)) fail(`unexpected "${NAME}" in ${path}; left unchanged`);
  const dropped = sync(spec, want, pruneHandler, `${NAME} in ${path}`);
  if (mode === 'remove' && dropped && !Object.keys(spec).length) delete config[NAME];
  else config[NAME] = spec;
}

// Applies the change to a parsed config, in place.
function merge(config, mode, tool, bin, path) {
  switch (tool) {
    case 'antigravity':
      named(config, mode, path, wanted(mode, tool, bin, (c) => ({ type: 'command', command: c, timeout: 5 })));
      break;
    case 'cursor':
      underHooks(config, mode, path, wanted(mode, tool, bin, (c) => ({ command: c, timeout: 3 })), pruneHandler);
      if (mode === 'add' && config.version === undefined) config.version = 1;
      break;
    case 'windsurf':
      underHooks(config, mode, path, wanted(mode, tool, bin, (c) => ({ command: c, show_output: false })), pruneHandler);
      break;
    default:
      underHooks(
        config,
        mode,
        path,
        wanted(mode, tool, bin, (c) => ({ hooks: [{ type: 'command', command: c, timeout: 3 }] })),
        pruneGroup,
      );
  }
}

function attempt(mode, tool, link, bin, strict) {
  // Nothing to remove from a missing file (or a dangling link).
  if (mode === 'remove' && !strict && !fm.fileExistsAtPath(link)) return;
  const path = resolve(link, strict);
  const file = load(path, strict);
  if (mode === 'remove' && file.raw === null) return;
  const config = parse(path, file.raw);
  const before = JSON.stringify(config);
  merge(config, mode, tool, bin, path);
  // Nothing to do: the file is left exactly as it is.
  if (JSON.stringify(config) === before) return;

  // A hooks-only file (Antigravity, Cursor, Windsurf) that held nothing but ours
  // goes away. Settings files that hold other things (Claude, Codex, Devin) stay,
  // and so does a symlinked file: its target gets what is left, so the link
  // doesn't dangle. Only reached when something of ours was dropped.
  const hooksOnly = ['antigravity', 'cursor', 'windsurf'].includes(tool);
  const keys = Object.keys(config).filter((k) => !(tool === 'cursor' && k === 'version' && !config.hooks));
  if (mode === 'remove' && hooksOnly && keys.length === 0 && path === link) return removeFile(path, file);
  writeJson(path, config, file, strict);
}

function run(argv) {
  const [mode, tool, path, flag, ...bins] = argv;
  if (!EVENTS[tool]) fail(`unknown tool: ${tool}`);
  if (mode !== 'add' && mode !== 'remove') fail(`unknown mode: ${mode}`);
  if (flag !== 'follow' && flag !== 'strict') fail(`unknown flag: ${flag}`);
  if (!bins.length || bins.some((b) => !b.startsWith('/'))) fail('the awake path must be absolute');
  OURS = new Set();
  for (const bin of bins) {
    for (const action of ['on', 'off']) {
      OURS.add(command(bin, tool, action));
      OURS.add(`${shellQuote(bin)} hook ${tool} ${action}`);
    }
  }
  // Someone else (the agent, the user) wrote the file while we merged: start over
  // from what is there now.
  for (let i = 0; ; i++) {
    try {
      return attempt(mode, tool, path, bins[0], flag === 'strict');
    } catch (e) {
      if (!(e instanceof Changed)) throw e;
      if (i >= 2) fail(`${path} keeps changing; left unchanged, try again`);
    }
  }
}
