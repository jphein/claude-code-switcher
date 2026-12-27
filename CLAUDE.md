<!-- claude-md-version: 84f2f1c | updated: 2026-04-07 -->
# Claude Code Switcher

CLI tool for switching Claude Code between API providers, model tiers, and Teams accounts.

## File Map
- `cc` — Main bash script (795 lines). Provider switches (incl. Ollama), model tier changes, multi-account management, setup wizards, status, check, help.
- `cc-scan` — Python script. Tests all 5 models × 5 providers in parallel, renders color matrix. Requires `httpx`.
- `cc-usage` — Python script. Checks usage/rate limits across multiple Teams accounts. Probes `api.anthropic.com/api/oauth/usage`. Requires `httpx`.
- `cc-test` — Bash test suite (70 local state checks, no API calls). It writes the real `~/.config/claude-code` (including the host's `model` file): run it only on a host whose provider you mean to reset.
- `tests/test-no-key-in-env.sh` — `cc teamclaude` never writes a proxy client key or URL userinfo into env.sh; the host's loopback forwarder (127.0.0.1:3456) holds the key. Runs in a throwaway HOME.
- `tests/test-model-file.sh` — the per-host model file: model commands never touch settings.json; env.sh exports only a model id's characters (hostile contents stay unset and never run, in dash and bash); links replaced, never written through; an old env.sh is named, not rewritten. Throwaway HOME.
- `tests/test-cli-flags.sh` — `--json` (one object on stdout, text on stderr) and `--dry-run` (a sandboxed switch reported by variable name, nothing written outside the sandbox, the direct.env key never printed). Runs in a throwaway HOME.
- `tests/test-foreign-owner.sh` — `tests/lib/foreign-owner.sh`, the way a suite gets a root-owned file (`foreign_owner_root MODE PATH`, MODE 644, 600 or 666): the shared test tool's `chown-test` (one exact sudoers entry) for 644 and 600 only (it gives no group or other write, so 666 comes from plain sudo), then plain sudo, then a skip with the reason; owner and mode are read back, and no suite gates on a `sudo -n true` canary. Stub sudo and stat; no root.
- `cc-api-test` — Original curl-based API test (superseded by `cc scan`). Paid: needs `--paid`, like `cc check`/`cc scan`/`cc-scan`.
- `install.sh` — Adds project dir to PATH.

## State Files
| File | Purpose |
|------|---------|
| `~/.config/claude-code/active-backend` | Current provider: teams\|teamclaude\|direct\|bedrock\|vertex\|foundry\|ollama |
| `~/.config/claude-code/env.sh` | Sourced by shell for provider env vars + account selection |
| `~/.config/claude-code/direct.env` | Anthropic API key |
| `~/.config/claude-code/foundry.env` | Azure endpoint + key |
| `~/.config/claude-code/ollama.env` | Ollama URL, model, tier mappings (lines must start with `export `) |
| `~/.config/claude-code/teamclaude.env` | teamclaude proxy URL + tc- key; optional `# TEAMCLAUDE_MODEL=fable` pin restored on switch |
| `~/.config/claude-code/accounts/<name>/` | Per-account config dirs (each has `.credentials.json`) |
| `~/.aws/credentials` | AWS credentials for Bedrock |
| `~/.config/claude-code/model` | This host's model (one line; row 1c891223). env.sh and the claude wrappers export it as `ANTHROPIC_MODEL` when sourced/launched; `--model` and `/model` still win. Never written to `~/.claude/settings.json`, which claude-config tracks for every host (Claude Code reads `~/.claude/settings.local.json` only as the project-local file of a session rooted at `~`, so that file cannot carry it) |
| `~/.claude/settings.json` | Read only, as the model fallback for a host with no `model` file yet |

## Provider Model IDs
Model IDs vary by provider. The `_opus_model`, `_opus45_model`, `_sonnet_model`, `_sonnet45_model`, `_haiku_model` functions in `cc` handle the mapping. Key differences:
- **bedrock**: `us.anthropic.` prefix, version suffixes like `-v1` or `-v1:0`
- **vertex**: `@` instead of `-` for date versions (e.g. `claude-opus-4-5@20251101`); dateless IDs (4.6 and later, e.g. `claude-opus-5-5`) are the same as first-party
- **Tiers (2026-10-30)**: `opus`/`sonnet`/`haiku` = the 5.5 models; `opus45`/`sonnet45` are legacy pins (the Claude API retires Sonnet 4.5 on 2026-11-30). Bedrock Sonnet/Haiku 5.5 inference-profile IDs follow the documented Opus 5.5 pattern (`us.anthropic.claude-opus-5-5`); they have not been checked against a live account
- **direct/foundry/teams**: Standard Anthropic IDs
- **ollama**: User-specified model names (e.g. `qwen3-coder`, `deepseek-r1:70b`). Tier mapping via `ANTHROPIC_DEFAULT_*_MODEL` env vars

## Auto-Failover Instructions

When Claude Code encounters API errors, use `cc` to switch providers or models:

### Rate Limit (429 / overloaded)
```bash
cc opus45    # Fall back to Opus 4.5 (legacy)
cc sonnet    # Or switch to Sonnet 5.5 for speed
cc bedrock   # Or switch entire provider
```

### Auth Failure (401/403)
```bash
cc check     # Diagnose (free probes only; `cc check --paid` bills real money, never from an agent)
cc scan --paid  # Full matrix of model availability (bills; people only)
cc teams     # Switch to Teams (OAuth, always works)
```

### Model Not Available (404)
```bash
cc scan --paid  # See which models are available where (bills; people only)
cc bedrock   # Bedrock typically has all models
```

### Recommended Failover Chain
1. `cc opus` (primary) → rate limited →
2. `cc opus45` (same provider, older model) → still limited →
3. `cc bedrock` then `cc opus` (switch provider) → no AWS creds →
4. `cc teams` (OAuth fallback, always works)
5. `cc ollama` (fully local, no rate limits, no auth — but reduced model quality)
6. `cc usage --probe` → `cc account <least-used>` (rotate Teams accounts)

After any switch: open a new Claude Code session for it to take effect.

## Ollama Integration

Requires Ollama v0.14+ (native Anthropic API at `/v1/messages`). No proxy needed.

```bash
cc setup-ollama              # First-time: configure URL, model, tier mappings
cc ollama                    # Switch to Ollama (uses configured default model)
cc ollama deepseek-r1:70b   # Switch + override model
```

Tier mapping: `cc opus`/`cc sonnet`/`cc haiku` work on the ollama provider by mapping to models configured in `ollama.env` via `ANTHROPIC_DEFAULT_*_MODEL` env vars.

Known limitations: streaming tool call timeouts (Ollama #14858), `/v1/messages/count_tokens` 404 degradation (#13949), 64K+ context required (`num_ctx`).

## Multi-Account Teams Rotation

For rotating across multiple Teams accounts to avoid rate limits. Each account gets its own isolated `CLAUDE_CONFIG_DIR` with separate OAuth tokens and usage quotas.

```bash
cc setup-accounts            # Guided setup for multiple account directories
cc usage                     # Quick status (token validity, tier, sessions)
cc usage --probe             # Probe API for rate limit utilization + reset times
cc usage --json              # JSON output for scripting
cc account                   # List available accounts
cc account claude3           # Switch to a specific account
```

### How It Works

Account directories live at `~/.config/claude-code/accounts/<name>/`, each containing its own `.credentials.json`. Also discovers ccs profiles from `~/.ccs/instances/`.

`cc account <name>` writes `CLAUDE_CONFIG_DIR=<path>` into `env.sh`, which Claude Code reads on next session start.

### Usage API

`cc usage --probe` hits `GET api.anthropic.com/api/oauth/usage` with header `anthropic-beta: oauth-2025-04-20`. Response includes utilization windows:

| Window | What it measures |
|--------|-----------------|
| `five_hour` | 5-hour rolling session burst limit (0-100%) |
| `seven_day` | 7-day rolling weekly limit, all models |
| `seven_day_opus` | 7-day Opus-specific limit |
| `seven_day_sonnet` | 7-day Sonnet-specific limit |
| `extra_usage` | Monthly overage credits (Teams/Enterprise) |

Each window has `utilization` (percentage) and `resets_at` (ISO timestamp). A 429 response means the account is rate-limited; `retry-after` header gives reset time.

### Current Accounts

| Slot | Account | Notes |
|------|---------|-------|
| `claude` | claude@techempower.org | TechEMPOWER seat 1 |
| `claude2` | claude2@techempower.org | TechEMPOWER seat 2 |
| `claude3` | claude3@techempower.org | TechEMPOWER seat 3 |
| `jphein` | jp@techempower.org | TechEMPOWER seat 4 (JP's own seat; monthly overage credits enabled) |

All 4 are owner-seats on the same TechEMPOWER Teams org, each with its own independent 5h/7d quota pool — **4 unique rotation quotas total**. `claude4` (claude4@techempower.org), decommissioned 2026-05-22, is a **live seat again** (verified 2026-10-22: active in teamclaude with its own 5h/7d windows). It has no switcher slot here; it serves only through teamclaude's rotation pool, which holds five accounts (these four plus claude4) in the ubox0 VM.

## Integration with cloud-chat-assistant

The `cc-scan` script reads credentials from `~/.config/cloud-chat-assistant/config.json` as fallback when provider-specific credential files are missing. This means AWS/Azure creds configured for the chat assistant are automatically available to `cc scan`.

## teamclaude Provider

The `teamclaude` provider enables integration with a local teamclaude proxy that multiplexes multiple Claude Teams accounts, allowing for rotation through different accounts to avoid rate limits. The proxy runs on port 3456 and handles authentication for multiple teams accounts.

To set up the teamclaude provider:
```bash
cc setup-teamclaude
```

This requires:
- A local teamclaude proxy running on :3456
- Configuration in `~/.config/claude-code/teamclaude.env` with:
  - `ANTHROPIC_BASE_URL=http://localhost:3456`
  - `ANTHROPIC_API_KEY=tc-...` (your teamclaude API key)

The proxy can be pinned to a specific model by adding a comment line to `teamclaude.env`:
```
# TEAMCLAUDE_MODEL=fable
```
