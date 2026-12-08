#!/bin/sh
# SEAM-410 step 2 · Codex, Devin, Gemini CLI and Kiro: made.sh notes (silently, after each step) the links a step made;
# at the next message remind.sh hands the agent one line: ask your person whether to keep it in the chat's SeamTrail
# project. Fed sample hook inputs; needs python3 for the hook-file checks. Nothing leaves this computer.
here=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
S=sess-410
PROJECT='44444444-4444-4444-8444-444444444444'

# app | made.sh | remind.sh | the data folder its scripts use under $T | an MCP tool that makes | one that reads | its shell tool
for row in \
  "codex|plugins/seamtrail-codex/scripts|plugins/seamtrail-codex/scripts|pd/codex|mcp__claude-artifacts__publish_version|mcp__figma__get_design_context|shell" \
  "devin|plugins/seamtrail-devin/scripts|plugins/seamtrail-devin/scripts|pd/devin|mcp__figma__create_new_file|mcp__notion__search|Bash" \
  "gemini|plugins/seamtrail-gemini/scripts|plugins/seamtrail-gemini/scripts|xdg/seamtrail/gemini|mcp_figma_create_new_file|mcp_figma_get_design_context|run_shell_command" \
  "kiro|plugins/seamtrail-kiro/kiro/seamtrail|plugins/seamtrail-kiro/kiro/seamtrail|xdg/seamtrail/kiro|figma/create_new_file|figma/get_design_context|execute_bash"; do
  IFS='|' read -r app mdir rdir dsub make read shell <<EOF
$row
EOF
  data="$T/$app-$dsub"
  run_made() { # tool, tool_input json, tool_response json, [session]
    printf '{"session_id":"%s","hook_event_name":"PostToolUse","tool_name":"%s","tool_input":%s,"tool_response":%s}' \
      "${4:-$S}" "$1" "$2" "$3" \
      | PLUGIN_DATA="$T/$app-pd/$app" XDG_STATE_HOME="$T/$app-xdg" sh "$here/$mdir/made.sh"
  }
  remind() { sh "$here/$rdir/remind.sh" "$data" "${1:-$S}"; }
  mkdir -p "$data"
  printf '%s\nCheckout v2\n' "$PROJECT" > "$data/project-$S"

  # A design made: nothing said now; at the next message, one line, once.
  out=$(run_made "$make" '{"title":"Login"}' '{"content":[{"type":"text","text":"Published at https://claude.ai/artifact/AbC123."}]}')
  [ -z "$out" ] && [ "$(cat "$data/made-new-$S" 2>/dev/null)" = "https://claude.ai/artifact/AbC123" ] \
    && ok "$app: a made link is noted silently after the step" || bad "$app: made.sh said '$out' or noted $(cat "$data/made-new-$S" 2>/dev/null)"
  line=$(remind)
  case "$line" in
    "SeamTrail: in your last answer you made something with a link: https://claude.ai/artifact/AbC123. Ask your person once whether to keep it in the SeamTrail project \"Checkout v2\"; on yes, call keep_links_and_choices with it, together with the choices you made by yourself that nobody asked for. If they say no, never ask about it again."*)
      ok "$app: the next message asks about it, naming the project and keep_links_and_choices" ;;
    *) bad "$app: remind said: $line" ;;
  esac
  [ -z "$(remind)" ] && ok "$app: asked once" || bad "$app: asked twice"

  # The same link again in this chat: never noted again.
  run_made "$make" '{}' '{"url":"https://claude.ai/artifact/AbC123"}' > /dev/null
  [ ! -s "$data/made-new-$S" ] && ok "$app: the same link is never asked about twice" || bad "$app: noted again"

  # Reads and SeamTrail's own tools never count.
  run_made "$read" '{}' '{"url":"https://www.figma.com/design/R1/Read"}' > /dev/null
  run_made "mcp__seamtrail__ask_seamtrail" '{}' '{"answer":"Created SEAM-9 https://example.atlassian.net/browse/SEAM-9"}' > /dev/null
  [ ! -s "$data/made-new-$S" ] && ok "$app: reads and SeamTrail's own tools never count" || bad "$app: noted $(cat "$data/made-new-$S")"

  # A pull request made on the command line, whatever shape the app gives the command in.
  run_made "$shell" '{"command":["bash","-lc","gh pr create --fill"]}' '{"output":"https://github.com/acme/web/pull/212\n"}' > /dev/null
  grep -qxF "https://github.com/acme/web/pull/212" "$data/made-new-$S" 2>/dev/null \
    && ok "$app: gh pr create in its shell tool ($shell) is noted" || bad "$app: pull request not noted"
  run_made "$shell" '{"command":"curl -s https://example.com/api"}' '{"output":"https://example.com/other"}' > /dev/null
  grep -qxF "https://example.com/other" "$data/made-new-$S" 2>/dev/null && bad "$app: an ordinary command counted" || ok "$app: an ordinary command never counts"

  # SeamTrail off in this chat, or no project picked: never asked; the noted links are dropped.
  : > "$data/off-$S"
  [ -z "$(remind)" ] && [ ! -f "$data/made-new-$S" ] && ok "$app: a chat with SeamTrail off is never asked" || bad "$app: off chat asked"
  rm -f "$data/off-$S"
  run_made "$make" '{}' '{"url":"https://www.figma.com/design/N2/New"}' other > /dev/null
  [ -z "$(remind other)" ] && ok "$app: a chat with no project picked is not asked" || bad "$app: no-project chat asked"

  # At most three links from one step.
  run_made "$make" '{}' '{"text":"https://a.example/1 https://a.example/2 https://a.example/3 https://a.example/4"}' > /dev/null
  [ "$(wc -l < "$data/made-new-$S" | tr -d ' ')" = 3 ] && ok "$app: at most three links from one step" || bad "$app: $(wc -l < "$data/made-new-$S") links noted"
  rm -f "$data/made-new-$S"
done

# VS Code drops what its message hook prints, so its made.sh speaks right after the step: the Copilot harness (camelCase)
# reads a top-level additionalContext; a snake_case payload (the older Local harness) gets hookSpecificOutput too.
V="$here/plugins/seamtrail-vscode/com.github.copilot/scripts/made.sh"
vs() { COPILOT_PLUGIN_DATA="$T/vscode" sh "$V"; }
out=$(printf '{"sessionId":"%s","toolName":"mcp_figma_create_new_file","toolArgs":{"name":"Login"},"toolResult":{"resultType":"success","textResultForLlm":"Made https://www.figma.com/design/V1/Login"}}' "$S" | vs)
printf '%s' "$out" | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read())
assert set(d) == {"additionalContext"}, d
t = d["additionalContext"]
assert t.startswith("SeamTrail: this step made something with a link: https://www.figma.com/design/V1/Login. At the end of your answer, ask your person once whether to keep it in the SeamTrail project this chat works on (ask which, if you do not know it); on yes, call keep_links_and_choices with it"), t
' && ok "vscode: the Copilot harness gets a top-level additionalContext right after the step" || bad "vscode camelCase: $out"
out=$(printf '{"sessionId":"%s","toolName":"mcp_figma_create_new_file","toolResult":{"textResultForLlm":"https://www.figma.com/design/V1/Login"}}' "$S" | vs)
[ -z "$out" ] && ok "vscode: the same link is never asked about twice" || bad "vscode asked twice: $out"
out=$(printf '{"session_id":"%s","hook_event_name":"PostToolUse","tool_name":"run_in_terminal","tool_input":{"command":"gh pr create --fill"},"tool_response":"https://github.com/acme/web/pull/7"}' "$S" | vs)
printf '%s' "$out" | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d["additionalContext"] == d["hookSpecificOutput"]["additionalContext"] and d["hookSpecificOutput"]["hookEventName"] == "PostToolUse", d
assert "https://github.com/acme/web/pull/7" in d["additionalContext"], d
' && ok "vscode: a snake_case payload (Local harness) gets hookSpecificOutput too; a pull request made in the terminal counts" || bad "vscode snake_case: $out"
for t in mcp_figma_get_design_context mcp_seamtrail_ask_seamtrail; do
  out=$(printf '{"sessionId":"%s","toolName":"%s","toolResult":{"textResultForLlm":"https://www.figma.com/design/V9/Other"}}' "$S" "$t" | vs)
  [ -n "$out" ] && bad "vscode: $t counted: $out"
done
ok "vscode: reads and SeamTrail's own tools never count"

# Each hook file runs made.sh after every step; Kiro's installer copies it.
python3 -I - "$here" <<'PY' || fail=1
import json, sys
root = sys.argv[1] + "/plugins"
def check(label, path, event, key="hooks"):
    d = json.load(open(f"{root}/{path}"))
    h = d.get("hooks", d)
    if isinstance(h, dict):
        entries = [e for e in h[event] if any("made.sh" in x["command"] for x in e["hooks"])]
    else:
        entries = [e for e in h if e.get("trigger") == event and "made.sh" in e["action"]["command"]]
    assert len(entries) == 1 and entries[0]["matcher"] == ".*", (label, entries)
    print(f"ok   {label}: its hook file runs made.sh after every step")
check("codex", "seamtrail-codex/hooks/hooks.json", "PostToolUse")
check("devin", "seamtrail-devin/hooks.json", "PostToolUse")
check("gemini", "seamtrail-gemini/hooks/hooks.json", "AfterTool")
check("kiro", "seamtrail-kiro/kiro/hooks/seamtrail.json", "PostToolUse")
v = json.load(open(f"{root}/seamtrail-vscode/com.github.copilot/hooks/hooks.json"))["hooks"]["postToolUse"]
assert len(v) == 1 and "made.sh" in v[0]["bash"], v
print("ok   vscode: its hook file runs made.sh after every step (postToolUse)")
PY
grep -q '^scripts="start message saved picked stop remind hint made"$' "$here/plugins/seamtrail-kiro/install.sh" \
  && ok "kiro: the installer copies made.sh" || bad "kiro: installer list"

[ "$fail" = 0 ] && echo "all made-others tests passed"
exit $fail
