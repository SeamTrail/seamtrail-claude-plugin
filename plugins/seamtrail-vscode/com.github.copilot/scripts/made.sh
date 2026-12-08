#!/bin/sh
# SeamTrail · after a step that made something with a link, in VS Code (SEAM-410; founder 2026-12-08: "it should work
# with every agent .. not only claude code", "yes build step 2"). The other plugins remind at the next message; VS Code
# drops what a config-file userPromptSubmitted hook prints (GitHub's Copilot hooks reference, read 8 Dec 2026), so this
# one speaks right after the step, as postToolUse allows: the Copilot harness reads a top-level additionalContext, the
# older Local harness hookSpecificOutput — a snake_case payload gets both, as start.sh answers. When a step made
# something (a design, a document, a page, a pull request) and its answer holds the link, the agent is told to ask its
# person, at the end of its answer, whether to keep it in the chat's SeamTrail project (keep_links_and_choices), with
# the choices it made by itself. Never for SeamTrail's own tools or for tools that only read; each link once per chat;
# at most three named at a time. Nothing leaves this computer. Silent on any failure — a hook must never get in the way.

input=$(cat)
. "$(dirname "$0")/lib.sh"
case "$session" in "" | *[!A-Za-z0-9_-]*) exit 0 ;; esac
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
  *bash* | *shell* | *terminal* | run_command | execute_command)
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
find "$data" -name 'made-seen-*' -mtime +1 -exec rm -f {} + 2>/dev/null
new=""
n=0
for l in $links; do
  grep -qxF "$l" "$data/made-seen-$session" 2>/dev/null && continue
  [ "$n" -ge 3 ] && break
  printf '%s\n' "$l" >> "$data/made-seen-$session"
  n=$((n + 1))
  new="${new:+$new, }$l"
done
[ -n "$new" ] || exit 0

text=$(printf '%s' "SeamTrail: this step made something with a link: $new. At the end of your answer, ask your person once whether to keep it in the SeamTrail project this chat works on (ask which, if you do not know it); on yes, call keep_links_and_choices with it, together with the choices you made by yourself in this answer that nobody asked for. If they say no, never ask about it again." | json_string)
if camel; then
  printf '{"additionalContext":%s}\n' "$text"
else
  printf '{"additionalContext":%s,"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":%s}}\n' "$text" "$text"
fi
exit 0
