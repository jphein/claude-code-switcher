#!/usr/bin/env bash
# tests/lib/foreign-owner.sh: how a suite gets a file owned by another user (root, mode 666) without asking for blanket sudo.
# Order: the shared test tool's chown-test verb (one exact sudoers entry), then plain sudo chown/chmod, then a skip with
# the reason. Neither route is trusted on its word: the helper checks the file's owner and mode afterwards. There is no
# `sudo -n true` canary: a policy that allows `true` but not chown made the old canary run the case and fail it.
# Runs with a stub sudo and a stub stat in PATH; needs no root and no sudo.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
LIB="$here/tests/lib/foreign-owner.sh"
pass=0; fail=0
ok()  { echo "  PASS  $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $1"; fail=$((fail + 1)); }
T=$(mktemp -d "${TMPDIR:-/var/tmp}/foreign-owner.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
[ -f "$LIB" ] || bad "no helper at tests/lib/foreign-owner.sh (every row below fails with it)"

# The stubs keep a fake owner and mode per path in $T/state. sudo logs its argv; MODE picks what each route does.
mkdir -p "$T/bin" "$T/state"
cat > "$T/bin/sudo" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$T/sudo.log"
[ "\$1" = -n ] || exit 9
shift
key() { printf '%s' "\$1" | tr / _; }
case "\$(cat "$T/mode")" in
  tool)  [ "\$1" = "$T/tool" ] && [ "\$2" = chown-test ] && [ "\$3" = root ] && [ "\$5" = --mode ] && [ "\$6" = 666 ] || exit 1
         echo "0 666" > "$T/state/\$(key "\$4")"; exit 0 ;;
  sudo)  [ "\$1" = "$T/tool" ] && exit 1
         case "\$1" in
           chown) [ "\$2" = root ] || exit 1; o=\$(cat "$T/state/\$(key "\$3")" 2>/dev/null || echo "1000 600"); echo "0 \${o#* }" > "$T/state/\$(key "\$3")" ;;
           chmod) [ "\$2" = 666 ] || exit 1; o=\$(cat "$T/state/\$(key "\$3")" 2>/dev/null || echo "1000 600"); echo "\${o% *} 666" > "$T/state/\$(key "\$3")" ;;
           *) exit 1 ;;
         esac ;;
  liar)  exit 0 ;;   # every command "succeeds" and changes nothing
  true-only) [ "\$1" = true ] && exit 0; exit 1 ;;
  *) exit 1 ;;
esac
EOF
cat > "$T/bin/stat" <<EOF
#!/bin/sh
# stat -c '%u %a' -- PATH
for a; do p=\$a; done
s="$T/state/\$(printf '%s' "\$p" | tr / _)"
if [ -f "\$s" ]; then cat "\$s"; else echo "\$(id -u) 600"; fi
EOF
chmod 755 "$T/bin/sudo" "$T/bin/stat"
: > "$T/tool"; chmod 755 "$T/tool"

# try MODE: a fresh file, then foreign_owner_root_666 on it in a subshell with the stubs first in PATH
try() {
  echo "$1" > "$T/mode"; : > "$T/sudo.log"; rm -f "$T/state/"*
  F="$T/f.$1"; : > "$F"
  out=$(PATH="$T/bin:$PATH" FOREIGN_OWNER_TOOL="$T/tool" bash -c '. "$1"; foreign_owner_root_666 "$2"; rc=$?; echo "rc=$rc via=$FOREIGN_OWNER_VIA why=$FOREIGN_OWNER_WHY"' _ "$LIB" "$F")
}

try tool
[ "$out" = "rc=0 via=tool why=" ] && [ "$(head -n 1 "$T/sudo.log")" = "-n $T/tool chown-test root $F --mode 666" ] && [ "$(wc -l < "$T/sudo.log")" = 1 ] \
  && ok "the tool route comes first: one sudo call, the tool's chown-test root PATH --mode 666" || bad "tool route: $out / $(tr '\n' '|' < "$T/sudo.log")"
try sudo
[ "$out" = "rc=0 via=sudo why=" ] && [ "$(sed -n 2p "$T/sudo.log")" = "-n chown root $F" ] && [ "$(sed -n 3p "$T/sudo.log")" = "-n chmod 666 $F" ] \
  && ok "the tool refused: plain sudo chown root, then chmod 666" || bad "sudo route: $out / $(tr '\n' '|' < "$T/sudo.log")"
try liar
case "$out" in "rc=1 via= why="*owner*) ok "a route that says yes but changes nothing is not believed: the owner and mode are checked" ;; *) bad "liar: $out" ;; esac
try true-only
case "$out" in "rc=1 via= why="?*) ok "sudo that allows only true: the case skips with a reason (no canary to fool)" ;; *) bad "true-only: $out" ;; esac
grep -qx -- '-n true' "$T/sudo.log" && bad "the helper ran sudo -n true" || ok "the helper never runs sudo -n true"
try none
case "$out" in "rc=1 via= why="?*) ok "no route: rc 1 and a reason to print" ;; *) bad "none: $out" ;; esac
F2="$T/f.unset"; : > "$F2"; echo none > "$T/mode"; : > "$T/sudo.log"
out=$(PATH="$T/bin:$PATH" bash -c 'unset FOREIGN_OWNER_TOOL; . "$1"; foreign_owner_root_666 "$2"; echo "rc=$?"' _ "$LIB" "$F2")
grep -q -- "-n /usr/local/sbin/test-foreign-uid chown-test root $F2 --mode 666" "$T/sudo.log" \
  && ok "the default tool is the installed /usr/local/sbin/test-foreign-uid" || bad "default tool: $(tr '\n' '|' < "$T/sudo.log")"
echo tool > "$T/mode"; : > "$T/sudo.log"
out=$(PATH="$T/bin:$PATH" FOREIGN_OWNER_TOOL="$T/tool" bash -c '. "$1"; foreign_owner_root_666 relative/f; echo "rc=$? why=$FOREIGN_OWNER_WHY"' _ "$LIB")
case "$out" in "rc=1 why="?*) [ ! -s "$T/sudo.log" ] && ok "a relative path is refused before any sudo call" || bad "relative path reached sudo" ;; *) bad "relative: $out" ;; esac

# the suites use it, and no suite keeps the old canary
grep -q '\. "\$here/tests/lib/foreign-owner.sh"' "$here/tests/test-cli-flags.sh" && grep -q 'foreign_owner_root_666' "$here/tests/test-cli-flags.sh" \
  && ok "test-cli-flags.sh uses the helper for its foreign-owner case" || bad "test-cli-flags.sh does not use the helper"
n=$(grep -H 'sudo -n true' "$here"/tests/*.sh "$here"/tests/lib/*.sh 2>/dev/null | grep -v '/test-foreign-owner\.sh:' | grep -vE '^[^:]*: *#' | wc -l)   # comments may name it
[ "$n" = 0 ] && ok "no suite gates on sudo -n true" || bad "$n suite(s) still gate on sudo -n true"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
