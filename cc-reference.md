# cc -- Claude Code Backend & Model Switcher

Switch Claude Code between API providers and model tiers from the command line.

## Install

```bash
ln -s "$(pwd)/cc" ~/bin/cc
ln -s "$(pwd)/cc-test" ~/bin/cc-test
ln -s "$(pwd)/cc-api-test" ~/bin/cc-api-test
```

## Commands

```
cc                  Show current provider + model
cc status           Same as above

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

cc help             Show built-in help
cc-test             Run local state tests (55 checks)
cc-api-test --paid  Test actual API connectivity per provider (bills)
```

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
    cc              Main script (symlinked to ~/bin/cc)
    cc-test         Local state test suite (55 checks)
    cc-api-test     API connectivity test
    README.md       This doc

~/.config/claude-code/
    active-backend  Current provider: teams|direct|bedrock|vertex|foundry
    env.sh          Sourced by shell for provider env vars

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

## Prerequisites

- **teams**: Claude Teams/Pro subscription + browser for OAuth
- **direct**: ANTHROPIC_API_KEY in environment
- **bedrock**: AWS CLI + credentials in ~/.aws/credentials
- **vertex**: gcloud CLI + authenticated + Vertex AI API enabled + Claude quota
- **foundry**: Azure AI Foundry endpoint + API key
