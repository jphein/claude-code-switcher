#!/usr/bin/env bash
# cc setup-* exit status (claude-code-switcher#16): a setup command that fails exits 1 and one that succeeds exits 0.
# Before, every setup-* branch dropped its function's status, so `cc setup-bedrock` with no aws CLI printed
# "✗ AWS CLI not found" and exited 0. Each command gets a missing-tool (or no-input) row and a success row with a stub
# tool on PATH and its answers on stdin. Runs in a throwaway HOME; no network (ollama's URL is a closed local port), no
# real tool, nothing outside the HOME is written.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
CC="$here/cc"
pass=0; fail=0
ok()   { echo "  PASS  $1"; pass=$((pass + 1)); }
bad()  { echo "  FAIL  $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1 (rc $RC; $(tail -n 2 "$H/out" | tr '\n' ' ' | cut -c1-160))"; fi; }
roots=()
cleanup() { for r in "${roots[@]}"; do rm -rf -- "$r"; done; }
trap cleanup EXIT
BASE=/usr/bin:/bin

fresh_home() {
  H=$(mktemp -d "${TMPDIR:-/var/tmp}/cc-setup.XXXXXX"); roots+=("$H")
  mkdir -p "$H/.config/claude-code" "$H/.claude" "$H/bin"
  echo teams > "$H/.config/claude-code/active-backend"
}
# run CMD INPUT: cc CMD in the throwaway HOME with INPUT on stdin; stdout+stderr to $H/out, rc to RC
run() { printf '%b' "$2" | HOME="$H" PATH="$H/bin:$BASE" CC_AUTO_SOURCE=1 bash "$CC" "$1" > "$H/out" 2>&1; RC=$?; }
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$H/bin/$1"; chmod +x "$H/bin/$1"; }
# a missing-tool row is a test only where the tool is really absent from the test's PATH
absent() { if PATH="$BASE" type -P "$1" >/dev/null 2>&1; then echo "  SKIP  $1 is on $BASE here: the missing-$1 row tests nothing"; return 1; fi; }

echo "setup-bedrock"
fresh_home
if absent aws; then run setup-bedrock ''; check "no aws CLI: exit 1, said" '[ $RC -eq 1 ] && grep -q "AWS CLI not found" "$H/out"'; fi
stub aws 'exit 0'; run setup-bedrock 'AKIDEXAMPLE\nsecretexample\nus-east-2\n'
check "stub aws, answers given: exit 0, credentials written" '[ $RC -eq 0 ] && grep -q "aws_access_key_id = AKIDEXAMPLE" "$H/.aws/credentials"'
rm -f "$H/.aws/credentials"; chmod 500 "$H/.aws"; run setup-bedrock 'AKIDEXAMPLE\nsecretexample\n\n'; chmod 700 "$H/.aws"
check "credentials cannot be written: exit 1" '[ $RC -eq 1 ]'

echo "setup-vertex"
fresh_home
if absent gcloud; then run setup-vertex ''; check "no gcloud: exit 1, said" '[ $RC -eq 1 ] && grep -q "gcloud not found" "$H/out"'; fi
stub gcloud 'echo "gcloud $*" >> "$HOME/gcloud.calls"; exit 0'; run setup-vertex 'my-project\n'
check "stub gcloud, project given: exit 0, project set" '[ $RC -eq 0 ] && grep -q "gcloud config set project my-project" "$H/gcloud.calls"'
stub gcloud '[ "$1" = auth ] && exit 1; exit 0'; run setup-vertex 'my-project\n'
check "gcloud auth login fails: exit 1" '[ $RC -eq 1 ]'
stub gcloud '[ "$1" = config ] && exit 1; exit 0'; run setup-vertex 'my-project\n'
check "gcloud config set project fails: exit 1" '[ $RC -eq 1 ]'
stub gcloud 'exit 0'; run setup-vertex ''
check "no project given: exit 1" '[ $RC -eq 1 ]'

echo "setup-foundry"
fresh_home
run setup-foundry 'my-resource\nazkey\n'
check "resource and key given: exit 0, foundry.env written" '[ $RC -eq 0 ] && grep -q "ANTHROPIC_FOUNDRY_RESOURCE=\"my-resource\"" "$H/.config/claude-code/foundry.env"'
run setup-foundry 'my-resource\n\n'
check "no key (Azure AD auth): exit 0, foundry.env without a key" '[ $RC -eq 0 ] && grep -q "ANTHROPIC_FOUNDRY_RESOURCE=" "$H/.config/claude-code/foundry.env" && ! grep -q API_KEY "$H/.config/claude-code/foundry.env"'
cp "$H/.config/claude-code/foundry.env" "$H/foundry.before"; run setup-foundry ''
check "no resource given: exit 1, foundry.env unchanged" '[ $RC -eq 1 ] && cmp -s "$H/foundry.before" "$H/.config/claude-code/foundry.env"'
rm -f "$H/.config/claude-code/foundry.env"; chmod 500 "$H/.config/claude-code"; run setup-foundry 'my-resource\n\n'; chmod 700 "$H/.config/claude-code"
check "foundry.env cannot be written: exit 1" '[ $RC -eq 1 ]'

echo "setup-direct"
fresh_home
run setup-direct 'sk-example-not-a-key\n'
check "key given: exit 0, direct.env written" '[ $RC -eq 0 ] && grep -q "ANTHROPIC_API_KEY=\"sk-example-not-a-key\"" "$H/.config/claude-code/direct.env"'
cp "$H/.config/claude-code/direct.env" "$H/direct.before"; run setup-direct ''
check "no key given: exit 1, direct.env unchanged" '[ $RC -eq 1 ] && cmp -s "$H/direct.before" "$H/.config/claude-code/direct.env"'
rm -f "$H/.config/claude-code/direct.env"; chmod 500 "$H/.config/claude-code"; run setup-direct 'sk-example-not-a-key\n'; chmod 700 "$H/.config/claude-code"
check "direct.env cannot be written: exit 1" '[ $RC -eq 1 ]'

echo "setup-teams"
fresh_home; run setup-teams ''
check "information only: exit 0" '[ $RC -eq 0 ]'

echo "setup-teamclaude"
fresh_home
if absent teamclaude; then run setup-teamclaude ''; check "no teamclaude CLI: exit 1, said" '[ $RC -eq 1 ] && grep -q "teamclaude CLI not found" "$H/out"'; fi
stub teamclaude 'exit 0'; run setup-teamclaude ''
check "stub teamclaude: exit 0" '[ $RC -eq 0 ] && grep -q "teamclaude CLI found" "$H/out"'

echo "setup-ollama"
fresh_home
if absent ollama; then run setup-ollama ''; check "no ollama: exit 1, said" '[ $RC -eq 1 ] && grep -q "Ollama not found" "$H/out"'; fi
stub ollama 'echo "ollama version is 0.14.2"'; run setup-ollama 'http://127.0.0.1:9\nqwen3-coder\n\n\n\n'
check "stub ollama, answers given: exit 0, ollama.env written" '[ $RC -eq 0 ] && grep -q "OLLAMA_MODEL=\"qwen3-coder\"" "$H/.config/claude-code/ollama.env"'
rm -f "$H/.config/claude-code/ollama.env"; chmod 500 "$H/.config/claude-code"; run setup-ollama 'http://127.0.0.1:9\n\n\n\n\n'; chmod 700 "$H/.config/claude-code"
check "ollama.env cannot be written: exit 1" '[ $RC -eq 1 ]'

echo "setup-accounts"
fresh_home
run setup-accounts '1\nt1\nn\n'
check "one account, no auth now: exit 0, its dir made" '[ $RC -eq 0 ] && [ -d "$H/.config/claude-code/accounts/t1" ]'
run setup-accounts 'two\n'
check "a count that is not a number: exit 1, said" '[ $RC -eq 1 ] && grep -q "not a number" "$H/out"'
if absent claude; then run setup-accounts '1\nt2\ny\n'; check "auth asked, no claude CLI: exit 1" '[ $RC -eq 1 ]'; fi
stub claude 'exit 0'; run setup-accounts '1\nt3\ny\n'
check "auth asked, stub claude logs in: exit 0" '[ $RC -eq 0 ]'
rm -rf "$H/.config/claude-code/accounts"; chmod 500 "$H/.config/claude-code"; run setup-accounts '1\nt4\nn\n'; chmod 700 "$H/.config/claude-code"
check "accounts dir cannot be made: exit 1" '[ $RC -eq 1 ]'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
