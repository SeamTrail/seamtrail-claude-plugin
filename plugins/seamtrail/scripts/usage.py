# SeamTrail · the tokens of a message (SEAM-365), for computers without node: the same rules as usage.js, which says
# what it does. Reads only the NUMBERS of Claude's replies in Claude Code's own log of this chat and its helper agents'
# logs — never a word — counts each reply once by its request id, and keeps where the count stands in usage-<chat>.json.
#
#   init  <dir> <chat> <log> <message id>           at each message (message.sh): counting starts from the log's end;
#                                                   for a chat already counted, where this message begins (.next)
#   count <dir> <chat> <log> <body file> <stopped>  at the turn's end (turn.sh, in the background): prints the body
#                                                   with {usage, endedAgoSec} added, and with the tokens how Claude
#                                                   Code is paid for (billing, plan.py; SEAM-390)
#   close <dir> <chat> <log> <turn file> <next id>  SEAM-391 · at a message whose earlier one never got its end
#                                                   (message.sh): that one's end, counted up to where this one began
#   fill  <dir> <log> <gaps file>                   SEAM-391 · now and then (start.sh, in the background): every
#                                                   message of each chat SeamTrail lists counted again from its log,
#                                                   one line per chat
#
# SEAM-392 · with the numbers, what tied each message's turn to a task (ticket numbers only): count and close add
# {commitTickets, branchTickets} (close askedTickets too), fill adds {askedTickets, commitTickets, branchTickets}.
import calendar
import json
import math
import os
import re
import sys
import time

SETTLE, MAX_WAIT, POLL, LONG, RECENT, LOCK_WAIT = 1.0, 8.0, 0.25, 100000, 200, 10.0
CLOSE_LOCK_WAIT, BUSY, TAIL = 2.0, 15 * 60, 50
CHAT = re.compile(r"[A-Za-z0-9_-]{8,100}")
MODEL = re.compile(r"[a-z0-9][a-z0-9._-]{1,80}")
HELPER = re.compile(r"agent-[A-Za-z0-9_-]+\.jsonl")


def size_of(f):
    try:
        return os.stat(f).st_size
    except OSError:
        return -1


def helper_dir(log):
    return re.sub(r"\.jsonl$", "", log) + os.sep + "subagents"


def helper_logs(log):
    try:
        return sorted(n for n in os.listdir(helper_dir(log)) if HELPER.fullmatch(n))
    except OSError:
        return []


def fresh(log):
    helpers = {}
    for n in helper_logs(log):
        helpers[n] = max(0, size_of(os.path.join(helper_dir(log), n)))
    return {"log": log, "pos": max(0, size_of(log)), "helpers": helpers, "recent": []}


def load(file):
    try:
        with open(file, encoding="utf-8") as f:
            s = json.load(f)
    except (OSError, ValueError):
        return None
    ok = isinstance(s, dict) and isinstance(s.get("log"), str)
    return s if ok and isinstance(s.get("pos"), int) and not isinstance(s.get("pos"), bool) else None


def save(file, s):
    tmp = "%s.%d.tmp" % (file, os.getpid())
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(s, f, separators=(",", ":"), ensure_ascii=False)
    os.replace(tmp, file)


def lines_from(f, start, up_to=None):
    size = size_of(f) if up_to is None else min(up_to, size_of(f))
    if size < 0:
        return [], start
    if size <= start:
        return [], min(size, start)
    with open(f, "rb") as h:
        h.seek(start)
        buf = h.read(size - start)
    last = buf.rfind(b"\n")
    if last < 0:
        return [], start
    return buf[:last].decode("utf-8", "replace").split("\n"), start + last + 1


def whole(v):
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or v <= 0:
        return 0
    return int(math.floor(v))


def add(models, seen, counted, line):
    if '"usage"' not in line:
        return False
    try:
        d = json.loads(line)
    except ValueError:
        return False
    return add_reply(models, seen, counted, d)


def add_reply(models, seen, counted, d):
    m = d.get("message") if isinstance(d, dict) and d.get("type") == "assistant" else None
    u = m.get("usage") if isinstance(m, dict) else None
    if not isinstance(u, dict):
        return False
    model = m.get("model") if isinstance(m.get("model"), str) else ""
    if not MODEL.fullmatch(model):
        return False
    rid, mid = d.get("requestId"), m.get("id")
    key = rid if isinstance(rid, str) and rid else (mid if isinstance(mid, str) else "")
    if not key or key in seen:
        return False
    seen.add(key)
    counted.append(key)
    write = whole(u.get("cache_creation_input_tokens"))
    cc = u.get("cache_creation") if isinstance(u.get("cache_creation"), dict) else {}
    write1h = min(write, whole(cc.get("ephemeral_1h_input_tokens")))
    prompt = whole(u.get("input_tokens")) + whole(u.get("cache_read_input_tokens")) + write
    name = (model + ("+fast" if u.get("speed") == "fast" else "") + ("+us" if u.get("inference_geo") == "us" else "")
            + ("+long" if prompt > LONG else ""))
    b = models.get(name)
    if b is None:
        b = models[name] = {"in": 0, "out": 0, "cacheRead": 0, "cacheWrite": 0, "cacheWrite1h": 0, "calls": 0,
                            "webSearches": 0}
    b["in"] += whole(u.get("input_tokens"))
    b["out"] += whole(u.get("output_tokens"))
    b["cacheRead"] += whole(u.get("cache_read_input_tokens"))
    b["cacheWrite"] += write
    b["cacheWrite1h"] += write1h
    b["calls"] += 1
    stu = u.get("server_tool_use") if isinstance(u.get("server_tool_use"), dict) else {}
    b["webSearches"] += whole(stu.get("web_search_requests"))
    return True


STAMP = re.compile(r"(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(\.\d+)?(Z|[+-]\d\d:?\d\d)?")


def stamp(value):
    # A log line's time, in milliseconds (Date.parse in usage.js); None when it is not one.
    m = STAMP.fullmatch(value) if isinstance(value, str) else None
    if not m:
        return None
    y, mo, d, h, mi, se, frac, zone = m.groups()
    try:
        t = calendar.timegm((int(y), int(mo), int(d), int(h), int(mi), int(se), 0, 0, 0))
    except (ValueError, OverflowError):
        return None
    ms = t * 1000 + (int(round(float(frac) * 1000)) if frac else 0)
    if zone and zone != "Z":
        sign = 1 if zone[0] == "+" else -1
        z = zone[1:].replace(":", "")
        ms -= sign * (int(z[:2]) * 60 + int(z[2:])) * 60000
    return ms


# SEAM-391 · the last thing Claude Code wrote while working on a message (usage.js says which lines).
ACTIVE = re.compile(r'"type"\s*:\s*"(assistant|user|system)"')


def active_at(line):
    if not ACTIVE.search(line):
        return None
    try:
        d = json.loads(line)
    except ValueError:
        return None
    if not isinstance(d, dict):
        return None
    at = stamp(d.get("timestamp"))
    if at is None:
        return None
    if d.get("type") == "assistant":
        return at
    if d.get("type") == "system":
        return at if d.get("subtype") == "api_error" else None
    m = d.get("message") if d.get("type") == "user" else None
    c = m.get("content") if isinstance(m, dict) else None
    if isinstance(c, str):
        return at if c.startswith("[Request interrupted") else None
    if not isinstance(c, list):
        return None
    for b in c:
        if isinstance(b, dict) and b.get("type") == "tool_result":
            return at
        if isinstance(b, dict) and b.get("type") == "text" and isinstance(b.get("text"), str) \
                and b["text"].startswith("[Request interrupted"):
            return at
    return None


def last_active(lines):
    for line in reversed(lines):
        at = active_at(line)
        if at is not None:
            return at
    return None


def settle(log):
    def mark():
        return ",".join([str(size_of(log))] + ["%s:%d" % (n, size_of(os.path.join(helper_dir(log), n)))
                                               for n in helper_logs(log)])
    end = time.time() + MAX_WAIT
    last, still = mark(), time.time()
    while time.time() < end:
        time.sleep(POLL)
        now = mark()
        if now != last:
            last, still = now, time.time()
        elif time.time() - still >= SETTLE:
            return


def next_of(file):
    try:
        with open(file, encoding="utf-8") as f:
            n = json.load(f)
    except (OSError, ValueError):
        return None
    ok = isinstance(n, dict) and isinstance(n.get("messageId"), str) and isinstance(n.get("log"), str)
    return n if ok and isinstance(n.get("size"), int) and not isinstance(n.get("size"), bool) else None


def count(directory, chat, log, message_id, closing=None):
    file = os.path.join(directory, "usage-%s.json" % chat)
    lock = file + ".lock"
    end = time.time() + (CLOSE_LOCK_WAIT if closing else LOCK_WAIT)
    while True:
        try:
            os.mkdir(lock)
            break
        except OSError:
            try:
                if time.time() - os.stat(lock).st_mtime > 30:
                    os.rmdir(lock)
            except OSError:
                pass
            if time.time() > end:
                return None
            time.sleep(0.1)
    try:
        s = load(file)
        if not s or s.get("log") != log:
            if not closing:
                save(file, fresh(log))
            return None
        # The next message began while this one was being counted: its replies wait for its own count. Read once the
        # log has settled, since a message queued meanwhile marks its start then. SEAM-391: counted at the next
        # message's start (closing), up to where it began — already written, so no wait.
        if not closing:
            settle(log)
        next_file = os.path.join(directory, "usage-%s.next" % chat)
        nxt = next_of(next_file)
        up_to = None
        if closing:
            if not nxt or nxt["messageId"] != closing or nxt["log"] != log or nxt["size"] < s["pos"]:
                return None
            up_to = nxt["size"]
        elif nxt and nxt["log"] == log and nxt["messageId"] != message_id and nxt["size"] > s["pos"]:
            up_to = nxt["size"]
        if nxt and nxt["messageId"] == message_id:
            try:
                os.remove(next_file)
            except OSError:
                pass
        models, counted = {}, []
        seen = set(s.get("recent") if isinstance(s.get("recent"), list) else [])
        order = list(s.get("recent") if isinstance(s.get("recent"), list) else [])
        ties = new_ties()  # SEAM-392: what the turn did, read now — while it is as the turn left it
        main_lines, main_end = lines_from(log, s["pos"], up_to)
        for line in main_lines:
            add(models, seen, counted, line)
            tie_line(ties, line)
        helpers = dict(s.get("helpers") or {})
        busy = 0
        for n in helper_logs(log):
            at = helpers.get(n)
            at = at if isinstance(at, int) and not isinstance(at, bool) else 0
            lines, done = lines_from(os.path.join(helper_dir(log), n), at)
            seen_any = False
            for line in lines:
                if add(models, seen, counted, line):
                    seen_any = True
                tie_line(ties, line)
            if seen_any:
                busy += 1
            helpers[n] = done
        save(file, {"log": log, "pos": main_end, "helpers": helpers, "recent": (order + counted)[-RECENT:]})
        calls = sum(b["calls"] for b in models.values())
        return {"models": models, "calls": calls, "subagents": busy,
                "lastAt": last_active(main_lines) if closing else None, "ties": ties_of(ties)}
    finally:
        try:
            os.rmdir(lock)
        except OSError:
            pass


def billing_here():
    # plan.py beside this file: turn.sh runs python with -I, so this folder is not on the import path.
    try:
        import importlib.util
        spec = importlib.util.spec_from_file_location(
            "seamtrail_plan", os.path.join(os.path.dirname(os.path.abspath(__file__)), "plan.py"))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.billing()
    except Exception:
        return None


# SEAM-392 · what a message's turn did: the same rules as usage.js, which says what they are — a file is read only when
# it has not changed since the step that used it finished.
KEY = re.compile(r"(^|[^A-Z0-9])([A-Z][A-Z0-9]{1,9}-[0-9]{1,7})")
ANY_KEY = re.compile(r"(^|[^A-Za-z0-9])([A-Za-z][A-Za-z0-9]{1,9}-[0-9]{1,7})(?![0-9])")
GIT_BRANCH = re.compile(r'"gitBranch"\s*:\s*"([^"\\]{1,250})"')
ARG = r"(\"(?:[^\"\\]|\\[\s\S])*\"|'[^']*'|[^\s;&|)]+)"
GIT_CALL = re.compile(r"\bgit((?:\s+-[cC]\s+" + ARG + r"|\s+--?[A-Za-z][\w.-]*(?:=\S+)?)*)\s+([a-z][\w-]*)")
GIT_DIR = re.compile(r"(?:^|\s)-C\s+" + ARG)
MESSAGE_ARG = re.compile(r"(?:^|\s)(?:-[A-Za-z]*m|--message)(?:=|\s+|(?=[\"']))" + ARG)
FILE_ARG = re.compile(r"(?:^|\s)(?:-[A-Za-z]*F|--file)(?:=|\s+|(?=[\"']))" + ARG)
HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_]\w*)\1[^\n]*\n([\s\S]*?)\n[ \t]*\2[ \t]*(?:\n|$)")
CD = re.compile(r"(?:^|[;&|(\n{])\s*cd\s+" + ARG)
SUMMARY = re.compile(r"^\[(\S+)(?: \(root-commit\))? [0-9a-f]{7,40}\] (.*)$", re.M)
STAMP_FIELD = re.compile(r'"timestamp"\s*:\s*"([^"]{10,40})"')
TOOL_ID = re.compile(r"[A-Za-z0-9_-]{1,100}")
WRITES = {"commit", "merge", "cherry-pick", "revert"}
EDITS = {"Edit", "Write", "MultiEdit", "NotebookEdit"}
SHELLS = {"Bash", "PowerShell"}
SEPARATOR = re.compile(r"&&|\|\||[;|\n]")


def keys_in(text, into):
    for m in KEY.finditer(str(text)):
        into.add(m.group(2))


def branch_keys(name, into):
    for m in ANY_KEY.finditer(str(name)):
        into.add(m.group(2).upper())


HEREDOC_MARK = re.compile(r"<<(-?)\s*(['\"]?)([A-Za-z_]\w*)\2")
GIT_WRITE_LINE = re.compile(r"\bgit\b[^\n]*\s(commit|merge|cherry-pick|revert)\b")


def shell_of(cmd):
    # The command as the shell runs it: here-documents given to anything but git blanked out (usage.js says why).
    out, blank = cmd, []
    for m in HEREDOC_MARK.finditer(cmd):
        if any(a <= m.start() < b for a, b in blank):
            continue
        start = cmd.find("\n", m.start())
        if start < 0:
            continue
        end, i = len(cmd), start + 1
        while i < len(cmd):
            nl = cmd.find("\n", i)
            stop = len(cmd) if nl < 0 else nl
            ln = cmd[i:stop]
            if (ln.lstrip("\t") if m.group(1) else ln) == m.group(3):
                end = i
                break
            if nl < 0:
                break
            i = nl + 1
        blank.append((start + 1, end))
        if GIT_WRITE_LINE.search(cmd[cmd.rfind("\n", 0, m.start()) + 1:m.start()]):
            continue
        out = out[:start + 1] + re.sub(r"[^\n]", " ", out[start + 1:end]) + out[end:]
    return out


def unquote(a):
    if len(a) >= 2 and ((a[0] == '"' and a.endswith('"')) or (a[0] == "'" and a.endswith("'"))):
        return a[1:-1]
    return a


def resolve_path(p, base):
    if not p or re.search(r"[$`*?]", p):
        return None
    if p == "~" or p.startswith("~/"):
        return os.path.join(os.path.expanduser("~"), p[2:])
    if os.path.isabs(p):
        return os.path.normpath(p)
    return os.path.normpath(os.path.join(base, p)) if base else None


def folder_at(cmd, index, cwd):
    d = cwd
    for m in CD.finditer(cmd):
        if m.start() >= index:
            break
        d = resolve_path(unquote(m.group(1)), d) or d
    return d


def read_if_since(f, at, most=65536):
    # A small file's text, only when it has not changed since `at` (ms); "" otherwise.
    try:
        st = os.stat(f)
        if not os.path.isfile(f) or not st.st_mtime * 1000 <= at:
            return ""
        with open(f, "rb") as h:
            return h.read(most).decode("utf-8", "replace")
    except OSError:
        return ""


def branch_at(directory, cache):
    # {name, since} of the branch checked out where a folder is (its HEAD file); None when not there, outside git or
    # not on a branch — never its parent's for a folder that is gone.
    if directory in cache:
        return cache[directory]
    found = None
    if os.path.isdir(directory):
        d = directory
        for _ in range(40):
            g = os.path.join(d, ".git")
            if os.path.exists(g):
                git_dir = g
                if os.path.isfile(g):
                    m = re.search(r"^gitdir:\s*(.+)$", read_if_since(g, math.inf, 4096), re.M)
                    git_dir = os.path.normpath(os.path.join(d, m.group(1).strip())) if m else None
                if git_dir:
                    head = os.path.join(git_dir, "HEAD")
                    m = re.search(r"^ref: refs/heads/(.+)$", read_if_since(head, math.inf, 1024), re.M)
                    if m:
                        try:
                            found = {"name": m.group(1).strip(), "since": os.stat(head).st_mtime * 1000}
                        except OSError:
                            found = None
                break
            up = os.path.dirname(d)
            if up == d:
                break
            d = up
    cache[directory] = found
    return found


def new_ties():
    return {"commits": set(), "branch": set(), "places": [], "pending": {}}


def tie_tool(t, x, cwd):
    tid = x.get("id")
    if not isinstance(tid, str) or not TOOL_ID.fullmatch(tid):
        return
    inp = x.get("input") if isinstance(x.get("input"), dict) else {}
    wait = {"write": False, "files": [], "dirs": []}
    if x.get("name") in EDITS:
        f = inp.get("file_path") if isinstance(inp.get("file_path"), str) else inp.get("notebook_path")
        if isinstance(f, str) and os.path.isabs(f):
            wait["dirs"].append(os.path.dirname(os.path.normpath(f)))
    elif x.get("name") in SHELLS and isinstance(inp.get("command"), str):
        cmd = shell_of(inp["command"])
        for m in CD.finditer(cmd):
            d = resolve_path(unquote(m.group(1)), folder_at(cmd, m.start(), cwd))
            if d:
                wait["dirs"].append(d)
        calls = list(GIT_CALL.finditer(cmd))
        for i, c in enumerate(calls):
            here = folder_at(cmd, c.start(), cwd)
            at = here
            for m in GIT_DIR.finditer(c.group(1)):
                at = resolve_path(unquote(m.group(1)), at) or at
            if at and at != here:
                wait["dirs"].append(at)
            if c.group(3) not in WRITES:
                continue
            wait["write"] = True
            region = cmd[c.start():calls[i + 1].start() if i + 1 < len(calls) else len(cmd)]
            for m in MESSAGE_ARG.finditer(region):
                keys_in(unquote(m.group(1)), t["commits"])
            for m in FILE_ARG.finditer(region):
                f = unquote(m.group(1))
                if f == "-":
                    h = HEREDOC.search(region)
                    if h:
                        keys_in(h.group(3), t["commits"])
                else:
                    file = resolve_path(f, at)
                    if file:
                        wait["files"].append(file)
            if c.group(3) == "merge":
                args = SEPARATOR.split(region[len(c.group(0)):])[0]
                branch_keys(FILE_ARG.sub(" ", MESSAGE_ARG.sub(" ", args)), t["commits"])
    else:
        return
    if wait["write"] or wait["files"] or wait["dirs"]:
        t["pending"][tid] = wait


def tie_result(t, tid, line):
    wait = t["pending"].pop(tid)
    f = STAMP_FIELD.search(line)
    at = stamp(f.group(1)) if f else None
    if at is not None:
        for file in wait["files"]:
            keys_in(read_if_since(file, at), t["commits"])
        for d in wait["dirs"]:
            t["places"].append((d, at))
    if not wait["write"]:
        return
    try:
        d = json.loads(line)
    except ValueError:
        return
    m = d.get("message") if isinstance(d, dict) and isinstance(d.get("message"), dict) else {}
    for x in m.get("content") if isinstance(m.get("content"), list) else []:
        if not isinstance(x, dict) or x.get("type") != "tool_result" or x.get("tool_use_id") != tid:
            continue
        content = x.get("content")
        if isinstance(content, str):
            text = content
        elif isinstance(content, list):
            text = "\n".join(y.get("text") if isinstance(y, dict) and isinstance(y.get("text"), str) else ""
                             for y in content)
        else:
            text = ""
        for s in SUMMARY.finditer(text):
            branch_keys(s.group(1), t["commits"])
            keys_in(s.group(2), t["commits"])


def tie_line(t, line):
    b = GIT_BRANCH.search(line)
    if b:
        branch_keys(b.group(1), t["branch"])
    if t["pending"] and '"tool_result"' in line:
        for tid in list(t["pending"]):
            if tid in line and re.search(r'"tool_use_id"\s*:\s*"' + tid + '"', line):
                tie_result(t, tid, line)
    if '"tool_use"' not in line:
        return
    try:
        d = json.loads(line)
    except ValueError:
        return
    if not isinstance(d, dict) or d.get("type") != "assistant" or not isinstance(d.get("message"), dict):
        return
    c = d["message"].get("content")
    cwd = d.get("cwd") if isinstance(d.get("cwd"), str) and os.path.isabs(d.get("cwd")) else None
    for x in c if isinstance(c, list) else []:
        if isinstance(x, dict) and x.get("type") == "tool_use":
            tie_tool(t, x, cwd)


def ties_of(t):
    branch = set(t["branch"])
    cache = {}
    for d, at in t["places"]:
        b = branch_at(d, cache)
        if b and b["since"] <= at:
            branch_keys(b["name"], branch)
    return {"commits": sorted(t["commits"])[:20], "branch": sorted(branch)[:10]}


PROMPT_TYPE = re.compile(r'"type"\s*:\s*"(user|attachment)"')


# Words the person did not write also start a message: Claude Code's notice that a helper task ended, a helper agent's
# report, another chat's or a teammate's message (the log says so in origin; the words say so too, as hint.py reads
# them at the message). They ask nothing: "" — not None, which would leave the message's words unknown.
NOT_THE_PERSON = re.compile(r"^\s*(<task-notification>|<agent-message[\s>]|<cross-session-message[\s>]|<teammate-message[\s>]|\[Cross-session delivery notice\]|Another Claude session sent a message)")
LOCAL_OUTPUT = re.compile(r"^\s*<local-command-(stdout|stderr|caveat)>")


def from_someone_else(o):
    return isinstance(o, dict) and isinstance(o.get("kind"), str) and o["kind"] != "human"


def text_of(c):
    if isinstance(c, str):
        return c
    if isinstance(c, list):
        return "\n".join(y["text"] if isinstance(y, dict) and y.get("type") == "text"
                         and isinstance(y.get("text"), str) else "" for y in c)
    return ""


# The person's words at a line that starts a message; "" for a message they did not write; None for any other line.
def prompt_of(line):
    if not PROMPT_TYPE.search(line) or '"tool_result"' in line:
        return None
    try:
        d = json.loads(line)
    except ValueError:
        return None
    if not isinstance(d, dict):
        return None
    if d.get("type") == "attachment":
        a = d.get("attachment")
        if not isinstance(a, dict) or a.get("type") != "queued_command":
            return None
        text = text_of(a.get("prompt"))
        typed = not a.get("isMeta") and a.get("commandMode", "prompt") == "prompt" and not from_someone_else(a.get("origin"))
        return text if typed and not NOT_THE_PERSON.search(text) else ""
    if d.get("type") != "user" or d.get("isCompactSummary") or not isinstance(d.get("message"), dict):
        return None
    if from_someone_else(d.get("origin")):
        return ""
    if d.get("isMeta"):
        return None
    text = text_of(d["message"].get("content"))
    if NOT_THE_PERSON.search(text):
        return ""
    return None if text.startswith("[Request interrupted") or LOCAL_OUTPUT.search(text) else text


def asked_of(prompt):
    keys = set()
    keys_in(prompt, keys)
    return ",".join(sorted(keys)[:5])


MESSAGE_ID = re.compile(r'"messageId"\s*:\s*"([A-Za-z0-9_-]{8,100})"')


def start_of(line):
    # SEAM-391 · a message's id and start, from Claude Code's line for message.sh's output (usage.js says more).
    if "UserPromptSubmit" not in line or "messageId" not in line:
        return None
    try:
        d = json.loads(line)
    except ValueError:
        return None
    a = d.get("attachment") if isinstance(d, dict) and d.get("type") == "attachment" else None
    if not isinstance(a, dict) or a.get("type") != "hook_success" or a.get("hookEvent") != "UserPromptSubmit":
        return None
    text = "\n".join(v for v in (a.get("stdout"), a.get("content")) if isinstance(v, str))
    m = MESSAGE_ID.search(text)
    at = stamp(d.get("timestamp"))
    return (m.group(1), at) if m and at is not None else None


def each_line(file):
    with open(file, encoding="utf-8", errors="replace") as f:
        for line in f:
            yield line.rstrip("\n")


def recount(log):
    # SEAM-391 · every message of one chat counted again from its log, in the log's order; SEAM-392: with what each
    # message's turn did.
    items, by_id, seen, cur, prompt = [], {}, set(), None, None
    for line in each_line(log):
        start = start_of(line)
        if start and start[0] not in by_id:
            cur = {"id": start[0], "at": start[1], "models": {}, "helpers": set(), "tail": [],
                   "asked": asked_of(prompt) if prompt is not None else None, "ties": new_ties()}
            prompt = None
            by_id[start[0]] = cur
            items.append(cur)
            continue
        said = prompt_of(line)
        if said is not None:
            prompt = said
        if cur is None:
            continue
        add(cur["models"], seen, [], line)
        tie_line(cur["ties"], line)
        if ACTIVE.search(line):
            cur["tail"].append(line)
            if len(cur["tail"]) > TAIL:
                cur["tail"].pop(0)
    def message_at(at):
        k = len(items) - 1
        while k >= 0 and items[k]["at"] > at:
            k -= 1
        return items[k] if k >= 0 else None
    for n in helper_logs(log):
        for line in each_line(os.path.join(helper_dir(log), n)):
            f = STAMP_FIELD.search(line)
            at = stamp(f.group(1)) if f else None
            m = message_at(at) if at is not None else None
            if m is None:
                continue
            tie_line(m["ties"], line)
            if '"usage"' not in line:
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if add_reply(m["models"], seen, [], d):
                m["helpers"].add(n)
    out = []
    for m in items:
        last = last_active(m["tail"])
        ties = ties_of(m["ties"])
        one = {
            "messageId": m["id"],
            "usage": {"models": m["models"], "calls": sum(b["calls"] for b in m["models"].values()),
                      "subagents": len(m["helpers"])},
            "agentSec": int((last - m["at"]) / 1000 + 0.5) if last is not None and last > m["at"] else 0,
        }
        if m["asked"] is not None:
            one["askedTickets"] = m["asked"]
        one["commitTickets"] = ties["commits"]
        one["branchTickets"] = ties["branch"]
        out.append(one)
    return out


def log_of(log, chat):
    here = os.path.join(os.path.dirname(log), "%s.jsonl" % chat)
    if size_of(here) >= 0:
        return here
    root = os.path.dirname(os.path.dirname(log))
    try:
        for d in sorted(os.listdir(root)):
            f = os.path.join(root, d, "%s.jsonl" % chat)
            if size_of(f) >= 0:
                return f
    except OSError:
        pass
    return None


def fill(log, gaps_file):
    try:
        with open(gaps_file, encoding="utf-8") as f:
            gaps = json.load(f)
    except (OSError, ValueError):
        return
    chats = gaps.get("chats") if isinstance(gaps, dict) and isinstance(gaps.get("chats"), list) else []
    for c in chats[:50]:
        chat = c.get("chat") if isinstance(c, dict) and isinstance(c.get("chat"), str) else ""
        if not CHAT.fullmatch(chat):
            continue
        file = log_of(log, chat)
        if not file:
            continue
        try:
            if time.time() - os.stat(file).st_mtime < BUSY:
                continue
        except OSError:
            continue
        turns = recount(file)
        if turns:
            sys.stdout.write(json.dumps({"chat": chat, "turns": turns}, separators=(",", ":")) + "\n")


def main():
    args = sys.argv[1:] + [""] * 6
    mode, directory, chat, log, fifth, stopped = args[:6]
    if mode == "fill":
        # fill <dir> <log> <gaps file>: here the third word is the log, the fourth the gaps.
        if directory and os.path.isabs(chat) and chat.endswith(".jsonl") and log:
            fill(chat, log)
        return
    ok = bool(directory) and bool(CHAT.fullmatch(chat)) and os.path.isabs(log) and log.endswith(".jsonl")
    if mode == "init":
        if not ok:
            return
        os.makedirs(directory, exist_ok=True)
        file = os.path.join(directory, "usage-%s.json" % chat)
        s = load(file)
        if not s or s.get("log") != log:
            save(file, fresh(log))
        elif CHAT.fullmatch(fifth):
            save(os.path.join(directory, "usage-%s.next" % chat), {"messageId": fifth, "log": log,
                                                                  "size": max(0, size_of(log))})
        return
    if mode == "close":
        if not ok or not fifth or not CHAT.fullmatch(stopped):
            return
        try:
            with open(fifth, encoding="utf-8") as f:
                t = json.load(f)
        except (OSError, ValueError):
            return
        mid = t.get("messageId") if isinstance(t, dict) and isinstance(t.get("messageId"), str) else ""
        if not CHAT.fullmatch(mid) or mid == stopped:
            return
        usage = count(directory, chat, log, mid, stopped)
        if not usage:
            return  # where it began in the log is not known: nothing is said, and it waits for the fill
        now = time.time() * 1000
        began = t.get("startedAt")
        began = began * 1000 if isinstance(began, (int, float)) and not isinstance(began, bool) and began > 0 else None
        if usage["lastAt"] is not None:
            ended = min(now, usage["lastAt"])
        else:
            ended = min(now, began) if began is not None else now  # nothing written for it: it ended where it began
        body = {"chat": chat, "messageId": mid}
        # What was asked (message.sh's cut, the same turn.sh sends) and its tickets, so the message keeps its row.
        if isinstance(t.get("hint"), str) and t.get("hint"):
            body["asked"] = t["hint"]
        if isinstance(t.get("tickets"), str) and t.get("tickets"):
            body["tickets"] = t["tickets"]
        if began is not None:
            body["agentSec"] = max(0, int((ended - began) / 1000 + 0.5))
        body["endedAgoSec"] = max(0, int((now - ended) / 1000 + 0.5))
        body["usage"] = {"models": usage["models"], "calls": usage["calls"], "subagents": usage["subagents"]}
        billing = billing_here()
        if billing:
            body["billing"] = billing
        # SEAM-392: what tied the turn to a task — the ticket numbers in the message (message.sh's), commits, branch.
        body["askedTickets"] = t["tickets"] if isinstance(t.get("tickets"), str) else ""
        body["commitTickets"] = usage["ties"]["commits"]
        body["branchTickets"] = usage["ties"]["branch"]
        sys.stdout.write(json.dumps(body, separators=(",", ":"), ensure_ascii=False))
        return
    body_file = fifth
    if mode != "count" or not body_file:
        return
    with open(body_file, encoding="utf-8") as f:
        body = json.load(f)
    mid = body.get("messageId") if isinstance(body.get("messageId"), str) else ""
    usage = count(directory, chat, log, mid) if ok else None
    if usage:
        body["usage"] = {"models": usage["models"], "calls": usage["calls"], "subagents": usage["subagents"]}
        try:
            at = float(stopped)
        except ValueError:
            at = 0
        if math.isfinite(at) and at > 0:
            body["endedAgoSec"] = max(0, int(time.time() - at + 0.5))
        # SEAM-390: on a plan, the tokens' cost at API prices is not what was paid.
        billing = billing_here()
        if billing:
            body["billing"] = billing
        # SEAM-392: what tied the turn to a task (turn.sh sent the message's own ticket numbers: askedTickets).
        body["commitTickets"] = usage["ties"]["commits"]
        body["branchTickets"] = usage["ties"]["branch"]
    sys.stdout.write(json.dumps(body, separators=(",", ":"), ensure_ascii=False))


try:
    main()
except Exception:
    pass
