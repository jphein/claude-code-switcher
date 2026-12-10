# claude-code-switcher — outside backends

Tiered backlog of every outside source or service this project talks to (rule: every project with outside sources keeps this file).
Status: live · planned · idea. Account/plan: what it needs. Caveats: rights/terms. Token: the credential the call needs (name the vault item or the kind, never a value). Token-less by: a route that needs no credential, or "unclear".

| tier | backend | what for | account / plan | caveats | status | Token | Token-less by |
|---|---|---|---|---|---|---|---|
| real API | Anthropic first-party API (teams and direct providers) | model calls through `cc teams` / `cc direct` | Teams accounts or a direct key | Teams account terms unclear | live | per-account OAuth login kept in each account's `CLAUDE_CONFIG_DIR`, or a direct key | no |
| real API | Anthropic usage endpoint (`api.anthropic.com/api/oauth/usage`) | `cc usage` and `cc usage --probe` rate-limit status | Teams account | endpoint is not a documented API in the repo | live | the account's OAuth token (same as above) | no |
| vendor | AWS Bedrock (`us.anthropic.` model IDs) | model calls through `cc bedrock` | AWS account (unclear) | unclear | live | AWS credentials set by `cc setup-bedrock` (`README.md:23`) | no |
| vendor | Google Vertex AI (`@`-dated model IDs) | model calls through `cc vertex` | GCP project (unclear) | unclear | live | unclear | unclear |
| real API | Ollama (self-hosted endpoint, URL and models in `ollama.env`) | local model calls through `cc ollama` | own host | no auth; reduced model quality | live | none | yes (`CLAUDE.md:64`: no auth) |

## Where this came from

- Anthropic first-party and teams: `CLAUDE.md:85`, `CLAUDE.md:17`
- Usage endpoint: `CLAUDE.md:9`, `CLAUDE.md:104`
- Bedrock: `CLAUDE.md:29`, `README.md:23`
- Vertex: `CLAUDE.md:30`
- Ollama: `CLAUDE.md:21`, `CLAUDE.md:33`, `CLAUDE.md:64`

Skeleton written 2026-12-10 from the repo's own files only; unclear cells are for the owner.
