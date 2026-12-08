#!/bin/sh
# SeamTrail · at message end (SEAM-233; founder 2026-10-24: "hook .. should be on start of message and before ending
# message"; 2026-10-25: "build the plugin side on a branch"). When Claude finishes answering a message, sends SeamTrail
# a cut of what the person asked and of Claude's final reply, so SeamTrail keeps one row per message, with the notes
# and changes made for it (each SeamTrail call made for the message carries its id: message.sh makes it, guard.sh
# adds it).
#
# What leaves this computer: the chat id, the message's id, the ticket numbers the message and the reply name, and two
# cuts cleaned HERE, before they are sent — code blocks, secrets and credentials taken out (hint-rules.json), then the
# text itself when short, else its first 300 and last 200 characters and its links: "asked" is the cut message.sh made
# of the person's message, "did" the same cut of Claude's final reply. Sent once per message, at its first stop: when
# a turn-end hook (stop.sh's reminder) makes Claude go on, that second answer is not sent. Cleaning needs node or
# python3: without either, nothing is sent. The call runs in the background, so the chat never waits for it; silent on
# any failure, and an older SeamTrail without it answers "not found" and keeps nothing.
#
# SEAM-365 (founder 2026-11-27: "which users and which all agent are working .. and how much token of coding agent it
# is using") · Numbers only, with the same call: how long Claude worked on the message (agentSec: from the message to
# this stop, both on this computer's clock), and its tokens, read by usage.js (or usage.py) from Claude Code's own log
# of this chat and its helper agents' logs on this computer — the model, tokens in and out, read from and written to the
# cache, web searches; never a word. Claude Code writes its log a moment after the turn ends, so in the background the
# count first waits until the log has stopped growing (at most 8 seconds) and says how long ago the turn ended
# (endedAgoSec). Tokens written after the count (when Claude goes on after a stop) are counted with the next message.
#
# SEAM-392 (founder 2026-12-08: "time and tokens and its costing should be exact without any guessing") · What tied the
# turn to a task goes with it, ticket numbers only: askedTickets, those in the person's own message (message.sh's; the
# reply's are still in tickets, but never tie the turn to a task), and, from the count, commitTickets and branchTickets
# (usage.js says how they are read).

token="${CLAUDE_PLUGIN_OPTION_SEAMTRAIL_TOKEN:-$SEAMTRAIL_TOKEN}"
url="${CLAUDE_PLUGIN_OPTION_SEAMTRAIL_URL:-${SEAMTRAIL_URL:-https://mcp.seamtrail.com/mcp}}"
[ -n "$token" ] || exit 0
data="$CLAUDE_PLUGIN_DATA"
[ -n "$data" ] || exit 0
stopped=$(date +%s)
input=$(cat)
session=$(printf '%s' "$input" | grep -o '"session_id"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
[ -n "$session" ] || exit 0
log=$(printf '%s' "$input" | grep -o '"transcript_path"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
turn="$data/turn-$session.json"
# SEAM-325: SeamTrail is off in this chat: the message's end is not sent either, nor counted.
if [ -f "$data/off-$session" ]; then rm -f "$turn" "$data/usage-$session.json" "$data/usage-$session.next"; exit 0; fi
[ -s "$turn" ] || exit 0
# A second stop for the same message (a turn-end hook made Claude go on): not the real answer.
printf '%s' "$input" | grep -q '"stop_hook_active"[[:space:]]*:[[:space:]]*true' && exit 0
here=$(dirname "$0")

# node, else python3 — but not macOS's stand-in without the developer tools, which would open an install window.
js=""
command -v node >/dev/null 2>&1 && js=node
py=""
if [ -z "$js" ]; then
  py=$(command -v python3 2>/dev/null)
  if [ -n "$py" ] && [ "$(uname)" = Darwin ] && [ "$py" = /usr/bin/python3 ] && ! xcode-select -p >/dev/null 2>&1; then py=""; fi
fi

# The body {chat, messageId, asked, did, tickets, agentSec}, from node, else python3.
body=""
if [ -n "$js" ]; then
  body=$(printf '%s' "$input" | node -e '
    const fs = require("fs"), cp = require("child_process");
    const [file, dir] = process.argv.slice(1);
    let s = ""; process.stdin.on("data", (d) => (s += d)).on("end", () => {
      try {
        const d = JSON.parse(s), t = JSON.parse(fs.readFileSync(file, "utf8"));
        const chat = String(d.session_id || ""), id = String(t.messageId || "");
        if (!chat || !/^[A-Za-z0-9_-]{8,100}$/.test(id)) return;
        const keys = new Set(String(t.tickets || "").split(",").filter(Boolean));
        let did = null;
        const reply = typeof d.last_assistant_message === "string" ? d.last_assistant_message : "";
        if (/\S/.test(reply)) {
          try {
            const out = JSON.parse(String(cp.execFileSync(process.execPath, [dir + "/hint.js", dir + "/hint-rules.json"],
              { input: JSON.stringify({ session_id: chat, prompt: reply }), timeout: 3000 })));
            did = out.hint || null;
            for (const k of String(out.tickets || "").split(",").filter(Boolean)) keys.add(k);
          } catch (e) {}
        }
        const asked = typeof t.hint === "string" && t.hint ? t.hint : null;
        if (!asked && !did && !keys.size) return;
        const out = { chat, messageId: id, asked, did, tickets: [...keys].sort().join(","),
          askedTickets: t.fromPerson === false ? "" : String(t.tickets || "") };
        // SEAM-365: how long Claude worked on the message, from its start (message.sh) to this stop.
        if (Number.isFinite(t.startedAt) && t.startedAt > 0)
          out.agentSec = Math.max(0, Math.round(Date.now() / 1000) - Math.round(t.startedAt));
        process.stdout.write(JSON.stringify(out));
      } catch (e) {}
    });' "$turn" "$here" 2>/dev/null)
elif [ -n "$py" ]; then
    body=$(printf '%s' "$input" | "$py" -I -c '
import json, re, subprocess, sys, time
path, here = sys.argv[1], sys.argv[2]
try:
    d = json.load(sys.stdin)
    with open(path) as f:
        t = json.load(f)
except Exception:
    sys.exit(0)
chat, mid = str(d.get("session_id") or ""), str(t.get("messageId") or "")
if not chat or not re.fullmatch(r"[A-Za-z0-9_-]{8,100}", mid):
    sys.exit(0)
keys = {k for k in str(t.get("tickets") or "").split(",") if k}
did = None
reply = d.get("last_assistant_message")
if isinstance(reply, str) and reply.strip():
    try:
        out = json.loads(subprocess.run([sys.executable, "-I", here + "/hint.py", here + "/hint-rules.json"],
                                        input=json.dumps({"session_id": chat, "prompt": reply}),
                                        capture_output=True, text=True, timeout=3).stdout)
        did = out.get("hint") or None
        keys |= {k for k in str(out.get("tickets") or "").split(",") if k}
    except Exception:
        pass
asked = t.get("hint") if isinstance(t.get("hint"), str) and t.get("hint") else None
if asked or did or keys:
    out = {"chat": chat, "messageId": mid, "asked": asked, "did": did, "tickets": ",".join(sorted(keys)),
           "askedTickets": "" if t.get("fromPerson") is False else str(t.get("tickets") or "")}
    began = t.get("startedAt")
    if isinstance(began, (int, float)) and not isinstance(began, bool) and began > 0:
        out["agentSec"] = max(0, int(time.time() + 0.5) - int(began + 0.5))
    print(json.dumps(out, separators=(",", ":"), ensure_ascii=False))
' "$turn" "$here" 2>/dev/null)
fi
[ -n "$body" ] || exit 0

# Once per message: the id is marked sent before the call goes.
mid=$(printf '%s' "$body" | grep -o '"messageId"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
[ -n "$mid" ] || exit 0
sent="$data/turn-$session.sent"
[ "$(cat "$sent" 2>/dev/null)" = "$mid" ] && exit 0
printf '%s' "$mid" > "$sent" 2>/dev/null || exit 0

# In the background, its output nowhere, so the chat never waits for it. SEAM-365: first the tokens are added to the
# body (the body as it was when they cannot be counted).
tmp=$(mktemp 2>/dev/null) || exit 0
printf '%s' "$body" > "$tmp"
(
  merged=""
  if [ -n "$log" ]; then
    if [ -n "$js" ]; then
      merged=$(node "$here/usage.js" count "$data" "$session" "$log" "$tmp" "$stopped" 2>/dev/null)
    elif [ -n "$py" ]; then
      merged=$("$py" -I "$here/usage.py" count "$data" "$session" "$log" "$tmp" "$stopped" 2>/dev/null)
    fi
  fi
  case "$merged" in "{"*) printf '%s' "$merged" > "$tmp" ;; esac
  curl -s --max-time 5 -X POST "${url%/}/hook/turn" \
    -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary @"$tmp" -o /dev/null 2>/dev/null
  rm -f "$tmp"
) >/dev/null 2>&1 </dev/null &
exit 0
