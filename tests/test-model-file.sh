#!/usr/bin/env bash
# The model choice is per host (row 1c891223): cc writes it to ~/.config/claude-code/model, never to the tracked
# ~/.claude/settings.json, and env.sh exports it as ANTHROPIC_MODEL when sourced. Only a model id's characters pass the
# reader, so the file can never carry shell text into a shell. Runs in a throwaway HOME; no network.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
CC="$here/cc"
pass=0; fail=0
ok()  { echo "  PASS  $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
command -v dash >/dev/null || { echo "SKIP: dash is needed (env.sh must work in a POSIX sh)"; exit 1; }
roots=(); trap 'for r in "${roots[@]}"; do rm -rf "$r"; done' EXIT
SETTINGS_TEXT='{"model": "claude-sonnet-5-5", "theme": "dark"}'
fresh_home() {
  H=$(mktemp -d "${TMPDIR:-/var/tmp}/cc-model.XXXXXX"); roots+=("$H")
  mkdir -p "$H/.config/claude-code" "$H/.claude" "$H/bin"
  printf '%s\n' "$SETTINGS_TEXT" > "$H/.claude/settings.json"
  printf '#!/bin/sh\necho "export ANTHROPIC_BASE_URL=http://localhost:3456"\n' > "$H/bin/teamclaude"; chmod +x "$H/bin/teamclaude"
}
run() { HOME="$H" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 bash "$CC" "$@" > "$H/out" 2> "$H/err"; RC=$?; }
MF() { head -n 1 "$H/.config/claude-code/model" 2>/dev/null; }
# sourced: what ANTHROPIC_MODEL is after sourcing env.sh in sh (dash) and in bash, and that no helper variable is left
sourced_dash() { HOME="$H" dash -c '. "$HOME/.config/claude-code/env.sh"; echo "${ANTHROPIC_MODEL-unset}${_cc_m+ LEFT}"'; }
sourced_bash() { HOME="$H" bash -c '. "$HOME/.config/claude-code/env.sh"; echo "${ANTHROPIC_MODEL-unset}${_cc_m+ LEFT}"'; }
settings_same() { [ "$(cat "$H/.claude/settings.json")" = "$SETTINGS_TEXT" ]; }

echo "a model command writes the model file, never settings.json"
fresh_home; run direct
check "provider switch: exit 0" '[ $RC -eq 0 ]'
check "provider switch: the model file holds its model" '[ "$(MF)" = claude-opus-5-5 ]'
for c in sonnet haiku opus45 sonnet45 opus; do
  run "$c"
  check "cc $c: exit 0, model file changed to a model id" '[ $RC -eq 0 ] && [[ "$(MF)" =~ ^claude- ]]'
done
check "settings.json byte-identical after six switches" 'settings_same'
check "the model file is 0644 and a regular file" '[ "$(stat -c %a "$H/.config/claude-code/model")" = 644 ] && [ -f "$H/.config/claude-code/model" ] && [ ! -L "$H/.config/claude-code/model" ]'
check "no temp file left" '[ -z "$(ls -A "$H/.config/claude-code" | grep "^\.model\.")" ]'

echo "env.sh exports the model file as ANTHROPIC_MODEL"
check "dash" '[ "$(sourced_dash)" = claude-opus-5-5 ]'
check "bash" '[ "$(sourced_bash)" = claude-opus-5-5 ]'
run sonnet
check "a model command needs no env.sh rewrite: the next source sees it" '[ "$(sourced_dash)" = claude-sonnet-5-5 ]'
check "status shows the model file" 'run status; grep -q "Model    : claude-sonnet-5-5" "$H/out"'
check "status --json shows it" 'run status --json; grep -q "\"model\": \"claude-sonnet-5-5\"" "$H/out"'

echo "every provider's id shape passes the reader"
for id in us.anthropic.claude-opus-5-5 'claude-opus-4-5@20251101' 'claude-sonnet-4-5-20250929[1m]' deepseek-r1:70b library/qwen3-coder; do
  printf '%s\n' "$id" > "$H/.config/claude-code/model"
  check "$id: dash and bash" '[ "$(sourced_dash)" = "$id" ] && [ "$(sourced_bash)" = "$id" ]'
done

echo "anything else is never exported, and never runs"
PWN="$H/PWNED"
long=$(printf 'x%.0s' $(seq 1 129))
for v in "claude-x\$(touch $PWN)" "claude-x\`touch $PWN\`" 'a b' '-rf' 'claude;id' 'claude|id' "claude'x" 'claude"x' '$HOME' "$long" '' '[1m]'; do
  printf '%s\n' "$v" > "$H/.config/claude-code/model"
  check "hostile [${v:0:24}]: unset in dash and bash" '[ "$(sourced_dash)" = unset ] && [ "$(sourced_bash)" = unset ]'
done
check "no injected command ran" '[ ! -e "$PWN" ]'
printf 'claude-opus-5-5\n$(touch %s)\n' "$PWN" > "$H/.config/claude-code/model"
check "only the first line is read" '[ "$(sourced_dash)" = claude-opus-5-5 ] && [ ! -e "$PWN" ]'
printf 'claude-x$(touch %s)\n' "$PWN" > "$H/.config/claude-code/model"
run status --json
check "status ignores an invalid model file (falls back to settings.json)" 'grep -q "\"model\": \"claude-sonnet-5-5\"" "$H/out" && [ ! -e "$PWN" ]'

echo "a model id cc would not write is refused"
fresh_home; run ollama 'bad name'
check "ollama with a bad name: exit 2, model file not made" '[ $RC -eq 2 ] && [ ! -e "$H/.config/claude-code/model" ]'
run ollama deepseek-r1:70b
check "ollama MODEL: the model file holds it" '[ $RC -eq 0 ] && [ "$(MF)" = deepseek-r1:70b ]'
check "ollama: env.sh exports it (dash)" '[ "$(sourced_dash)" = deepseek-r1:70b ]'

echo "a link at the model file's path is replaced, never written through"
fresh_home; echo KEEP > "$H/target"; ln -s "$H/target" "$H/.config/claude-code/model"
run haiku
check "exit 0, the link replaced by a file, its target untouched" '[ $RC -eq 0 ] && [ ! -L "$H/.config/claude-code/model" ] && [ "$(cat "$H/target")" = KEEP ]'

echo "an env.sh from before the model file is named, not rewritten"
fresh_home; printf 'unset ANTHROPIC_MODEL\nexport CLAUDE_CODE_USE_BEDROCK=1\n' > "$H/.config/claude-code/env.sh"; echo bedrock > "$H/.config/claude-code/active-backend"
old=$(sha256sum < "$H/.config/claude-code/env.sh")
run sonnet
check "exit 0, a warning naming cc bedrock, env.sh unchanged" '[ $RC -eq 0 ] && grep -q "run cc bedrock once" "$H/err" && [ "$(sha256sum < "$H/.config/claude-code/env.sh")" = "$old" ]'
run bedrock
check "cc bedrock refreshes it: the reader line is in" '[ $RC -eq 0 ] && grep -qx "# cc-model-file-1" "$H/.config/claude-code/env.sh"'
run sonnet
check "and the warning is gone" '[ $RC -eq 0 ] && ! grep -q "does not read the model file" "$H/err"'

echo "--dry-run reports the model file and writes nothing"
fresh_home; run direct; before=$(cd "$H" && find .config .claude -type f -exec sha256sum {} + | sort)
run haiku --dry-run --json
check "plan: model from/to, files = [model]" '[ $RC -eq 0 ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d[\"model\"][\"from\"]==\"claude-opus-5-5\" and d[\"model\"][\"to\"]!=\"claude-opus-5-5\" and d[\"files\"]==[\"model\"]" "$H/out"'
check "nothing written" '[ "$(cd "$H" && find .config .claude -type f -exec sha256sum {} + | sort)" = "$before" ]'

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
