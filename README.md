# cc -- Claude Code Backend & Model Switcher

Switch Claude Code between API providers and model tiers from the command line.

## Install

```bash
git clone https://github.com/jphein/claude-code-switcher.git ~/Projects/claude-code-switcher
cd ~/Projects/claude-code-switcher
./install.sh
source ~/.bashrc
```

This adds the project folder to your PATH.

## First-Time Setup

Configure credentials for the providers you want to use:

```bash
cc setup-teams      # Info on Claude Teams OAuth (no creds needed)
cc setup-direct     # Anthropic API key for direct API
cc setup-bedrock    # AWS credentials for Bedrock
cc setup-vertex     # Google Cloud auth for Vertex AI
cc setup-foundry    # Azure endpoint + key for AI Foundry
```

## Commands

```
cc                  Show current provider + model
cc status           Same as above
cc status --json    Provider, model, version as JSON (see Scripting below)

cc teams            Claude Teams (OAuth browser login)  [default]
cc direct           Direct Anthropic API (API key)
cc bedrock          Amazon Bedrock (us-west-1)
cc vertex           Google Vertex AI (us-east5)
cc foundry          Azure AI Foundry

cc opus             Opus 5.5   -- primary
cc opus45           Opus 4.5   -- legacy fallback
cc sonnet           Sonnet 5.5 -- fast + capable
cc sonnet45         Sonnet 4.5 -- legacy; Claude API retires it 2026-11-30
cc haiku            Haiku 5.5  -- fastest, cheapest

cc check            Test connectivity (free probes; --paid adds paid providers)
cc scan --paid      Full model matrix — test all 5 models × 5 providers (bills)
cc help             Show built-in help

cc setup-teams      Info on Claude Teams OAuth
cc setup-direct     Configure Anthropic API key
cc setup-bedrock    Configure AWS credentials
cc setup-vertex     Authenticate with Google Cloud
cc setup-foundry    Configure Azure AI Foundry

cc-test             Run local state tests (55 checks)
cc-api-test --paid  Test actual API connectivity per provider (bills)
```

### ⚠️ Only `--paid` spends money: `cc check --paid`, `cc scan --paid`, `cc-scan --paid`, `cc-api-test --paid`

Nothing in this repo spends money unless you type `--paid` (since 2026-10-30). Without it, `cc check` probes only the free targets (the teamclaude status endpoint and local Ollama) and shows `skipped: paid probe, run \`cc check --paid\`` for each paid provider it has credentials for. `cc scan`, `cc-scan` and `cc-api-test` print the same `skipped: paid probe, run \`<command> --paid\`` and exit before sending anything. `cc-test` asserts all four refusals with a dummy key.

With `--paid`, each one sends a real one-token request ("hi", `max_tokens: 1`) to every configured provider. On Bedrock that bills as AWS Marketplace with the default AWS credentials (`aws bedrock-runtime invoke-model … us.anthropic.claude-opus-5-5`), which promotional credits never cover. In October 2026 a loop of such probes billed Opus 4.6 on realm-cloud on two days: about 551 calls on 10-28 and about 58 on 10-29, seen as roughly 12 input tokens per output token in Cost Explorer. That is why the guard exists.

- **Agents, status lines, prompts, cron jobs and timers:** never pass `--paid`. To learn the active provider, read `~/.config/claude-code/active-backend` (and the model from `~/.config/claude-code/env.sh`), or run `cc status`, which reads local files only and makes no network call.
- **People:** pass `--paid` by hand only, one run at a time, when you are actually debugging a provider.

### Scripting: `--json` and `--dry-run`

`foundry.env` is read as data, never sourced (since 1.1.0): `export NAME="value"` lines for `ANTHROPIC_FOUNDRY_RESOURCE`, `ANTHROPIC_FOUNDRY_BASE_URL` (or the older `AZURE_FOUNDRY_ENDPOINT`) and `ANTHROPIC_FOUNDRY_API_KEY` (or `AZURE_ANTHROPIC_API_KEY`), as `cc setup-foundry` writes them; a value with any character outside letters, digits and `. _ : / + = ~ % @ ? & , -` is skipped with a warning that names the variable only. An Ollama model name (`cc ollama MODEL`) is letters, digits and `. _ : / -`; when `ollama.env` has no `OLLAMA_MODEL` line, the line is added. cc prints an Ollama URL without its `user:password@`, query or fragment; env.sh still gets the whole URL.

Both flags work anywhere in the arguments (`cc --dry-run direct`, `cc haiku --dry-run --json`, `cc teamclaude --dry-run --mitm`).

- **`--json`** prints one JSON object on stdout; the human text goes to stderr. It works for `status` (`provider`, `model`, `version`, `env_file`, `config_dir`), `version`, `usage` (cc-usage's own JSON) and every switch command (`{"ok": true, "dry_run": false, "command", "provider", "model"}`). A command that fails, or whose JSON cannot be produced, exits non-zero with nothing on stdout. Any other command refuses it with exit 2.
- **`--dry-run`** runs a switch (a provider, `teamclaude [--mitm]`, `ollama [MODEL]`, a model tier, `account NAME`) against a sandbox and reports what it would change: backend from → to, model from → to, the env.sh variables it would set, change or drop, and the files that would change. **Names only:** env.sh can carry an API key (`direct`, `foundry`), so no value is ever printed. Nothing outside the sandbox is written. The sandbox is a 0700 directory inside `~/.config/claude-code` (copies of the files cc writes, links to the rest, and a copy of settings.json, which a switch only reads), removed on exit. One a killed run left is swept by the next dry run only when it is provably cc's (the mktemp name shape and an owner file), was made in this boot of this machine (the kernel's boot id) and in this pid namespace (a config dir shared with another machine or container keeps the other's; one left by a killed run before a reboot stays until removed by hand), and its run's pid no longer runs; no age is trusted. With no `~/.config/claude-code` yet, a dry run does not create it: the sandbox goes to `$XDG_RUNTIME_DIR`. A switch whose write fails (a directory where the model file goes, an unwritable or unreadable file, a full disk) exits 1 with no JSON and no plan. `vertex --dry-run` does not run `gcloud`, which writes its own logs and caches outside the sandbox; the one outside command a dry run runs is `teamclaude env`, which only reads. `setup-*`, `check`, `scan` and `usage` refuse `--dry-run` with exit 2; on `status`, `version` and `account` (the listing) it is the command itself.

```bash
cc --dry-run direct          # what would switching to direct change?
cc haiku --dry-run --json    # {"dry_run": true, "backend": {...}, "model": {"from": ..., "to": ...}, "env": {...}, "files": ["model"]}
cc status --json | jq -r .provider
```

## Scan — Model Availability Matrix

`cc scan --paid` tests every Claude model against every provider in parallel and shows a color-coded matrix:

```
  cc scan — Claude Model Availability Matrix

  Credentials:   OAuth    --    aws   token    key

               teams    direct  bedrock  vertex  foundry
  ──────────────────────────────────────────────────────
     Opus 5.5    --       --   ✓ 1285ms   --      --
     Opus 4.5    --       --   ✓  958ms   --      --
   Sonnet 5.5    --       --   ✓  742ms   --      --
   Sonnet 4.5    --       --   ✓ 1155ms   --      --
    Haiku 5.5    --       --   ✓  765ms   --      --
  ──────────────────────────────────────────────────────
```

Requires `httpx` (`pip install httpx`). Reads credentials from the same sources as `cc check` plus `~/.config/cloud-chat-assistant/config.json` as fallback.

## Rate-Limit Workflow

```
Hit Opus limits?   -->  cc opus45  -->  open new session
Need speed?        -->  cc sonnet  -->  open new session
Need cheapest?     -->  cc haiku   -->  open new session
Back to primary?   -->  cc opus    -->  open new session
```

## How It Works

1. `cc <provider>` writes three files:
   - `~/.config/claude-code/active-backend` -- persists provider choice
   - `~/.config/claude-code/env.sh` -- env vars for the provider
   - `~/.config/claude-code/model` -- this host's model (one line); env.sh exports it as `ANTHROPIC_MODEL`. `~/.claude/settings.json` is never written

2. Model commands (opus/opus45/sonnet/sonnet45/haiku) only change the model within the current provider.

3. After switching provider, source the env or open a new terminal:
   ```bash
   source ~/.config/claude-code/env.sh
   ```

## File Layout

```
~/Projects/claude-code-switcher/
    cc              Main script (added to PATH via install.sh)
    cc-scan         Model availability matrix (Python, requires httpx)
    cc-test         Local state test suite (55 checks)
    cc-api-test     API connectivity test
    install.sh      Adds project dir to PATH
    README.md       This doc

~/.config/claude-code/
    active-backend  Current provider: teams|direct|bedrock|vertex|foundry
    env.sh          Sourced by shell for provider env vars
    direct.env      Anthropic API key (from cc setup-direct)
    foundry.env     Azure endpoint + key (from cc setup-foundry)

~/.aws/credentials        AWS credentials (from cc setup-bedrock)
~/.config/claude-code/model  This host's model (exported as ANTHROPIC_MODEL; --model and /model still win)
~/.claude/settings.json   Read only: the model fallback for a host with no model file
```

## Model IDs by Provider

| Provider | Opus 5.5 | Opus 4.5 | Sonnet 5.5 | Sonnet 4.5 | Haiku 5.5 |
|----------|----------|----------|------------|------------|-----------|
| teams/direct | claude-opus-5-5 | claude-opus-4-5-20251101 | claude-sonnet-5-5 | claude-sonnet-4-5-20250929 | claude-haiku-5-5 |
| bedrock | us.anthropic.claude-opus-5-5 | us.anthropic.claude-opus-4-5-20251101-v1:0 | us.anthropic.claude-sonnet-5-5 | us.anthropic.claude-sonnet-4-5-20250929-v1:0 | us.anthropic.claude-haiku-5-5 |
| vertex | claude-opus-5-5 | claude-opus-4-5@20251101 | claude-sonnet-5-5 | claude-sonnet-4-5@20250929 | claude-haiku-5-5 |
| foundry | claude-opus-5-5 | claude-opus-4-5-20251101 | claude-sonnet-5-5 | claude-sonnet-4-5-20250929 | claude-haiku-5-5 |

## Provider Env Vars

| Provider | Variables Set |
|----------|-------------|
| teams    | Unsets ANTHROPIC_API_KEY (uses OAuth browser login) |
| direct   | None (uses ANTHROPIC_API_KEY from env) |
| bedrock  | CLAUDE_CODE_USE_BEDROCK=1, AWS_REGION=us-west-1 |
| vertex   | CLAUDE_CODE_USE_VERTEX=1, CLOUD_ML_REGION=us-east5, ANTHROPIC_VERTEX_PROJECT_ID |
| foundry  | ANTHROPIC_BASE_URL=\<azure endpoint\> |

## Terminal Flash Fix

Claude Code's spinner and progress updates can trigger terminal bells, causing screen flashes. Run once to fix:

```bash
./fix-terminal-flash.sh
```

This disables:
- GNOME Terminal cursor/text blinking
- System visual/audible bells
- Shell bell-style
- tmux bells (if using tmux)

## Prerequisites

- **teams**: Claude Teams/Pro subscription + browser for OAuth
- **direct**: ANTHROPIC_API_KEY in environment
- **bedrock**: AWS CLI + credentials in ~/.aws/credentials
- **vertex**: gcloud CLI + authenticated + Vertex AI API enabled + Claude quota
- **foundry**: Azure AI Foundry endpoint + API key

## License

AGPL-3.0-or-later © 2026 Jeffrey Pine Hein. See [LICENSE](LICENSE).
