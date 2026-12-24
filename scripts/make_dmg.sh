#!/bin/sh
# Packages an app and a link to /Applications into a compressed disk image:
#   scripts/make_dmg.sh <Swash.app> <output.dmg>
# The release and every PR build run this, so a packaging failure shows before a release needs it.
# The size is explicit because hdiutil's own estimate can come out too small for the app, which
# fails with "No space left on device" (GOTCHAS #221). Free space inside the image compresses away.
set -eu
APP="$1"
OUT="$2"

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
cp -R "$APP" "$ROOT/"
ln -s /Applications "$ROOT/Applications"

APP_MB="$(du -sm "$ROOT" | cut -f1)"
SIZE_MB=$((APP_MB + APP_MB / 4 + 100))
echo "Packaging ${APP_MB} MB into a ${SIZE_MB} MB disk image. Free space on this machine:"
df -h "$ROOT" "$(dirname "$OUT")"

hdiutil create -volname "Swash" -srcfolder "$ROOT" -size "${SIZE_MB}m" -ov -format UDZO "$OUT"
hdiutil verify "$OUT"
