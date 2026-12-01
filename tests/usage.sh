#!/bin/sh
# SEAM-365 · the tokens of each message (founder 2026-11-27: "which users and which all agent are working .. and how much
# token of coding agent it is using"): message.sh marks where Claude Code's log of the chat ends, turn.sh counts the
# replies written since — numbers only, each reply once, its helper agents' too — and sends them with the end of the
# message, with how long Claude worked. Needs node or python3. No network: curl is a stand-in that logs what it was given.
here=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
S="$here/plugins/seamtrail/scripts"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export S T
python3 -I - <<'PY'
import json, os, subprocess, threading, time
S, T = os.environ["S"], os.environ["T"]
fail = 0
def check(label, cond, info=""):
    global fail
    print(("ok   " if cond else "FAIL ") + label + ("" if cond else f" — {info}"))
    fail |= not cond

def which(t):
    r = subprocess.run(["sh", "-c", f"command -v {t}"], capture_output=True, text=True).stdout.strip()
    return r if r.startswith("/") else None

BIN = f"{T}/bin"
os.makedirs(BIN)
with open(f"{BIN}/curl", "w") as f:
    f.write(r'''#!/bin/sh
{ printf 'ARGS:'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >> "$CURL_LOG"
prev=""; out=""; code=""
for a in "$@"; do
  if [ "$prev" = "--data-binary" ]; then
    printf 'BODY:' >> "$CURL_LOG"
    if [ "$a" = "@-" ]; then cat >> "$CURL_LOG"; else cat "${a#@}" >> "$CURL_LOG"; fi
    printf '\n' >> "$CURL_LOG"
  fi
  [ "$prev" = "-o" ] && out="$a"
  [ "$prev" = "-w" ] && code=1
  prev="$a"
done
[ -n "$out" ] && [ "$out" != /dev/null ] && printf '' > "$out"
[ -n "$code" ] && printf '200'
exit 0
''')
os.chmod(f"{BIN}/curl", 0o755)

BASICS = ["sh", "cat", "grep", "sed", "head", "dirname", "uname", "xcode-select", "printf", "mktemp", "rm", "tr",
          "find", "mkdir", "sort", "paste", "sleep", "uuidgen", "date"]
def path_with(*tools):
    d = os.path.join(T, "path-" + "-".join(tools or ("none",)))
    if not os.path.isdir(d):
        os.makedirs(d)
        for t in BASICS + list(tools):
            w = which(t)
            if w and not os.path.exists(os.path.join(d, t)):
                os.symlink(w, os.path.join(d, t))
        os.symlink(f"{BIN}/curl", os.path.join(d, "curl"))
    return d

DATA, LOG = f"{T}/data", f"{T}/curl.log"
def run(script, payload, path):
    env = {"PATH": path, "HOME": T, "TMPDIR": T, "CLAUDE_PLUGIN_DATA": DATA, "CURL_LOG": LOG, "SEAMTRAIL_TOKEN": "tok-1"}
    t0 = time.time()
    subprocess.run(["sh", f"{S}/{script}"], input=json.dumps(payload), capture_output=True, text=True, env=env, timeout=30)
    return time.time() - t0
def reset():
    open(LOG, "w").close()
def turns():
    out, cur = [], None
    try:
        lines = open(LOG).read().splitlines()
    except FileNotFoundError:
        return []
    for line in lines:
        if line.startswith("ARGS:"):
            cur = "/hook/turn" in line
        elif line.startswith("BODY:") and cur:
            try:
                out.append(json.loads(line[5:]))
            except ValueError:
                pass
    return out
def wait_turn(secs=15):
    end = time.time() + secs
    while time.time() < end:
        got = turns()
        if got:
            return got[0]
        time.sleep(0.1)
    return None

SECRET = "gh" + "p_abcdefghijklmnopqrstuvwxyz0123456789"  # two pieces: no token-shaped string in this file
def reply(rid, model, i=0, o=0, cr=0, cw=0, cw1h=0, speed="standard", geo="global", web=0):
    return {"type": "assistant", "requestId": rid, "sessionId": "s",
            "message": {"id": "msg_" + rid, "model": model, "role": "assistant",
                        "content": [{"type": "text", "text": f"Done, and the key is {SECRET}"}],
                        "usage": {"input_tokens": i, "output_tokens": o, "cache_read_input_tokens": cr,
                                  "cache_creation_input_tokens": cw,
                                  "cache_creation": {"ephemeral_5m_input_tokens": cw - cw1h, "ephemeral_1h_input_tokens": cw1h},
                                  "speed": speed, "inference_geo": geo, "service_tier": "standard",
                                  "server_tool_use": {"web_search_requests": web}}}}
def write(path, *rows, end="\n"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "a") as f:
        for i, r in enumerate(rows):
            f.write(json.dumps(r) + ("\n" if i < len(rows) - 1 else end))
def turn_id(chat):
    try:
        return json.load(open(f"{DATA}/turn-{chat}.json")).get("messageId")
    except (OSError, ValueError):
        return None
def zero(**kw):
    b = {"in": 0, "out": 0, "cacheRead": 0, "cacheWrite": 0, "cacheWrite1h": 0, "calls": 0, "webSearches": 0}
    b.update(kw)
    return b

tools = [t for t in ("node", "python3") if which(t)]
check("at least one of node and python3 runs here", len(tools) >= 1)
first = {}
for name in tools:
    path, chat = path_with(name), f"chat-usage-{name}-01"
    log = f"{T}/projects/p/{chat}.jsonl"
    helpers = f"{T}/projects/p/{chat}/subagents"
    # The chat's history before the plugin counts: never counted, nor a helper agent's old work.
    write(log, {"type": "user", "promptId": "p0", "message": {"content": f"old work {SECRET}"}},
          reply("r-old", "claude-opus-5-5", i=1000, o=1000))
    write(f"{helpers}/agent-old.jsonl", reply("r-old-helper", "claude-haiku-5-5", i=900, o=900))
    reset()
    run("message.sh", {"session_id": chat, "transcript_path": log, "prompt": "fix PAY-4"}, path)
    check(f"{name}: message.sh marks where the log ends", os.path.exists(f"{DATA}/usage-{chat}.json"), os.listdir(DATA))
    t = json.load(open(f"{DATA}/turn-{chat}.json"))
    check(f"{name}: the message's start waits with its id", isinstance(t.get("startedAt"), int) and t.get("messageId"), json.dumps(t))

    write(log,
          {"type": "user", "promptId": "p1", "message": {"content": f"fix PAY-4 {SECRET}"}},
          # One reply written over three lines, each with the same numbers: counted once.
          reply("r3", "claude-opus-5-5", i=10, o=200, cr=5000, cw=300),
          reply("r3", "claude-opus-5-5", i=10, o=200, cr=5000, cw=300),
          reply("r3", "claude-opus-5-5", i=10, o=200, cr=5000, cw=300),
          reply("r4", "claude-opus-5-5", i=5, o=50, cr=6000, cw=1000, cw1h=1000, web=2),
          {"type": "assistant", "message": {"model": "<synthetic>", "usage": {"input_tokens": 0, "output_tokens": 0}}},
          reply("r5", "claude-opus-5-5", i=1, o=10, cr=100, speed="fast"),
          reply("r6", "claude-haiku-5-5", i=50000, o=10, cr=60000),
          reply("r7", "claude-sonnet-5-5", i=10, o=10, geo="us"),
          {"type": "attachment", "usage": "not a reply"})
    write(f"{helpers}/agent-h1.jsonl", reply("r8", "claude-haiku-5-5", i=100, o=20), reply("r8", "claude-haiku-5-5", i=100, o=20))
    write(f"{helpers}/agent-old.jsonl", reply("r9", "claude-haiku-5-5", i=7, o=3))
    took = run("turn.sh", {"session_id": chat, "transcript_path": log, "hook_event_name": "Stop", "stop_hook_active": False,
                           "last_assistant_message": "Fixed PAY-4."}, path)
    check(f"turn.sh with {name}: returns at once; the count waits in the background", took < 1.5, f"{took:.2f}s")
    b = wait_turn()
    u = (b or {}).get("usage") or {}
    want = {
        "claude-opus-5-5": zero(**{"in": 15, "out": 250, "cacheRead": 11000, "cacheWrite": 1300, "cacheWrite1h": 1000,
                                   "calls": 2, "webSearches": 2}),
        "claude-opus-5-5+fast": zero(**{"in": 1, "out": 10, "cacheRead": 100, "calls": 1}),
        "claude-haiku-5-5+long": zero(**{"in": 50000, "out": 10, "cacheRead": 60000, "calls": 1}),
        "claude-sonnet-5-5+us": zero(**{"in": 10, "out": 10, "calls": 1}),
        "claude-haiku-5-5": zero(**{"in": 107, "out": 23, "calls": 2}),
    }
    check(f"turn.sh with {name}: each reply once, by model, apart where priced apart; helper agents too",
          u.get("models") == want, json.dumps(u.get("models")))
    check(f"turn.sh with {name}: 7 calls, 2 helper agents", u.get("calls") == 7 and u.get("subagents") == 2, json.dumps(u))
    check(f"turn.sh with {name}: how long Claude worked, and how long ago the turn ended",
          isinstance(b.get("agentSec"), int) and 0 <= b["agentSec"] <= 5 and isinstance(b.get("endedAgoSec"), int)
          and 0 <= b["endedAgoSec"] <= 10, json.dumps({k: b.get(k) for k in ("agentSec", "endedAgoSec")}))
    check(f"turn.sh with {name}: no words from the log leave", SECRET not in open(LOG).read(), open(LOG).read()[:300])
    check(f"turn.sh with {name}: the rest of the body is as before", b.get("chat") == chat and b.get("messageId") == t["messageId"]
          and "PAY-4" in (b.get("tickets") or ""), json.dumps(b))
    first[name] = u

    # The next message counts only what is new; a line still being written waits for the next count.
    run("message.sh", {"session_id": chat, "transcript_path": log, "prompt": "and the docs"}, path)
    write(log, reply("r10", "claude-opus-5-5", i=1, o=1))
    half = json.dumps(reply("r11", "claude-opus-5-5", i=2, o=2))
    with open(log, "a") as f:
        f.write(half[:40])
    reset()
    run("turn.sh", {"session_id": chat, "transcript_path": log, "hook_event_name": "Stop", "last_assistant_message": "Done."}, path)
    u = ((wait_turn() or {}).get("usage") or {})
    check(f"turn.sh with {name}: the next message counts only what is new, not a half-written line",
          u.get("models") == {"claude-opus-5-5": zero(**{"in": 1, "out": 1, "calls": 1})} and u.get("subagents") == 0, json.dumps(u))
    with open(log, "a") as f:
        f.write(half[40:] + "\n")

    # The log still grows a moment after the turn ends: the count waits for it.
    run("message.sh", {"session_id": chat, "transcript_path": log, "prompt": "and the tests"}, path)
    reset()
    late = threading.Timer(0.6, lambda: write(log, reply("r12", "claude-opus-5-5", i=3, o=3)))
    late.start()
    run("turn.sh", {"session_id": chat, "transcript_path": log, "hook_event_name": "Stop", "last_assistant_message": "Done."}, path)
    late.join()
    u = ((wait_turn() or {}).get("usage") or {})
    check(f"turn.sh with {name}: waits for the log to settle — the finished half line and a late reply count now",
          u.get("models") == {"claude-opus-5-5": zero(**{"in": 5, "out": 5, "calls": 2})}, json.dumps(u))

    # A message queued while the one before is still being counted: each counts only its own replies.
    run("message.sh", {"session_id": chat, "transcript_path": log, "prompt": "and the changelog"}, path)
    write(log, reply("r14", "claude-opus-5-5", i=7, o=7))
    reset()
    run("turn.sh", {"session_id": chat, "transcript_path": log, "hook_event_name": "Stop", "last_assistant_message": "Done."}, path)
    run("message.sh", {"session_id": chat, "transcript_path": log, "prompt": "queued: and the readme"}, path)
    queued = turn_id(chat)
    nxt = threading.Timer(0.3, lambda: write(log, reply("r15", "claude-opus-5-5", i=11, o=11)))
    nxt.start()
    u = ((wait_turn() or {}).get("usage") or {})
    nxt.join()
    check(f"turn.sh with {name}: a queued message's reply is not counted with the message before it",
          u.get("models") == {"claude-opus-5-5": zero(**{"in": 7, "out": 7, "calls": 1})}, json.dumps(u))
    reset()
    run("turn.sh", {"session_id": chat, "transcript_path": log, "hook_event_name": "Stop", "last_assistant_message": "Done."}, path)
    b = wait_turn() or {}
    check(f"turn.sh with {name}: ... it is counted with its own message",
          b.get("messageId") == queued and (b.get("usage") or {}).get("models") == {"claude-opus-5-5": zero(**{"in": 11, "out": 11, "calls": 1})},
          json.dumps(b))

    # "No SeamTrail" in this chat: nothing counted or sent, and the count's mark goes.
    open(f"{DATA}/off-{chat}", "w").close()
    run("message.sh", {"session_id": chat, "transcript_path": log, "prompt": "more"}, path)
    write(log, reply("r13", "claude-opus-5-5", i=9, o=9))
    reset()
    run("turn.sh", {"session_id": chat, "transcript_path": log, "hook_event_name": "Stop", "last_assistant_message": "Done."}, path)
    time.sleep(2)
    check(f"with {name}: a chat turned off sends nothing and keeps no count", turns() == [] and not os.path.exists(f"{DATA}/usage-{chat}.json"),
          open(LOG).read()[:300])
    os.remove(f"{DATA}/off-{chat}")

    # Without the log's place (an older Claude Code): the end goes as before, with no tokens.
    chat2 = f"chat-nolog-{name}-01"
    run("message.sh", {"session_id": chat2, "prompt": "fix PAY-4"}, path)
    reset()
    run("turn.sh", {"session_id": chat2, "hook_event_name": "Stop", "last_assistant_message": "Fixed PAY-4."}, path)
    b = wait_turn() or {}
    check(f"with {name}: no log named — the end goes as before, with no tokens", b.get("chat") == chat2 and "usage" not in b
          and "endedAgoSec" not in b, json.dumps(b))

if len(first) == 2:
    check("node and python3 count the same", first["node"] == first["python3"], json.dumps(first))
print("ALL PASSED" if not fail else "SOME FAILED")
raise SystemExit(1 if fail else 0)
PY
