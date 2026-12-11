#!/usr/bin/env bash
# Renders one App Store app preview from recorded footage (record.sh) and its timeline in
# scripts/app_preview/previews/<name>.json (whose footage shots can play other previews' recordings,
# named by their "source"): composes every frame with Flair's brand effects and
# camera moves in WebKit (compose.html, render.swift), then encodes and checks it with media-core
# (finalize.mjs).
#
# Usage: scripts/app_preview/render.sh <name> [--stills 1.5,4,9]
# Output: build/app-preview/<name>-preview.mp4 (1920×1080, H.264, 30 fps, silent stereo AAC) and
# <name>-preview-poster.png (the poster frame), or
# with --stills, JPEGs of those moments in build/app-preview/<name>/stills.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NAME="${1:?usage: render.sh <name> [--stills t1,t2]}"
WORK="$ROOT/build/app-preview"
OUT="$WORK/$NAME"
# The recordings its footage shots play: a shot's "source", or the preview's own.
SOURCES=$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" ".join(sorted({s.get("source", sys.argv[2]) for s in d["timeline"] if s["type"] == "footage"})))' \
    "$ROOT/scripts/app_preview/previews/$NAME.json" "$NAME")
for SRC in $SOURCES; do
    [ -f "$WORK/$SRC/footage.mov" ] || { echo "No footage for $SRC: run scripts/app_preview/record.sh $SRC first." >&2; exit 1; }
done
mkdir -p "$OUT"

# Flair 0.157 (the brand effects and camera moves) and media-core 2.1 (encoding to Apple's spec),
# kept out of the site's packages. An older media-core is replaced.
MEDIA_CORE="github:Pixerate/media-core#v2.1.0"
if [ ! -d "$WORK/node_modules/@pixerate/flair" ] || [ ! -d "$WORK/node_modules/@pixerate/media-core" ] \
    || ! grep -q "$MEDIA_CORE" "$WORK/package.json" 2>/dev/null; then
    [ -f "$WORK/package.json" ] || echo '{ "name": "swash-app-preview", "private": true, "type": "module" }' > "$WORK/package.json"
    (cd "$WORK" && npm install --no-audit --no-fund @pixerate/flair@^0.157.3 "@pixerate/media-core@$MEDIA_CORE")
fi

# Each recording as numbered 30 fps frames, which the page draws one at a time.
for SRC in $SOURCES; do
    REC="$WORK/$SRC"
    if [ ! -f "$REC/frames/info.json" ] || [ "$REC/footage.mov" -nt "$REC/frames/info.json" ]; then
        rm -rf "${REC:?}/frames"; mkdir -p "$REC/frames"
        ffmpeg -v error -i "$REC/footage.mov" -vf fps=30 -q:v 3 "$REC/frames/%05d.jpg"
        echo "{\"count\":$(find "$REC/frames" -name '*.jpg' | wc -l | tr -d ' '),\"fps\":30}" > "$REC/frames/info.json"
    fi
done

RENDER="$WORK/render"
[ -x "$RENDER" ] && [ "$RENDER" -nt "$ROOT/scripts/app_preview/render.swift" ] || swiftc -O "$ROOT/scripts/app_preview/render.swift" -o "$RENDER"

# Serve the repository root for the page (module scripts can't load from file://).
PORT=8766
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$ROOT" >/dev/null 2>&1 &
SERVER=$!
trap 'kill "$SERVER" 2>/dev/null || true' EXIT
sleep 1
PAGE="http://127.0.0.1:$PORT/scripts/app_preview/compose.html?preview=$NAME"

if [ "${2:-}" = "--stills" ]; then
    mkdir -p "$OUT/stills"
    "$RENDER" "$PAGE" /dev/null --stills "${3:?times, e.g. 1.5,4,9}" "$OUT/stills"
    exit 0
fi
"$RENDER" "$PAGE" "$OUT/rendered.mp4"
# Run from build/app-preview, where media-core is installed (Node resolves packages from the script).
cp "$ROOT/scripts/app_preview/finalize.mjs" "$WORK/finalize.mjs"
# The poster frame: the preview's "poster" in seconds (the first frame when left out).
POSTER=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("poster", 0))' "$ROOT/scripts/app_preview/previews/$NAME.json")
node "$WORK/finalize.mjs" "$OUT/rendered.mp4" "$WORK/$NAME-preview.mp4" "$POSTER"
