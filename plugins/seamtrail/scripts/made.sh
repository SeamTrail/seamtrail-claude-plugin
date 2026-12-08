#!/bin/sh
# SeamTrail · after a step that made something with a link (SEAM-410; founder 2026-12-08: "if there are made through
# seamtrail .. it should be asked to store in the current project of chat"). When a tool call made a design, a
# document, a page or a pull request and its answer holds the link, Claude is reminded, right then, to ask its person
# at the end of the answer whether to keep it in the chat's SeamTrail project (keep_links_and_choices), with the
# choices it made by itself. SeamTrail itself also asks this on every answer; this is the nudge at the moment it
# happens, so a link made in a turn with no SeamTrail call is not missed.
#
# Only in a chat whose person picked a SeamTrail project; never in a chat with SeamTrail off; never for SeamTrail's
# own tools (what they make is already in SeamTrail) or for tools that only read; each link once per chat. Nothing
# leaves this computer: it only adds a line for Claude. Silent on any failure — a hook must never get in the way.

input=$(cat)
data="$CLAUDE_PLUGIN_DATA"
[ -n "$data" ] || exit 0
session=$(printf '%s' "$input" | grep -o '"session_id"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
case "$session" in "" | *[!A-Za-z0-9_-]*) exit 0 ;; esac
[ -f "$data/off-$session" ] && exit 0
project=$(sed -n 1p "$data/project-$session" 2>/dev/null)
case "$project" in "" | ask | *[!0-9a-fA-F-]*) exit 0 ;; esac
name=$(sed -n 2p "$data/project-$session" 2>/dev/null)
case "$name" in *[!A-Za-z0-9\ _.,:\(\)-]* | "") where="the chat's SeamTrail project" ;; *) where="the SeamTrail project \"$name\"" ;; esac

tool=$(printf '%s' "$input" | grep -o '"tool_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
base=${tool##*__}
# SeamTrail's own tools: what they make (a ticket, a page) is attached already.
case "$base" in
  remember | resolve | settle_question | widen_memory | ask_seamtrail | make_change | undo_change | \
  keep_links_and_choices | set_chat_project | list_projects | project_context | get_project | get_chain | \
  ticket_details | search_memory | search | fetch | check_connection | open_seamtrail) exit 0 ;;
esac
made=""
case "$tool" in
  mcp__*)
    # A tool that makes something, by its name; one that only reads never counts.
    lower=$(printf '%s' "$base" | tr 'A-Z' 'a-z')
    case "$lower" in
      get_* | get | list* | search* | read* | fetch* | find* | query* | describe* | guide* | whoami* | *_status) ;;
      *create* | *publish* | *new_* | *upload* | *add_* | *save* | *post* | *generate* | *render* | *import* | \
        *export* | *share* | *duplicate* | *copy* | *deploy* | *compose* | *make* | *write*) made=1 ;;
    esac
    ;;
  Bash)
    # Commands that make something with a web address: a pull request, a gist, a release, a deploy.
    cmd=$(printf '%s' "$input" | grep -o '"command"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1)
    case "$cmd" in
      *"gh pr create"* | *"gh gist create"* | *"gh release create"* | *"gh repo create"* | *"gh issue create"* | \
        *"vercel"* | *"netlify deploy"* | *"wrangler deploy"* | *"wrangler pages deploy"* | *"firebase deploy"* | \
        *"fly deploy"* | *"surge "*) made=1 ;;
    esac
    ;;
esac
[ -n "$made" ] || exit 0

# The links in the step's answer: web addresses only, never this computer's own, never SeamTrail's.
links=$(printf '%s' "$input" | grep -oE 'https?://[A-Za-z0-9._~:/?#@!$&*+,;=%-]+' | sed 's/[.,;:]*$//' \
  | grep -vE '^https?://(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\])([:/]|$)|^https?://[^/]*\.local([:/]|$)|^https?://([^/]*\.)?seamtrail\.com([:/]|$)' \
  | awk '!seen[$0]++')
[ -n "$links" ] || exit 0
mkdir -p "$data" 2>/dev/null || exit 0
find "$data" -name 'made-*' -mtime +1 -exec rm -f {} + 2>/dev/null
new=""
n=0
for l in $links; do
  grep -qxF "$l" "$data/made-$session" 2>/dev/null && continue
  [ "$n" -ge 3 ] && break
  printf '%s\n' "$l" >> "$data/made-$session"
  n=$((n + 1))
  new="${new:+$new, }$l"
done
[ -n "$new" ] || exit 0

line="SeamTrail: this step made something with a link: $new. At the end of your answer, ask your person once whether to keep it in $where; on yes, call keep_links_and_choices with it, together with the choices you made by yourself in this answer that nobody asked for. If they say no, never ask about it again."
# The line goes to Claude as JSON: no character in it needs escaping but a quote or a backslash.
esc=$(printf '%s' "$line" | sed 's/\\/\\\\/g; s/"/\\"/g')
printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"%s"}}\n' "$esc"
exit 0
