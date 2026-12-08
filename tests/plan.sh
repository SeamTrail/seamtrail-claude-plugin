#!/bin/sh
# SEAM-390 · how Claude Code is paid for (founder 2026-12-08: "no person needs to say anything .. it should be auto.. hide
# work at api prices if paid plans are there .. on api show api prices"): plan.js and plan.py follow the order Claude
# Code picks its login in, read only the plan's fields of its login file, and say nothing rather than guess. Then one
# message end through turn.sh carries it with the tokens. No network: curl is a stand-in that logs what it was given.
here=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
S="$here/plugins/seamtrail/scripts"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export S T
python3 -I - <<'PY'
import json, os, shutil, subprocess, time
S, T = os.environ["S"], os.environ["T"]
fail = 0
def check(label, cond, info=""):
    global fail
    print(("ok   " if cond else "FAIL ") + label + ("" if cond else f" — {info}"))
    fail |= not cond

KEY = "sk-ant-" + "api03-" + "x" * 30 + "LAST20CHARSOFTHEKEY1"  # in pieces: no key-shaped string in this file
MAX = {"organizationType": "claude_max", "organizationRateLimitTier": "default_claude_max_20x",
       "hasExtraUsageEnabled": False, "billingType": "stripe_subscription",
       "emailAddress": "someone@example.com", "displayName": "Someone", "accountUuid": "uuid-1"}
PLAN_MAX = {"pay": "plan", "plan": "claude_max", "tier": "default_claude_max_20x", "extra": False}

def home(name, config=None, settings=None, project_settings=None, profile=False):
    h = os.path.join(T, name)
    os.makedirs(os.path.join(h, ".claude"), exist_ok=True)
    os.makedirs(os.path.join(h, "project", ".claude"), exist_ok=True)
    if config is not None:
        json.dump(config, open(os.path.join(h, ".claude.json"), "w"))
    if settings is not None:
        json.dump(settings, open(os.path.join(h, ".claude", "settings.json"), "w"))
    if project_settings is not None:
        json.dump(project_settings, open(os.path.join(h, "project", ".claude", "settings.local.json"), "w"))
    if profile:
        os.makedirs(os.path.join(h, ".config", "anthropic", "configs"), exist_ok=True)
        open(os.path.join(h, ".config", "anthropic", "configs", "default"), "w").write("{}")
    return h

def both(h, **env):
    e = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": h, "CLAUDE_PROJECT_DIR": os.path.join(h, "project")}
    e.update(env)
    out = {}
    if shutil.which("node"):
        r = subprocess.run(["node", f"{S}/plan.js"], capture_output=True, text=True, env=e, cwd=h, timeout=20)
        out["node"] = json.loads(r.stdout or "null")
    r = subprocess.run(["python3", "-I", f"{S}/plan.py"], capture_output=True, text=True, env=e, cwd=h, timeout=20)
    out["python3"] = json.loads(r.stdout or "null")
    return out

def case(label, want, h, **env):
    got = both(h, **env)
    check(label, all(v == want for v in got.values()), json.dumps(got))

h = home("max", config={"oauthAccount": MAX})
case("a Max login: its plan, from the plan's fields only", PLAN_MAX, h)
got = both(h)
check("nothing else of the login leaves (no email, name or account id)",
      "someone@example.com" not in json.dumps(got) and "Someone" not in json.dumps(got) and "uuid-1" not in json.dumps(got),
      json.dumps(got))

h = home("pro", config={"oauthAccount": {"organizationType": "claude_pro", "seatTier": "standard",
                                         "planDisplayName": "Pro", "hasExtraUsageEnabled": True}})
case("a Pro login with extra usage on: its name and the extra usage", {"pay": "plan", "plan": "claude_pro",
     "seat": "standard", "name": "Pro", "extra": True}, h)

h = home("max-key", config={"oauthAccount": MAX, "customApiKeyResponses": {"approved": [], "rejected": [KEY[-20:]]}})
case("an API key in the environment that was turned down: the plan pays", PLAN_MAX, h,
     ANTHROPIC_API_KEY=KEY, CLAUDE_CODE_ENTRYPOINT="cli")
case("... but claude -p uses the key without asking: billed per token", {"pay": "api", "via": "api_key"}, h,
     ANTHROPIC_API_KEY=KEY, CLAUDE_CODE_ENTRYPOINT="sdk-cli")
case("... and so does the desktop app", {"pay": "api", "via": "api_key"}, h,
     ANTHROPIC_API_KEY=KEY, CLAUDE_CODE_ENTRYPOINT="claude-desktop")

h = home("max-key-yes", config={"oauthAccount": MAX, "customApiKeyResponses": {"approved": [KEY[-20:]], "rejected": []}})
case("an API key that was accepted: billed per token, over the plan", {"pay": "api", "via": "api_key"}, h,
     ANTHROPIC_API_KEY="  " + KEY + "\n", CLAUDE_CODE_ENTRYPOINT="cli")

h = home("max-vscode", config={"oauthAccount": MAX})
case("VS Code asks first: a key never answered is not used", PLAN_MAX, h,
     ANTHROPIC_API_KEY=KEY, CLAUDE_CODE_ENTRYPOINT="claude-vscode")

h = home("cloud", config={"oauthAccount": MAX})
case("Bedrock: billed per token by the cloud", {"pay": "api", "via": "cloud"}, h, CLAUDE_CODE_USE_BEDROCK="1")
case("Vertex too", {"pay": "api", "via": "cloud"}, h, CLAUDE_CODE_USE_VERTEX="true")
case("a company gateway: not known, never guessed", None, h, CLAUDE_CODE_USE_GATEWAY="1")
case("a bearer token: billed per token", {"pay": "api", "via": "auth_token"}, h, ANTHROPIC_AUTH_TOKEN="tok")
case("a long-lived plan token: a plan, which one not said", {"pay": "plan"}, h, CLAUDE_CODE_OAUTH_TOKEN="tok")
case("Claude Code on the web: the plan, a key there does not change it", PLAN_MAX, h,
     CLAUDE_CODE_REMOTE="true", ANTHROPIC_API_KEY=KEY, CLAUDE_CODE_ENTRYPOINT="sdk-cli")
case("an Anthropic profile picked by name: billed per token", {"pay": "api", "via": "profile"}, h,
     ANTHROPIC_PROFILE="work")

h = home("helper", config={"oauthAccount": MAX}, settings={"apiKeyHelper": "~/bin/key.sh"})
case("an apiKeyHelper in the person's settings: billed per token, over the plan", {"pay": "api", "via": "key_helper"}, h)
h = home("helper-project", config={"oauthAccount": MAX}, project_settings={"apiKeyHelper": "./key.sh"})
case("... or in the project's own settings", {"pay": "api", "via": "key_helper"}, h)

h = home("profile-only", profile=True)
case("a profile in ~/.config/anthropic and no claude.ai login: billed per token", {"pay": "api", "via": "profile"}, h)
h = home("profile-and-max", config={"oauthAccount": MAX}, profile=True)
case("... with a claude.ai login there, the login wins", PLAN_MAX, h)

h = home("console", config={"primaryApiKey": "present", "oauthAccount": {"organizationType": "something_else"}})
case("the key /login made for a Console account: billed per token", {"pay": "api", "via": "console_key"}, h)

h = home("nothing", config={})
case("no login found: nothing said", None, h)
h = home("broken")
open(os.path.join(h, ".claude.json"), "w").write("{not json")
case("a login file that cannot be read: nothing said", None, h)

d = os.path.join(T, "own-config")
os.makedirs(d)
json.dump({"oauthAccount": {"organizationType": "claude_team", "seatTier": "premium"}}, open(os.path.join(d, ".claude.json"), "w"))
h = home("config-dir", config={"oauthAccount": MAX})
case("CLAUDE_CONFIG_DIR: its own login file", {"pay": "plan", "plan": "claude_team", "seat": "premium"}, h,
     CLAUDE_CONFIG_DIR=d)

h = home("odd", config={"oauthAccount": {"organizationType": "claude_max; rm -rf", "planDisplayName": "<b>x</b>"}})
case("odd values are left out, never passed on", None, h)

# End to end: a message's end carries it with the tokens.
BIN = f"{T}/bin"
os.makedirs(BIN)
with open(f"{BIN}/curl", "w") as f:
    f.write('''#!/bin/sh
prev=""
for a in "$@"; do
  if [ "$prev" = "--data-binary" ]; then printf 'BODY:' >> "$CURL_LOG"; cat "${a#@}" >> "$CURL_LOG"; printf '\\n' >> "$CURL_LOG"; fi
  prev="$a"
done
exit 0
''')
os.chmod(f"{BIN}/curl", 0o755)
h = home("e2e", config={"oauthAccount": MAX})
DATA, LOG = f"{T}/data", f"{T}/curl.log"
env = {"PATH": f"{BIN}:" + os.environ.get("PATH", "/usr/bin:/bin"), "HOME": h, "TMPDIR": T, "CLAUDE_PLUGIN_DATA": DATA,
       "CURL_LOG": LOG, "SEAMTRAIL_TOKEN": "tok-1", "CLAUDE_PROJECT_DIR": os.path.join(h, "project")}
chat, log = "chat-plan-e2e-0001", os.path.join(h, "logs", "chat.jsonl")
os.makedirs(os.path.dirname(log))
open(log, "w").close()
sh = lambda script, payload: subprocess.run(["sh", f"{S}/{script}"], input=json.dumps(payload), capture_output=True,
                                            text=True, env=env, timeout=30)
sh("message.sh", {"session_id": chat, "transcript_path": log, "prompt": "fix PAY-4"})
with open(log, "a") as f:
    f.write(json.dumps({"type": "assistant", "requestId": "r1", "message": {"id": "m1", "model": "claude-opus-5-5",
            "usage": {"input_tokens": 10, "output_tokens": 20}}}) + "\n")
open(LOG, "w").close()
sh("turn.sh", {"session_id": chat, "transcript_path": log, "hook_event_name": "Stop", "last_assistant_message": "Fixed PAY-4."})
body, end = None, time.time() + 20
while time.time() < end and body is None:
    for line in open(LOG).read().splitlines():
        if line.startswith("BODY:") and '"usage"' in line:
            body = json.loads(line[5:])
    time.sleep(0.2)
check("turn.sh: the message's end carries the plan with its tokens",
      bool(body) and body.get("billing") == PLAN_MAX and "usage" in body, json.dumps(body))
print("ALL PASSED" if not fail else "SOME FAILED")
raise SystemExit(1 if fail else 0)
PY
