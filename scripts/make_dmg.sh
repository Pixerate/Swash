#!/bin/sh
# Packages an app and a link to /Applications into a compressed disk image:
#   scripts/make_dmg.sh <Swash.app> <output.dmg>
# The release and every PR build run this, so a packaging failure shows before a release needs it.
# The size is explicit because hdiutil's own estimate can come out too small for the app, which
# fails with "No space left on device" (GOTCHAS #221). Free space inside the image compresses away.
# "create failed - Resource busy" gets two more attempts, after printing what holds the volume
# (GOTCHAS #226). Every other error fails straight away. scripts/run_make_dmg_tests.sh checks both.
set -eu
APP="$1"
OUT="$2"
ATTEMPTS=3

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ROOT="$WORK/root"
mkdir "$ROOT"
cp -R "$APP" "$ROOT/"
ln -s /Applications "$ROOT/Applications"

APP_MB="$(du -sm "$ROOT" | cut -f1)"
SIZE_MB=$((APP_MB + APP_MB / 4 + 100))
echo "Packaging ${APP_MB} MB into a ${SIZE_MB} MB disk image. Free space on this machine:"
df -h "$ROOT" "$(dirname "$OUT")"

# Mount points of attached disk images named Swash ("/Volumes/Swash", "/Volumes/Swash 1"…), one a line
swash_volumes() {
  hdiutil info | sed -nE 's|^/dev/.*[[:space:]](/Volumes/Swash( [0-9]+)?)$|\1|p' | sort
}

# Who has files open on a volume. Spotlight and XProtect run as root, and lsof only shows other
# users' processes to root, so use sudo where it needs no password (as on the CI runners).
show_holders() {
  echo "Open files on $1:"
  if sudo -n true 2>/dev/null; then
    sudo -n lsof +f -- "$1" || echo "(lsof listed none)"
  else
    lsof +f -- "$1" || echo "(lsof listed none; without root it can't see system processes)"
  fi
}

# Detaches a volume a failed attempt left behind. Forcing is safe: the next attempt starts again.
detach_leftover() {
  for pause in 2 5; do
    if hdiutil detach "$1"; then return 0; fi
    sleep "$pause"
  done
  hdiutil detach "$1" -force || echo "Couldn't detach $1; carrying on without it"
}

# Volumes already there (a downloaded Swash DMG, say) aren't ours to detach
swash_volumes > "$WORK/volumes-before"

attempt=1
while :; do
  status=0
  hdiutil create -volname "Swash" -srcfolder "$ROOT" -size "${SIZE_MB}m" -ov -format UDZO "$OUT" \
    > "$WORK/create.log" 2>&1 || status=$?
  cat "$WORK/create.log"
  if [ "$status" -eq 0 ]; then break; fi
  if ! grep -q "create failed - Resource busy" "$WORK/create.log"; then exit "$status"; fi

  echo "::warning::hdiutil create failed with Resource busy (attempt $attempt of $ATTEMPTS, GOTCHAS #226)"
  swash_volumes > "$WORK/volumes-after" || true
  comm -13 "$WORK/volumes-before" "$WORK/volumes-after" > "$WORK/leftovers"
  # Holders first: they may let go within seconds
  while IFS= read -r volume; do show_holders "$volume" < /dev/null; done < "$WORK/leftovers"
  if [ ! -s "$WORK/leftovers" ]; then echo "The failed attempt left no Swash volume mounted."; fi
  echo "Attached disk images:"
  hdiutil info || true
  while IFS= read -r volume; do detach_leftover "$volume" < /dev/null; done < "$WORK/leftovers"

  if [ "$attempt" -ge "$ATTEMPTS" ]; then exit "$status"; fi
  sleep $((attempt * 10))
  attempt=$((attempt + 1))
done
hdiutil verify "$OUT"
