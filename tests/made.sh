#!/bin/sh
# SEAM-410 · made.sh: after a step that made something with a link, Claude is reminded to ask its person whether to
# keep it in the chat's SeamTrail project (keep_links_and_choices), with the choices it made by itself. Fed sample
# PostToolUse inputs; needs python3 for the checks. Nothing leaves this computer.
here=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
P="$here/plugins/seamtrail"
DATA=$(mktemp -d)
export CLAUDE_PLUGIN_DATA="$DATA"
S=sess-410
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
trap 'rm -rf "$DATA"' EXIT

post() { # tool name, tool_input json, tool_response json, [session]
  printf '{"session_id":"%s","hook_event_name":"PostToolUse","tool_name":"%s","tool_input":%s,"tool_response":%s}' \
    "${4:-$S}" "$1" "$2" "$3" | sh "$P/scripts/made.sh"
}
says() { # output → the line for Claude, or nothing
  printf '%s' "$1" | python3 -I -c 'import json,sys; t=sys.stdin.read().strip(); print(json.loads(t)["hookSpecificOutput"]["additionalContext"] if t else "")'
}

# No project picked for the chat yet: nothing (SeamTrail asks for the project first).
out=$(post mcp__claude-artifacts__publish_version '{"title":"Login"}' '{"url":"https://claude.ai/artifact/AbC123"}')
if [ -z "$out" ]; then ok "no project picked for the chat: nothing"; else bad "no project: $out"; fi

printf '44444444-4444-4444-8444-444444444444\nCheckout v2\n' > "$DATA/project-$S"

# A design published: one line, valid JSON, naming the link, the project and what to call.
out=$(post mcp__claude-artifacts__publish_version '{"title":"Login"}' '{"url":"https://claude.ai/artifact/AbC123","version":"v1"}')
line=$(says "$out")
case "$line" in
  "SeamTrail: this step made something with a link: https://claude.ai/artifact/AbC123. At the end of your answer, ask your person once whether to keep it in the SeamTrail project \"Checkout v2\"; on yes, call keep_links_and_choices with it, together with the choices you made by yourself in this answer that nobody asked for. If they say no, never ask about it again.")
    ok "a published design: Claude is told to ask about it at the end of the answer, with its own choices" ;;
  *) bad "published design: $line" ;;
esac
printf '%s' "$out" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert d["hookSpecificOutput"]["hookEventName"]=="PostToolUse"' \
  && ok "the answer is the hook's JSON for Claude Code" || bad "not valid hook JSON"

# The same link again in this chat: nothing. In another chat: asked there too.
out=$(post mcp__claude-artifacts__publish_version '{}' '{"url":"https://claude.ai/artifact/AbC123"}')
if [ -z "$out" ]; then ok "the same link is never asked about twice in a chat"; else bad "asked twice: $out"; fi
printf '44444444-4444-4444-8444-444444444444\nCheckout v2\n' > "$DATA/project-other"
out=$(post mcp__claude-artifacts__publish_version '{}' '{"url":"https://claude.ai/artifact/AbC123"}' other)
case "$(says "$out")" in *"https://claude.ai/artifact/AbC123"*) ok "another chat is asked about it there" ;; *) bad "other chat: $out" ;; esac

# Tools that only read never count, whatever links they return.
for t in mcp__figma__get_design_context mcp__claude-artifacts__list_artifacts mcp__notion__search mcp__x__read_page mcp__x__fetch_url; do
  out=$(post "$t" '{}' '{"url":"https://www.figma.com/design/Zz/Read"}')
  if [ -n "$out" ]; then bad "$t counted as making something: $out"; fi
done
ok "reads (get, list, search, read, fetch) never count"

# SeamTrail's own tools: what they make is attached already (by any connection's prefix, the claude.ai one too).
for t in mcp__plugin_seamtrail_seamtrail__ask_seamtrail mcp__SeamTrail__make_change mcp__7211e336-bab7-4712-9751-ae88f4151898__keep_links_and_choices; do
  out=$(post "$t" '{}' '{"answer":"Created SEAM-9 https://example.atlassian.net/browse/SEAM-9"}')
  if [ -n "$out" ]; then bad "$t (SeamTrail's own) counted: $out"; fi
done
ok "SeamTrail's own tools never count"

# Several links: at most three named; this computer's own, SeamTrail's and trailing punctuation left out.
out=$(post mcp__figma__create_new_file '{}' '{"text":"Made https://www.figma.com/design/A1/Login. Also http://localhost:5173/x, https://seamtrail.com/p/1, https://claude.ai/artifact/B2, https://claude.ai/artifact/C3; https://claude.ai/artifact/D4"}')
line=$(says "$out")
case "$line" in
  *"made something with a link: https://www.figma.com/design/A1/Login, https://claude.ai/artifact/B2, https://claude.ai/artifact/C3. At the end"*)
    ok "at most three links, never this computer's own or SeamTrail's, no trailing dots or commas" ;;
  *) bad "several links: $line" ;;
esac
out=$(post mcp__figma__create_new_file '{}' '{"text":"https://claude.ai/artifact/D4"}')
case "$(says "$out")" in *"https://claude.ai/artifact/D4"*) ok "a link left out for the three-link limit is asked about later" ;; *) bad "D4 lost: $out" ;; esac

# Bash: a pull request made with gh, and a deploy; any other command never counts.
out=$(post Bash '{"command":"gh pr create --fill"}' '{"stdout":"https://github.com/acme/web/pull/212\n","stderr":""}')
case "$(says "$out")" in *"https://github.com/acme/web/pull/212"*) ok "a pull request made with gh pr create" ;; *) bad "gh pr create: $out" ;; esac
out=$(post Bash '{"command":"git push origin seam-410"}' '{"stdout":"","stderr":"remote: Create a pull request: https://github.com/acme/web/pull/new/seam-410"}')
if [ -z "$out" ]; then ok "git push's own \"create a pull request\" link is not something made"; else bad "git push counted: $out"; fi
out=$(post Bash '{"command":"curl -s https://example.com/api"}' '{"stdout":"https://example.com/other"}')
if [ -z "$out" ]; then ok "an ordinary command never counts"; else bad "curl counted: $out"; fi

# SeamTrail off in this chat: never.
: > "$DATA/off-$S"
out=$(post mcp__figma__create_new_file '{}' '{"text":"https://www.figma.com/design/E5/New"}')
if [ -z "$out" ]; then ok "a chat with SeamTrail off is never asked"; else bad "off chat: $out"; fi
rm -f "$DATA/off-$S"

# A project name SeamTrail escaped never shows its codes: the chat's project, unnamed.
printf '44444444-4444-4444-8444-444444444444\nPay \\"UPI\\" \\u00b7 Team\n' > "$DATA/project-$S"
out=$(post mcp__figma__create_new_file '{}' '{"text":"https://www.figma.com/design/F6/New"}')
case "$(says "$out")" in *"keep it in the chat's SeamTrail project; on yes"*) ok "an escaped project name is left out" ;; *) bad "escaped name: $out" ;; esac

# hooks.json runs it after every MCP tool and Bash.
python3 -I -c '
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]["PostToolUse"]
e = [x for x in h if any(c["command"].endswith("/scripts/made.sh") for c in x["hooks"])]
assert len(e) == 1 and e[0]["matcher"] == "^(mcp__.*|Bash)$", e
' "$P/hooks/hooks.json" && ok "hooks.json runs made.sh after every MCP tool and Bash" || bad "hooks.json entry"

[ "$fail" = 0 ] && echo "all made tests passed"
exit $fail
