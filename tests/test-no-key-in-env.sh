#!/usr/bin/env bash
# cc teamclaude must never write a proxy client key into env.sh (row d3d3cc19; katana leak 2026-11-17, row 438265ac):
# every host runs its own loopback forwarder on 127.0.0.1:3456 that holds the key in a 0600 file, so a key in env.sh
# sits in every process env and any tool's error text can print it. env.sh's teamclaude block is generated from an
# allowlist (xreview PR 11 r1): fixed loopback endpoints, whatever the CLI or the cached env says. Runs in a throwaway
# HOME with a stub teamclaude and a stub curl; no network.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
pass=0; fail=0
ok()  { echo "  PASS  $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $1"; fail=$((fail + 1)); }
KEY=tck_FAKEKEY_d3d3cc19
# CA fixtures: a CA path is kept only when it is teamclaude's own CA file in the config dir and parses as a
# certificate. @H@ in a fixture is the case's throwaway HOME.
command -v openssl >/dev/null || { echo "SKIP: openssl is needed for the CA fixtures"; exit 1; }
CAD=$(mktemp -d "${TMPDIR:-/var/tmp}/cc-nokey-ca.XXXXXX"); trap 'rm -rf "$CAD"' EXIT
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout /dev/null -subj /CN=cc-test \
  -days 2 -out "$CAD/real.pem" >/dev/null 2>&1 || { echo "cannot make a test certificate"; exit 1; }
cp "$CAD/real.pem" "$CAD/$KEY"   # a REAL certificate whose file name is the key
CA_OK='@H@/.config/teamclaude-ca.pem'; BUNDLE='@H@/.config/teamclaude-ca-bundle.pem'
at_h() { printf '%s' "${1//@H@/$LAST_HOME}"; }

MITM_OUT="export HTTPS_PROXY=http://127.0.0.1:3456
export HTTP_PROXY=http://127.0.0.1:3456
export https_proxy=http://127.0.0.1:3456
export http_proxy=http://127.0.0.1:3456
export NO_PROXY='localhost,127.0.0.1,::1,10.0.0.0/8'
export no_proxy='localhost,127.0.0.1,::1,10.0.0.0/8'
export NODE_EXTRA_CA_CERTS='$CA_OK'
unset ANTHROPIC_BASE_URL"
REV_OUT="export ANTHROPIC_BASE_URL=http://localhost:3456"
# Hostile CLI/cache output: every way a key or a remote destination could ride in.
HOSTILE="export HTTPS_PROXY=https://$KEY@remote.example:3443
export HTTP_PROXY=http://user@$KEY@127.0.0.1:3456
export https_proxy=http://$KEY:x@localhost:3456
export ANTHROPIC_BASE_URL=http://$KEY@remote.example:3456/tc-acct/x
export TC_KEY=$KEY
export ANTHROPIC_API_KEY=$KEY
export NO_PROXY='a;\$(echo $KEY)'
export NODE_EXTRA_CA_CERTS='/tmp/x\$(id)'
# a comment naming $KEY
export API_TIMEOUT_MS=600000"

# run_case LABEL MODE(--mitm|"") REMOTE_ENV_BODY("" = none) HOW(cli|cached) CLI_STDOUT [CLI_STDERR] [CLI_RC]
run_case() {
  local label=$1 flag=$2 remote=$3 how=$4 out_body=$5 err_body=${6:-} cli_rc=${7:-0}
  local h; h=$(mktemp -d "${TMPDIR:-/var/tmp}/cc-nokey.XXXXXX")
  mkdir -p "$h/.config/claude-code" "$h/.claude" "$h/bin"
  echo '{"model":"x"}' > "$h/.claude/settings.json"
  out_body=${out_body//@H@/$h}; remote=${remote//@H@/$h}
  cp "$CAD/real.pem" "$h/.config/teamclaude-ca-bundle.pem"
  if [ "${CA_JUNK:-}" = 1 ]; then printf -- '-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n' > "$h/.config/teamclaude-ca.pem"
  else cp "$CAD/real.pem" "$h/.config/teamclaude-ca.pem"; fi
  if [ "$how" = cli ]; then
    # a stale cache from an older cc, world-readable: the run must leave it 0600 and clean
    printf 'export HTTPS_PROXY=http://%s@remote.example:3443\n' "$KEY" > "$h/.config/claude-code/teamclaude.env"
    chmod 644 "$h/.config/claude-code/teamclaude.env"
    printf '%s\n' "$out_body" > "$h/cli.out"; printf '%s\n' "$err_body" > "$h/cli.err"
    printf '#!/bin/sh\ncat "%s"\ncat "%s" >&2\nexit %s\n' "$h/cli.out" "$h/cli.err" "$cli_rc" > "$h/bin/teamclaude"
    chmod +x "$h/bin/teamclaude"
  elif [ "$how" = cached ]; then
    printf '%s\n' "$out_body" > "$h/.config/claude-code/teamclaude.env"; chmod "${CACHE_MODE:-644}" "$h/.config/claude-code/teamclaude.env"
  fi   # how=none: no CLI and no cache
  [ -n "$remote" ] && printf '%s\n' "$remote" > "$h/.config/claude-code/teamclaude-remote.env"
  local out; out=$(HOME=$h PATH="$h/bin:${CC_PATH:-/usr/bin:/bin}" CC_AUTO_SOURCE=1 bash "$here/cc" teamclaude $flag 2>&1)
  printf '%s\n' "$out" > "$h/.out"   # cc's own terminal output (stdout and stderr), for the cases that read it
  local env="$h/.config/claude-code/env.sh"
  if [ ! -s "$env" ]; then bad "$label: env.sh written"; rm -rf "$h"; return; fi
  if grep -qF "$KEY" "$env"; then bad "$label: no client key in env.sh"; else ok "$label: no client key in env.sh"; fi
  if grep -qE '://[^/ ]*@' "$env"; then bad "$label: no userinfo in any URL"; else ok "$label: no userinfo in any URL"; fi
  if grep -q 'remote\.example' "$env"; then bad "$label: no remote destination"; else ok "$label: no remote destination"; fi
  if printf '%s' "$out" | grep -qF "$KEY"; then bad "$label: key not printed (stdout+stderr)"; else ok "$label: key not printed (stdout+stderr)"; fi
  # source env.sh in a clean shell and read back the exact endpoint values
  local got; got=$(env -i HOME="$h" PATH=/usr/bin:/bin bash -c '. "$1" >/dev/null 2>&1; printf "%s|%s|%s|%s|%s|%s|%s" "${HTTPS_PROXY-}" "${HTTP_PROXY-}" "${https_proxy-}" "${http_proxy-}" "${ANTHROPIC_BASE_URL-}" "${TC_KEY-}" "${NODE_EXTRA_CA_CERTS-}"' _ "$env")
  local L=http://127.0.0.1:3456
  if [ -n "$flag" ]; then
    case "$got" in "$L|$L|$L|$L||"*) ok "$label: sourced endpoints are exactly the loopback proxy" ;;
      *) bad "$label: sourced endpoints are exactly the loopback proxy (got $got)" ;; esac
  else
    case "$got" in "||||http://localhost:3456|"*) ok "$label: sourced base URL is exactly loopback" ;;
      *) bad "$label: sourced base URL is exactly loopback (got $got)" ;; esac
  fi
  # r3: sourced over a HOSTILE inherited environment (an earlier backend, the old remote mode), nothing key-bearing
  # or remote survives
  local inh; inh=$(env -i HOME="$h" PATH=/usr/bin:/bin ANTHROPIC_API_KEY="$KEY" TC_KEY="$KEY" TC_REMOTE=remote.example:3443 \
    ALL_PROXY="http://$KEY@remote.example:3443" all_proxy="http://$KEY@remote.example:3443" \
    HTTPS_PROXY="http://$KEY@remote.example:3443" http_proxy="http://$KEY@remote.example:3443" NO_PROXY='*' no_proxy='*' \
    bash -c '. "$1" >/dev/null 2>&1; env' _ "$env")
  if printf '%s\n' "$inh" | grep -qE "$KEY|remote\.example|^(NO_PROXY|no_proxy)=\*$"; then
    bad "$label: sourced over a hostile environment, no key, remote or '*' bypass survives ($(printf '%s\n' "$inh" | grep -E "$KEY|remote|PROXY=\*" | cut -d= -f1 | tr '\n' ' '))"
  else ok "$label: sourced over a hostile environment, no key, remote or '*' bypass survives"; fi
  if [ -n "$(env -i HOME="$h" PATH=/usr/bin:/bin bash -c '. "$1" 2>&1 >/dev/null' _ "$env")" ]; then
    bad "$label: env.sh sources without errors"; else ok "$label: env.sh sources without errors"; fi
  if [ -f "$h/.config/claude-code/teamclaude.env" ]; then   # every path now leaves only a cleaned cache (PR 13 r1)
    if grep -qF "$KEY" "$h/.config/claude-code/teamclaude.env"; then bad "$label: cached teamclaude.env has no key"
    else ok "$label: cached teamclaude.env has no key"; fi
  fi
  if [ -f "$h/.config/claude-code/teamclaude.env" ]; then
    [ "$(stat -c %a "$h/.config/claude-code/teamclaude.env")" = 600 ] && ok "$label: cached teamclaude.env is 0600" \
      || bad "$label: cached teamclaude.env is 0600 ($(stat -c %a "$h/.config/claude-code/teamclaude.env"))"
  fi
  printf '%s|%s' "$got" "$env" > "$h/.got"; LAST_HOME=$h
}
last_env() { cut -d'|' -f8 "$LAST_HOME/.got"; }
last_ca()  { cut -d'|' -f7 "$LAST_HOME/.got"; }

R1="TC_REMOTE=10.0.6.107:3443
TC_KEY=$KEY
TC_SCHEME=https
TC_CA=$BUNDLE"

run_case "mitm, cli, remote.env present" --mitm "$R1" cli "$MITM_OUT"
grep -q 'teamclaude-remote.env' "$(last_env)" && ok "remote.env present: env.sh says it is ignored" || bad "remote.env present: env.sh says it is ignored"
[ "$(last_ca)" = "$(at_h "$BUNDLE")" ] && ok "TC_CA still names the CA bundle (a path, not a secret)" || bad "TC_CA still names the CA bundle (got $(last_ca))"
rm -rf "$LAST_HOME"
run_case "mitm, cli, no remote.env" --mitm "" cli "$MITM_OUT"
grep -q 'teamclaude-remote.env' "$(last_env)" && bad "no remote.env: no notice" || ok "no remote.env: no notice"
[ "$(last_ca)" = "$(at_h "$CA_OK")" ] && ok "the CLI's CA path is kept" || bad "the CLI's CA path is kept (got $(last_ca))"
grep -qx "export NO_PROXY='localhost,127.0.0.1,::1,10.0.0.0/8'" "$(last_env)" && ok "the CLI's NO_PROXY is kept" || bad "the CLI's NO_PROXY is kept"
rm -rf "$LAST_HOME"
run_case "mitm, cached env, remote.env present" --mitm "$R1" cached "$MITM_OUT"; rm -rf "$LAST_HOME"
run_case "reverse, cli, remote.env present" "" "$R1" cli "$REV_OUT"; rm -rf "$LAST_HOME"

# adversarial: hostile CLI output, hostile cache, key on the CLI's stderr, a failing CLI
run_case "mitm, hostile cli output" --mitm "" cli "$HOSTILE"
grep -q '^export API_TIMEOUT_MS=600000$' "$(last_env)" && ok "hostile: the numeric timeout is kept" || bad "hostile: the numeric timeout is kept"
[ -z "$(last_ca)" ] && ok "hostile: a CA path with shell syntax is dropped" || bad "hostile: a CA path with shell syntax is dropped (got $(last_ca))"
grep -qx "export NO_PROXY='localhost,127.0.0.1,::1'" "$(last_env)" && ok "hostile: a NO_PROXY with shell syntax falls back to loopback" || bad "hostile: NO_PROXY falls back"
rm -rf "$LAST_HOME"
R2="TC_REMOTE=remote.example:3443
TC_KEY=$KEY
TC_CA=/x\$(id)"
run_case "mitm, hostile remote.env TC_CA and timeout" --mitm "$R2" cli "${MITM_OUT}
export API_TIMEOUT_MS=1;echo $KEY"
[ "$(last_ca)" = "$(at_h "$CA_OK")" ] && ok "hostile TC_CA: dropped, the CLI's CA path kept" || bad "hostile TC_CA: dropped (got $(last_ca))"
grep -q 'API_TIMEOUT_MS' "$(last_env)" && bad "hostile timeout: dropped" || ok "hostile timeout: dropped"
rm -rf "$LAST_HOME"
run_case "reverse, hostile cli output" "" "$R1" cli "$HOSTILE"; rm -rf "$LAST_HOME"

# r2: a key inside a value the allowlist reads, '*' in NO_PROXY, a key-named CA path, a hostile model comment
run_case "mitm, key inside NO_PROXY and the CA path" --mitm "" cli "export NO_PROXY='$KEY,*,10.0.0.0/8,.ts.net,fd7a::1'
export NODE_EXTRA_CA_CERTS='$CAD/$KEY'"
grep -qx "export NO_PROXY='localhost,127.0.0.1,::1,10.0.0.0/8,.ts.net,fd7a::1'" "$(last_env)" \
  && ok "NO_PROXY: hosts, CIDRs and dotted names kept; '*' and a dotless token dropped" || bad "NO_PROXY policy ($(grep NO_PROXY= "$(last_env)"))"
[ -z "$(last_ca)" ] && ok "a real certificate whose path is not teamclaude's CA file (named after the key) is dropped" || bad "a key-named certificate path is dropped (got $(last_ca))"
rm -rf "$LAST_HOME"
# The fleet's real NO_PROXY (familiar, 2026-12-11) keeps every entry: LAN hosts are reached by bare name (familiar:8085
# is the palace daemon) and .local; a dotless entry as long as a client key (tc- + 48) is still dropped.
FLEET_NP='localhost,127.0.0.1,::1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,.jphe.in,.realm.watch,.local,familiar,disks,ubox0,nodered,game,katana,gatekeeper,.ts.net,100.64.0.0/10'
LONGKEY=tc-$(printf 'a%.0s' $(seq 48))
run_case "mitm, the fleet's real NO_PROXY plus a key-length token" --mitm "" cli "export NO_PROXY='${FLEET_NP},${LONGKEY},Familiar_X'"
grep -qx "export NO_PROXY='${FLEET_NP}'" "$(last_env)" \
  && ok "NO_PROXY: every fleet entry kept (bare LAN names, .local); a key-length token and a non-hostname dropped" \
  || bad "NO_PROXY fleet entries ($(grep NO_PROXY= "$(last_env)"))"
rm -rf "$LAST_HOME"
# row 81431e0 (2026-12-25): a LAN name under the .lan suffix (familiar.lan) went through the forwarder, which answered
# a 502/404 that looked like the target's own. A leading-dot suffix from policy (.lan, like .local) is kept, in the
# CLI path and the cached path both; a bare `lan` label is kept too.
for how in cli cached; do
  run_case "mitm, NO_PROXY with the .lan suffix ($how)" --mitm "" "$how" "export NO_PROXY='localhost,127.0.0.1,::1,.lan,lan,.local'"
  grep -qx "export NO_PROXY='localhost,127.0.0.1,::1,.lan,lan,.local'" "$(last_env)" \
    && grep -qx "export no_proxy='localhost,127.0.0.1,::1,.lan,lan,.local'" "$(last_env)" \
    && ok "NO_PROXY ($how): the .lan suffix kept, both spellings of the variable" \
    || bad "NO_PROXY ($how) .lan suffix ($(grep -i no_proxy= "$(last_env)" | tr '\n' ' '))"
  rm -rf "$LAST_HOME"
done
# xreview 13 r1: a key inside a dotted name (its label fits DNS's 63) and universal CIDRs. Every label is cut at 32
# characters, an IPv4 entry needs octets <= 255 and a prefix of 8..32. Both the CLI path and the cached path, and the
# rewritten cache too.
L32=$(printf 'b%.0s' $(seq 32)); L33=$(printf 'c%.0s' $(seq 33))
NP_HOSTILE="${LONGKEY}.local,.${LONGKEY}.local,a.${LONGKEY}.jphe.in,0.0.0.0/0,10.0.0.0/7,300.1.1.1,0.0.0.0,${L33},.${L33},${L33}.jphe.in,${L32},.${L32},${L32}.jphe.in,10.1.2.3"
NP_KEPT="localhost,127.0.0.1,::1,${L32},.${L32},${L32}.jphe.in,10.1.2.3"
for how in cli cached; do
  run_case "mitm ($how), key-in-a-dotted-name, universal CIDRs, 32/33 label boundaries" --mitm "" "$how" "export NO_PROXY='${NP_HOSTILE}'"
  grep -qx "export NO_PROXY='${NP_KEPT}'" "$(last_env)" \
    && ok "NO_PROXY ($how): a key inside a dotted name, 0.0.0.0/0, /7, octet 300 and 33-char labels dropped; 32 kept" \
    || bad "NO_PROXY ($how) hostile entries ($(grep NO_PROXY= "$(last_env)"))"
  if grep -qF "$LONGKEY" "$(last_env)" "$LAST_HOME/.config/claude-code/teamclaude.env"; then bad "($how) the key-shaped label is in env.sh or the cache"
  else ok "($how) the key-shaped label is in neither env.sh nor the cache"; fi
  grep -qF '0.0.0.0' "$LAST_HOME/.config/claude-code/teamclaude.env" && bad "($how) the cache keeps 0.0.0.0" || ok "($how) the cache drops 0.0.0.0"
  rm -rf "$LAST_HOME"
done
CA_JUNK=1 run_case "mitm, teamclaude-ca.pem with a PEM header but no certificate" --mitm "" cli "$MITM_OUT"
[ -z "$(last_ca)" ] && ok "a CA file that does not parse as a certificate is dropped" || bad "a non-parsing CA file is dropped (got $(last_ca))"
rm -rf "$LAST_HOME"
R3="TC_CA=$CAD/$KEY"
run_case "mitm, remote.env TC_CA names a non-certificate" --mitm "$R3" cached "$MITM_OUT"
[ "$(last_ca)" = "$(at_h "$CA_OK")" ] && ok "TC_CA that is not a certificate: dropped" || bad "TC_CA not a certificate: dropped (got $(last_ca))"
rm -rf "$LAST_HOME"
INJ="# TEAMCLAUDE_MODEL=$KEY'+open('PWNED','w').write('x')+'"
run_case "reverse, hostile TEAMCLAUDE_MODEL comment in the cache" "" "" cached "$REV_OUT
$INJ"
[ -e "$LAST_HOME/PWNED" ] || [ -e PWNED ] && bad "model comment: no code runs" || ok "model comment: no code runs"
grep -qsF "$KEY" "$LAST_HOME/.claude/settings.json" "$LAST_HOME/.config/claude-code/model" && bad "model comment: not written to settings.json or the model file" || ok "model comment: not written to settings.json or the model file"
grep -q 'TEAMCLAUDE_MODEL' "$LAST_HOME/.config/claude-code/teamclaude.env" && bad "a hostile model comment is gone from the rewritten cache" || ok "a hostile model comment is gone from the rewritten cache"
rm -rf "$LAST_HOME"; rm -f PWNED
run_case "reverse, valid TEAMCLAUDE_MODEL comment (positive control)" "" "" cached "$REV_OUT
# TEAMCLAUDE_MODEL=claude-opus-5-5"
grep -qx 'claude-opus-5-5' "$LAST_HOME/.config/claude-code/model" && ok "a valid model id is applied (the host's model file)" || bad "a valid model id is applied ($(cat "$LAST_HOME/.config/claude-code/model" 2>&1))"
[ "$(cat "$LAST_HOME/.claude/settings.json")" = '{"model":"x"}' ] && ok "settings.json is left alone (row 1c891223)" || bad "settings.json is left alone (row 1c891223)"
grep -qx '# TEAMCLAUDE_MODEL=claude-opus-5-5' "$LAST_HOME/.config/claude-code/teamclaude.env" && ok "a valid model comment survives the cache rewrite" || bad "a valid model comment survives the cache rewrite"
rm -rf "$LAST_HOME"
# xreview 13 r2 #1: a key inside a model id ('claude-' + a client key) passes a loose model pattern; every segment of a
# model id is at most 16 characters, so it is dropped from env.sh, the cache and settings.json, on both paths.
for how in cli cached; do
  run_case "reverse ($how), a client key inside the model comment" "" "" "$how" "$REV_OUT
# TEAMCLAUDE_MODEL=claude-${LONGKEY}"
  if grep -qsF "$LONGKEY" "$(last_env)" "$LAST_HOME/.config/claude-code/teamclaude.env" "$LAST_HOME/.claude/settings.json" "$LAST_HOME/.config/claude-code/model"; then
    bad "($how) a key-shaped model id reaches env.sh, the cache, settings.json or the model file"
  else ok "($how) a key-shaped model id reaches neither env.sh, the cache, settings.json nor the model file"; fi
  rm -rf "$LAST_HOME"
done
run_case "reverse, a dated model id (positive control)" "" "" cached "$REV_OUT
# TEAMCLAUDE_MODEL=claude-sonnet-4-5-20250929[1m]"
grep -qxF 'claude-sonnet-4-5-20250929[1m]' "$LAST_HOME/.config/claude-code/model" && ok "a dated [1m] model id is applied" || bad "a dated [1m] model id is applied ($(cat "$LAST_HOME/.config/claude-code/model" 2>&1))"
rm -rf "$LAST_HOME"
# xreview 13 r2 #5: when the cache cannot be replaced (mktemp fails here), the old cache must not stay as it was: it is
# removed, and env.sh says so.
mkdir -p "$CAD/failmk"; printf '#!/bin/sh\nexit 1\n' > "$CAD/failmk/mktemp"; chmod +x "$CAD/failmk/mktemp"
CC_PATH="$CAD/failmk:/usr/bin:/bin" run_case "mitm (cached), the cache cannot be replaced" --mitm "" cached "export NO_PROXY='*,$KEY'
export HTTPS_PROXY=http://$KEY@remote.example:3443"
[ -e "$LAST_HOME/.config/claude-code/teamclaude.env" ] && bad "an unreplaceable hostile cache is removed ($(cat "$LAST_HOME/.config/claude-code/teamclaude.env"))" || ok "an unreplaceable hostile cache is removed"
grep -q 'could not rewrite' "$(last_env)" && ok "env.sh says the cache could not be rewritten" || bad "env.sh says the cache could not be rewritten"
rm -rf "$LAST_HOME"
# xreview 13 r3 #1: replacement, removal and emptying all fail (mktemp and rm fail, the file is read-only): env.sh and
# stderr must say the cache still holds its old content, never that it was removed.
mkdir -p "$CAD/failall"; cp "$CAD/failmk/mktemp" "$CAD/failall/mktemp"
printf '#!/bin/sh\ncase "$*" in *teamclaude.env*) exit 1 ;; esac\nexec /bin/rm "$@"\n' > "$CAD/failall/rm"; chmod +x "$CAD/failall/rm"
# A 0444 file only stops truncation for an unprivileged user (root writes it anyway), so as root this case is skipped
# and says so, rather than failing a correct cc (xreview 13 r4).
if [ "$(id -u)" = 0 ]; then
  echo "  SKIP  the uncleanable-cache case needs an unprivileged user (running as root)"
else
  CACHE_MODE=444 CC_PATH="$CAD/failall:/usr/bin:/bin" run_case "mitm (cached), the cache can be neither replaced, removed nor emptied" --mitm "" cached "export NO_PROXY='*,.jphe.in'"
  grep -q 'still holds its old content' "$(last_env)" && ok "env.sh says the cache still holds its old content" || bad "env.sh says the cache still holds its old content ($(grep WARNING "$(last_env)"))"
  grep -q 'was removed' "$(last_env)" && bad "env.sh does not claim a removal that did not happen" || ok "env.sh does not claim a removal that did not happen"
  grep -q 'still holds its old content' "$LAST_HOME/.out" && ok "stderr says so too" || bad "stderr says so too"
  grep -q 'was removed' "$LAST_HOME/.out" && bad "stderr does not claim a removal that did not happen" || ok "stderr does not claim a removal that did not happen"
fi
rm -rf "$LAST_HOME"
run_case "mitm, hostile cached env" --mitm "" cached "$HOSTILE"; rm -rf "$LAST_HOME"
run_case "reverse, hostile cached env" "" "" cached "$HOSTILE"; rm -rf "$LAST_HOME"
run_case "mitm, key on the CLI's stderr" --mitm "" cli "$MITM_OUT" "teamclaude env: cannot reach http://$KEY@remote.example:3443"; rm -rf "$LAST_HOME"
run_case "mitm, CLI fails with a key on stderr" --mitm "$R1" cli "" "error: proxy http://$KEY@10.0.6.107:3443 refused" 3
grep -q 'teamclaude env exited 3' "$(last_env)" && ok "failing CLI: env.sh names the failure" || bad "failing CLI: env.sh names the failure"
rm -rf "$LAST_HOME"

# r4: no CLI and no cache still writes the fixed block and its unsets (run_case sources it over a hostile env)
run_case "mitm, no CLI and no cache" --mitm "" none ""
grep -q 'teamclaude CLI not found' "$(last_env)" && ok "no CLI, no cache: env.sh says so" || bad "no CLI, no cache: env.sh says so"
rm -rf "$LAST_HOME"
run_case "reverse, no CLI and no cache" "" "" none ""; rm -rf "$LAST_HOME"
# r4: without openssl nothing can parse the CA file, so no CA line is written (fail closed)
NOSSL=$CAD/nossl-bin; mkdir -p "$NOSSL"
for f in /usr/bin/* /bin/*; do b=${f##*/}; [ "$b" = openssl ] || [ -e "$NOSSL/$b" ] || [ -L "$NOSSL/$b" ] || ln -s "$f" "$NOSSL/$b"; done
CC_PATH=$NOSSL run_case "mitm, openssl absent" --mitm "" cli "$MITM_OUT"
[ -z "$(last_ca)" ] && ok "openssl absent: no CA line (fail closed)" || bad "openssl absent: no CA line (got $(last_ca))"
rm -rf "$LAST_HOME"

# cc check: the teamclaude probe is local, ignores ~/.curlrc and the proxy env, and sends no key
h=$(mktemp -d "${TMPDIR:-/var/tmp}/cc-nokey.XXXXXX"); mkdir -p "$h/.config/claude-code" "$h/.claude" "$h/bin"
echo '{"model":"x"}' > "$h/.claude/settings.json"
printf '%s\n' "$R1" > "$h/.config/claude-code/teamclaude-remote.env"
printf 'proxy = "http://%s@remote.example:3443"\n' "$KEY" > "$h/.curlrc"
printf '#!/bin/sh\nfor a in "$@"; do printf "%%s\\n" "$a"; done >> "%s/curl.args"; echo ---- >> "%s/curl.args"\nprintf 200\n' "$h" "$h" > "$h/bin/curl"
chmod +x "$h/bin/curl"
cout=$(HOME=$h PATH="$h/bin:/usr/bin:/bin" HTTPS_PROXY="http://$KEY@remote.example:3443" http_proxy="http://$KEY@remote.example:3443" bash "$here/cc" check 2>&1)
probe=$(awk -v RS='----\n' '/teamclaude\/status/' "$h/curl.args")
if [ -z "$probe" ]; then bad "cc check: probes the teamclaude status endpoint ($(tr '\n' ' ' < "$h/curl.args" | cut -c1-200))"; else
  ok "cc check: probes the teamclaude status endpoint"
  [ "$(printf '%s\n' "$probe" | head -1)" = -q ] && ok "cc check: -q comes first (no ~/.curlrc)" || bad "cc check: -q comes first"
  printf '%s\n' "$probe" | grep -qx -- '--noproxy' && ok "cc check: --noproxy given" || bad "cc check: --noproxy given"
  printf '%s\n' "$probe" | grep -qx 'http://127.0.0.1:3456/teamclaude/status' && ok "cc check: literal loopback URL" || bad "cc check: literal loopback URL"
  printf '%s\n' "$probe" | grep -qF "$KEY" && bad "cc check: no key in the probe's arguments" || ok "cc check: no key in the probe's arguments"
fi
printf '%s' "$cout" | grep -qF "$KEY" && bad "cc check: key not printed" || ok "cc check: key not printed"
rm -rf "$h"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
