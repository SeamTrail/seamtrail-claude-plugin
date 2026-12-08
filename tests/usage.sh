#!/bin/sh
# SEAM-365 · the tokens of each message (founder 2026-11-27: "which users and which all agent are working .. and how much
# token of coding agent it is using"): message.sh marks where Claude Code's log of the chat ends, turn.sh counts the
# replies written since — numbers only, each reply once, its helper agents' too — and sends them with the end of the
# message, with how long Claude worked. Needs node or python3. No network: curl is a stand-in that logs what it was given.
# SEAM-391 · a message that got no turn end (sent while Claude was still answering, stopped, failed) gets it when the
# next message begins; and at a chat's start, now and then, the chats SeamTrail lists are counted again from their logs.
# SEAM-392 · with the numbers, what tied the turn to a task: the ticket numbers in the person's own message, in the
# commits Claude made and in the branch it worked in — ticket numbers only.
here=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
S="$here/plugins/seamtrail/scripts"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export S T
python3 -I - <<'PY'
import datetime, json, os, subprocess, threading, time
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
# One write to the log per call, so calls made at the same moment (one in the background) never mix there.
rec=$(mktemp)
{ printf 'ARGS:'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >> "$rec"
prev=""; out=""; code=""
for a in "$@"; do
  if [ "$prev" = "--data-binary" ]; then
    printf 'BODY:' >> "$rec"
    if [ "$a" = "@-" ]; then cat >> "$rec"; else cat "${a#@}" >> "$rec"; fi
    printf '\n' >> "$rec"
  fi
  [ "$prev" = "-o" ] && out="$a"
  [ "$prev" = "-w" ] && code=1
  prev="$a"
done
cat "$rec" >> "$CURL_LOG"
rm -f "$rec"
if [ -n "$out" ] && [ "$out" != /dev/null ]; then
  case "$*" in
    *"/hook/turns/gaps"*) cat "$GAPS" > "$out" 2>/dev/null || printf '' > "$out" ;;
    *) printf '' > "$out" ;;
  esac
fi
[ -n "$code" ] && printf '200'
exit 0
''')
os.chmod(f"{BIN}/curl", 0o755)

BASICS = ["sh", "cat", "grep", "sed", "head", "dirname", "uname", "xcode-select", "printf", "mktemp", "rm", "tr",
          "find", "mkdir", "sort", "paste", "sleep", "uuidgen", "date", "cp", "nice"]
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

DATA, LOG, GAPS = f"{T}/data", f"{T}/curl.log", f"{T}/gaps.json"
def run(script, payload, path):
    env = {"PATH": path, "HOME": T, "TMPDIR": T, "CLAUDE_PLUGIN_DATA": DATA, "CURL_LOG": LOG, "SEAMTRAIL_TOKEN": "tok-1",
           "GAPS": GAPS}
    t0 = time.time()
    subprocess.run(["sh", f"{S}/{script}"], input=json.dumps(payload), capture_output=True, text=True, env=env, timeout=30)
    return time.time() - t0
def reset():
    open(LOG, "w").close()
def turns(door="/hook/turn "):
    out, cur = [], None
    try:
        lines = open(LOG).read().splitlines()
    except FileNotFoundError:
        return []
    for line in lines:
        if line.startswith("ARGS:"):
            cur = door in line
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

def wait_fill(secs=15):
    end = time.time() + secs
    while time.time() < end:
        got = turns("/hook/turns/fill ")
        if got:
            time.sleep(0.5)
            return turns("/hook/turns/fill ")
        time.sleep(0.1)
    return []
def iso(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")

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
first, refilled, ties = {}, {}, {}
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

    # SEAM-391 · A message stopped (Esc) — or sent while Claude was still answering, or failed — gets no turn end. Its end
    # goes when the next message begins: what was asked, its tokens up to there, its time up to the last thing written.
    chat3 = f"chat-close-{name}-01"
    log3 = f"{T}/projects/p/{chat3}.jsonl"
    write(log3, reply("r-c-old", "claude-opus-5-5", i=500, o=500))
    run("message.sh", {"session_id": chat3, "transcript_path": log3, "prompt": "fix PAY-7"}, path)
    a = json.load(open(f"{DATA}/turn-{chat3}.json"))
    now = time.time()
    a["startedAt"] = int(now) - 100
    json.dump(a, open(f"{DATA}/turn-{chat3}.json", "w"))
    write(log3, dict(reply("r-c1", "claude-opus-5-5", i=20, o=30), timestamp=iso(now - 70)),
          dict(reply("r-c2", "claude-opus-5-5", i=1, o=2), timestamp=iso(now - 60)),
          {"type": "user", "message": {"content": "[Request interrupted by user]"}, "timestamp": iso(now - 40)})
    reset()
    took = run("message.sh", {"session_id": chat3, "transcript_path": log3, "prompt": "go on please"}, path)
    check(f"message.sh with {name}: returns at once; the earlier message's end goes in the background", took < 1.5,
          f"{took:.2f}s")
    b = wait_turn() or {}
    check(f"message.sh with {name}: a stopped message's end goes when the next begins — its id, what was asked, its tickets",
          b.get("chat") == chat3 and b.get("messageId") == a["messageId"] and b.get("asked") == "fix PAY-7"
          and b.get("tickets") == "PAY-7", json.dumps(b))
    check(f"message.sh with {name}: ... with its tokens up to where the next began",
          (b.get("usage") or {}).get("models") == {"claude-opus-5-5": zero(**{"in": 21, "out": 32, "calls": 2})}
          and (b.get("usage") or {}).get("calls") == 2, json.dumps(b.get("usage")))
    check(f"message.sh with {name}: ... and its time up to the last thing written for it (the stop)",
          59 <= b.get("agentSec", -1) <= 61 and 39 <= b.get("endedAgoSec", -1) <= 45,
          json.dumps({k: b.get(k) for k in ("agentSec", "endedAgoSec")}))
    check(f"message.sh with {name}: ... with the ticket numbers its own message named (SEAM-392); no commit, no branch",
          b.get("askedTickets") == "PAY-7" and b.get("commitTickets") == [] and b.get("branchTickets") == [], json.dumps(b))
    check(f"message.sh with {name}: no words from the log leave", SECRET not in open(LOG).read(), open(LOG).read()[:300])
    later = turn_id(chat3)
    write(log3, reply("r-c3", "claude-opus-5-5", i=4, o=4))
    reset()
    run("turn.sh", {"session_id": chat3, "transcript_path": log3, "hook_event_name": "Stop", "last_assistant_message": "Done."}, path)
    b = wait_turn() or {}
    check(f"turn.sh with {name}: the next message's end has only its own tokens",
          b.get("messageId") == later and (b.get("usage") or {}).get("models") == {"claude-opus-5-5": zero(**{"in": 4, "out": 4, "calls": 1})},
          json.dumps(b))
    reset()
    run("message.sh", {"session_id": chat3, "transcript_path": log3, "prompt": "thanks"}, path)
    time.sleep(1.5)
    check(f"message.sh with {name}: a message that got its end is not sent again", turns() == [], open(LOG).read()[:300])

    # SEAM-392 · What tied the turn to a task: the ticket numbers in the person's own message (never the reply's), in the
    # commits Claude made — the message, its -F file, git's "[branch sha] subject" line, a merge's branch — and in the
    # branch it worked in: the chat's, and a worktree's own where it edited files or ran git. A file is read only when
    # it has not changed since the step finished (its result's time in the log).
    chat5 = f"chat-ties-{name}-01"
    log5 = f"{T}/projects/p/{chat5}.jsonl"
    repo = f"{T}/repo-{name}"
    os.makedirs(f"{repo}/.git", exist_ok=True)
    with open(f"{repo}/.git/HEAD", "w") as f:
        f.write("ref: refs/heads/main\n")
    def worktree(wt, branch, when=None):
        g = f"{repo}/.git/worktrees/{os.path.basename(wt)}"
        os.makedirs(g, exist_ok=True)
        os.makedirs(f"{wt}/src", exist_ok=True)
        with open(f"{g}/HEAD", "w") as f:
            f.write(f"ref: refs/heads/{branch}\n")
        with open(f"{wt}/.git", "w") as f:
            f.write(f"gitdir: {g}\n")
        if when is not None:
            os.utime(f"{g}/HEAD", (when, when))
    def note(file, text, when=None):
        with open(file, "w") as f:
            f.write(text)
        if when is not None:
            os.utime(file, (when, when))
    wt, moved = f"{T}/wt-{name}", f"{T}/wt-moved-{name}"
    worktree(wt, "seam-392-web")
    # Checked out on another branch after the step: what it was then is not known, so it ties nothing.
    worktree(moved, "pay-40-z", time.time() + 3600)
    msg = f"{T}/msg-{name}.txt"
    note(msg, f"PAY-21: refunds\n\nbody {SECRET}\n")
    write(log5, reply("r-t-old", "claude-opus-5-5", i=1, o=1))
    run("message.sh", {"session_id": chat5, "transcript_path": log5, "prompt": "build PAY-20 please"}, path)
    def tool(tid, kind, inp, at=None):
        row = {"type": "assistant", "cwd": repo, "gitBranch": "feature/pay-30-x",
               "message": {"role": "assistant", "content": [{"type": "tool_use", "id": tid, "name": kind, "input": inp}]}}
        if at is not None:
            row["timestamp"] = iso(at)
        return row
    def result(tid, text, at):
        return {"type": "user", "cwd": repo, "gitBranch": "feature/pay-30-x", "timestamp": iso(at),
                "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": tid, "content": text}]}}
    done = time.time() + 1
    write(log5,
          tool("tu-1", "Bash", {"command": f"cd {wt} && git add -A && git commit -q -F {msg}"}),
          result("tu-1", "", done),
          tool("tu-2", "Bash", {"command": 'git commit -m "PAY-22: docs" && git log -1'}),
          result("tu-2", "[pay-23-branch 1a2b3c4] PAY-24: subject\n 1 file changed", done),
          tool("tu-3", "Bash", {"command": f'git -C {wt} merge --no-ff pay-25 -m "merge it"'}),
          result("tu-3", "Merge made by the 'ort' strategy.", done),
          tool("tu-4", "Edit", {"file_path": f"{wt}/src/a.ts", "old_string": SECRET, "new_string": "x"}),
          result("tu-4", "ok", done),
          tool("tu-7", "Edit", {"file_path": f"{moved}/src/b.ts", "old_string": "a", "new_string": "b"}),
          result("tu-7", "ok", done),
          # A ticket number in a command that is no commit, or a file only read: neither ties the turn to it.
          tool("tu-5", "Bash", {"command": "grep -rn PAY-26 src"}),
          result("tu-5", "", done),
          tool("tu-6", "Read", {"file_path": f"{T}/elsewhere/PAY-27.ts"}),
          # A git command written into a script is not one the turn ran; a commit's message in a here-document is.
          tool("tu-8", "Bash", {"command": "python3 - <<'PY'\nprint('git commit -m \"PAY-28: not run\"')\nPY"}),
          result("tu-8", "", done),
          tool("tu-9", "Bash", {"command": "git commit -m \"$(cat <<'EOF'\nPAY-29: from a here-document\n\nbody\nEOF\n)\""}),
          result("tu-9", "", done),
          reply("r-t1", "claude-opus-5-5", i=5, o=5))
    reset()
    run("turn.sh", {"session_id": chat5, "transcript_path": log5, "hook_event_name": "Stop",
                    "last_assistant_message": "Done, PAY-50 too."}, path)
    b = wait_turn() or {}
    check(f"turn.sh with {name}: the ticket numbers the person's own message named, apart from the reply's",
          b.get("askedTickets") == "PAY-20" and b.get("tickets") == "PAY-20,PAY-50", json.dumps(b))
    check(f"turn.sh with {name}: the commits' ticket numbers — the message, its -F file, git's line, a merge's branch",
          b.get("commitTickets") == ["PAY-21", "PAY-22", "PAY-23", "PAY-24", "PAY-25", "PAY-29"],
          json.dumps(b.get("commitTickets")))
    check(f"turn.sh with {name}: the branches it worked in — the chat's, and the worktree's where it edited and ran git; "
          "not one checked out on another branch since", b.get("branchTickets") == ["PAY-30", "SEAM-392"],
          json.dumps(b.get("branchTickets")))
    check(f"turn.sh with {name}: still no words leave", SECRET not in open(LOG).read(), open(LOG).read()[:300])
    ties[name] = {k: b.get(k) for k in ("askedTickets", "commitTickets", "branchTickets")}
    # Words the person did not write (here Claude Code's notice that a helper task ended) ask nothing: the ticket
    # numbers in them stay the message's, but never tie its work to a task.
    run("message.sh", {"session_id": chat5, "transcript_path": log5,
                       "prompt": "<task-notification>\n<task-id>b1</task-id>\n<summary>PAY-62 is done</summary>\n</task-notification>"},
        path)
    write(log5, reply("r-t2", "claude-opus-5-5", i=2, o=2))
    reset()
    run("turn.sh", {"session_id": chat5, "transcript_path": log5, "hook_event_name": "Stop", "last_assistant_message": "Seen."},
        path)
    b = wait_turn() or {}
    check(f"turn.sh with {name}: a message the person did not write ties nothing by its words",
          b.get("askedTickets") == "" and b.get("tickets") == "PAY-62", json.dumps(b))
    ties[name]["notTheirs"] = b.get("askedTickets")

    # SEAM-391 · At a chat's start, at most every six hours: the chats SeamTrail lists are counted again from their logs,
    # each message apart (where it began in the log), a helper agent's reply with the message it was written in, never
    # the history before SeamTrail's first message — numbers only. A chat whose log is not here, or is being written
    # now, is left as it is.
    chat4 = f"chat-fill-{name}-01"
    log4 = f"{T}/projects/q/{chat4}.jsonl"  # another folder than this chat's: found through Claude Code's projects
    m1, m2, m3 = f"fill-{name}-m1-01", f"fill-{name}-m2-02", f"fill-{name}-m3-03"
    m4, m5, m6 = f"fill-{name}-m4-04", f"fill-{name}-m5-05", f"fill-{name}-m6-06"
    base = time.time() - 3600
    # SEAM-392: counted again an hour later, a worktree and a commit's message file unchanged since are read as they
    # were then; those changed since (wt, msg: just now) are not.
    kept, kept_msg = f"{T}/wt-kept-{name}", f"{T}/msg-kept-{name}.txt"
    worktree(kept, "pay-39-x", base - 100)
    note(kept_msg, "PAY-38: old\n", base - 100)
    def began(mid, at):
        fields = json.dumps({"chatId": chat4, "chatTickets": "", "messageId": mid}, separators=(",", ":"))
        return {"type": "attachment", "timestamp": iso(at), "attachment": {
            "type": "hook_success", "hookName": "UserPromptSubmit", "hookEvent": "UserPromptSubmit", "exitCode": 0,
            "stdout": f"\nSeamTrail fields for this message: put exactly these into every SeamTrail tool call you make for it, as they are: {fields}.",
            "stderr": "", "content": ""}}
    write(log4,
          {"type": "user", "message": {"content": f"before SeamTrail {SECRET}"}, "timestamp": iso(base - 10)},
          dict(reply("f-old", "claude-opus-5-5", i=999, o=999), timestamp=iso(base - 5)),
          began(m1, base),
          dict(reply("f1", "claude-opus-5-5", i=10, o=10), timestamp=iso(base + 5)),
          # SEAM-392: m2's own words name two tickets; it commits a third, and works on a fourth's branch. Read from the
          # log alone: a -F file and a worktree's branch are not read now, long after the turn.
          {"type": "user", "message": {"content": "now PAY-31 and PAY-32"}, "timestamp": iso(base + 19)},
          began(m2, base + 20),
          dict(reply("f2", "claude-opus-5-5", i=20, o=20), timestamp=iso(base + 30)),
          dict(reply("f2", "claude-opus-5-5", i=20, o=20), timestamp=iso(base + 31)),
          dict(tool("tf-1", "Bash", {"command": f'cd {wt} && git commit -q -m "PAY-34: x" && git commit -F {msg} && '
                                                f'cd {kept} && git commit -F {kept_msg}'}, base + 32),
               gitBranch="seam-35-y"),
          {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "tf-1", "content": "ok"}]},
           "timestamp": iso(base + 50)},
          {"type": "attachment", "attachment": {"type": "queued_command", "prompt": "queued PAY-33"}, "timestamp": iso(base + 99)},
          began(m3, base + 100),
          dict(reply("f3", "claude-haiku-5-5", i=3, o=3), timestamp=iso(base + 104)),
          # SEAM-392: a helper agent's report starts m4 and a helper task's notice m5: words the person did not write
          # ask nothing. A line Claude Code adds after the person's words (an image's note) does not hide them (m6).
          {"type": "attachment", "timestamp": iso(base + 110), "attachment": {
              "type": "queued_command", "prompt": '<agent-message from="a1">PAY-60 built</agent-message>',
              "commandMode": "prompt", "isMeta": True, "origin": {"kind": "peer", "from": "a1"}}},
          began(m4, base + 111),
          dict(reply("f5", "claude-haiku-5-5", i=1, o=1), timestamp=iso(base + 115)),
          {"type": "user", "origin": {"kind": "task-notification"}, "timestamp": iso(base + 120),
           "message": {"content": "<task-notification>\n<summary>PAY-61 done</summary>\n</task-notification>"}},
          began(m5, base + 121),
          dict(reply("f6", "claude-haiku-5-5", i=1, o=1), timestamp=iso(base + 125)),
          {"type": "user", "origin": {"kind": "human"}, "timestamp": iso(base + 130),
           "message": {"content": [{"type": "image", "source": {}}, {"type": "text", "text": "see PAY-63"}]}},
          {"type": "user", "isMeta": True, "timestamp": iso(base + 130),
           "message": {"content": [{"type": "text", "text": "[Image: source: /x/PAY-64.png]"}]}},
          began(m6, base + 131),
          dict(reply("f7", "claude-haiku-5-5", i=1, o=1), timestamp=iso(base + 135)))
    helper4 = f"{T}/projects/q/{chat4}/subagents/agent-f.jsonl"
    write(helper4, dict(reply("f4", "claude-haiku-5-5", i=7, o=7), timestamp=iso(base + 40)),
          tool("th-1", "Bash", {"command": 'git commit -m "PAY-37: helper"'}, base + 41))
    busy4 = f"{T}/projects/q/chat-busy-{name}-01.jsonl"
    write(busy4, began(f"busy-{name}-01", base), dict(reply("b1", "claude-opus-5-5", i=1, o=1), timestamp=iso(base + 1)))
    old = time.time() - 30 * 60
    for f in (log4, helper4):
        os.utime(f, (old, old))
    json.dump({"chats": [{"chat": chat4, "messages": [m1, m2]}, {"chat": f"chat-busy-{name}-01", "messages": [f"busy-{name}-01"]},
                         {"chat": "chat-not-here-0001", "messages": ["gone-0000-01"]}]}, open(GAPS, "w"))
    if os.path.exists(f"{DATA}/fill-at"):
        os.remove(f"{DATA}/fill-at")
    starting = {"session_id": f"chat-start-{name}-01", "transcript_path": f"{T}/projects/p/chat-start-{name}-01.jsonl",
                "hook_event_name": "SessionStart", "source": "startup"}
    reset()
    took = run("start.sh", starting, path)
    check(f"start.sh with {name}: returns at once; the fill runs in the background", took < 1.5, f"{took:.2f}s")
    got = wait_fill()
    one = lambda **kw: {"models": kw["models"], "calls": kw["calls"], "subagents": kw["subagents"]}
    want = [{"chat": chat4, "turns": [
        {"messageId": m1, "usage": one(models={"claude-opus-5-5": zero(**{"in": 10, "out": 10, "calls": 1})}, calls=1, subagents=0),
         "agentSec": 5, "askedTickets": "", "commitTickets": [], "branchTickets": []},
        {"messageId": m2, "usage": one(models={"claude-opus-5-5": zero(**{"in": 20, "out": 20, "calls": 1}),
                                               "claude-haiku-5-5": zero(**{"in": 7, "out": 7, "calls": 1})}, calls=2, subagents=1),
         "agentSec": 30, "askedTickets": "PAY-31,PAY-32", "commitTickets": ["PAY-34", "PAY-37", "PAY-38"],
         "branchTickets": ["PAY-30", "PAY-39", "SEAM-35"]},
        {"messageId": m3, "usage": one(models={"claude-haiku-5-5": zero(**{"in": 3, "out": 3, "calls": 1})}, calls=1, subagents=0),
         "agentSec": 4, "askedTickets": "PAY-33", "commitTickets": [], "branchTickets": []},
    ] + [{"messageId": m, "usage": one(models={"claude-haiku-5-5": zero(**{"in": 1, "out": 1, "calls": 1})}, calls=1, subagents=0),
          "agentSec": 4, "askedTickets": asked, "commitTickets": [], "branchTickets": []}
         for m, asked in ((m4, ""), (m5, ""), (m6, "PAY-63"))]}]
    check(f"start.sh with {name}: each message of a listed chat counted again, apart; not one being written, not one not here",
          got == want, json.dumps(got))
    check(f"start.sh with {name}: no words leave", SECRET not in open(LOG).read(), open(LOG).read()[:300])
    reset()
    run("start.sh", starting, path)
    time.sleep(1.5)
    check(f"start.sh with {name}: not again within six hours", "/hook/turns/gaps" not in open(LOG).read(), open(LOG).read()[:300])
    refilled[name] = json.loads(json.dumps(got).replace(f"-{name}-", "-X-"))

if len(first) == 2:
    check("node and python3 count the same", first["node"] == first["python3"], json.dumps(first))
if len(refilled) == 2:
    check("node and python3 count a chat again the same", refilled["node"] == refilled["python3"], json.dumps(refilled))
if len(ties) == 2:
    check("node and python3 read what a turn did the same", ties["node"] == ties["python3"], json.dumps(ties))
print("ALL PASSED" if not fail else "SOME FAILED")
raise SystemExit(1 if fail else 0)
PY
