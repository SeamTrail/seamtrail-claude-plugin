// SeamTrail · the tokens of a message (SEAM-365; founder 2026-11-27: "which users and which all agent are working ..
// and how much token of coding agent it is using"). Claude Code keeps its own log of each chat on this computer (the
// hook's transcript_path), and each helper agent's log beside it, in <chat>/subagents/. This reads only the NUMBERS of
// Claude's replies in them — the model, tokens in and out, read from and written to the cache, web searches — and never
// a word. Each reply is counted once, by its request id: Claude Code writes one reply over several lines, each with the
// same numbers.
//
//   init  <dir> <chat> <log> <message id>          message.sh, at each message: marks where this chat's log ends now,
//         once per log, so a chat with a long history (or resumed, or forked) counts only from here on; and, for a
//         chat already counted, where this message begins (usage-<chat>.next), so the message before it — still being
//         counted when the next one was queued — stops there.
//   count <dir> <chat> <log> <body file> <stopped> turn.sh, at the turn's end, in the background: waits until the logs
//         have stopped growing (Claude Code writes them a moment after the turn ends; at most 8 seconds), adds up the
//         replies written since the last count (up to where a later message began), and prints the turn's body with
//         {usage: {models, calls, subagents}, endedAgoSec} added — the body as it was when nothing could be counted —
//         and, with the tokens, how Claude Code is paid for (billing: a plan or billed per token, plan.js; SEAM-390).
//   close <dir> <chat> <log> <turn file> <next id> SEAM-391 · message.sh, when a message begins and the one before it
//         never got its end — the person sent this one while Claude was still answering, or the answer was stopped
//         (Esc) or failed, and Claude Code runs no turn-end hook then: counts the earlier message's replies up to where
//         this one began, at once (they are written), and prints the earlier message's end {chat, messageId, asked,
//         tickets, agentSec, endedAgoSec, usage, billing} — asked is message.sh's cut, the same turn.sh sends; its time runs from its start to the last thing Claude Code wrote for it (a reply,
//         a tool's result, the stop, an error). Counted only when this message's start was marked (<next id>): else
//         where the earlier one ended is not known, and its end goes without tokens.
//   fill  <dir> <log> <gaps file>                  SEAM-391 · start.sh, now and then, in the background: SeamTrail's
//         list of this person's chats with messages that never got their numbers ({chats: [{chat, messages}]}). For
//         each such chat whose log is on this computer and is not being written now, counts every message in it again
//         from Claude Code's own log — each reply with the message it was written for, by where that message began in
//         the log; a helper agent's reply by when it was written — and prints one line per chat: {chat, turns:
//         [{messageId, usage, agentSec}]}. SeamTrail fills the gaps and gives tokens counted with a later message back
//         to their own. Still numbers only.
//
// SEAM-392 · With the numbers, what tied each message's turn to a task — ticket numbers only, never a word (see "what a
// message's turn did" below): count and close add {commitTickets, branchTickets} (close adds askedTickets too, the
// ticket numbers message.sh found in the message; turn.sh sends them for count), and fill adds {askedTickets,
// commitTickets, branchTickets} to each message — the same rules, so a chat counted again weeks later finds the same.
//
// Tokens are grouped by model, and apart where they are priced apart: "+fast" (fast mode), "+us" (the US-only region)
// and "+long" (a prompt over 100,000 tokens). Where this chat's count stands is kept in usage-<chat>.json in the
// plugin's data folder. A helper agent still working in the background when the next message begins is counted with
// whichever message counts it first. Same rules as usage.py, which runs where node does not.
"use strict";
const fs = require("fs");
const path = require("path");

const SETTLE_MS = 1000, MAX_WAIT_MS = 8000, POLL_MS = 250, LONG = 100000, RECENT = 200, LOCK_MS = 10000;
const CLOSE_LOCK_MS = 2000, BUSY_MS = 15 * 60 * 1000, TAIL = 50;
const CHAT = /^[A-Za-z0-9_-]{8,100}$/;
const MODEL = /^[a-z0-9][a-z0-9._-]{1,80}$/;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const sizeOf = (f) => {
  try {
    return fs.statSync(f).size;
  } catch (e) {
    return -1;
  }
};
const helperDir = (log) => log.replace(/\.jsonl$/, "") + path.sep + "subagents";
function helperLogs(log) {
  try {
    return fs.readdirSync(helperDir(log)).filter((n) => /^agent-[A-Za-z0-9_-]+\.jsonl$/.test(n)).sort();
  } catch (e) {
    return [];
  }
}
// Where every log ends now: nothing written before this is counted.
function fresh(log) {
  const helpers = {};
  for (const n of helperLogs(log)) helpers[n] = Math.max(0, sizeOf(path.join(helperDir(log), n)));
  return { log, pos: Math.max(0, sizeOf(log)), helpers, recent: [] };
}
function load(file) {
  try {
    const s = JSON.parse(fs.readFileSync(file, "utf8"));
    return s && typeof s.log === "string" && Number.isInteger(s.pos) ? s : null;
  } catch (e) {
    return null;
  }
}
function save(file, s) {
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(s));
  fs.renameSync(tmp, file);
}

// The whole lines from byte `from` on (up to byte `upTo`, when given); a line still being written waits for the next
// count.
function linesFrom(f, from, upTo) {
  const size = Number.isInteger(upTo) ? Math.min(upTo, sizeOf(f)) : sizeOf(f);
  if (size < 0) return { lines: [], end: from };
  if (size < from) return { lines: [], end: size }; // the log got shorter: go on from its end, never count twice
  if (size === from) return { lines: [], end: from };
  const fd = fs.openSync(f, "r");
  try {
    const buf = Buffer.alloc(size - from);
    fs.readSync(fd, buf, 0, buf.length, from);
    const last = buf.lastIndexOf(10);
    if (last < 0) return { lines: [], end: from };
    return { lines: buf.subarray(0, last).toString("utf8").split("\n"), end: from + last + 1 };
  } finally {
    fs.closeSync(fd);
  }
}

const whole = (v) => (Number.isFinite(v) && v > 0 ? Math.floor(v) : 0);
// One reply's numbers into its group; false for anything that is not a reply not counted yet.
function add(models, seen, counted, line) {
  if (!line.includes('"usage"')) return false;
  let d;
  try {
    d = JSON.parse(line);
  } catch (e) {
    return false;
  }
  return addReply(models, seen, counted, d);
}
function addReply(models, seen, counted, d) {
  const m = d && d.type === "assistant" ? d.message : null;
  const u = m && m.usage;
  if (!u || typeof u !== "object") return false;
  const model = typeof m.model === "string" ? m.model : "";
  if (!MODEL.test(model)) return false; // "<synthetic>": a line Claude Code made itself, no call behind it
  const key = typeof d.requestId === "string" && d.requestId ? d.requestId : typeof m.id === "string" ? m.id : "";
  if (!key || seen.has(key)) return false;
  seen.add(key);
  counted.push(key);
  const write = whole(u.cache_creation_input_tokens);
  const write1h = Math.min(write, whole(u.cache_creation && u.cache_creation.ephemeral_1h_input_tokens));
  const prompt = whole(u.input_tokens) + whole(u.cache_read_input_tokens) + write;
  const name =
    model + (u.speed === "fast" ? "+fast" : "") + (u.inference_geo === "us" ? "+us" : "") + (prompt > LONG ? "+long" : "");
  const b =
    models[name] ||
    (models[name] = { in: 0, out: 0, cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0, calls: 0, webSearches: 0 });
  b.in += whole(u.input_tokens);
  b.out += whole(u.output_tokens);
  b.cacheRead += whole(u.cache_read_input_tokens);
  b.cacheWrite += write;
  b.cacheWrite1h += write1h;
  b.calls += 1;
  b.webSearches += whole(u.server_tool_use && u.server_tool_use.web_search_requests);
  return true;
}

// SEAM-391 · The last thing Claude Code wrote while working on a message — a reply, a tool's result, the person's stop
// (Esc) or an error — and when: where that message's work ended. Never the person's own message, nor a note Claude Code
// adds (the next message's own lines come after its start, so they are never read here).
const ACTIVE = /"type"\s*:\s*"(assistant|user|system)"/;
function activeAt(line) {
  if (!ACTIVE.test(line)) return null;
  let d;
  try {
    d = JSON.parse(line);
  } catch (e) {
    return null;
  }
  const at = d && typeof d.timestamp === "string" ? Date.parse(d.timestamp) : NaN;
  if (!Number.isFinite(at)) return null;
  if (d.type === "assistant") return at;
  if (d.type === "system") return d.subtype === "api_error" ? at : null;
  const c = d.type === "user" && d.message ? d.message.content : null;
  if (typeof c === "string") return c.startsWith("[Request interrupted") ? at : null;
  if (!Array.isArray(c)) return null;
  for (const b of c) {
    if (b && b.type === "tool_result") return at;
    if (b && b.type === "text" && typeof b.text === "string" && b.text.startsWith("[Request interrupted")) return at;
  }
  return null;
}
// The last of those among these lines (read from the end: only the last one is wanted).
function lastActive(lines) {
  for (let i = lines.length - 1; i >= 0; i--) {
    const at = activeAt(lines[i]);
    if (at !== null) return at;
  }
  return null;
}

// Until every log has stopped growing for a second, or 8 seconds have gone.
async function settle(log) {
  const mark = () =>
    [sizeOf(log), ...helperLogs(log).map((n) => n + ":" + sizeOf(path.join(helperDir(log), n)))].join(",");
  const end = Date.now() + MAX_WAIT_MS;
  let last = mark(), still = Date.now();
  while (Date.now() < end) {
    await sleep(POLL_MS);
    const now = mark();
    if (now !== last) {
      last = now;
      still = Date.now();
    } else if (Date.now() - still >= SETTLE_MS) return;
  }
}

// One count at a time per chat; a lock left by a count that died is taken over after 30 seconds.
async function locked(lock, fn, waitMs = LOCK_MS) {
  const end = Date.now() + waitMs;
  for (;;) {
    try {
      fs.mkdirSync(lock);
      break;
    } catch (e) {
      try {
        if (Date.now() - fs.statSync(lock).mtimeMs > 30000) fs.rmdirSync(lock);
      } catch (e2) {}
      if (Date.now() > end) return null;
      await sleep(100);
    }
  }
  try {
    return await fn();
  } finally {
    try {
      fs.rmdirSync(lock);
    } catch (e) {}
  }
}

// Where a later message began in this log, when one did: {messageId, log, size}.
function nextOf(file) {
  try {
    const n = JSON.parse(fs.readFileSync(file, "utf8"));
    return n && typeof n.messageId === "string" && typeof n.log === "string" && Number.isInteger(n.size) ? n : null;
  } catch (e) {
    return null;
  }
}

// SEAM-391: `closing` is the id of the message that began after this one, when this one is counted at its start
// (close): its replies end where that message began, already written, so there is no waiting.
async function count(dir, chat, log, messageId, closing) {
  const file = path.join(dir, `usage-${chat}.json`);
  return locked(file + ".lock", async () => {
    const s = load(file);
    // No start seen for this log (the plugin updated mid-chat, or its state was lost): counting starts from here.
    if (!s || s.log !== log) {
      if (!closing) save(file, fresh(log));
      return null;
    }
    // The next message began while this one was being counted: its replies wait for its own count. Read once the log
    // has settled, since a message queued meanwhile marks its start then. SEAM-391: counted at the next message's
    // start (closing), up to where it began — already written, so no wait.
    if (!closing) await settle(log);
    const nextFile = path.join(dir, `usage-${chat}.next`);
    const next = nextOf(nextFile);
    if (closing && (!next || next.messageId !== closing || next.log !== log || next.size < s.pos)) return null;
    const upTo = closing
      ? next.size
      : next && next.log === log && next.messageId !== messageId && next.size > s.pos
        ? next.size
        : undefined;
    if (next && next.messageId === messageId) {
      try {
        fs.unlinkSync(nextFile);
      } catch (e) {}
    }
    const models = {}, seen = new Set(Array.isArray(s.recent) ? s.recent : []), counted = [];
    // SEAM-392: what the turn did, from the same lines, read now — while it is as the turn left it.
    const ties = newTies();
    const main = linesFrom(log, s.pos, upTo);
    for (const line of main.lines) {
      add(models, seen, counted, line);
      tieLine(ties, line);
    }
    const helpers = Object.assign({}, s.helpers);
    let busy = 0;
    for (const n of helperLogs(log)) {
      const r = linesFrom(path.join(helperDir(log), n), Number.isInteger(helpers[n]) ? helpers[n] : 0);
      let any = false;
      for (const line of r.lines) {
        if (add(models, seen, counted, line)) any = true;
        tieLine(ties, line);
      }
      if (any) busy++;
      helpers[n] = r.end;
    }
    save(file, { log, pos: main.end, helpers, recent: [...seen].slice(-RECENT) });
    const calls = Object.values(models).reduce((a, b) => a + b.calls, 0);
    return {
      models,
      calls,
      subagents: busy,
      lastAt: closing ? lastActive(main.lines) : null,
      ties: tiesOf(ties),
    };
  }, closing ? CLOSE_LOCK_MS : LOCK_MS);
}

// SEAM-391 · How Claude Code is paid for, as plan.js finds it now (SEAM-390).
function billingHere() {
  try {
    return require(path.join(__dirname, "plan.js")).billing(process.env) || null;
  } catch (e) {
    return null;
  }
}

// ---------------------------------------------------------------- SEAM-392 · what a message's turn did

// SEAM-392 (founder 2026-12-08: "time and tokens and its costing should be exact without any guessing") · What tied a
// message's turn to a task, read from the same lines of the log as its numbers — ticket numbers only, never a word:
// · the branch it worked in: each line's gitBranch ("seam-392" → SEAM-392), and the branch checked out where it edited
//   files, ran cd or git -C — a worktree's own, from git's HEAD file;
// · the commits it made: the ticket numbers in a git commit's or merge's own message (-m, a here-document, or the -F
//   file), in the branch a merge takes in, and in git's "[branch abc1234] subject" line for a commit, cherry-pick or
//   revert.
// A file is read only when it has not changed since the step that used it finished (its tool's result in the log):
// git's HEAD file then still shows the branch checked out at that step, and the -F file the commit's message. So the
// same is found at the turn's end and when a chat is counted again weeks later — or nothing, never a guess.
// A ticket number as hint.js finds one in a message (capitals); in a branch's name, any case.
const KEY = /(^|[^A-Z0-9])([A-Z][A-Z0-9]{1,9}-[0-9]{1,7})/g;
const ANY_KEY = /(^|[^A-Za-z0-9])([A-Za-z][A-Za-z0-9]{1,9}-[0-9]{1,7})(?![0-9])/g;
const keysIn = (text, into) => {
  for (const m of String(text).matchAll(KEY)) into.add(m[2]);
};
const branchKeys = (name, into) => {
  for (const m of String(name).matchAll(ANY_KEY)) into.add(m[2].toUpperCase());
};
const GIT_BRANCH = /"gitBranch"\s*:\s*"([^"\\]{1,250})"/;
const ARG = `("(?:[^"\\\\]|\\\\[\\s\\S])*"|'[^']*'|[^\\s;&|)]+)`;
// git, its own options (-C <dir>, -c <name=value>, --no-pager …), and what it is asked to do.
const GIT_CALL = new RegExp(`\\bgit((?:\\s+-[cC]\\s+${ARG}|\\s+--?[A-Za-z][\\w.-]*(?:=\\S+)?)*)\\s+([a-z][\\w-]*)`, "g");
const GIT_DIR = new RegExp(`(?:^|\\s)-C\\s+${ARG}`, "g");
const MESSAGE_ARG = new RegExp(`(?:^|\\s)(?:-[A-Za-z]*m|--message)(?:=|\\s+|(?=["']))${ARG}`, "g");
const FILE_ARG = new RegExp(`(?:^|\\s)(?:-[A-Za-z]*F|--file)(?:=|\\s+|(?=["']))${ARG}`, "g");
const HEREDOC = /<<-?\s*(['"]?)([A-Za-z_]\w*)\1[^\n]*\n([\s\S]*?)\n[ \t]*\2[ \t]*(?:\n|$)/;
const CD = new RegExp(`(?:^|[;&|(\\n{])\\s*cd\\s+${ARG}`, "g");
const SUMMARY = /^\[(\S+)(?: \(root-commit\))? [0-9a-f]{7,40}\] (.*)$/gm;
const STAMP_FIELD = /"timestamp"\s*:\s*"([^"]{10,40})"/;
const WRITES = new Set(["commit", "merge", "cherry-pick", "revert"]);
const EDITS = new Set(["Edit", "Write", "MultiEdit", "NotebookEdit"]);
const SHELLS = new Set(["Bash", "PowerShell"]);

// A here-document: its word, and whether its lines may start with tabs ("<<-").
const HEREDOC_MARK = /<<(-?)\s*(['"]?)([A-Za-z_]\w*)\2/g;
// The command as the shell runs it: the here-documents given to anything but git blanked out (the same length, so
// places stay), since a git command written into a script or a file is not one the turn ran.
function shellOf(cmd) {
  let out = cmd;
  const blank = [];
  for (const m of cmd.matchAll(HEREDOC_MARK)) {
    if (blank.some(([a, b]) => m.index >= a && m.index < b)) continue;
    const from = cmd.indexOf("\n", m.index);
    if (from < 0) continue;
    let end = cmd.length;
    for (let i = from + 1; i < cmd.length; ) {
      const nl = cmd.indexOf("\n", i);
      const stop = nl < 0 ? cmd.length : nl;
      const ln = cmd.slice(i, stop);
      if ((m[1] ? ln.replace(/^\t+/, "") : ln) === m[3]) {
        end = i;
        break;
      }
      if (nl < 0) break;
      i = nl + 1;
    }
    blank.push([from + 1, end]);
    const line = cmd.slice(cmd.lastIndexOf("\n", m.index) + 1, m.index);
    if (/\bgit\b[^\n]*\s(commit|merge|cherry-pick|revert)\b/.test(line)) continue;
    out = out.slice(0, from + 1) + out.slice(from + 1, end).replace(/[^\n]/g, " ") + out.slice(end);
  }
  return out;
}
const unquote = (a) =>
  a.length >= 2 && ((a[0] === '"' && a.endsWith('"')) || (a[0] === "'" && a.endsWith("'"))) ? a.slice(1, -1) : a;
// A folder or file named in a command, as a full path; null when it cannot be known without running the shell.
function resolvePath(p, base) {
  if (!p || /[$`*?]/.test(p)) return null;
  if (p === "~" || p.startsWith("~/")) return path.join(require("os").homedir(), p.slice(2));
  if (path.isAbsolute(p)) return path.resolve(p);
  return base ? path.resolve(base, p) : null;
}
// The folder a command is in at `index`: its line's folder, moved by each cd before it.
function folderAt(cmd, index, cwd) {
  let dir = cwd;
  for (const m of cmd.matchAll(CD)) {
    if (m.index >= index) break;
    dir = resolvePath(unquote(m[1]), dir) || dir;
  }
  return dir;
}
// A small file's text, only when it has not changed since `at` (ms); "" otherwise.
function readIfSince(f, at, max = 65536) {
  try {
    const st = fs.statSync(f);
    if (!st.isFile() || !(st.mtimeMs <= at)) return "";
    const fd = fs.openSync(f, "r");
    try {
      const buf = Buffer.alloc(Math.min(max, st.size));
      fs.readSync(fd, buf, 0, buf.length, 0);
      return buf.toString("utf8");
    } finally {
      fs.closeSync(fd);
    }
  } catch (e) {
    return "";
  }
}
// The branch checked out in the repository or worktree a folder is in, and when git last wrote that (its HEAD file):
// {name, since}; null for a folder that is not there (never its parent's), outside git, or not on a branch.
function branchAt(dir, cache) {
  if (cache.has(dir)) return cache.get(dir);
  let found = null;
  try {
    if (fs.statSync(dir).isDirectory())
      for (let d = dir, i = 0; i < 40; i++) {
        const g = path.join(d, ".git");
        let st = null;
        try {
          st = fs.statSync(g);
        } catch (e) {}
        if (st) {
          let gitDir = g;
          if (st.isFile()) {
            const m = /^gitdir:\s*(.+)$/m.exec(readIfSince(g, Infinity, 4096));
            gitDir = m ? path.resolve(d, m[1].trim()) : null;
          }
          if (gitDir) {
            const head = path.join(gitDir, "HEAD");
            const m = /^ref: refs\/heads\/(.+)$/m.exec(readIfSince(head, Infinity, 1024));
            if (m) found = { name: m[1].trim(), since: fs.statSync(head).mtimeMs };
          }
          break;
        }
        const up = path.dirname(d);
        if (up === d) break;
        d = up;
      }
  } catch (e) {
    found = null;
  }
  cache.set(dir, found);
  return found;
}

// pending: the tools called in the turn whose result is not read yet — what to read once it is there.
const newTies = () => ({ commits: new Set(), branch: new Set(), places: [], pending: new Map() });
// One call of a tool in the turn: the ticket numbers its own words give now; the files and folders it names wait for
// its result (when it finished).
const TOOL_ID = /^[A-Za-z0-9_-]{1,100}$/;
function tieTool(t, x, cwd) {
  if (typeof x.id !== "string" || !TOOL_ID.test(x.id)) return;
  const input = x.input && typeof x.input === "object" ? x.input : {};
  const wait = { write: false, files: [], dirs: [] };
  if (EDITS.has(x.name)) {
    const f = typeof input.file_path === "string" ? input.file_path : input.notebook_path;
    if (typeof f === "string" && path.isAbsolute(f)) wait.dirs.push(path.dirname(path.resolve(f)));
  } else if (SHELLS.has(x.name) && typeof input.command === "string") {
    const cmd = shellOf(input.command);
    for (const m of cmd.matchAll(CD)) {
      const dir = resolvePath(unquote(m[1]), folderAt(cmd, m.index, cwd));
      if (dir) wait.dirs.push(dir);
    }
    const calls = [...cmd.matchAll(GIT_CALL)];
    calls.forEach((c, i) => {
      const here = folderAt(cmd, c.index, cwd);
      let at = here;
      for (const m of c[1].matchAll(GIT_DIR)) at = resolvePath(unquote(m[1]), at) || at;
      if (at && at !== here) wait.dirs.push(at);
      if (!WRITES.has(c[3])) return;
      wait.write = true;
      // This call's own words: up to the next git call.
      const region = cmd.slice(c.index, i + 1 < calls.length ? calls[i + 1].index : cmd.length);
      for (const m of region.matchAll(MESSAGE_ARG)) keysIn(unquote(m[1]), t.commits);
      for (const m of region.matchAll(FILE_ARG)) {
        const f = unquote(m[1]);
        if (f === "-") {
          const h = HEREDOC.exec(region);
          if (h) keysIn(h[3], t.commits);
        } else {
          const file = resolvePath(f, at);
          if (file) wait.files.push(file);
        }
      }
      // The branch a merge takes in ("git merge --no-ff seam-392").
      if (c[3] === "merge")
        branchKeys(
          region.slice(c[0].length).split(/&&|\|\||[;|\n]/)[0].replace(MESSAGE_ARG, " ").replace(FILE_ARG, " "),
          t.commits,
        );
    });
  } else return;
  if (wait.write || wait.files.length || wait.dirs.length) t.pending.set(x.id, wait);
}
// A tool's result: what it named is read as it was when it finished.
function tieResult(t, id, line) {
  const wait = t.pending.get(id);
  t.pending.delete(id);
  const stamp = STAMP_FIELD.exec(line);
  const at = stamp ? Date.parse(stamp[1]) : NaN;
  if (Number.isFinite(at)) {
    for (const f of wait.files) keysIn(readIfSince(f, at), t.commits);
    for (const d of wait.dirs) t.places.push([d, at]);
  }
  if (!wait.write) return;
  let d;
  try {
    d = JSON.parse(line);
  } catch (e) {
    return;
  }
  const c = d && d.message && Array.isArray(d.message.content) ? d.message.content : [];
  for (const x of c) {
    if (!x || x.type !== "tool_result" || x.tool_use_id !== id) continue;
    const text =
      typeof x.content === "string"
        ? x.content
        : Array.isArray(x.content)
          ? x.content.map((y) => (y && typeof y.text === "string" ? y.text : "")).join("\n")
          : "";
    for (const m of text.matchAll(SUMMARY)) {
      branchKeys(m[1], t.commits);
      keysIn(m[2], t.commits);
    }
  }
}
// One log line's part in what the turn did.
function tieLine(t, line) {
  const b = GIT_BRANCH.exec(line);
  if (b) branchKeys(b[1], t.branch);
  if (t.pending.size > 0 && line.includes('"tool_result"'))
    for (const id of [...t.pending.keys()])
      if (line.includes(id) && new RegExp(`"tool_use_id"\\s*:\\s*"${id}"`).test(line)) tieResult(t, id, line);
  if (!line.includes('"tool_use"')) return;
  let d;
  try {
    d = JSON.parse(line);
  } catch (e) {
    return;
  }
  if (!d || d.type !== "assistant" || !d.message || !Array.isArray(d.message.content)) return;
  const cwd = typeof d.cwd === "string" && path.isAbsolute(d.cwd) ? d.cwd : null;
  for (const x of d.message.content) if (x && x.type === "tool_use") tieTool(t, x, cwd);
}
// What is sent: {commits, branch}, sorted, with the branch of each place it worked, as it was then.
function tiesOf(t) {
  const branch = new Set(t.branch);
  const cache = new Map();
  for (const [dir, at] of t.places) {
    const b = branchAt(dir, cache);
    if (b && b.since <= at) branchKeys(b.name, branch);
  }
  return { commits: [...t.commits].sort().slice(0, 20), branch: [...branch].sort().slice(0, 10) };
}
// The ticket numbers in the person's own message, as message.sh finds them (hint.js): at most five.
const PROMPT_TYPE = /"type"\s*:\s*"(user|attachment)"/;
// Words the person did not write also start a message: Claude Code's notice that a helper task ended, a helper agent's
// report, another chat's or a teammate's message (the log says so in origin; the words say so too, as hint.js reads
// them at the message). They ask nothing: "" — not null, which would leave the message's words unknown.
const NOT_THE_PERSON = /^\s*(<task-notification>|<agent-message[\s>]|<cross-session-message[\s>]|<teammate-message[\s>]|\[Cross-session delivery notice\]|Another Claude session sent a message)/;
const LOCAL_OUTPUT = /^\s*<local-command-(stdout|stderr|caveat)>/;
const fromSomeoneElse = (o) => !!o && typeof o === "object" && typeof o.kind === "string" && o.kind !== "human";
const textOf = (c) =>
  typeof c === "string"
    ? c
    : Array.isArray(c)
      ? c.map((y) => (y && y.type === "text" && typeof y.text === "string" ? y.text : "")).join("\n")
      : "";
// The person's words at a line that starts a message; "" for a message they did not write; null for any other line.
function promptOf(line) {
  if (!PROMPT_TYPE.test(line) || line.includes('"tool_result"')) return null;
  let d;
  try {
    d = JSON.parse(line);
  } catch (e) {
    return null;
  }
  if (!d || typeof d !== "object") return null;
  if (d.type === "attachment") {
    const a = d.attachment;
    if (!a || typeof a !== "object" || a.type !== "queued_command") return null;
    const text = textOf(a.prompt);
    const typed = !a.isMeta && (a.commandMode === undefined || a.commandMode === "prompt") && !fromSomeoneElse(a.origin);
    return typed && !NOT_THE_PERSON.test(text) ? text : "";
  }
  if (d.type !== "user" || d.isCompactSummary || !d.message || typeof d.message !== "object") return null;
  if (fromSomeoneElse(d.origin)) return "";
  if (d.isMeta) return null;
  const text = textOf(d.message.content);
  if (NOT_THE_PERSON.test(text)) return "";
  return text.startsWith("[Request interrupted") || LOCAL_OUTPUT.test(text) ? null : text;
}
const askedOf = (prompt) => {
  const keys = new Set();
  keysIn(prompt, keys);
  return [...keys].sort().slice(0, 5).join(",");
};

// SEAM-391 · A message's id, from Claude Code's line for message.sh's output at that message ("SeamTrail fields for
// this message: … "messageId":"…"") — the first time it shows, so the message's start; null for any other line.
const MESSAGE_ID = /"messageId"\s*:\s*"([A-Za-z0-9_-]{8,100})"/;
function startOf(line) {
  if (!line.includes("UserPromptSubmit") || !line.includes("messageId")) return null;
  let d;
  try {
    d = JSON.parse(line);
  } catch (e) {
    return null;
  }
  const a = d && d.type === "attachment" ? d.attachment : null;
  if (!a || a.type !== "hook_success" || a.hookEvent !== "UserPromptSubmit") return null;
  const text = [a.stdout, a.content].filter((v) => typeof v === "string").join("\n");
  const m = MESSAGE_ID.exec(text);
  const at = typeof d.timestamp === "string" ? Date.parse(d.timestamp) : NaN;
  return m && Number.isFinite(at) ? { id: m[1], at } : null;
}

async function eachLine(file, fn) {
  const readline = require("readline");
  const rl = readline.createInterface({ input: fs.createReadStream(file, { encoding: "utf8" }), crlfDelay: Infinity });
  for await (const line of rl) fn(line);
}

// SEAM-391 · Every message of one chat counted again from its log: [{messageId, usage, agentSec}], in the log's order.
// SEAM-392: with what each message's turn did — the ticket numbers in the person's message (the last one before its
// start: typed, or queued), its commits and its branch (askedTickets, commitTickets, branchTickets).
async function recount(log) {
  const list = [], byId = new Map(), seen = new Set();
  let cur = null, prompt = null;
  await eachLine(log, (line) => {
    const start = startOf(line);
    if (start && !byId.has(start.id)) {
      cur = { id: start.id, at: start.at, models: {}, helpers: new Set(), tail: [], asked: null, ties: newTies() };
      if (prompt !== null) cur.asked = askedOf(prompt);
      prompt = null;
      byId.set(start.id, cur);
      list.push(cur);
      return;
    }
    const said = promptOf(line);
    if (said !== null) prompt = said;
    if (!cur) return; // before SeamTrail's first message in this chat: never counted
    add(cur.models, seen, [], line);
    tieLine(cur.ties, line);
    // Only the last lines that may say Claude worked are kept, and read at the end (lastActive).
    if (ACTIVE.test(line)) {
      cur.tail.push(line);
      if (cur.tail.length > TAIL) cur.tail.shift();
    }
  });
  // A helper agent's reply — and what it did (SEAM-392) — goes to the message being worked on when it was written.
  const messageAt = (at) => {
    let k = list.length - 1;
    while (k >= 0 && list[k].at > at) k--;
    return k < 0 ? null : list[k];
  };
  for (const n of helperLogs(log)) {
    await eachLine(path.join(helperDir(log), n), (line) => {
      const stamp = STAMP_FIELD.exec(line);
      const m = stamp ? messageAt(Date.parse(stamp[1])) : null;
      if (!m) return;
      tieLine(m.ties, line);
      if (!line.includes('"usage"')) return;
      let d;
      try {
        d = JSON.parse(line);
      } catch (e) {
        return;
      }
      if (addReply(m.models, seen, [], d)) m.helpers.add(n);
    });
  }
  return list.map((m) => {
    const last = lastActive(m.tail);
    const ties = tiesOf(m.ties);
    return {
      messageId: m.id,
      usage: {
        models: m.models,
        calls: Object.values(m.models).reduce((a, b) => a + b.calls, 0),
        subagents: m.helpers.size,
      },
      agentSec: last !== null && last > m.at ? Math.round((last - m.at) / 1000) : 0,
      ...(m.asked !== null ? { askedTickets: m.asked } : {}),
      commitTickets: ties.commits,
      branchTickets: ties.branch,
    };
  });
}

// SEAM-391 · Where a chat's log is: beside this chat's, else in another folder of Claude Code's projects.
function logOf(log, chat) {
  const here = path.join(path.dirname(log), `${chat}.jsonl`);
  if (sizeOf(here) >= 0) return here;
  const root = path.dirname(path.dirname(log));
  try {
    for (const d of fs.readdirSync(root)) {
      const f = path.join(root, d, `${chat}.jsonl`);
      if (sizeOf(f) >= 0) return f;
    }
  } catch (e) {}
  return null;
}

async function fill(log, gapsFile) {
  let gaps;
  try {
    gaps = JSON.parse(fs.readFileSync(gapsFile, "utf8"));
  } catch (e) {
    return;
  }
  const chats = gaps && Array.isArray(gaps.chats) ? gaps.chats : [];
  for (const c of chats.slice(0, 50)) {
    const chat = c && typeof c.chat === "string" ? c.chat : "";
    if (!CHAT.test(chat)) continue;
    const file = logOf(log, chat);
    if (!file) continue;
    try {
      // Still being written (a chat working now): its own ends count it; filled another time.
      if (Date.now() - fs.statSync(file).mtimeMs < BUSY_MS) continue;
    } catch (e) {
      continue;
    }
    const turns = await recount(file);
    if (turns.length > 0) process.stdout.write(JSON.stringify({ chat, turns }) + "\n");
  }
}

async function main() {
  const [mode, dir, chat, log, fifth, stoppedArg] = process.argv.slice(2);
  if (mode === "fill") {
    // fill <dir> <log> <gaps file>: here the third word is the log, the fourth the gaps.
    if (dir && path.isAbsolute(chat || "") && /\.jsonl$/.test(chat) && log) await fill(chat, log);
    return;
  }
  const ok = dir && CHAT.test(chat || "") && path.isAbsolute(log || "") && /\.jsonl$/.test(log);
  if (mode === "init") {
    if (!ok) return;
    fs.mkdirSync(dir, { recursive: true });
    const file = path.join(dir, `usage-${chat}.json`);
    const s = load(file);
    if (!s || s.log !== log) save(file, fresh(log));
    else if (/^[A-Za-z0-9_-]{8,100}$/.test(fifth || ""))
      save(path.join(dir, `usage-${chat}.next`), { messageId: fifth, log, size: Math.max(0, sizeOf(log)) });
    return;
  }
  if (mode === "close") {
    if (!ok || !fifth || !CHAT.test(stoppedArg || "")) return;
    let t;
    try {
      t = JSON.parse(fs.readFileSync(fifth, "utf8"));
    } catch (e) {
      return;
    }
    const id = t && typeof t.messageId === "string" ? t.messageId : "";
    if (!CHAT.test(id) || id === stoppedArg) return;
    const usage = await count(dir, chat, log, id, stoppedArg);
    // Where it began in the log is not known (no mark): nothing is said, and it waits for the fill.
    if (!usage) return;
    const now = Date.now();
    const began = Number.isFinite(t.startedAt) && t.startedAt > 0 ? t.startedAt * 1000 : null;
    // Nothing written for it: it ended where it began.
    const ended = usage.lastAt !== null ? Math.min(now, usage.lastAt) : began !== null ? Math.min(now, began) : now;
    const body = { chat, messageId: id };
    // What was asked (message.sh's cut, the same turn.sh sends) and its tickets, so the message keeps its row.
    if (typeof t.hint === "string" && t.hint) body.asked = t.hint;
    if (typeof t.tickets === "string" && t.tickets) body.tickets = t.tickets;
    if (began !== null) body.agentSec = Math.max(0, Math.round((ended - began) / 1000));
    body.endedAgoSec = Math.max(0, Math.round((now - ended) / 1000));
    body.usage = { models: usage.models, calls: usage.calls, subagents: usage.subagents };
    const billing = billingHere();
    if (billing) body.billing = billing;
    // SEAM-392: what tied the turn to a task — the ticket numbers in the message (message.sh's), its commits, its branch.
    body.askedTickets = t.fromPerson === false ? "" : typeof t.tickets === "string" ? t.tickets : "";
    body.commitTickets = usage.ties.commits;
    body.branchTickets = usage.ties.branch;
    process.stdout.write(JSON.stringify(body));
    return;
  }
  const bodyFile = fifth;
  if (mode !== "count" || !bodyFile) return;
  const body = JSON.parse(fs.readFileSync(bodyFile, "utf8"));
  const usage = ok ? await count(dir, chat, log, typeof body.messageId === "string" ? body.messageId : "") : null;
  if (usage) {
    body.usage = { models: usage.models, calls: usage.calls, subagents: usage.subagents };
    const stopped = Number(stoppedArg);
    if (Number.isFinite(stopped) && stopped > 0) body.endedAgoSec = Math.max(0, Math.round(Date.now() / 1000 - stopped));
    // SEAM-390: on a plan, the tokens' cost at API prices is not what was paid.
    const billing = billingHere();
    if (billing) body.billing = billing;
    // SEAM-392: what tied the turn to a task (turn.sh sent the message's own ticket numbers: askedTickets).
    body.commitTickets = usage.ties.commits;
    body.branchTickets = usage.ties.branch;
  }
  process.stdout.write(JSON.stringify(body));
}
main().catch(() => {});
