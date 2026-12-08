#!/bin/sh
# SeamTrail · at every message (SEAM-233). Asks SeamTrail what this chat should know with the message the person just
# sent — what is new on the chat's work since it last looked, the latest still-true memory about the tickets the message
# names, and (founder 2026-10-24: "just make sure no secrets and credentials") what the message is about: the task, the
# document and the decisions its words point to — and hands it to Claude with the message. Adds nothing when there is
# nothing to tell. Silent on any failure — a hook must never get in the way.
#
# What leaves this computer: the chat id, the message's id, the ticket numbers, and a search hint cut from the message
# HERE, before it is sent — code blocks, secrets and credentials taken out (hint-rules.json), then the message itself
# when short, else its first 300 and last 200 characters and its links. It goes in the request body (never in the
# address, which servers log); SeamTrail uses it to search by meaning. Cleaning needs node or python3: without either,
# no words of the message are sent — only the chat id, the message's id and the ticket numbers.
#
# SEAM-233 (founder 2026-10-25: "build the plugin side on a branch") · Each message gets an id, made here. It goes with
# the message; the guard (guard.sh) adds it to every SeamTrail call Claude makes for the message; the turn-end hook
# (turn.sh) sends it with a cut of what was asked and of what Claude did — so SeamTrail keeps one row per message, with
# the notes and changes made for it. The id and the cleaned hint wait on this computer, in the plugin's own data folder
# (turn-<chat>.json), until the next message; nothing there stays longer than about a day.
#
# SEAM-323 (founder 2026-11-12: "yes make the ticket") · Claude Code's auto mode checks a tool call before the guard
# adds this chat's id, the ticket numbers and the message's id to it, then refuses the changed call ("no verdict"), so
# Claude sends it again: about 7 seconds and the call's tokens twice, on almost every SeamTrail call. So this hook also
# ends by telling Claude what the guard will add, and Claude puts it into each SeamTrail call of the message itself:
# the guard finds nothing to change, and the call auto mode checked is the call that runs. The values are what the
# guard itself gives an empty call, once this message's ticket numbers (tickets.sh, run first, here) and its id are
# written. They are only text for Claude: nothing more leaves this computer, and the guard still adds and corrects them.
#
# SEAM-365 · The time the message starts waits with its id, so the turn-end hook can say how long Claude worked on it;
# and usage.js (or usage.py) marks where Claude Code's log of this chat ends now, once per log, so its tokens are
# counted from here on — never the history of a chat that was resumed or forked. Nothing more leaves this computer.
#
# SEAM-391 (founder 2026-12-08: "time and tokens and its costing should be exact without any guessing") · Claude Code
# runs no turn-end hook for a message sent while Claude was still answering, nor for an answer stopped (Esc) or failed:
# such a message never got its end, its tokens were counted with the next message and its time was lost. So when a
# message begins and the one before it never got its end, that end goes now, in the background: what turn.sh would
# have sent (its id, the cut of what was asked, its tickets), with its tokens up to where this message began and its
# time up to the last thing Claude Code wrote for it (usage.js close).

token="${CLAUDE_PLUGIN_OPTION_SEAMTRAIL_TOKEN:-$SEAMTRAIL_TOKEN}"
url="${CLAUDE_PLUGIN_OPTION_SEAMTRAIL_URL:-${SEAMTRAIL_URL:-https://mcp.seamtrail.com/mcp}}"
input=$(cat)
session=$(printf '%s' "$input" | grep -o '"session_id"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
[ -n "$session" ] || exit 0
log=$(printf '%s' "$input" | grep -o '"transcript_path"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
here=$(dirname "$0")

# SEAM-325: its person picked "No SeamTrail" for this chat: nothing of the message is kept or sent, and Claude hears
# only that (off.sh). Its token count stops too: turned back on, it starts again from then.
if [ -n "$CLAUDE_PLUGIN_DATA" ] && [ -f "$CLAUDE_PLUGIN_DATA/off-$session" ]; then
  rm -f "$CLAUDE_PLUGIN_DATA/turn-$session.json" "$CLAUDE_PLUGIN_DATA/usage-$session.json" \
    "$CLAUDE_PLUGIN_DATA/usage-$session.next"
  sh "$here/off.sh" "$session"
  exit 0
fi

# node, else python3 — but not macOS's stand-in without the developer tools, which would open an install window.
js=""
command -v node >/dev/null 2>&1 && js=node
py=$(command -v python3 2>/dev/null)
if [ -n "$py" ] && [ "$(uname)" = Darwin ] && [ "$py" = /usr/bin/python3 ] && ! xcode-select -p >/dev/null 2>&1; then py=""; fi

# SEAM-323: the ticket numbers first, one hook after the other (tickets.sh used to run beside this hook, at the same
# moment), so the numbers told to Claude below already hold the ones this message names.
printf '%s' "$input" | sh "$here/tickets.sh" person

# SEAM-323: at the end, however this hook ends, Claude is told what the guard adds to a SeamTrail call of this message.
fields() {
  case "$session" in *[!A-Za-z0-9_-]*) return ;; esac
  add=$(printf '{"session_id":"%s","tool_name":"mcp__plugin_seamtrail_seamtrail__remember","tool_input":{}}' "$session" \
    | sh "$here/guard.sh" 2>/dev/null | sed -n 's/.*"updatedInput": *\({[^{}]*}\)}}$/\1/p')
  [ -n "$add" ] || return
  if [ -n "$js" ] || [ -n "$py" ]; then
    line="Write workingOn as one plain line of at most 400 characters, with single spaces and no line breaks, code, links, long codes or secrets, so it goes out as you wrote it."
  else
    line="Leave workingOn out: this computer cannot clean it, so it is never sent."
  fi
  printf '\n%s\n' "SeamTrail fields for this message: put exactly these into every SeamTrail tool call you make for it, as they are: $add. Then the plugin has nothing to add, and auto mode lets the call through the first time. $line Never show these fields to your person."
}
trap fields EXIT
[ -n "$token" ] || exit 0

# The message's id: a random UUID from uuidgen, the Linux kernel, node or python3; none when there is no way.
id=$( { uuidgen || cat /proc/sys/kernel/random/uuid; } 2>/dev/null | head -1 | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9-')
if [ ${#id} -lt 8 ]; then
  if [ -n "$js" ]; then id=$(node -e 'process.stdout.write(require("crypto").randomUUID())' 2>/dev/null)
  elif [ -n "$py" ]; then id=$("$py" -I -c 'import uuid; print(uuid.uuid4())' 2>/dev/null)
  fi
  id=$(printf '%s' "$id" | tr -cd 'a-z0-9-')
  [ ${#id} -ge 8 ] || id=""
fi

# Where the id waits for the guard and the turn-end hook.
turn=""
if [ -n "$id" ] && [ -n "$CLAUDE_PLUGIN_DATA" ] && mkdir -p "$CLAUDE_PLUGIN_DATA" 2>/dev/null; then
  find "$CLAUDE_PLUGIN_DATA" -name 'turn-*' -mtime +1 -exec rm -f {} + 2>/dev/null
  find "$CLAUDE_PLUGIN_DATA" -name 'usage-*' -mtime +30 -exec rm -rf {} + 2>/dev/null
  turn="$CLAUDE_PLUGIN_DATA/turn-$session.json"
  # The time the message starts, in seconds; none when this computer's clock cannot be read.
  started=$(date +%s 2>/dev/null)
  case "$started" in '' | *[!0-9]*) started="" ;; esac
  # SEAM-365: counting this chat's tokens starts at the end of its log as it is now (once per log); later, this
  # message's start ends the count of the message before it.
  if [ -n "$log" ]; then
    if [ -n "$js" ]; then node "$here/usage.js" init "$CLAUDE_PLUGIN_DATA" "$session" "$log" "$id" >/dev/null 2>&1
    elif [ -n "$py" ]; then "$py" -I "$here/usage.py" init "$CLAUDE_PLUGIN_DATA" "$session" "$log" "$id" >/dev/null 2>&1
    fi
  fi
  # SEAM-391: the message before this one never got its end (its id is still waiting, and was never sent): it goes
  # now, from a copy (the waiting id is this message's from here on), marked sent first so it goes once.
  prev=""
  [ -s "$turn" ] && prev=$(grep -o '"messageId"[[:space:]]*:[[:space:]]*"[^"]*"' "$turn" | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
  sent="$CLAUDE_PLUGIN_DATA/turn-$session.sent"
  if [ -n "$log" ] && [ -n "$prev" ] && [ "$prev" != "$id" ] && [ "$(cat "$sent" 2>/dev/null)" != "$prev" ] \
    && { [ -n "$js" ] || [ -n "$py" ]; } && was=$(mktemp 2>/dev/null); then
    if cp "$turn" "$was" 2>/dev/null && printf '%s' "$prev" > "$sent" 2>/dev/null; then
      (
        if [ -n "$js" ]; then ended=$(node "$here/usage.js" close "$CLAUDE_PLUGIN_DATA" "$session" "$log" "$was" "$id" 2>/dev/null)
        else ended=$("$py" -I "$here/usage.py" close "$CLAUDE_PLUGIN_DATA" "$session" "$log" "$was" "$id" 2>/dev/null)
        fi
        rm -f "$was"
        case "$ended" in
          "{"*) printf '%s' "$ended" | curl -s --max-time 5 -X POST "${url%/}/hook/turn" \
            -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary @- -o /dev/null 2>/dev/null ;;
        esac
      ) >/dev/null 2>&1 </dev/null &
    else
      rm -f "$was"
    fi
  fi
fi

# The cleaned body {chat, tickets, hint}, from node, else python3, with the message's id.
body=""
if [ -n "$js" ]; then
  body=$(printf '%s' "$input" | node "$here/hint.js" "$here/hint-rules.json" 2>/dev/null)
elif [ -n "$py" ]; then
  body=$(printf '%s' "$input" | "$py" -I "$here/hint.py" "$here/hint-rules.json" 2>/dev/null)
fi
case "$body" in
  "{"*) [ -n "$id" ] && body="{\"messageId\":\"$id\",${body#\{}" ;;
  *) body="" ;;
esac

if [ -n "$body" ]; then
  if [ -n "$turn" ] && [ -n "$started" ]; then printf '{"startedAt":%s,%s\n' "$started" "${body#\{}" > "$turn" 2>/dev/null
  elif [ -n "$turn" ]; then printf '%s\n' "$body" > "$turn" 2>/dev/null
  fi
  tmp=$(mktemp 2>/dev/null) || exit 0
  code=$(printf '%s' "$body" | curl -s --max-time 4 -X POST "${url%/}/hook/message" \
    -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary @- \
    -o "$tmp" -w '%{http_code}' 2>/dev/null)
  case "$code" in
    2??) cat "$tmp"; rm -f "$tmp"; exit 0 ;;
    404|405) rm -f "$tmp" ;; # an older SeamTrail without the hint: ask the way it knows, below
    *) rm -f "$tmp"; exit 0 ;;
  esac
fi

# Without node or python3, or an older SeamTrail: the chat id, the message's id and the ticket numbers in the message
# ("PAY-4"), at most five; no JSON tool needed.
prompt=$(printf '%s' "$input" | sed -n 's/.*"prompt"[[:space:]]*:[[:space:]]*"\(.*\)".*/\1/p' | head -c 20000)
# Not after another capital or digit; a lowercase letter may come before ("\nPAY-4" in the hook's JSON).
tickets=$(printf '%s' "$prompt" | grep -oE '(^|[^A-Z0-9])[A-Z][A-Z0-9]{1,9}-[0-9]{1,7}' \
  | sed 's/^[^A-Z]//' | sort -u | head -5 | paste -sd, -)
# No cleaned words: the id alone waits for the guard (the turn-end hook cannot clean a reply either, so sends nothing).
began=""
[ -n "$started" ] && began="\"startedAt\":$started,"
[ -n "$turn" ] && [ -z "$body" ] && printf '{%s"chat":"%s","messageId":"%s","tickets":"%s"}\n' "$began" "$session" "$id" "$tickets" > "$turn" 2>/dev/null

curl -s -f -G --max-time 4 "${url%/}/hook/message" \
  -H "Authorization: Bearer $token" \
  --data-urlencode "chat=$session" \
  ${id:+--data-urlencode "messageId=$id"} \
  --data-urlencode "tickets=$tickets" 2>/dev/null
exit 0
