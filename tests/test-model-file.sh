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

echo "exactly 128 characters still pass (the cap is inclusive)"
fresh_home; id128="claude-$(printf 'x%.0s' $(seq 1 121))"; run direct
printf '%s\n' "$id128" > "$H/.config/claude-code/model"
check "a 128-character id is exported" '[ ${#id128} -eq 128 ] && [ "$(sourced_dash)" = "$id128" ] && [ "$(sourced_bash)" = "$id128" ]'

echo "a later model command wins over the ollama model (xreview PR 17 r1 #1)"
fresh_home; run ollama deepseek-r1:70b; run sonnet
check "after cc ollama X; cc sonnet, env.sh exports sonnet (dash and bash)" '[ "$(sourced_dash)" = claude-sonnet-5-5 ] && [ "$(sourced_bash)" = claude-sonnet-5-5 ]'
check "the ollama env.sh carries no fixed ANTHROPIC_MODEL export" '! grep -q "^export ANTHROPIC_MODEL=" "$H/.config/claude-code/env.sh"'

echo "an interrupted write leaves no temp file (xreview PR 17 r1 #2)"
if command -v setsid >/dev/null; then
  fresh_home; run direct
  printf '#!/bin/sh\nsleep 3\nexec /bin/mv "$@"\n' > "$H/bin/mv"; chmod +x "$H/bin/mv"   # a pause before the rename
  HOME="$H" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 setsid bash "$CC" sonnet > /dev/null 2>&1 &
  pid=$!; sleep 1; kill -TERM -- "-$pid" 2>/dev/null; wait "$pid"; rc=$?
  rm -f "$H/bin/mv"
  check "TERM mid-write: non-zero exit, no .model.* left, the old model kept" '[ $rc -ne 0 ] && [ -z "$(ls -A "$H/.config/claude-code" | grep "^\.model\.")" ] && [ "$(MF)" = claude-opus-5-5 ]'
else
  echo "  SKIP  setsid is needed to signal the run's process group"
fi

if command -v setsid >/dev/null; then
  # a pause after the temp file exists and before its rename: the trap names it (xreview PR 17 r2 #1)
  fresh_home; run direct
  printf '#!/bin/sh\nsleep 3\nexec /bin/chmod "$@"\n' > "$H/bin/chmod"; chmod +x "$H/bin/chmod"
  HOME="$H" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 setsid bash "$CC" haiku > /dev/null 2>&1 &
  pid=$!; sleep 1; pre=$(ls -A "$H/.config/claude-code" | grep -c "^\.model\.")
  kill -TERM -- "-$pid" 2>/dev/null; wait "$pid"; rc=$?
  rm -f "$H/bin/chmod"
  check "TERM after the temp file exists: it was there, and is gone" '[ "$pre" -eq 1 ] && [ $rc -ne 0 ] && [ -z "$(ls -A "$H/.config/claude-code" | grep "^\.model\.")" ] && [ "$(MF)" = claude-opus-5-5 ]'
fi

echo "a write that fails after the temp file exists removes it (xreview PR 17 r3)"
# a file-size limit of 0 makes the write itself fail (EFBIG; SIGXFSZ ignored, as an inherited disposition), after the
# exclusive create of the empty temp file succeeded
fresh_home; run direct
# stderr goes through a pipe (the limit would stop a write to a file too)
errtxt=$(HOME="$H" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 bash -c 'trap "" XFSZ; ulimit -f 0; exec bash "$1" sonnet' _ "$CC" 2>&1 > /dev/null); rc=$?
check "exit non-zero, the old model kept, no .model.* left" '[ $rc -ne 0 ] && [ "$(MF)" = claude-opus-5-5 ] && [ -z "$(ls -A "$H/.config/claude-code" | grep "^\.model\.")" ]'
check "it says the write failed" '[[ "$errtxt" == *"could not write the model"* ]]'
# a name already taken: the exclusive create fails, and that file is left as it was
fresh_home; run direct; echo KEEP > "$H/.config/claude-code/.model.taken"
check "a temp name that exists is never reused (noclobber control)" '( set -C; : > "$H/.config/claude-code/.model.taken" ) 2>/dev/null; [ "$(cat "$H/.config/claude-code/.model.taken")" = KEEP ]'

echo "a caller's noclobber does not stop the write after the exclusive create (xreview PR 17 r4)"
fresh_home; run direct
HOME="$H" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 bash -C "$CC" sonnet > /dev/null 2>&1; rc=$?
check "bash -C cc sonnet: exit 0, the model switched, no .model.* left" '[ $rc -eq 0 ] && [ "$(MF)" = claude-sonnet-5-5 ] && [ -z "$(ls -A "$H/.config/claude-code" | grep "^\.model\.")" ]'
# bash keeps SHELLOPTS readonly, so the assignment is made by env (xreview PR 17 r5); the control proves it took
ctl=$(env SHELLOPTS=noclobber bash -c 'case $- in *C*) echo on ;; *) echo off ;; esac')
env HOME="$H" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 SHELLOPTS=noclobber bash "$CC" haiku > /dev/null 2>&1; rc=$?
check "exported SHELLOPTS=noclobber (control: the child has noclobber on): the same" '[ "$ctl" = on ] && [ $rc -eq 0 ] && [ "$(MF)" = claude-haiku-5-5 ]'

echo "the reader, cc and the dry-run plan apply one rule to brackets (xreview PR 17 r2 #2)"
fresh_home; run direct
for v in 'foo[2m]' 'x[1m][1m]' 'claude[1m]x' 'a]b' 'a[b' 'claude-opus-5-5[1m'; do
  printf '%s\n' "$v" > "$H/.config/claude-code/model"
  run teamclaude --dry-run --json
  check "[$v]: not exported, and the plan says unset" '[ "$(sourced_dash)" = unset ] && [ "$(sourced_bash)" = unset ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1]))[\"env\"]; assert \"ANTHROPIC_MODEL\" not in d[\"set\"]" "$H/out"'
done
printf 'x[1m]\n' > "$H/.config/claude-code/model"
run teamclaude --dry-run --json
check "[x[1m]]: exported, and the plan says set" '[ "$(sourced_dash)" = "x[1m]" ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1]))[\"env\"]; assert \"ANTHROPIC_MODEL\" in d[\"set\"]" "$H/out"'

echo "a model file this user cannot read: the switch and its plan agree (xreview PR 17 r1 #3)"
if [ "$(id -u)" -ne 0 ]; then
  fresh_home; run direct; chmod 000 "$H/.config/claude-code/model"
  run haiku --dry-run --json
  check "the dry run plans it: exit 0, files = [model]" '[ $RC -eq 0 ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d[\"files\"]==[\"model\"]" "$H/out"'
  run teamclaude --dry-run --json   # the stub's cache pins no model, so the switch leaves the model file alone
  check "a dry run that leaves the model alone does not list it" '[ $RC -eq 0 ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert \"model\" not in d[\"files\"] and d[\"files\"]" "$H/out"'
  run haiku
  check "the real switch replaces it (control)" '[ $RC -eq 0 ] && [ "$(MF)" = claude-haiku-5-5 ]'
else
  echo "  SKIP  the unreadable-file case needs an unprivileged user"
fi

echo "the dry-run plan names ANTHROPIC_MODEL (xreview PR 17 r1 #4)"
fresh_home; run direct; run sonnet --dry-run --json
check "a model switch: ANTHROPIC_MODEL changed and set" '[ $RC -eq 0 ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1]))[\"env\"]; assert \"ANTHROPIC_MODEL\" in d[\"changed\"] and \"ANTHROPIC_MODEL\" in d[\"set\"] and \"ANTHROPIC_MODEL\" not in d[\"unset\"]" "$H/out"'
check "the model value itself is not printed" '! grep -q claude-sonnet-5-5\" "$H/out" || python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d[\"model\"][\"to\"]==\"claude-sonnet-5-5\"" "$H/out"'
printf 'unset ANTHROPIC_MODEL\nexport CLAUDE_CODE_USE_BEDROCK=1\n' > "$H/.config/claude-code/env.sh"
run direct --dry-run --json
check "refreshing an old env.sh: ANTHROPIC_MODEL set" '[ $RC -eq 0 ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1]))[\"env\"]; assert \"ANTHROPIC_MODEL\" in d[\"set\"]" "$H/out"'

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
