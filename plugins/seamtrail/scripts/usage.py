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
        main_lines, main_end = lines_from(log, s["pos"], up_to)
        for line in main_lines:
            add(models, seen, counted, line)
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
            if seen_any:
                busy += 1
            helpers[n] = done
        save(file, {"log": log, "pos": main_end, "helpers": helpers, "recent": (order + counted)[-RECENT:]})
        calls = sum(b["calls"] for b in models.values())
        return {"models": models, "calls": calls, "subagents": busy,
                "lastAt": last_active(main_lines) if closing else None}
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
    # SEAM-391 · every message of one chat counted again from its log, in the log's order.
    items, by_id, seen, cur = [], {}, set(), None
    for line in each_line(log):
        start = start_of(line)
        if start and start[0] not in by_id:
            cur = {"id": start[0], "at": start[1], "models": {}, "helpers": set(), "tail": []}
            by_id[start[0]] = cur
            items.append(cur)
            continue
        if cur is None:
            continue
        add(cur["models"], seen, [], line)
        if ACTIVE.search(line):
            cur["tail"].append(line)
            if len(cur["tail"]) > TAIL:
                cur["tail"].pop(0)
    for n in helper_logs(log):
        for line in each_line(os.path.join(helper_dir(log), n)):
            if '"usage"' not in line:
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            at = stamp(d.get("timestamp")) if isinstance(d, dict) else None
            if at is None:
                continue
            k = len(items) - 1
            while k >= 0 and items[k]["at"] > at:
                k -= 1
            if k < 0:
                continue
            if add_reply(items[k]["models"], seen, [], d):
                items[k]["helpers"].add(n)
    out = []
    for m in items:
        last = last_active(m["tail"])
        out.append({
            "messageId": m["id"],
            "usage": {"models": m["models"], "calls": sum(b["calls"] for b in m["models"].values()),
                      "subagents": len(m["helpers"])},
            "agentSec": int((last - m["at"]) / 1000 + 0.5) if last is not None and last > m["at"] else 0,
        })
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
    sys.stdout.write(json.dumps(body, separators=(",", ":"), ensure_ascii=False))


try:
    main()
except Exception:
    pass
