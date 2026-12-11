#!/usr/bin/env bash
# Records the app footage for one App Store preview (scripts/app_preview/previews/<name>.json):
# launches a Debug copy of Swash with the preview's document, writing partner mode and scripted
# partner (Swash/DemoScriptedBandleader.swift, so no account or network is needed), records its
# window while drive.js types and clicks through the preview's actions, then quits that copy.
#
# Needs Screen Recording and Accessibility permission for the terminal running it. It takes over
# the screen for the length of the recording: don't type or click until it says it's done.
#
# Usage: scripts/app_preview/record.sh <name> [path/to/Swash.app]
# Output: build/app-preview/<name>/footage.mov (the window at 2× points) and marks.json.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NAME="${1:?usage: record.sh <name> [Swash.app]}"
PREVIEW="$ROOT/scripts/app_preview/previews/$NAME.json"
APP="${2:-$ROOT/build/DerivedData-app-preview/Build/Products/Debug/Swash.app}"
OUT="$ROOT/build/app-preview/$NAME"
mkdir -p "$OUT"
# The window's place and size in points: 1280×800 records at 2560×1600 on a Retina display.
X=80 Y=60 W=1280 H=800

CLICK="$ROOT/build/app-preview/click"
[ -x "$CLICK" ] || swiftc -O "$ROOT/scripts/app_preview/click.swift" -o "$CLICK"

if [ ! -d "$APP" ]; then
    echo "Building Swash, Debug, signed ad hoc..."
    xcodebuild -scheme Swash -configuration Debug -destination 'platform=macOS' \
        -derivedDataPath "$ROOT/build/DerivedData-app-preview" CODE_SIGN_IDENTITY="-" build >/dev/null
fi

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print(v if isinstance(v,str) else json.dumps(v) if v is not None else "")' "$PREVIEW" "$1"; }
DOC_FILE="$(field docFile)"
if [ -n "$DOC_FILE" ]; then
    cp "$ROOT/$DOC_FILE" "$OUT/document.md"
else
    # Written as it is: `field` ends what it prints with a newline, and an extra blank line at the
    # end is one the writing partner tidies away mid-recording, moving the text up a line
    python3 -I -c 'import json,sys; sys.stdout.write(json.load(open(sys.argv[1]))["doc"])' "$PREVIEW" > "$OUT/document.md"
fi
DOC="$OUT/$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["name"].capitalize())' "$PREVIEW").md"
mv "$OUT/document.md" "$DOC"
MODE="$(field mode)"; APPEARANCE="$(field appearance)"; PARTNER="$(field partner)"; TEXT_SIZE="$(field textSize)"

EXTRA=()
[ -n "$PARTNER" ] && EXTRA=(-demoPartnerScript "$(printf %s "$PARTNER" | base64)")
# The arguments override the app's settings for this launch only: the mode, its introductions
# already seen, text big enough to read in a preview, the default toolbar, and a window not restored from an earlier run.
open -n -a "$APP" "$DOC" --args -ApplePersistenceIgnoreState YES -NSQuitAlwaysKeepsWindows NO \
    -suppressDefaultAppPrompt YES -appearance "${APPEARANCE:-dark}" -typographyTextSize "${TEXT_SIZE:-20}" \
    -writingPartnerMode "${MODE:-off}" -writingPartnerIntroducedModes copyedit,ghostwrite \
    -writingPartnerIntroShown YES -writingPartnerUndoReminderShown YES \
    -"NSToolbar Configuration mainToolbar" '<dict/>' \
    ${EXTRA[@]+"${EXTRA[@]}"} --demo-pro
sleep 7
PID="$(pgrep -n -f "$APP/Contents/MacOS/Swash")"
trap 'kill "$PID" 2>/dev/null || true' EXIT

# Long enough for every action, with a margin; trimmed when the preview is rendered.
SECONDS_NEEDED="$(python3 -I - "$PREVIEW" <<'EOF'
import json, sys
p = json.load(open(sys.argv[1])); t = 6.0
for a in p["actions"]:
    t += a.get("wait", 0) + len(a.get("type", "")) / a.get("cps", 14) * 2.4 + a.get("repeat", 1 if "key" in a else 0) * (a.get("interval", 0.15) + 0.05) + (0.5 if "menu" in a else 0)
print(int(t) + 6)
EOF
)"
echo "Recording $NAME for ${SECONDS_NEEDED}s; hands off the keyboard and mouse."
rm -f "$OUT/footage.mov"
python3 -I -c 'import time; print(int(time.time()*1000))' > "$OUT/record-start"
screencapture -v -V"$SECONDS_NEEDED" -R"$X,$Y,$W,$H" "$OUT/footage.mov" &
CAPTURE=$!
sleep 0.5
osascript -l JavaScript "$ROOT/scripts/app_preview/drive.js" "$PID" "$PREVIEW" "$X" "$Y" "$W" "$H" "$CLICK" > "$OUT/marks-epoch.json"
wait "$CAPTURE"
# Marks in seconds from the start of the recording.
python3 -I - "$OUT" <<'EOF'
import json, sys, os
out = sys.argv[1]
start = int(open(os.path.join(out, "record-start")).read())
marks = json.load(open(os.path.join(out, "marks-epoch.json")))
json.dump({k: round((v - start) / 1000, 3) for k, v in marks.items()}, open(os.path.join(out, "marks.json"), "w"), indent=2)
EOF
kill "$PID"; while kill -0 "$PID" 2>/dev/null; do sleep 0.2; done
trap - EXIT
echo "Done: $OUT/footage.mov"
cat "$OUT/marks.json"
