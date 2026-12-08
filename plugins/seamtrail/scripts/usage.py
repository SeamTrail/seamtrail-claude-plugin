# SeamTrail · the tokens of a message (SEAM-365), for computers without node: the same rules as usage.js, which says
# what it does. Reads only the NUMBERS of Claude's replies in Claude Code's own log of this chat and its helper agents'
# logs — never a word — counts each reply once by its request id, and keeps where the count stands in usage-<chat>.json.
#
#   init  <dir> <chat> <log> <message id>           at each message (message.sh): counting starts from the log's end;
#                                                   for a chat already counted, where this message begins (.next)
#   count <dir> <chat> <log> <body file> <stopped>  at the turn's end (turn.sh, in the background): prints the body
#                                                   with {usage, endedAgoSec} added, and with the tokens how Claude
#                                                   Code is paid for (billing, plan.py; SEAM-390)
import json
import math
import os
import re
import sys
import time

SETTLE, MAX_WAIT, POLL, LONG, RECENT, LOCK_WAIT = 1.0, 8.0, 0.25, 100000, 200, 10.0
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


def count(directory, chat, log, message_id):
    file = os.path.join(directory, "usage-%s.json" % chat)
    lock = file + ".lock"
    end = time.time() + LOCK_WAIT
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
            save(file, fresh(log))
            return None
        settle(log)
        # The next message began while this one was being counted: its replies wait for its own count.
        next_file = os.path.join(directory, "usage-%s.next" % chat)
        nxt = next_of(next_file)
        up_to = None
        if nxt and nxt["log"] == log and nxt["messageId"] != message_id and nxt["size"] > s["pos"]:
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
        return {"models": models, "calls": calls, "subagents": busy}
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


def main():
    args = sys.argv[1:] + [""] * 6
    mode, directory, chat, log, fifth, stopped = args[:6]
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
    body_file = fifth
    if mode != "count" or not body_file:
        return
    with open(body_file, encoding="utf-8") as f:
        body = json.load(f)
    mid = body.get("messageId") if isinstance(body.get("messageId"), str) else ""
    usage = count(directory, chat, log, mid) if ok else None
    if usage:
        body["usage"] = usage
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
