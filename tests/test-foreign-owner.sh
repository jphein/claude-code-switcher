#!/usr/bin/env bash
# tests/lib/foreign-owner.sh: how a suite gets a file owned by another user (root, with a mode it names) without asking
# for blanket sudo. Order: the shared test tool's chown-test verb (one exact sudoers entry), for modes 644 and 600 only,
# then plain sudo chown/chmod, then a skip with the reason. The tool gives no group or other write: with
# fs.protected_hardlinks=1 no one else can then link the root-owned file, so a root-owned 666 file only comes from plain
# sudo. Neither route is trusted on its word: the helper checks the file's owner and mode afterwards. There is no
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
  tool)  [ "\$1" = "$T/tool" ] && [ "\$2" = chown-test ] && [ "\$3" = root ] && [ "\$5" = --mode ] || exit 1
         case "\$6" in 644|600) ;; *) exit 2 ;; esac   # the tool gives no group or other write
         echo "0 \$6" > "$T/state/\$(key "\$4")"; exit 0 ;;
  sudo)  [ "\$1" = "$T/tool" ] && exit 1
         case "\$1" in
           chown) [ "\$2" = root ] || exit 1; o=\$(cat "$T/state/\$(key "\$3")" 2>/dev/null || echo "1000 600"); echo "0 \${o#* }" > "$T/state/\$(key "\$3")" ;;
           chmod) case "\$2" in 644|600|666) ;; *) exit 1 ;; esac; o=\$(cat "$T/state/\$(key "\$3")" 2>/dev/null || echo "1000 600"); echo "\${o% *} \$2" > "$T/state/\$(key "\$3")" ;;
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
if [ -f "\$s" ]; then cat "\$s"; else echo "\$(id -u) 640"; fi
EOF
chmod 755 "$T/bin/sudo" "$T/bin/stat"
: > "$T/tool"; chmod 755 "$T/tool"

# try ROUTE WANT: a fresh file, then foreign_owner_root WANT on it in a subshell with the stubs first in PATH
try() {
  echo "$1" > "$T/mode"; : > "$T/sudo.log"; rm -f "$T/state/"*
  F="$T/f.$1.$2"; : > "$F"
  out=$(PATH="$T/bin:$PATH" FOREIGN_OWNER_TOOL="$T/tool" bash -c '. "$1"; foreign_owner_root "$3" "$2"; rc=$?; echo "rc=$rc via=$FOREIGN_OWNER_VIA why=$FOREIGN_OWNER_WHY"' _ "$LIB" "$F" "$2")
}

for m in 644 600; do
  try tool $m
  [ "$out" = "rc=0 via=tool why=" ] && [ "$(head -n 1 "$T/sudo.log")" = "-n $T/tool chown-test root $F --mode $m" ] && [ "$(wc -l < "$T/sudo.log")" = 1 ] \
    && ok "mode $m: the tool route comes first: one sudo call, the tool's chown-test root PATH --mode $m" || bad "tool route $m: $out / $(tr '\n' '|' < "$T/sudo.log")"
done
try sudo 666
[ "$out" = "rc=0 via=sudo why=" ] && ! grep -q chown-test "$T/sudo.log" && [ "$(sed -n 1p "$T/sudo.log")" = "-n chown root $F" ] && [ "$(sed -n 2p "$T/sudo.log")" = "-n chmod 666 $F" ] \
  && ok "mode 666 never asks the tool (it gives no group or other write): plain sudo chown root, then chmod 666" || bad "666: $out / $(tr '\n' '|' < "$T/sudo.log")"
try tool 666
case "$out" in "rc=1 via= why="?*) ! grep -q chown-test "$T/sudo.log" && ok "mode 666 where only the tool would answer: a skip with a reason, the tool never asked" || bad "666 asked the tool" ;; *) bad "666 with the tool only: $out" ;; esac
try sudo 644
[ "$out" = "rc=0 via=sudo why=" ] && [ "$(sed -n 2p "$T/sudo.log")" = "-n chown root $F" ] && [ "$(sed -n 3p "$T/sudo.log")" = "-n chmod 644 $F" ] \
  && ok "mode 644, the tool refused: plain sudo chown root, then chmod 644" || bad "sudo route 644: $out / $(tr '\n' '|' < "$T/sudo.log")"
try liar 644
case "$out" in "rc=1 via= why="*owner*) ok "a route that says yes but changes nothing is not believed: the owner and mode are checked" ;; *) bad "liar: $out" ;; esac
try true-only 644
case "$out" in "rc=1 via= why="?*) ok "sudo that allows only true: the case skips with a reason (no canary to fool)" ;; *) bad "true-only: $out" ;; esac
grep -qx -- '-n true' "$T/sudo.log" && bad "the helper ran sudo -n true" || ok "the helper never runs sudo -n true"
try none 644
case "$out" in "rc=1 via= why="?*) ok "no route: rc 1 and a reason to print" ;; *) bad "none: $out" ;; esac
echo tool > "$T/mode"; : > "$T/sudo.log"; F3="$T/f.badmode"; : > "$F3"
out=$(PATH="$T/bin:$PATH" FOREIGN_OWNER_TOOL="$T/tool" bash -c '. "$1"; foreign_owner_root 777 "$2"; echo "rc=$? why=$FOREIGN_OWNER_WHY"' _ "$LIB" "$F3")
case "$out" in "rc=1 why="?*) [ ! -s "$T/sudo.log" ] && ok "a mode other than 644, 600 or 666 is refused before any sudo call" || bad "mode 777 reached sudo" ;; *) bad "mode 777: $out" ;; esac
F2="$T/f.unset"; : > "$F2"; echo none > "$T/mode"; : > "$T/sudo.log"
out=$(PATH="$T/bin:$PATH" bash -c 'unset FOREIGN_OWNER_TOOL; . "$1"; foreign_owner_root 644 "$2"; echo "rc=$?"' _ "$LIB" "$F2")
grep -q -- "-n /usr/local/sbin/test-foreign-uid chown-test root $F2 --mode 644" "$T/sudo.log" \
  && ok "the default tool is the installed /usr/local/sbin/test-foreign-uid" || bad "default tool: $(tr '\n' '|' < "$T/sudo.log")"
echo tool > "$T/mode"; : > "$T/sudo.log"
out=$(PATH="$T/bin:$PATH" FOREIGN_OWNER_TOOL="$T/tool" bash -c '. "$1"; foreign_owner_root 644 relative/f; echo "rc=$? why=$FOREIGN_OWNER_WHY"' _ "$LIB")
case "$out" in "rc=1 why="?*) [ ! -s "$T/sudo.log" ] && ok "a relative path is refused before any sudo call" || bad "relative path reached sudo" ;; *) bad "relative: $out" ;; esac

# the suites use it, and no suite keeps the old canary
grep -q '\. "\$here/tests/lib/foreign-owner.sh"' "$here/tests/test-cli-flags.sh" && grep -q 'foreign_owner_root 644 ' "$here/tests/test-cli-flags.sh" \
  && grep -q 'foreign_owner_root 666 ' "$here/tests/test-cli-flags.sh" \
  && ok "test-cli-flags.sh uses the helper for both foreign-owner cases (644 through the tool, 666 through sudo)" || bad "test-cli-flags.sh does not use the helper for both cases"
# foreign_owner_dir VAR: the shared tool takes only files in the caller's runtime dir (dreamteam#769 r3), so the 644 case's
# HOME sits in a fresh private dir there; no runtime dir, and the case is skipped with the reason
mkdir -m 700 "$T/rt"
out=$(XDG_RUNTIME_DIR="$T/rt" bash -c '. "$1"; foreign_owner_dir RB; rc=$?; echo "rc=$rc dir=$RB why=$FOREIGN_OWNER_WHY"' _ "$LIB")
d=${out#*dir=}; d=${d%% why=*}
case "$out" in "rc=0 dir=$T/rt/"*" why=") [ -d "$d" ] && [ "$(stat -c '%u %a' "$d")" = "$(id -u) 700" ] && ok "foreign_owner_dir: a fresh 0700 dir of this user's in XDG_RUNTIME_DIR" || bad "foreign_owner_dir dir: $out" ;;
  *) bad "foreign_owner_dir: $out" ;; esac
out=$(XDG_RUNTIME_DIR="$T/none" bash -c '. "$1"; foreign_owner_dir RB; echo "rc=$? dir=$RB why=$FOREIGN_OWNER_WHY"' _ "$LIB" 2>&1)
case "$out" in "rc=1 dir= why=no runtime dir $T/none"*) [ ! -e "$T/none" ] && ok "foreign_owner_dir: a missing runtime dir is no dir (1), with the reason, and it is not made" || bad "made $T/none" ;;
  *) bad "foreign_owner_dir missing: $out" ;; esac
chmod 750 "$T/rt"; out=$(XDG_RUNTIME_DIR="$T/rt" bash -c '. "$1"; foreign_owner_dir RB; echo "rc=$? why=$FOREIGN_OWNER_WHY"' _ "$LIB" 2>&1); chmod 700 "$T/rt"
case "$out" in "rc=1 why="*"not this user's private"*) ok "foreign_owner_dir: a runtime dir others can enter is no dir (1)" ;; *) bad "foreign_owner_dir 750: $out" ;; esac
grep -q 'foreign_owner_dir ' "$here/tests/test-cli-flags.sh" && grep -qE 'fresh_home "\$[A-Za-z_]+"' "$here/tests/test-cli-flags.sh" \
  && ok "test-cli-flags.sh puts the 644 case's HOME in a dir from foreign_owner_dir" || bad "test-cli-flags.sh does not use foreign_owner_dir"
n=$(grep -H 'sudo -n true' "$here"/tests/*.sh "$here"/tests/lib/*.sh 2>/dev/null | grep -v '/test-foreign-owner\.sh:' | grep -vE '^[^:]*: *#' | wc -l)   # comments may name it
[ "$n" = 0 ] && ok "no suite gates on sudo -n true" || bad "$n suite(s) still gate on sudo -n true"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
