# tests/lib/foreign-owner.sh: sourced by a suite that needs a file owned by another user.
#   foreign_owner_root MODE PATH -> 0 when PATH is now owned by root with MODE (644, 600 or 666); FOREIGN_OWNER_VIA = tool | sudo
#                                -> 1 otherwise; FOREIGN_OWNER_WHY says why, for the suite's SKIP line
#   foreign_owner_root_666 PATH  -> foreign_owner_root 666 PATH
# Routes, in order:
#   1. the shared test tool (dreamteam scripts/test-foreign-uid, one exact sudoers entry), for MODE 644 or 600 only:
#      sudo -n $FOREIGN_OWNER_TOOL chown-test root PATH --mode MODE
#      (it changes only the caller's own regular file, with one link, in a directory of the caller's that no one else
#      can write, under /tmp, /var/tmp, /run/user/<uid> or ~/.cache; it gives no group or other write, since with
#      fs.protected_hardlinks=1 anyone may link a file they can read and write, so a root-owned 666 file never comes
#      from it)
#   2. plain sudo -n chown root PATH, then sudo -n chmod MODE PATH, where sudo still allows them
# Neither route is believed on its exit code: the owner and mode are read back with stat. There is no `sudo -n true`
# canary, because a policy that allows true but not chown would make the case run and fail instead of skip.
# Removing the file needs no sudo: the suite owns the directory.
FOREIGN_OWNER_TOOL=${FOREIGN_OWNER_TOOL:-/usr/local/sbin/test-foreign-uid}
FOREIGN_OWNER_VIA=""; FOREIGN_OWNER_WHY=""

foreign_owner__is_root() { [ "$(stat -c '%u %a' -- "$2" 2>/dev/null)" = "0 $1" ]; }

foreign_owner_root() {
  local m=$1 f=$2
  FOREIGN_OWNER_VIA=""; FOREIGN_OWNER_WHY=""
  case "$m" in 644|600|666) ;; *) FOREIGN_OWNER_WHY="mode $m is not 644, 600 or 666"; return 1 ;; esac
  case "$f" in /*) ;; *) FOREIGN_OWNER_WHY="the path is not absolute: $f"; return 1 ;; esac
  if [ "$m" != 666 ] && sudo -n "$FOREIGN_OWNER_TOOL" chown-test root "$f" --mode "$m" > /dev/null 2>&1 && foreign_owner__is_root "$m" "$f"; then
    FOREIGN_OWNER_VIA=tool; return 0
  fi
  if sudo -n chown root "$f" > /dev/null 2>&1 && sudo -n chmod "$m" "$f" > /dev/null 2>&1 && foreign_owner__is_root "$m" "$f"; then
    FOREIGN_OWNER_VIA=sudo; return 0
  fi
  local via="sudo chown/chmod"; [ "$m" = 666 ] || via="$FOREIGN_OWNER_TOOL chown-test nor sudo chown/chmod"
  FOREIGN_OWNER_WHY="neither $via left it root-owned mode $m (owner and mode now: $(stat -c '%u %a' -- "$f" 2>/dev/null))"
  [ "$m" != 666 ] || FOREIGN_OWNER_WHY="$FOREIGN_OWNER_WHY; the shared tool gives no group or other write, so 666 needs plain sudo"
  return 1
}

foreign_owner_root_666() { foreign_owner_root 666 "$1"; }
