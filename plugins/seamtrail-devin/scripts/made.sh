#!/bin/sh
# SeamTrail · after a step that made something with a link, in Devin (SEAM-410; founder 2026-12-08: "it should work
# with every agent .. not only claude code", "yes build step 2"). Notes, on this computer only, the links a step made (a
# design, a document, a page, a pull request), so that at the next message remind.sh hands the agent one line: ask your
# person whether to keep it in the chat's SeamTrail project (keep_links_and_choices), with the choices it made by
# itself. It speaks only at the next message, because Devin's message hook is the one known to hand text to the agent.
# Never for SeamTrail's own tools or for tools that only read; each link once per chat, at most three from one step.
# Nothing leaves this computer. Silent on any failure — a hook must never get in the way.

input=$(cat)
data="${PLUGIN_DATA:-${XDG_STATE_HOME:-$HOME/.local/state}/seamtrail/devin}"
session=$(printf '%s' "$input" | grep -o '"session_id"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
case "$session" in "" | *[!A-Za-z0-9_-]*) exit 0 ;; esac
tool=$(printf '%s' "$input" | grep -o '"tool_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/' | tr 'A-Z' 'a-z')
[ -n "$tool" ] || exit 0
# SeamTrail's own tools: what they make (a ticket, a page) is attached already.
case "$tool" in *seamtrail*) exit 0 ;; esac
base=${tool##*__}
base=${base##*/}
case "$base" in
  remember | resolve | settle_question | widen_memory | ask_seamtrail | make_change | undo_change | \
  keep_links_and_choices | set_chat_project | list_projects | project_context | get_project | get_chain | \
  ticket_details | search_memory | check_connection | open_seamtrail) exit 0 ;;
esac
made=""
case "$base" in
  # A command line: only commands that make something with a web address (a pull request, a gist, a release, a deploy).
  *bash* | *shell* | exec_command | *terminal* | run_command | execute_command)
    case "$input" in
      *"gh pr create"* | *"gh gist create"* | *"gh release create"* | *"gh repo create"* | *"gh issue create"* | \
        *"vercel"* | *"netlify deploy"* | *"wrangler deploy"* | *"wrangler pages deploy"* | *"firebase deploy"* | \
        *"fly deploy"* | *"surge "*) made=1 ;;
    esac
    ;;
  # A tool that only reads never counts; one that makes something, by its name.
  get_* | get | list* | search* | read* | fetch* | find* | query* | describe* | guide* | whoami* | *_status | \
    *_get_* | *_list_* | *_search* | *_read_* | *_fetch* | *_find_* | *_query*) ;;
  *create* | *publish* | *new_* | *upload* | *add_* | *save* | *post* | *generate* | *render* | *import* | \
    *export* | *share* | *duplicate* | *copy* | *deploy* | *compose* | *make* | *write*) made=1 ;;
esac
[ -n "$made" ] || exit 0

# The links in the step's answer: web addresses only, never this computer's own, never SeamTrail's.
links=$(printf '%s' "$input" | grep -oE 'https?://[A-Za-z0-9._~:/?#@!$&*+,;=%-]+' | sed 's/[.,;:]*$//' \
  | grep -vE '^https?://(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\])([:/]|$)|^https?://[^/]*\.local([:/]|$)|^https?://([^/]*\.)?seamtrail\.com([:/]|$)' \
  | awk '!seen[$0]++')
[ -n "$links" ] || exit 0
mkdir -p "$data" 2>/dev/null || exit 0
find "$data" \( -name 'made-seen-*' -o -name 'made-new-*' \) -mtime +1 -exec rm -f {} + 2>/dev/null
n=0
for l in $links; do
  grep -qxF "$l" "$data/made-seen-$session" 2>/dev/null && continue
  [ "$n" -ge 3 ] && break
  printf '%s\n' "$l" >> "$data/made-seen-$session"
  printf '%s\n' "$l" >> "$data/made-new-$session"
  n=$((n + 1))
done
exit 0
