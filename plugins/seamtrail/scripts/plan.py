# SeamTrail · how this chat's Claude Code is paid for (SEAM-390), for computers without node: the same rules as
# plan.js, which says what it does — the order Claude Code picks its login in, from the environment Claude Code gave
# this hook, its settings files and the plan's fields of its login file. Nothing found: None, never a guess.
import json
import os
import re
import sys

CLOUD = ("CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
         "CLAUDE_CODE_USE_ANTHROPIC_AWS", "CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD", "CLAUDE_CODE_USE_MANTLE")
PLAN = re.compile(r"claude_[a-z0-9_]{2,40}")
WORD = re.compile(r"[a-z0-9_]{1,60}")
NAME = re.compile(r"[A-Za-z0-9 .+()-]{1,40}")
NO_ASK = {"sdk-cli", "sdk-ts", "sdk-py", "claude-desktop", "local-agent"}


def on(v):
    return isinstance(v, str) and re.fullmatch(r"1|true|yes|on", v.strip(), re.I) is not None


def is_set(v):
    return isinstance(v, str) and v.strip() != ""


def read_json(f):
    try:
        with open(f, encoding="utf-8") as fh:
            d = json.load(fh)
        return d if isinstance(d, dict) else None
    except (OSError, ValueError):
        return None


def managed_settings():
    if sys.platform == "darwin":
        return "/Library/Application Support/ClaudeCode/managed-settings.json"
    if sys.platform.startswith("win"):
        return "C:\\Program Files\\ClaudeCode\\managed-settings.json"
    return "/etc/claude-code/managed-settings.json"


def key_helper(env, config_dir):
    project = env.get("CLAUDE_PROJECT_DIR") if is_set(env.get("CLAUDE_PROJECT_DIR")) else os.getcwd()
    files = [managed_settings(), os.path.join(config_dir, "settings.json"),
             os.path.join(project, ".claude", "settings.json"), os.path.join(project, ".claude", "settings.local.json")]
    for f in files:
        s = read_json(f)
        if s and is_set(s.get("apiKeyHelper")):
            return True
    return False


def profile_folder(env, home):
    base = env.get("XDG_CONFIG_HOME") if is_set(env.get("XDG_CONFIG_HOME")) else os.path.join(home, ".config")
    try:
        return len(os.listdir(os.path.join(base, "anthropic", "configs"))) > 0
    except OSError:
        return False


def plan_of(account):
    if not isinstance(account, dict) or not isinstance(account.get("organizationType"), str) \
            or not PLAN.fullmatch(account["organizationType"]):
        return None
    out = {"pay": "plan", "plan": account["organizationType"]}
    tier = account.get("organizationRateLimitTier") or account.get("userRateLimitTier")
    if isinstance(tier, str) and WORD.fullmatch(tier):
        out["tier"] = tier
    if isinstance(account.get("seatTier"), str) and WORD.fullmatch(account["seatTier"]):
        out["seat"] = account["seatTier"]
    name = account.get("planDisplayName").strip() if isinstance(account.get("planDisplayName"), str) else ""
    if NAME.fullmatch(name):
        out["name"] = name
    if isinstance(account.get("hasExtraUsageEnabled"), bool):
        out["extra"] = account["hasExtraUsageEnabled"]
    return out


def billing(env=None, home=None):
    env = os.environ if env is None else env
    home = home or os.path.expanduser("~")
    if any(on(env.get(k)) for k in CLOUD):
        return {"pay": "api", "via": "cloud"}
    if on(env.get("CLAUDE_CODE_USE_GATEWAY")):
        return None
    own_dir = env.get("CLAUDE_CONFIG_DIR") if is_set(env.get("CLAUDE_CONFIG_DIR")) else None
    config_dir = own_dir or os.path.join(home, ".claude")
    config = read_json(os.path.join(own_dir or home, ".claude.json")) or {}
    remote = on(env.get("CLAUDE_CODE_REMOTE"))
    if on(env.get("CLAUDE_CODE_SIMPLE")):
        return {"pay": "api", "via": "api_key"} if is_set(env.get("ANTHROPIC_API_KEY")) else None
    if not remote and is_set(env.get("ANTHROPIC_AUTH_TOKEN")):
        return {"pay": "api", "via": "auth_token"}
    if not remote and is_set(env.get("ANTHROPIC_API_KEY")):
        answers = config.get("customApiKeyResponses") if isinstance(config.get("customApiKeyResponses"), dict) else {}
        approved = answers.get("approved") if isinstance(answers.get("approved"), list) else []
        if env.get("CLAUDE_CODE_ENTRYPOINT", "") in NO_ASK or env["ANTHROPIC_API_KEY"].strip()[-20:] in approved:
            return {"pay": "api", "via": "api_key"}
    if not remote and key_helper(env, config_dir):
        return {"pay": "api", "via": "key_helper"}
    if is_set(env.get("CLAUDE_CODE_OAUTH_TOKEN")):
        return {"pay": "plan"}
    if remote:
        return plan_of(config.get("oauthAccount")) or {"pay": "plan"}
    if is_set(env.get("ANTHROPIC_PROFILE")) or (is_set(env.get("ANTHROPIC_FEDERATION_RULE_ID"))
                                               and is_set(env.get("ANTHROPIC_ORGANIZATION_ID"))):
        return {"pay": "api", "via": "profile"}
    plan = plan_of(config.get("oauthAccount"))
    if plan:
        return plan
    if profile_folder(env, home):
        return {"pay": "api", "via": "profile"}
    if is_set(config.get("primaryApiKey")):
        return {"pay": "api", "via": "console_key"}
    return None


if __name__ == "__main__":
    sys.stdout.write(json.dumps(billing(), separators=(",", ":")))
