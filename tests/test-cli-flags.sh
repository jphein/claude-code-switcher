#!/usr/bin/env bash
# cc --json and --dry-run (claude-code-switcher#10, lexicon interfaces gaps no_json / no_dry_run / no_tests).
# --json: one JSON object on stdout, the human text on stderr. --dry-run: a command that writes runs against a sandbox
# and reports what it would change, by NAME only (env.sh can carry an API key), and writes nothing outside the sandbox.
# Runs in a throwaway HOME with a stub teamclaude; no network, no paid probe.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
CC="$here/cc"
pass=0; fail=0
ok()  { echo "  PASS  $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
SECRET=FAKEKEY_cliflags_0123456789   # a recognisable stand-in, not shaped like any vendor key
roots=()
cleanup() { for r in "${roots[@]}"; do rm -rf "$r"; done; }
trap cleanup EXIT

# fresh_home: a HOME on bedrock with a direct.env that holds a (fake) key and a teamclaude stub
fresh_home() {
  H=$(mktemp -d "${TMPDIR:-/var/tmp}/cc-flags.XXXXXX"); roots+=("$H")
  mkdir -p "$H/.config/claude-code/accounts/team2" "$H/.claude" "$H/bin"
  echo '{"model": "claude-opus-5-5", "theme": "dark"}' > "$H/.claude/settings.json"
  echo bedrock > "$H/.config/claude-code/active-backend"
  printf '# Claude Code active backend: bedrock (old)\nunset ANTHROPIC_BASE_URL\nexport CLAUDE_CODE_USE_BEDROCK=1\nexport AWS_REGION=us-west-1\n' \
    > "$H/.config/claude-code/env.sh"
  printf 'export ANTHROPIC_API_KEY=%s\n' "$SECRET" > "$H/.config/claude-code/direct.env"
  chmod 600 "$H/.config/claude-code/direct.env" "$H/.config/claude-code/env.sh"
  printf '#!/bin/sh\necho "export ANTHROPIC_BASE_URL=http://localhost:3456"\n' > "$H/bin/teamclaude"; chmod +x "$H/bin/teamclaude"
}
# snap: a fingerprint of everything cc may write (content and mode), and the config dir's listing
snap() { (cd "$H" && find .config .claude -printf '%p %m\n' | sort; find .config .claude -type f -exec sha256sum {} + | sort); }
# run ARGS...: cc in the throwaway HOME; stdout to $H/out, stderr to $H/err, rc to RC
run() { HOME="$H" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 bash "$CC" "$@" > "$H/out" 2> "$H/err"; RC=$?; }
js() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2], {}, {"d": d}))' "$H/out" "$1" 2>/dev/null; }
valid_json() { python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$H/out" 2>/dev/null; }

echo "status --json"
fresh_home; run status --json
check "exit 0" '[ $RC -eq 0 ]'
check "stdout is one JSON object" 'valid_json'
check "provider bedrock" '[ "$(js "d[\"provider\"]")" = bedrock ]'
check "model from settings" '[ "$(js "d[\"model\"]")" = claude-opus-5-5 ]'
check "version present" '[ -n "$(js "d[\"version\"]")" ]'
check "no box text on stdout" '! grep -q "╔" "$H/out"'
run --json
check "bare cc --json is status" '[ "$(js "d[\"provider\"]")" = bedrock ]'

echo "version --json"
run version --json
check "version JSON" '[ $RC -eq 0 ] && [ -n "$(js "d[\"version\"]")" ]'

echo "--dry-run direct (a provider switch whose env.sh carries a key)"
fresh_home; before=$(snap); run --dry-run direct
check "exit 0" '[ $RC -eq 0 ]'
check "nothing written outside the sandbox" '[ "$(snap)" = "$before" ]'
check "no sandbox left behind" '[ -z "$(ls -A "$H/.config/claude-code" | grep -i dry)" ]'
check "says backend bedrock → direct" 'grep -q "bedrock → direct" "$H/out"'
check "names the key variable" 'grep -q ANTHROPIC_API_KEY "$H/out"'
check "never prints the key" '! grep -q "$SECRET" "$H/out" "$H/err"'
check "says nothing was written" 'grep -qi "nothing written" "$H/out"'
check "does not claim a switch" '! grep -qi "switched" "$H/out" "$H/err"'

echo "--dry-run --json direct"
fresh_home; before=$(snap); run direct --dry-run --json
check "exit 0, JSON" '[ $RC -eq 0 ] && valid_json'
check "dry_run true" '[ "$(js "d[\"dry_run\"]")" = True ]'
check "backend from/to" '[ "$(js "d[\"backend\"][\"from\"]")/$(js "d[\"backend\"][\"to\"]")" = bedrock/direct ]'
check "env set names ANTHROPIC_API_KEY" '[ "$(js "\"ANTHROPIC_API_KEY\" in d[\"env\"][\"set\"]")" = True ]'
check "env drops the bedrock names" '[ "$(js "\"CLAUDE_CODE_USE_BEDROCK\" in d[\"env\"][\"dropped\"]")" = True ]'
check "files lists env.sh and active-backend" '[ "$(js "{\"env.sh\",\"active-backend\"} <= set(d[\"files\"])")" = True ]'
check "never prints the key (JSON)" '! grep -q "$SECRET" "$H/out" "$H/err"'
check "nothing written" '[ "$(snap)" = "$before" ]'

echo "--dry-run haiku (a model switch)"
fresh_home; before=$(snap); run haiku --dry-run --json
check "exit 0, JSON" '[ $RC -eq 0 ] && valid_json'
check "model from/to" '[ "$(js "d[\"model\"][\"from\"]")" = claude-opus-5-5 ] && [ "$(js "d[\"model\"][\"to\"]")" != claude-opus-5-5 ]'
check "files lists settings.json only" '[ "$(js "d[\"files\"] == [\"settings.json\"]")" = True ]'
check "nothing written" '[ "$(snap)" = "$before" ]'

echo "--dry-run teamclaude --mitm (flag order kept for the subcommand)"
fresh_home; before=$(snap); run teamclaude --dry-run --mitm --json
check "exit 0, JSON" '[ $RC -eq 0 ] && valid_json'
check "backend to teamclaude" '[ "$(js "d[\"backend\"][\"to\"]")" = teamclaude ]'
check "MITM block planned (HTTPS_PROXY set)" '[ "$(js "\"HTTPS_PROXY\" in d[\"env\"][\"set\"]")" = True ]'
check "nothing written (no cache made)" '[ "$(snap)" = "$before" ]'

echo "--dry-run ollama MODEL (writes ollama.env)"
fresh_home; before=$(snap); run ollama --dry-run deepseek-r1:70b --json
check "exit 0, JSON" '[ $RC -eq 0 ] && valid_json'
check "files lists ollama.env" '[ "$(js "\"ollama.env\" in d[\"files\"]")" = True ]'
check "nothing written" '[ "$(snap)" = "$before" ]'

echo "--dry-run account team2"
fresh_home; before=$(snap); run --dry-run account team2 --json
check "exit 0, JSON" '[ $RC -eq 0 ] && valid_json'
check "env sets CLAUDE_CONFIG_DIR" '[ "$(js "\"CLAUDE_CONFIG_DIR\" in d[\"env\"][\"set\"]")" = True ]'
check "nothing written" '[ "$(snap)" = "$before" ]'

echo "a real switch with --json"
fresh_home; run sonnet --json
check "exit 0, JSON" '[ $RC -eq 0 ] && valid_json'
check "ok and dry_run false" '[ "$(js "d[\"ok\"]")/$(js "d[\"dry_run\"]")" = True/False ]'
check "model written" '[ "$(js "d[\"model\"]")" = "$(python3 -c "import json;print(json.load(open(\"$H/.claude/settings.json\"))[\"model\"])")" ]'
check "human text on stderr" 'grep -q "Sonnet" "$H/err"'
check "settings keeps its other keys" 'grep -q theme "$H/.claude/settings.json"'
fresh_home; run direct --json
check "provider switch: JSON names provider, not the key" '[ "$(js "d[\"provider\"]")" = direct ] && ! grep -q "$SECRET" "$H/out" "$H/err"'

echo "refusals"
fresh_home; before=$(snap)
for c in setup-direct setup-accounts check scan usage; do
  run "$c" --dry-run
  check "--dry-run $c refused (exit 2, nothing written)" '[ $RC -eq 2 ] && [ "$(snap)" = "$before" ] && grep -q "dry-run" "$H/err"'
done
for c in check help setup; do
  run "$c" --json
  check "--json $c refused (exit 2)" '[ $RC -eq 2 ] && grep -q "json" "$H/err"'
done
run --dry-run status
check "--dry-run status is a plain status (exit 0)" '[ $RC -eq 0 ] && grep -q bedrock "$H/out"'

echo "a failing command under --json"
fresh_home; run account nosuch --json
check "exit 1, nothing on stdout" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'

echo "the sandbox is private and removed even when the run fails"
fresh_home; mkdir -p "$H/bin2"; printf '#!/bin/sh\nexit 3\n' > "$H/bin/python3"; chmod +x "$H/bin/python3"
run --dry-run sonnet
check "no sandbox left after a failed run" '[ -z "$(ls -A "$H/.config/claude-code" | grep -i dry)" ]'
check "a failed report exits non-zero and says so" '[ $RC -ne 0 ] && grep -q "report failed" "$H/err" && [ ! -s "$H/out" ]'

echo "a sandbox a killed run left (over an hour old) is swept; a fresh one is not"
fresh_home; mkdir -p "$H/.config/claude-code/.dry-run.old1" "$H/.config/claude-code/.dry-run.new1"
touch -d '2 hours ago' "$H/.config/claude-code/.dry-run.old1"
run --dry-run sonnet
check "old sandbox swept" '[ ! -e "$H/.config/claude-code/.dry-run.old1" ]'
check "fresh sandbox (another run's) kept" '[ -d "$H/.config/claude-code/.dry-run.new1" ]'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
