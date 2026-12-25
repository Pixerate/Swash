#!/bin/sh
# Checks how scripts/make_dmg.sh handles hdiutil's errors, with stand-ins for hdiutil, lsof, sudo
# and sleep: "Resource busy" is retried a bounded number of times, anything else fails at once
# (GOTCHAS #226). Takes about a second and runs on Linux too.
set -eu
cd "$(dirname "$0")/.."
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
mkdir -p "$DIR/bin" "$DIR/Swash.app"
echo app > "$DIR/Swash.app/app"

# FAILS: how many creates fail; MESSAGE: with what; LEAVES: whether a failure leaves its volume mounted;
# OTHER: whether another Swash volume was mounted before
cat > "$DIR/bin/hdiutil" <<'STUB'
#!/bin/sh
echo "$*" >> "$STATE/calls"
case "$1" in
  info)
    if [ "$OTHER" = yes ]; then printf '/dev/disk8s1\tApple_HFS\t/Volumes/Swash\n'; fi
    if [ -e "$STATE/mounted" ]; then printf '/dev/disk9s1\tApple_HFS\t%s\n' "$LEFTOVER"; fi ;;
  create)
    n=$(($(cat "$STATE/creates" 2>/dev/null || echo 0) + 1)); echo "$n" > "$STATE/creates"
    if [ "$n" -le "$FAILS" ]; then
      if [ "$LEAVES" = yes ]; then touch "$STATE/mounted"; fi
      echo "hdiutil: create failed - $MESSAGE" >&2; exit 1
    fi ;;
  detach)
    # Held until forced
    if [ "${3:-}" != -force ]; then echo "hdiutil: couldn't unmount - Resource busy" >&2; exit 16; fi
    rm -f "$STATE/mounted" ;;
  verify) exit "$VERIFY" ;;
esac
STUB
printf '#!/bin/sh\necho "mds_stores 123 root $*"\n' > "$DIR/bin/lsof"
printf '#!/bin/sh\nshift\nexec "$@"\n' > "$DIR/bin/sudo"
printf '#!/bin/sh\n' > "$DIR/bin/sleep"
chmod +x "$DIR"/bin/*

# run <name> <fails> <message> <leaves> <verify status> <expected status> <expected creates>
run() {
  NAME="$1"; LEFTOVER="/Volumes/Swash"
  if [ "$OTHER" = yes ]; then LEFTOVER="/Volumes/Swash 1"; fi
  STATE="$DIR/state"; rm -rf "$STATE"; mkdir "$STATE"
  got=0
  OTHER="$OTHER" LEFTOVER="$LEFTOVER" STATE="$STATE" FAILS="$2" MESSAGE="$3" LEAVES="$4" VERIFY="$5" PATH="$DIR/bin:$PATH" \
    scripts/make_dmg.sh "$DIR/Swash.app" "$DIR/out.dmg" > "$STATE/log" 2>&1 || got=$?
  creates="$(cat "$STATE/creates")"
  if [ "$got" -ne "$6" ] || [ "$creates" -ne "$7" ]; then
    fail "exit $got after $creates creates, expected $6 after $7"
  fi
}
fail() { echo "FAIL $NAME: $1"; cat "$STATE/log"; exit 1; }
logged() { grep -qF -- "$1" "$STATE/log" || fail "log lacks: $1"; }
called() { grep -qxF -- "$1" "$STATE/calls" || fail "hdiutil wasn't called with: $1"; }
not_called() { if grep -qF -- "$1" "$STATE/calls"; then fail "hdiutil was called with: $1"; fi; }

OTHER=no
run "passes first time" 0 "" no 0 0 1
called "verify $DIR/out.dmg"
not_called detach

run "busy once, volume left mounted" 1 "Resource busy" yes 0 0 2
logged "mds_stores 123 root +f -- /Volumes/Swash"
called "detach /Volumes/Swash -force"
called "verify $DIR/out.dmg"

OTHER=yes
run "busy once, beside a volume that was there before" 1 "Resource busy" yes 0 0 2
logged "hdiutil: create failed - Resource busy"
logged "mds_stores 123 root +f -- /Volumes/Swash 1"
called "detach /Volumes/Swash 1 -force"
if grep -qxE "detach /Volumes/Swash( -force)?" "$STATE/calls"; then fail "detached a volume that was there before"; fi
called "verify $DIR/out.dmg"
OTHER=no

run "busy once, nothing left mounted" 1 "Resource busy" no 0 0 2
logged "left no Swash volume mounted"
not_called detach

run "busy every time" 9 "Resource busy" yes 0 1 3
not_called verify

run "another error" 9 "No space left on device" no 0 1 1
logged "hdiutil: create failed - No space left on device"
not_called verify

run "verify fails" 0 "" no 1 1 1

echo "make_dmg: all 7 cases passed"
