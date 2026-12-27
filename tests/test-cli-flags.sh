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

# fresh_home [BASE]: a HOME (in BASE, else TMPDIR) on bedrock with a direct.env that holds a (fake) key and a teamclaude stub
fresh_home() {
  H=$(mktemp -d "${1:-${TMPDIR:-/var/tmp}}/cc-flags.XXXXXX"); roots+=("$H")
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
check "files lists the model file only (never settings.json)" '[ "$(js "d[\"files\"] == [\"model\"]")" = True ]'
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
check "model written to the host's model file" '[ "$(js "d[\"model\"]")" = "$(head -n 1 "$H/.config/claude-code/model")" ] && [ "$(js "d[\"model\"]")" != claude-opus-5-5 ]'
check "human text on stderr" 'grep -q "Sonnet" "$H/err"'
check "settings.json is left alone (row 1c891223)" '[ "$(cat "$H/.claude/settings.json")" = "{\"model\": \"claude-opus-5-5\", \"theme\": \"dark\"}" ]'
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

echo "the sandbox is removed even when the report fails"
# a python3 that fails only the report (its program reads CC_REAL), so the switch itself succeeds in the sandbox
fresh_home; printf '#!/bin/sh\ncase "$*" in *CC_REAL*) exit 3 ;; esac\nexec /usr/bin/python3 "$@"\n' > "$H/bin/python3"; chmod +x "$H/bin/python3"
run --dry-run sonnet
check "no sandbox left after a failed run" '[ -z "$(ls -A "$H/.config/claude-code" | grep -i dry)" ]'
check "a failed report exits non-zero and says so" '[ $RC -ne 0 ] && grep -q "report failed" "$H/err" && [ ! -s "$H/out" ]'

echo "the sweep takes only cc's own sandboxes whose run is gone (xreview #15 r1 #4)"
fresh_home; C="$H/.config/claude-code"
sleep 0 & dead=$!; wait "$dead"
boot=$(cat /proc/sys/kernel/random/boot_id); ns=$(readlink /proc/self/ns/pid)
me="$boot $ns"   # the identity cc writes: the kernel's boot id and the pid namespace
T=cc-owner-1      # the owner line's format tag
mkdir -p "$C/.dry-run.dead01" "$C/.dry-run.live01" "$C/.dry-run.noown1" "$C/.dry-run.archive" "$C/.dry-run.badpid" "$C/.dry-run.pid001" \
  "$C/.dry-run.ohost1" "$C/.dry-run.ons001" "$C/.dry-run.oldfmt" "$C/.dry-run.hstfmt"
echo "$T 1 $me" > "$C/.dry-run.pid001/owner"
echo "$T $dead $me" > "$C/.dry-run.dead01/owner"; echo "$T $$ $me" > "$C/.dry-run.live01/owner"; echo "$T $dead $me" > "$C/.dry-run.archive/owner"
echo 'x; rm -rf ~' > "$C/.dry-run.badpid/owner"
echo "$T $dead 00000000-0000-4000-8000-000000000000 $ns" > "$C/.dry-run.ohost1/owner"   # another machine, same namespace inode
echo "$T $dead $boot pid:[1]" > "$C/.dry-run.ons001/owner"
echo "$dead $HOSTNAME $ns" > "$C/.dry-run.hstfmt/owner"   # a hostname proves no machine (xreview #15 r7 #1)
mkdir -p "$C/.dry-run.untag1"; echo "$dead $me" > "$C/.dry-run.untag1/owner"   # untagged, even naming this very boot (r8 #1)
mkdir -p "$C/.dry-run.othtag"; echo "cc-owner-2 $dead $me" > "$C/.dry-run.othtag/owner"   # a format this cc does not know
echo "$dead" > "$C/.dry-run.oldfmt/owner"
touch -d '2 days ago' "$C"/.dry-run.*
run --dry-run sonnet
check "a sandbox whose run is gone is swept" '[ ! -e "$C/.dry-run.dead01" ]'
check "a sandbox whose run is alive is kept, however old" '[ -d "$C/.dry-run.live01" ]'
check "a directory without an owner file is kept" '[ -d "$C/.dry-run.noown1" ]'
check "a directory of another name shape is kept" '[ -d "$C/.dry-run.archive" ]'
check "an owner file that is not a pid is kept" '[ -d "$C/.dry-run.badpid" ]'
check "a pid that runs as another user (pid 1) is kept (xreview #15 r2 #4)" '[ -d "$C/.dry-run.pid001" ]'
check "another boot's sandbox, same pid namespace inode, is kept (xreview #15 r7 #1)" '[ -d "$C/.dry-run.ohost1" ]'
check "an owner naming a hostname, not a boot id, is kept (xreview #15 r7 #1)" '[ -d "$C/.dry-run.hstfmt" ]'
check "an untagged owner is kept even when its fields match this run (xreview #15 r8 #1)" '[ -d "$C/.dry-run.untag1" ]'
check "an owner with another format tag is kept" '[ -d "$C/.dry-run.othtag" ]'
check "another pid namespace's sandbox is kept (xreview #15 r6 #1)" '[ -d "$C/.dry-run.ons001" ]'
check "an owner with no host or namespace is kept" '[ -d "$C/.dry-run.oldfmt" ]'
fresh_home; cat > "$H/bin/python3" <<'STUB'
#!/bin/sh
# records the sandbox's owner line when the dry-run report runs (CC_SBX is the sandbox's cfg/)
[ -n "${CC_SBX:-}" ] && cat "$CC_SBX/../owner" > "$HOME/owner-seen"
exec /usr/bin/python3 "$@"
STUB
chmod +x "$H/bin/python3"; run --dry-run sonnet
check "a dry run's own owner line is: cc-owner-1 pid boot pidns" '[ $RC -eq 0 ] && grep -Eq "^cc-owner-1 [1-9][0-9]* " "$H/owner-seen" && [ "$(cut -d" " -f3- "$H/owner-seen")" = "$me" ]'

echo "no config entry can collide with the settings copy (xreview #15 r1 #1)"
fresh_home; C="$H/.config/claude-code"
echo REAL-CFG-SETTINGS > "$C/settings.json"; echo REAL-ABSENT > "$C/settings.absent"; echo '{"model": "real-ja"}' > "$C/settings.json.absent"   # JSON, so a write-through would succeed
before=$(snap); run haiku --dry-run
check "with ~/.claude/settings.json: nothing written" '[ $RC -eq 0 ] && [ "$(snap)" = "$before" ]'
rm "$H/.claude/settings.json"; before=$(snap); run haiku --dry-run
check "without it: nothing written" '[ "$(snap)" = "$before" ]'

echo "an Ollama model is a name, never sed text (xreview #15 r1 #2)"
fresh_home; printf 'export OLLAMA_MODEL="qwen3-coder"\n' > "$H/.config/claude-code/ollama.env"
evil=$(printf 'x"|\nw %s/pwned\n#' "$H")
before=$(snap); run --dry-run ollama "$evil"
check "dry run: refused (exit 2), nothing written" '[ $RC -eq 2 ] && [ ! -e "$H/pwned" ] && [ "$(snap)" = "$before" ]'
run ollama "$evil"
check "real run: refused (exit 2), no file written by sed" '[ $RC -eq 2 ] && [ ! -e "$H/pwned" ] && [ "$(snap)" = "$before" ]'
run ollama deepseek-r1:70b
check "a real model name still works" '[ $RC -eq 0 ] && grep -q "OLLAMA_MODEL=\"deepseek-r1:70b\"" "$H/.config/claude-code/ollama.env"'

echo "foundry.env is data, never sourced (xreview #15 r1 #3)"
fresh_home; F="$H/.config/claude-code/foundry.env"
printf 'export ANTHROPIC_FOUNDRY_API_KEY="$(touch %s/pwned2)FAKEKEY_sub"\nexport ANTHROPIC_FOUNDRY_API_KEY =FAKEKEY_bad\n' "$H" > "$F"
before=$(snap); run --dry-run foundry
check "dry run: no command in it ran" '[ ! -e "$H/pwned2" ] && [ "$(snap)" = "$before" ]'
check "dry run: no value from it on stdout or stderr" '! grep -q "FAKEKEY" "$H/out" "$H/err"'
run foundry
check "real run: no command in it ran" '[ ! -e "$H/pwned2" ]'
check "real run: no value from it on stdout or stderr" '! grep -q "FAKEKEY" "$H/out" "$H/err"'
check "real run: the bad value is not in env.sh" '! grep -q "FAKEKEY" "$H/.config/claude-code/env.sh"'
printf '# Azure AI Foundry credentials (sourced by cc foundry)\nexport ANTHROPIC_FOUNDRY_BASE_URL="https://res.services.ai.azure.com/anthropic"\nexport ANTHROPIC_FOUNDRY_API_KEY="%s"\n' "$SECRET" > "$F"
run foundry
check "setup-foundry's file: key and base URL reach env.sh" 'grep -q "^export ANTHROPIC_FOUNDRY_API_KEY=$SECRET\$" "$H/.config/claude-code/env.sh" && grep -q "^export ANTHROPIC_FOUNDRY_BASE_URL=https://res.services.ai.azure.com/anthropic\$" "$H/.config/claude-code/env.sh"'
check "and the key is not printed" '! grep -q "$SECRET" "$H/out" "$H/err"'

echo "a dry run on a fresh HOME makes no config dir (xreview #15 r1 #5)"
fresh_home; rm -rf "$H/.config"
run --dry-run direct
check "dry run: exit 0, no ~/.config/claude-code made" '[ $RC -eq 0 ] && [ ! -e "$H/.config/claude-code" ]'
run --dry-run setup-direct
check "refused dry run: no ~/.config/claude-code made" '[ $RC -eq 2 ] && [ ! -e "$H/.config/claude-code" ]'
for c in status version account; do
  run "$c" --dry-run
  check "read-only $c --dry-run: exit 0, no ~/.config/claude-code made (xreview #15 r2 #2)" '[ $RC -eq 0 ] && [ ! -e "$H/.config/claude-code" ]'
done
for c in status version; do
  run "$c" --json
  check "read-only $c --json: exit 0, JSON, no ~/.config/claude-code made (xreview #15 r9 #2)" '[ $RC -eq 0 ] && valid_json && [ ! -e "$H/.config/claude-code" ]'
done

echo "what this user cannot write for real, the dry run cannot write either (xreview #15 r14)"
if [ "$(id -u)" -ne 0 ]; then
  # a settings.json owned by someone else: this user's copy of it is writable whatever its mode. The cp stub stands in
  # for that (an unprivileged cp -p keeps no owner), so the sandbox's copy comes out writable.
  # a model switch never writes settings.json (row 1c891223), so a read-only one changes nothing for it
  fresh_home; chmod 444 "$H/.claude/settings.json"; before=$(sha256sum < "$H/.claude/settings.json")
  run sonnet --json
  check "a read-only settings.json: a model switch still works and leaves it alone" '[ $RC -eq 0 ] && [ "$(sha256sum < "$H/.claude/settings.json")" = "$before" ]'
  run haiku --dry-run --json
  check "the dry run plans it the same" '[ $RC -eq 0 ] && valid_json'
  # a read-only model file is still replaced (by a rename in its directory), for real and in the plan
  fresh_home; echo claude-opus-5-5 > "$H/.config/claude-code/model"; chmod 444 "$H/.config/claude-code/model"
  run sonnet --dry-run --json
  check "a read-only model file: the dry run plans the switch" '[ $RC -eq 0 ] && valid_json'
  run sonnet --json
  check "a read-only model file: the real switch replaces it (control)" '[ $RC -eq 0 ] && [ "$(head -n 1 "$H/.config/claude-code/model")" != claude-opus-5-5 ]'
  fresh_home; chmod 444 "$H/.config/claude-code/env.sh"
  printf '#!/bin/sh\nfor a; do last=$a; done\n/bin/cp "$@" && /bin/chmod u+w "$last"\n' > "$H/bin/cp"; chmod +x "$H/bin/cp"
  run direct --json
  check "real run on an unwritable env.sh: exit 1 (control), env.sh still read-only" '[ $RC -eq 1 ] && [ "$(stat -c %a "$H/.config/claude-code/env.sh")" = 444 ]'
  run direct --dry-run --json
  check "the dry run on it: exit 1, no plan" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
  # an env.sh another user owns, mode 666: the write works but the real switch's chmod 600 cannot (xreview #15 r15 #1).
  # Needs a root-owned file others can write: only plain sudo makes one (tests/lib/foreign-owner.sh; the shared test tool
  # gives no group or other write), else the case skips.
  . "$here/tests/lib/foreign-owner.sh"
  fresh_home
  if foreign_owner_root 666 "$H/.config/claude-code/env.sh"; then
    echo "  (foreign owner via $FOREIGN_OWNER_VIA)"
    run direct --json
    check "real run on someone else's 666 env.sh: exit 1 (control)" '[ $RC -eq 1 ]'
    run direct --dry-run --json
    check "the dry run on someone else's env.sh: exit 1, no plan" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
    run sonnet --dry-run --json
    check "a switch that leaves env.sh alone still plans" '[ $RC -eq 0 ] && valid_json'
    rm -f "$H/.config/claude-code/env.sh"
  else
    echo "  SKIP  the foreign-owner env.sh case: $FOREIGN_OWNER_WHY"
  fi
  # an env.sh root owns, mode 644: this user can neither write it nor chmod it. The shared test tool makes this one (the
  # file must sit in the caller's runtime dir, so this HOME is in a dir from foreign_owner_dir, and its directory must be
  # the caller's and private: mkdir under umask 002 leaves it 775), then plain sudo, else a skip.
  RB=""; foreign_owner_dir RB && { roots+=("$RB"); fresh_home "$RB"; chmod go-w "$H/.config/claude-code"; }
  if [ -n "$RB" ] && foreign_owner_root 644 "$H/.config/claude-code/env.sh"; then
    echo "  (foreign owner 644 via $FOREIGN_OWNER_VIA)"
    run direct --json
    check "real run on someone else's 644 env.sh: exit 1" '[ $RC -eq 1 ]'
    run direct --dry-run --json
    check "the dry run on someone else's 644 env.sh: exit 1, no plan" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
    run sonnet --dry-run --json
    check "a switch that leaves the 644 env.sh alone still plans" '[ $RC -eq 0 ] && valid_json'
    rm -f "$H/.config/claude-code/env.sh"
  else
    echo "  SKIP  the foreign-owner 644 env.sh case: $FOREIGN_OWNER_WHY"
  fi
  # a config dir this user cannot add files to: the real switch cannot create ollama.env, so the plan cannot either
  fresh_home; chmod 500 "$H/.config/claude-code"
  run ollama mymodel --json
  check "real run in an unwritable config dir: exit 1 (control)" '[ $RC -eq 1 ]'
  run ollama mymodel --dry-run --json
  check "the dry run: exit 1, no plan, no sandbox left" '[ $RC -eq 1 ] && [ ! -s "$H/out" ] && [ -z "$(ls -A "$H/.config/claude-code" | grep -i dry)" ]'
  chmod 700 "$H/.config/claude-code"
  run sonnet --dry-run
  check "a plan after that run leaves no sandbox" '[ $RC -eq 0 ] && [ -z "$(ls -A "$H/.config/claude-code" | grep -i dry)" ]'
else
  echo "  SKIP  the unwritable-file cases need an unprivileged user"
fi

echo "a config dir that cannot be made stops a switch before anything (xreview #15 r9 #2)"
fresh_home; rm -rf "$H/.config"; touch "$H/.config"   # a regular file where the dir's parent should be
run direct --json
check "exit 1, nothing on stdout, says so" '[ $RC -eq 1 ] && [ ! -s "$H/out" ] && grep -q "cannot make" "$H/err"'
run direct --dry-run --json
check "the dry run says the same: exit 1, no plan (xreview #15 r10 #2)" '[ $RC -eq 1 ] && [ ! -s "$H/out" ] && grep -q "would fail: cannot make" "$H/err" && [ -f "$H/.config" ]'
fresh_home; rm -rf "$H/.config"; mkdir "$H/.config"; chmod 500 "$H/.config"
if [ "$(id -u)" -ne 0 ]; then
  run direct --dry-run --json
  check "an unwritable parent: the dry run fails too" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
fi
chmod 700 "$H/.config"; rmdir "$H/.config"
run direct --dry-run --json
check "a fresh HOME (no .config at all): the dry run still plans, writes nothing" '[ $RC -eq 0 ] && valid_json && [ ! -e "$H/.config" ]'
# a HOME whose missing component is longer than NAME_MAX: the real switch cannot make the dir, so neither can the plan
long=$(printf '%0256d' 0); HL="$H/$long"
HOME="$HL" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 bash "$CC" direct --json > "$H/out" 2> "$H/err"; RC=$?
check "an over-long HOME component: the real switch exits 1 (control)" '[ $RC -eq 1 ]'
HOME="$HL" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 bash "$CC" direct --dry-run --json > "$H/out" 2> "$H/err"; RC=$?
check "an over-long HOME component: the dry run exits 1, no plan (xreview #15 r11 #1)" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
# a HOME longer than PATH_MAX made of short components
seg=$(printf '%0200d' 0); HP="$H"; for i in $(seq 25); do HP="$HP/$seg"; done
HOME="$HP" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 bash "$CC" direct --dry-run --json > "$H/out" 2> "$H/err"; RC=$?
check "a HOME past PATH_MAX: the dry run exits 1, no plan" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
# limits that cannot be read: in doubt the plan says the switch would fail
printf '#!/bin/sh\nexit 1\n' > "$H/bin/getconf"; chmod +x "$H/bin/getconf"
run direct --dry-run --json
check "unreadable filesystem limits: the dry run exits 1, no plan" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
rm -f "$H/bin/getconf"
run status --json
check "status still answers: exit 0, JSON" '[ $RC -eq 0 ] && valid_json'

echo "a failed write fails the switch, with no JSON and no plan (xreview #15 r1 #6)"
fresh_home; mkdir "$H/.config/claude-code/model"   # a directory in the way: the rename cannot replace it
run sonnet --json
check "real run: exit 1, nothing on stdout, nothing moved into the directory" '[ $RC -eq 1 ] && [ ! -s "$H/out" ] && [ -z "$(ls -A "$H/.config/claude-code/model")" ] && [ -z "$(ls -A "$H/.config/claude-code" | grep "^\.model\.")" ]'
run --dry-run sonnet
check "dry run: exit 1, nothing on stdout, says it would fail" '[ $RC -eq 1 ] && [ ! -s "$H/out" ] && grep -q "would fail" "$H/err"'
if [ "$(id -u)" != 0 ]; then
  fresh_home; chmod 444 "$H/.config/claude-code/active-backend"
  run direct --json
  check "an unwritable active-backend: exit 1, nothing on stdout" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
else
  echo "  SKIP  the unwritable-file case needs an unprivileged user"
fi

echo "foundry with no key (Entra ID) is a supported setup (xreview #15 r2 #1)"
fresh_home; printf 'export ANTHROPIC_FOUNDRY_RESOURCE="my-resource"\n' > "$H/.config/claude-code/foundry.env"
run foundry --json
check "exit 0, JSON, resource in env.sh, no key line" '[ $RC -eq 0 ] && valid_json && grep -qx "export ANTHROPIC_FOUNDRY_RESOURCE=my-resource" "$H/.config/claude-code/env.sh" && ! grep -q ANTHROPIC_FOUNDRY_API_KEY= "$H/.config/claude-code/env.sh"'

if [ "$(id -u)" != 0 ]; then
  echo "an unreadable file fails the switch, never a half-written env.sh (xreview #15 r2 #3)"
  fresh_home; E="$H/.config/claude-code/env.sh"; cp "$E" "$H/env.orig"; chmod 000 "$E"
  run account team2 --json
  check "account: exit 1, nothing on stdout" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
  chmod 600 "$E"
  check "account: env.sh keeps its provider lines" 'cmp -s "$E" "$H/env.orig"'
  chmod 000 "$E"; run --dry-run account team2
  check "account dry run: exit 1, nothing on stdout" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
  chmod 600 "$E"
  fresh_home; chmod 000 "$H/.config/claude-code/direct.env"
  run direct --json
  check "direct with an unreadable direct.env: exit 1, nothing on stdout" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
  fresh_home; printf 'export ANTHROPIC_FOUNDRY_API_KEY="%s"\n' "$SECRET" > "$H/.config/claude-code/foundry.env"; chmod 000 "$H/.config/claude-code/foundry.env"
  run foundry --json
  check "foundry with an unreadable foundry.env: exit 1, nothing on stdout" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
else
  echo "  SKIP  the unreadable-file cases need an unprivileged user"
fi

echo "a failed ollama.env chmod fails the switch (xreview #15 r2 #5)"
fresh_home; printf '#!/bin/sh\ncase "$*" in *ollama.env*) exit 1 ;; esac\nexec /bin/chmod "$@"\n' > "$H/bin/chmod"; chmod +x "$H/bin/chmod"
run ollama mymodel --json
check "exit 1, nothing on stdout" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'

echo "account NAME after a provider switch exports the account (xreview #15 r1 #7)"
fresh_home; run direct; before=$(snap)
run --dry-run account team2 --json
check "dry run: plans CLAUDE_CONFIG_DIR, writes nothing" '[ "$(js "\"CLAUDE_CONFIG_DIR\" in d[\"env\"][\"changed\"]")" = True ] && [ "$(snap)" = "$before" ]'
run account team2
check "real run: env.sh exports the real account path" 'grep -qx "export CLAUDE_CONFIG_DIR=$H/.config/claude-code/accounts/team2" "$H/.config/claude-code/env.sh"'
run account default
check "a second account replaces the first" '[ "$(grep -c "^export CLAUDE_CONFIG_DIR=" "$H/.config/claude-code/env.sh")" = 1 ] && grep -qx "export CLAUDE_CONFIG_DIR=$H/.claude" "$H/.config/claude-code/env.sh"'

echo "a failed write in the middle of env.sh fails the switch (xreview #15 r3 #1)"
# RLIMIT_FSIZE makes a write past 2 KiB fail with EFBIG (SIGXFSZ ignored, which survives exec): the long URL line fails
# and the shorter lines after it would hide that if the status were the last line's
fresh_home; long=$(printf 'a%.0s' $(seq 3000))
printf 'export OLLAMA_URL="http://localhost:11434/%s"\n' "$long" > "$H/.config/claude-code/ollama.env"
HOME="$H" PATH="$H/bin:/usr/bin:/bin" CC_AUTO_SOURCE=1 bash -c 'ulimit -f 2; trap "" XFSZ; exec bash "$0" "$@"' "$CC" ollama --json \
  > "$H/out" 2> "$H/err"; RC=$?
check "exit 1, no ok:true on stdout" '[ $RC -eq 1 ] && ! grep -q "\"ok\": true" "$H/out"'

echo "a vertex dry run never runs gcloud (xreview #15 r3 #2)"
fresh_home; printf '#!/bin/sh\ntouch "$HOME/gcloud-ran"\necho stubproj\n' > "$H/bin/gcloud"; chmod +x "$H/bin/gcloud"
before=$(snap); run --dry-run vertex --json
check "dry run: exit 0, gcloud not run, nothing written" '[ $RC -eq 0 ] && [ ! -e "$H/gcloud-ran" ] && [ "$(snap)" = "$before" ]'
run vertex
check "real run: the stub is the gcloud cc runs (positive control)" '[ -e "$H/gcloud-ran" ] && grep -qx "export ANTHROPIC_VERTEX_PROJECT_ID=stubproj" "$H/.config/claude-code/env.sh"'

echo "a JSON form that cannot be produced exits 1 (xreview #15 r3 #3)"
fresh_home; printf '#!/bin/sh\nexit 3\n' > "$H/bin/python3"; chmod +x "$H/bin/python3"
run status --json
check "status --json: exit 1, nothing on stdout" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
run version --json
check "version --json: exit 1, nothing on stdout" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'
fresh_home; printf '#!/bin/sh\ncase "$*" in *CC_J_CMD*) exit 3 ;; esac\nexec /usr/bin/python3 "$@"\n' > "$H/bin/python3"; chmod +x "$H/bin/python3"
run direct --json
check "a switch whose JSON result fails: exit 1, nothing on stdout" '[ $RC -eq 1 ] && [ ! -s "$H/out" ]'

echo "ollama MODEL with a URL-only ollama.env adds the model line (xreview #15 r3 #4)"
fresh_home; printf 'export OLLAMA_URL="http://localhost:11434"\n' > "$H/.config/claude-code/ollama.env"
before=$(snap); run --dry-run ollama mymodel --json
check "dry run: exit 0, nothing written" '[ $RC -eq 0 ] && [ "$(snap)" = "$before" ]'
run ollama mymodel --json
check "real run: ollama.env and the model file name the model" '[ $RC -eq 0 ] && grep -qx "export OLLAMA_MODEL=\"mymodel\"" "$H/.config/claude-code/ollama.env" && [ "$(head -n 1 "$H/.config/claude-code/model")" = mymodel ]'

echo "a credential in the ollama URL is never printed (xreview #15 r3 #5)"
fresh_home; printf 'export OLLAMA_URL="http://u:PWSECRET_x@gpu0:11434/v1?token=QSECRET_y"\n' > "$H/.config/claude-code/ollama.env"
run ollama --json
check "--json: neither secret on stdout or stderr" '[ $RC -eq 0 ] && ! grep -q "PWSECRET\|QSECRET" "$H/out" "$H/err"'
check "--json: the host is still shown" 'grep -q "URL: http://\*\*\*@gpu0:11434/\.\.\.$" "$H/err"'
run ollama
check "human run: neither secret printed" '[ $RC -eq 0 ] && ! grep -q "PWSECRET\|QSECRET" "$H/out" "$H/err"'
check "env.sh still gets the whole URL" 'grep -q "ANTHROPIC_BASE_URL=http://u:PWSECRET_x@gpu0:11434/v1?token=QSECRET_y" "$H/.config/claude-code/env.sh"'
fresh_home; printf 'export OLLAMA_URL="//u:PWSECRET_x@gpu0:11434/v1"\n' > "$H/.config/claude-code/ollama.env"
run ollama --json
check "a //host URL with userinfo: no secret printed (xreview #15 r4 #1)" '[ $RC -eq 0 ] && ! grep -q PWSECRET "$H/out" "$H/err"'
check "a //host URL is shown as //***@host" 'grep -q "URL: //\*\*\*@gpu0:11434/\.\.\.$" "$H/err"'
fresh_home; printf 'export OLLAMA_URL="https://gpu.example.net/PATHSECRET_0123456789/ollama"\n' > "$H/.config/claude-code/ollama.env"
run ollama --json
check "a secret path prefix is never printed (xreview #15 r12 #2)" '[ $RC -eq 0 ] && ! grep -q PATHSECRET "$H/out" "$H/err" && grep -q "URL: https://gpu.example.net/\.\.\.$" "$H/err"'
check "env.sh still gets the whole path" 'grep -q "ANTHROPIC_BASE_URL=https://gpu.example.net/PATHSECRET_0123456789/ollama" "$H/.config/claude-code/env.sh"'
fresh_home; printf 'export OLLAMA_URL="https://gpu.example.net/proxy@PATHSECRET_0123456789/ollama"\n' > "$H/.config/claude-code/ollama.env"
run ollama --json
check "an @ in the path: nothing of it shown, the URL hidden (xreview #15 r13 #1)" '[ $RC -eq 0 ] && ! grep -q PATHSECRET "$H/out" "$H/err" && grep -q "URL: https://(hidden)$" "$H/err"'
fresh_home; printf 'export OLLAMA_URL="u:PWSECRET_x/y"\n' > "$H/.config/claude-code/ollama.env"
run ollama --json
check "a host that is not a plain name: hidden" '[ $RC -eq 0 ] && ! grep -q PWSECRET "$H/out" "$H/err" && grep -q "URL: (hidden)$" "$H/err"'
fresh_home; printf 'export OLLAMA_URL="http://[fd00::7]:11434/v1"\n' > "$H/.config/claude-code/ollama.env"
run ollama --json
check "an IPv6 host is still shown" '[ $RC -eq 0 ] && grep -q "URL: http://\[fd00::7\]:11434/\.\.\.$" "$H/err"'
fresh_home; printf 'export OLLAMA_URL="http://gpu0:11434?token=QSECRET_z"\n' > "$H/.config/claude-code/ollama.env"
run ollama --json
check "a query with no path is never printed" '[ $RC -eq 0 ] && ! grep -q QSECRET "$H/out" "$H/err" && grep -q "URL: http://gpu0:11434$" "$H/err"'
fresh_home; printf 'export OLLAMA_URL="u:PWSECRET_x@gpu0:11434/v1//extra"\n' > "$H/.config/claude-code/ollama.env"
run ollama --json
check "a scheme-less URL with a // in its path: no secret printed (xreview #15 r5 #1)" '[ $RC -eq 0 ] && ! grep -q PWSECRET "$H/out" "$H/err"'

echo "an ollama.env with no final newline keeps its lines apart (xreview #15 r4 #2)"
fresh_home; printf 'export OLLAMA_URL="http://gpu0:11434"' > "$H/.config/claude-code/ollama.env"
run ollama mymodel --json
check "both lines whole, the model used" '[ $RC -eq 0 ] && grep -qx "export OLLAMA_URL=\"http://gpu0:11434\"" "$H/.config/claude-code/ollama.env" && grep -qx "export OLLAMA_MODEL=\"mymodel\"" "$H/.config/claude-code/ollama.env" && [ "$(head -n 1 "$H/.config/claude-code/model")" = mymodel ]'

echo "an unreadable ollama.env fails the switch (xreview #15 r4 #3)"
if [ "$(id -u)" -ne 0 ]; then
  fresh_home; printf 'export OLLAMA_MODEL="custom"\n' > "$H/.config/claude-code/ollama.env"; chmod 000 "$H/.config/claude-code/ollama.env"
  envb=$(sha256sum < "$H/.config/claude-code/env.sh"); run ollama --json
  check "exit 1, nothing on stdout, env.sh kept" '[ $RC -eq 1 ] && [ ! -s "$H/out" ] && [ "$(sha256sum < "$H/.config/claude-code/env.sh")" = "$envb" ]'
  chmod 600 "$H/.config/claude-code/ollama.env"
else
  echo "  SKIP  the unreadable-file case needs an unprivileged user"
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
