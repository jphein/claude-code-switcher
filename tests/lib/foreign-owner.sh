# tests/lib/foreign-owner.sh: sourced by a suite that needs a file owned by another user.
#   foreign_owner_root_666 PATH  -> 0 when PATH is now owned by root with mode 666; FOREIGN_OWNER_VIA = tool | sudo
#                                -> 1 otherwise; FOREIGN_OWNER_WHY says why, for the suite's SKIP line
# Routes, in order:
#   1. the shared test tool (dreamteam scripts/test-foreign-uid, one exact sudoers entry):
#      sudo -n $FOREIGN_OWNER_TOOL chown-test root PATH --mode 666
#      (it changes only the caller's own regular file, with one link, under /tmp, /var/tmp, /run/user/<uid> or ~/.cache)
#   2. plain sudo -n chown root PATH, then sudo -n chmod 666 PATH, where sudo still allows them
# Neither route is believed on its exit code: the owner and mode are read back with stat. There is no `sudo -n true`
# canary, because a policy that allows true but not chown would make the case run and fail instead of skip.
# Removing the file needs no sudo: the suite owns the directory.
FOREIGN_OWNER_TOOL=${FOREIGN_OWNER_TOOL:-/usr/local/sbin/test-foreign-uid}
FOREIGN_OWNER_VIA=""; FOREIGN_OWNER_WHY=""

foreign_owner__is_root_666() { [ "$(stat -c '%u %a' -- "$1" 2>/dev/null)" = "0 666" ]; }

foreign_owner_root_666() {
  local f=$1
  FOREIGN_OWNER_VIA=""; FOREIGN_OWNER_WHY=""
  case "$f" in /*) ;; *) FOREIGN_OWNER_WHY="the path is not absolute: $f"; return 1 ;; esac
  if sudo -n "$FOREIGN_OWNER_TOOL" chown-test root "$f" --mode 666 > /dev/null 2>&1 && foreign_owner__is_root_666 "$f"; then
    FOREIGN_OWNER_VIA=tool; return 0
  fi
  if sudo -n chown root "$f" > /dev/null 2>&1 && sudo -n chmod 666 "$f" > /dev/null 2>&1 && foreign_owner__is_root_666 "$f"; then
    FOREIGN_OWNER_VIA=sudo; return 0
  fi
  FOREIGN_OWNER_WHY="neither $FOREIGN_OWNER_TOOL chown-test nor sudo chown/chmod left it root-owned mode 666 (owner and mode now: $(stat -c '%u %a' -- "$f" 2>/dev/null))"
  return 1
}
