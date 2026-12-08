#!/bin/sh
# SeamTrail · chat start (SEAM-215, SEAM-230, SEAM-228, SEAM-273). Registers this chat with SeamTrail (its id, name,
# folder and this plugin's version), so the chat id the guard adds to SeamTrail calls is believed, and SeamTrail can say
# when a newer plugin is out. SeamTrail answers with plain text, which Claude Code adds to the chat: the context of the
# project the person picked for this chat, or, not picked yet, the question Claude asks at the first message ("Which
# SeamTrail project is this chat for?" — the git remote and branch only order its options).
# It also keeps, on this computer, the chat's project, so the turn-end check (stop.sh) names it — or stays quiet.
# Silent on any failure — a hook must never get in the way.
#
# SEAM-391 (founder 2026-12-08: "time and tokens and its costing should be exact without any guessing") · At most every
# six hours, at a chat's start, in the background: SeamTrail lists this person's chats with messages whose numbers never
# came (sent while Claude was still answering, stopped, failed, or from a plugin before it counted them), and usage.js
# (or usage.py) counts each such chat again from Claude Code's own log on this computer, so SeamTrail can fill them and
# give tokens counted with a later message back to their own. What leaves this computer: numbers only — chat and
# message ids, each model's tokens, how long Claude worked — never a word. A chat whose log is not here stays as it is.

token="${CLAUDE_PLUGIN_OPTION_SEAMTRAIL_TOKEN:-$SEAMTRAIL_TOKEN}"
url="${CLAUDE_PLUGIN_OPTION_SEAMTRAIL_URL:-${SEAMTRAIL_URL:-https://mcp.seamtrail.com/mcp}}"
input=$(cat)
data="$CLAUDE_PLUGIN_DATA"

session=$(printf '%s' "$input" | grep -o '"session_id"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
# SEAM-230: the chat's custom name, when it has one, so SeamTrail can show the person which chat a note came from.
title=$(printf '%s' "$input" | grep -o '"session_title"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
# A new (or resumed) chat starts clean: nothing saved yet, no project known yet.
if [ -n "$data" ] && [ -n "$session" ]; then rm -f "$data/saved-$session" "$data/project-$session"; fi
# SEAM-325: its person picked "No SeamTrail" for this chat: nothing is sent, and Claude hears only that.
if [ -n "$data" ] && [ -n "$session" ] && [ -f "$data/off-$session" ]; then
  sh "$(dirname "$0")/off.sh" "$session"
  exit 0
fi

[ -z "$token" ] && exit 0
dir="${CLAUDE_PROJECT_DIR:-$PWD}"
remote=$(git -C "$dir" remote get-url origin 2>/dev/null)
branch=$(git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null)
# SEAM-273: this plugin's own version, from its manifest, so SeamTrail can tell this chat when a newer one is out.
root="${CLAUDE_PLUGIN_ROOT:-$(dirname "$0")/..}"
version=$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([0-9.]*\)".*/\1/p' "$root/.claude-plugin/plugin.json" 2>/dev/null | head -1)

tmp=$(mktemp -d 2>/dev/null) || exit 0
if curl -s -f -G --max-time 10 "${url%/}/hook/start" \
  -H "Authorization: Bearer $token" \
  --data-urlencode "remote=$remote" \
  --data-urlencode "branch=$branch" \
  --data-urlencode "chat=$session" \
  --data-urlencode "chatName=$title" \
  --data-urlencode "folder=$dir" \
  --data-urlencode "version=$version" \
  -D "$tmp/headers" -o "$tmp/body" 2>/dev/null; then
  # SEAM-325: SeamTrail says the chat is off (picked on another computer, or a named chat after /clear): it is kept off
  # here too, and Claude hears the line made on this computer.
  if [ -n "$data" ] && [ -n "$session" ] && grep -qi '^x-seamtrail-off:[[:space:]]*1' "$tmp/headers"; then
    mkdir -p "$data" && : > "$data/off-$session"
    sh "$(dirname "$0")/off.sh" "$session"
    rm -rf "$tmp"
    exit 0
  fi
  cat "$tmp/body"
  project=$(grep -i '^x-seamtrail-project:' "$tmp/headers" | head -1 | sed 's/^[^:]*:[[:space:]]*//' | tr -d '\r')
  name=$(grep -i '^x-seamtrail-project-name:' "$tmp/headers" | head -1 | sed 's/^[^:]*:[[:space:]]*//' | tr -d '\r')
  if [ -n "$data" ] && [ -n "$session" ] && [ -n "$project" ]; then
    mkdir -p "$data" && printf '%s\n%s\n' "$project" "$name" > "$data/project-$session"
  fi
fi
rm -rf "$tmp"

# SEAM-391: the fill, at most every six hours (marked before it runs, so two chats starting together run it once).
log=$(printf '%s' "$input" | grep -o '"transcript_path"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
mark="$data/fill-at"
if [ -n "$data" ] && [ -n "$log" ] && { [ ! -f "$mark" ] || [ -n "$(find "$mark" -mmin +360 2>/dev/null)" ]; }; then
  here=$(dirname "$0")
  # node, else python3 — but not macOS's stand-in without the developer tools, which would open an install window.
  js=""
  command -v node >/dev/null 2>&1 && js=node
  py=""
  if [ -z "$js" ]; then
    py=$(command -v python3 2>/dev/null)
    if [ -n "$py" ] && [ "$(uname)" = Darwin ] && [ "$py" = /usr/bin/python3 ] && ! xcode-select -p >/dev/null 2>&1; then py=""; fi
  fi
  if { [ -n "$js" ] || [ -n "$py" ]; } && mkdir -p "$data" 2>/dev/null && : > "$mark" 2>/dev/null; then
    (
      gaps=$(mktemp 2>/dev/null) || exit 0
      out=$(mktemp 2>/dev/null) || { rm -f "$gaps"; exit 0; }
      # SEAM-392: ?ties=1 — also the chats whose turns were never read for what they did (commits, branch, asked).
      if curl -s -f --max-time 10 "${url%/}/hook/turns/gaps?ties=1" -H "Authorization: Bearer $token" -o "$gaps" 2>/dev/null \
        && grep -q '"messages"' "$gaps"; then
        if [ -n "$js" ]; then nice node "$here/usage.js" fill "$data" "$log" "$gaps" > "$out" 2>/dev/null
        else nice "$py" -I "$here/usage.py" fill "$data" "$log" "$gaps" > "$out" 2>/dev/null
        fi
        # One chat a line, read from a file (a long line read from a pipe goes a byte at a time).
        while IFS= read -r line; do
          case "$line" in
            "{"*) printf '%s' "$line" | curl -s --max-time 10 -X POST "${url%/}/hook/turns/fill" \
              -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary @- -o /dev/null 2>/dev/null ;;
          esac
        done < "$out"
      fi
      rm -f "$gaps" "$out"
    ) >/dev/null 2>&1 </dev/null &
  fi
fi
exit 0
