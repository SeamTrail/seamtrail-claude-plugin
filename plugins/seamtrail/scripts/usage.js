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
//
// Tokens are grouped by model, and apart where they are priced apart: "+fast" (fast mode), "+us" (the US-only region)
// and "+long" (a prompt over 100,000 tokens). Where this chat's count stands is kept in usage-<chat>.json in the
// plugin's data folder. A helper agent still working in the background when the next message begins is counted with
// whichever message counts it first. Same rules as usage.py, which runs where node does not.
"use strict";
const fs = require("fs");
const path = require("path");

const SETTLE_MS = 1000, MAX_WAIT_MS = 8000, POLL_MS = 250, LONG = 100000, RECENT = 200, LOCK_MS = 10000;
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
async function locked(lock, fn) {
  const end = Date.now() + LOCK_MS;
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

async function count(dir, chat, log, messageId) {
  const file = path.join(dir, `usage-${chat}.json`);
  return locked(file + ".lock", async () => {
    const s = load(file);
    // No start seen for this log (the plugin updated mid-chat, or its state was lost): counting starts from here.
    if (!s || s.log !== log) {
      save(file, fresh(log));
      return null;
    }
    await settle(log);
    // The next message began while this one was being counted: its replies wait for its own count.
    const nextFile = path.join(dir, `usage-${chat}.next`);
    const next = nextOf(nextFile);
    const upTo = next && next.log === log && next.messageId !== messageId && next.size > s.pos ? next.size : undefined;
    if (next && next.messageId === messageId) {
      try {
        fs.unlinkSync(nextFile);
      } catch (e) {}
    }
    const models = {}, seen = new Set(Array.isArray(s.recent) ? s.recent : []), counted = [];
    const main = linesFrom(log, s.pos, upTo);
    for (const line of main.lines) add(models, seen, counted, line);
    const helpers = Object.assign({}, s.helpers);
    let busy = 0;
    for (const n of helperLogs(log)) {
      const r = linesFrom(path.join(helperDir(log), n), Number.isInteger(helpers[n]) ? helpers[n] : 0);
      let any = false;
      for (const line of r.lines) if (add(models, seen, counted, line)) any = true;
      if (any) busy++;
      helpers[n] = r.end;
    }
    save(file, { log, pos: main.end, helpers, recent: [...seen].slice(-RECENT) });
    const calls = Object.values(models).reduce((a, b) => a + b.calls, 0);
    return { models, calls, subagents: busy };
  });
}

async function main() {
  const [mode, dir, chat, log, fifth, stoppedArg] = process.argv.slice(2);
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
  const bodyFile = fifth;
  if (mode !== "count" || !bodyFile) return;
  const body = JSON.parse(fs.readFileSync(bodyFile, "utf8"));
  const usage = ok ? await count(dir, chat, log, typeof body.messageId === "string" ? body.messageId : "") : null;
  if (usage) {
    body.usage = usage;
    const stopped = Number(stoppedArg);
    if (Number.isFinite(stopped) && stopped > 0) body.endedAgoSec = Math.max(0, Math.round(Date.now() / 1000 - stopped));
    // SEAM-390: on a plan, the tokens' cost at API prices is not what was paid.
    try {
      const billing = require(path.join(__dirname, "plan.js")).billing(process.env);
      if (billing) body.billing = billing;
    } catch (e) {}
  }
  process.stdout.write(JSON.stringify(body));
}
main().catch(() => {});
