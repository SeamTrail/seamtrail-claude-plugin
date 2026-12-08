// SeamTrail · how this chat's Claude Code is paid for (SEAM-390; founder 2026-12-08: "no person needs to say anything ..
// it should be auto.. hide work at api prices if paid plans are there .. on api show api prices"). A message's tokens
// cost money only when they are billed per token (an API key, a cloud account); on a plan (Pro, Max, Team, Enterprise)
// the plan's fee pays for them. This works out which one Claude Code itself is using, in the order Claude Code picks
// its login (checked in Claude Code 2.1.300), from the environment Claude Code gave this hook, its settings files and
// its login file (~/.claude.json, or the one in CLAUDE_CONFIG_DIR):
//
//   1. a cloud or gateway switch (CLAUDE_CODE_USE_BEDROCK, _VERTEX, _FOUNDRY, ...)   billed per token by the cloud
//   2. ANTHROPIC_AUTH_TOKEN                                                          billed per token
//   3. ANTHROPIC_API_KEY, when Claude Code uses it: always in a session that does not ask (claude -p, the SDKs, the
//      desktop app), else when the answer to "Do you want to use this API key?" kept in the login file was yes
//                                                                                    billed per token
//   4. an apiKeyHelper in the settings                                               billed per token
//   5. CLAUDE_CODE_OAUTH_TOKEN (claude setup-token): a plan, which one not said here
//   6. an Anthropic profile chosen with ANTHROPIC_PROFILE, or workload identity     billed per token
//   7. the claude.ai login: its plan (organizationType "claude_max" and the like)
//   8. an Anthropic profile in ~/.config/anthropic with no claude.ai login, or the API key /login made for a Console
//      account                                                                       billed per token
//
// From the login file it reads only the plan's fields (organizationType, the rate limit tier, seatTier,
// planDisplayName, hasExtraUsageEnabled) and whether a key's last 20 characters are among the answers — never the
// email, a name, a token or a key, and none of them leave this computer. Nothing found: null, never a guess.
// Same rules as plan.py, which runs where node does not.
"use strict";
const fs = require("fs");
const os = require("os");
const path = require("path");

const CLOUD = [
  "CLAUDE_CODE_USE_BEDROCK",
  "CLAUDE_CODE_USE_VERTEX",
  "CLAUDE_CODE_USE_FOUNDRY",
  "CLAUDE_CODE_USE_ANTHROPIC_AWS",
  "CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD",
  "CLAUDE_CODE_USE_MANTLE",
];
const PLAN = /^claude_[a-z0-9_]{2,40}$/;
const WORD = /^[a-z0-9_]{1,60}$/;
// Sessions that use ANTHROPIC_API_KEY without asking (Claude Code's non-interactive runs; VS Code asks).
const NO_ASK = new Set(["sdk-cli", "sdk-ts", "sdk-py", "claude-desktop", "local-agent"]);

const on = (v) => typeof v === "string" && /^(1|true|yes|on)$/i.test(v.trim());
const set = (v) => typeof v === "string" && v.trim() !== "";
function readJson(f) {
  try {
    const d = JSON.parse(fs.readFileSync(f, "utf8"));
    return d && typeof d === "object" ? d : null;
  } catch (e) {
    return null;
  }
}
function managedSettings() {
  if (process.platform === "darwin") return "/Library/Application Support/ClaudeCode/managed-settings.json";
  if (process.platform === "win32") return "C:\\Program Files\\ClaudeCode\\managed-settings.json";
  return "/etc/claude-code/managed-settings.json";
}
// An apiKeyHelper in any settings file Claude Code reads: managed, the person's own, the project's.
function keyHelper(env, configDir) {
  const project = set(env.CLAUDE_PROJECT_DIR) ? env.CLAUDE_PROJECT_DIR : process.cwd();
  const files = [
    managedSettings(),
    path.join(configDir, "settings.json"),
    path.join(project, ".claude", "settings.json"),
    path.join(project, ".claude", "settings.local.json"),
  ];
  return files.some((f) => {
    const s = readJson(f);
    return !!s && set(s.apiKeyHelper);
  });
}
function profileFolder(env, home) {
  const base = set(env.XDG_CONFIG_HOME) ? env.XDG_CONFIG_HOME : path.join(home, ".config");
  try {
    return fs.readdirSync(path.join(base, "anthropic", "configs")).length > 0;
  } catch (e) {
    return false;
  }
}
// The plan of the claude.ai login, by its fields only.
function planOf(account) {
  if (!account || typeof account !== "object" || !PLAN.test(account.organizationType || "")) return null;
  const out = { pay: "plan", plan: account.organizationType };
  const tier = account.organizationRateLimitTier || account.userRateLimitTier;
  if (typeof tier === "string" && WORD.test(tier)) out.tier = tier;
  if (typeof account.seatTier === "string" && WORD.test(account.seatTier)) out.seat = account.seatTier;
  const name = typeof account.planDisplayName === "string" ? account.planDisplayName.trim() : "";
  if (/^[A-Za-z0-9 .+()-]{1,40}$/.test(name)) out.name = name;
  if (typeof account.hasExtraUsageEnabled === "boolean") out.extra = account.hasExtraUsageEnabled;
  return out;
}

function billing(env, home) {
  env = env || process.env;
  home = home || os.homedir();
  if (CLOUD.some((k) => on(env[k]))) return { pay: "api", via: "cloud" };
  // A company gateway: what it bills is not known here.
  if (on(env.CLAUDE_CODE_USE_GATEWAY)) return null;
  const configDir = set(env.CLAUDE_CONFIG_DIR) ? env.CLAUDE_CONFIG_DIR : path.join(home, ".claude");
  const config = readJson(path.join(set(env.CLAUDE_CONFIG_DIR) ? env.CLAUDE_CONFIG_DIR : home, ".claude.json")) || {};
  // Claude Code on the web runs on the person's plan; a key or token there does not change that.
  const remote = on(env.CLAUDE_CODE_REMOTE);
  if (on(env.CLAUDE_CODE_SIMPLE)) return set(env.ANTHROPIC_API_KEY) ? { pay: "api", via: "api_key" } : null;
  if (!remote && set(env.ANTHROPIC_AUTH_TOKEN)) return { pay: "api", via: "auth_token" };
  if (!remote && set(env.ANTHROPIC_API_KEY)) {
    const answers = config.customApiKeyResponses || {};
    const approved = Array.isArray(answers.approved) && answers.approved.includes(env.ANTHROPIC_API_KEY.trim().slice(-20));
    if (NO_ASK.has(env.CLAUDE_CODE_ENTRYPOINT || "") || approved) return { pay: "api", via: "api_key" };
  }
  if (!remote && keyHelper(env, configDir)) return { pay: "api", via: "key_helper" };
  if (set(env.CLAUDE_CODE_OAUTH_TOKEN)) return { pay: "plan" };
  if (remote) return planOf(config.oauthAccount) || { pay: "plan" };
  if (set(env.ANTHROPIC_PROFILE) || (set(env.ANTHROPIC_FEDERATION_RULE_ID) && set(env.ANTHROPIC_ORGANIZATION_ID)))
    return { pay: "api", via: "profile" };
  const plan = planOf(config.oauthAccount);
  if (plan) return plan;
  if (profileFolder(env, home)) return { pay: "api", via: "profile" };
  if (set(config.primaryApiKey)) return { pay: "api", via: "console_key" };
  return null;
}

module.exports = { billing };

if (require.main === module) process.stdout.write(JSON.stringify(billing(process.env, os.homedir())));
