#!/usr/bin/env bash
# Generates the Mac App Store screenshots (2880×1800, 16:10) for the listing in
# docs/APP_STORE_LISTING.md: captures the App Store build of Swash editing the sample documents,
# then composes each window onto a brand background with a headline carrying the site's ribbon curl
# (scripts/render_app_store_headline.swift, scripts/compose_app_store_screenshot.swift). See .agents/skills/app-store-screenshots.
#
# Needs Screen Recording and Accessibility permission for the terminal running it (System Events
# sizes the window and presses View menu items). Only the copy of Swash this
# script launches is driven and quit.
#
# ONLY=subscription makes the subscriptions' App Review screenshot instead (see below).
# Usage: [LOCALE=en-US] [ONLY="editor focus"] [RIBBON=0.6] scripts/generate_app_store_screenshots.sh [path/to/Swash.app]
# LOCALE is the listing localisation (en-GB, the primary, or en-US): it picks the captions and the
# sample documents (en-US uses US-English copies in scripts/app_store_samples/en-US).
# Output: build/app-store-screenshots/<locale>/<n>-<name>.png (composed) and raw/ (window only).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# A Debug build of the App Store scheme, so --demo-unauth works: an ad hoc build can't read the
# signed app's saved sign-in, and would otherwise stop at a keychain prompt before any window opens
# (GOTCHAS). Nothing Debug-only shows in the document window.
APP="${1:-$ROOT/build/DerivedData-appstore-shots/Build/Products/Debug/Swash.app}"
LOCALE="${LOCALE:-en-GB}"
case "$LOCALE" in en-GB|en-US) ;; *) echo "LOCALE must be en-GB or en-US" >&2; exit 1 ;; esac
OUT="$ROOT/build/app-store-screenshots/$LOCALE"
RAW="$OUT/raw"
mkdir -p "$RAW"

if [ ! -d "$APP" ]; then
    echo "Building Swash (App Store), Debug, signed ad hoc..."
    xcodebuild -scheme "Swash (App Store)" -configuration Debug \
        -destination 'generic/platform=macOS' -derivedDataPath "$ROOT/build/DerivedData-appstore-shots" \
        CODE_SIGN_IDENTITY="-" build >/dev/null
    # The build stamps a new CFBundleVersion into Swash/Info.plist; don't leave that behind.
    git -C "$ROOT" diff --quiet -- Swash/Info.plist || echo "Note: the build changed Swash/Info.plist (CFBundleVersion); restore it with git checkout if that's all it changed."
fi

# Sizes the window to 1280×800 points (2560×1600 pixels on a Retina display), scrolls to the top,
# and optionally shows the outline and turns on Focus Mode with the caret in the first body
# paragraph. Toggles go through the launched copy's own View menu; keys are sent only while that
# copy is confirmed frontmost, so they can never land in another app. JavaScript for Automation,
# because it can reach the text area to give it the keyboard.
DRIVE="$(mktemp -t swash-drive).js"
cat > "$DRIVE" <<'EOF'
function run([pid, wantOutline, wantFocus]) {
  const se = Application('System Events');
  const p = se.processes.whose({ unixId: Number(pid) })[0];
  const front = (what) => { if (!p.frontmost()) throw new Error(`Swash isn't in front; not ${what}.`); };
  const viewItem = (name) => p.menuBars[0].menus.byName('View').menuItems.byName(name).click();
  p.frontmost = true;
  for (let i = 0; i < 20 && !p.frontmost(); i++) delay(0.25);
  front('driving it');
  const w = p.windows[0];
  w.position = [80, 60];
  w.size = [1280, 800];
  delay(1);
  if (wantOutline === 'yes') viewItem('Show Outline');
  // A document opens with the caret at its end and its text view without the keyboard. Give the
  // text view the keyboard through accessibility (System Events' "click at" presses an element,
  // it isn't a mouse click, and Swash ignores a selection set through accessibility).
  const text = w.entireContents().find((e) => { try { return e.role() === 'AXTextArea'; } catch (x) { return false; } });
  if (!text) throw new Error('No text area in the document window.');
  text.attributes['AXFocused'].value = true;
  delay(0.5);
  front('sending keys');
  se.keyCode(126, { using: 'command down' }); // to the top
  delay(0.5);
  if (wantFocus === 'yes') {
    // Down to the first body paragraph ("Most of the work…" in Field Notes), paced so no move
    // is dropped; otherwise everything visible is dimmed.
    for (let i = 0; i < 6; i++) { front('sending keys'); se.keyCode(125); delay(0.2); }
    delay(0.5);
    viewItem('Focus Mode');
  }
}
EOF
# capture <name> <document> <outline yes|no> <focus yes|no> <launch arguments…>
capture() {
    local name="$1" doc="$2" outline="$3" focus="$4"
    # ONLY="focus dark" recaptures just those; the others are composed from their last capture.
    if [ -n "${ONLY:-}" ] && [[ " $ONLY " != *" $name "* ]]; then return 0; fi
    shift 4
    # Opened through Launch Services so the sandboxed app may read the file; the arguments
    # override the app's defaults for this launch only. -ApplePersistenceIgnoreState stops it
    # restoring windows from an earlier run (killing it leaves them saved), so window 1 is the
    # document.
    open -n -a "$APP" "$doc" --args -ApplePersistenceIgnoreState YES -NSQuitAlwaysKeepsWindows NO -suppressDefaultAppPrompt YES "$@" --demo-unauth
    sleep 7
    local pid id
    pid="$(pgrep -n -f "$APP/Contents/MacOS/Swash")"
    osascript -l JavaScript "$DRIVE" "$pid" "$outline" "$focus" >/dev/null
    sleep 3
    id="$(swift "$ROOT/scripts/get_window_id.swift" "$pid")"
    screencapture -o -l "$id" "$RAW/$name.png"
    # Focus Mode is saved as the person's choice: turn it back off before quitting.
    if [ "$focus" = yes ]; then
        osascript -e "tell application \"System Events\" to click menu item \"Focus Mode\" of menu \"View\" of menu bar 1 of (first process whose unix id is $pid)" >/dev/null
        sleep 1
    fi
    kill "$pid"
    while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
    echo "Captured $RAW/$name.png"
}

# The headlines carry the ribbon curl from the marketing site's headline (Flair's swash-text
# shader), drawn by scripts/app_store_headline/index.html in a WKWebView. Module scripts need
# HTTP, so the repository root is served on localhost while the headlines render. RIBBON is how
# far through one swash the frame is taken (0.6: the whole curl drawn, before it frosts away).
RIBBON="${RIBBON:-0.6}"
PORT=8765
[ -d "$ROOT/site/node_modules/@pixerate/flair" ] || (cd "$ROOT/site" && npm ci >/dev/null)
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$ROOT" >/dev/null 2>&1 &
SERVER=$!
trap 'kill $SERVER 2>/dev/null || true' EXIT
sleep 1

# compose <n> <name> <headline> <subhead>
compose() {
    swift "$ROOT/scripts/render_app_store_headline.swift" "http://127.0.0.1:$PORT/scripts/app_store_headline/index.html" \
        "$RAW/$2-headline.png" "$3" "$RIBBON" >/dev/null
    swift "$ROOT/scripts/compose_app_store_screenshot.swift" "$RAW/$2.png" "$OUT/$1-$2.png" "$3" "$4" "$RAW/$2-headline.png"
}

# The sample documents, and the one caption that differs: US English says "math", prices in
# dollars, and so on (the copies keep the same file names, so the window titles match).
if [ "$LOCALE" = en-US ]; then
    FIELD_NOTES="$ROOT/scripts/app_store_samples/en-US/Field Notes.md"
    LAUNCH_PLAN="$ROOT/scripts/app_store_samples/en-US/Launch Plan.md"
    TRIP_PLANNING="$ROOT/scripts/app_store_samples/en-US/Trip Planning.md"
    RICH_HEADLINE="Diagrams, math and tables"
else
    FIELD_NOTES="$ROOT/site/sample/Field Notes.md"
    LAUNCH_PLAN="$ROOT/site/sample/Launch Plan.md"
    TRIP_PLANNING="$ROOT/docs/images/Trip Planning.md"
    RICH_HEADLINE="Diagrams, maths and tables"
fi

capture editor "$FIELD_NOTES" yes no -appearance light
capture rich "$LAUNCH_PLAN" no no -appearance light
# Focus dimming only shows while a document is being written; documents open for reading.
capture focus "$FIELD_NOTES" no yes -appearance dark -startInWriting YES
capture dark "$TRIP_PLANNING" yes no -appearance dark
rm -f "$DRIVE"

# The subscriptions' App Review screenshot, only with ONLY=subscription: Settings › Account
# showing the Swash Pro plans and prices. It comes from a Release-AppStore build with DEBUG
# added, so it has the App Store build's Settings (no Updates tab) and its demo store
# (--demo-unauth: signed out, the real product names and US prices, no keychain). Written as
# JPEG, which has no alpha channel, to build/app-store-screenshots/<locale>/subscription-review.jpg.
if [[ " ${ONLY:-} " == *" subscription "* ]]; then
    DEMO="$ROOT/build/DerivedData-appstore-demo/Build/Products/Release-AppStore/Swash.app"
    if [ ! -d "$DEMO" ]; then
        echo "Building Swash (App Store), Release-AppStore with demo mode, signed ad hoc..."
        xcodebuild -scheme "Swash (App Store)" -configuration Release-AppStore \
            -destination 'generic/platform=macOS' -derivedDataPath "$ROOT/build/DerivedData-appstore-demo" \
            CODE_SIGN_IDENTITY="-" 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=APP_STORE DEBUG' build >/dev/null
        git -C "$ROOT" diff --quiet -- Swash/Info.plist || echo "Note: the build changed Swash/Info.plist (CFBundleVersion); restore it with git checkout if that's all it changed."
    fi
    # With a document open, Settings opens in front of it and active.
    open -n -a "$DEMO" "$FIELD_NOTES" --args -ApplePersistenceIgnoreState YES -NSQuitAlwaysKeepsWindows NO \
        -suppressDefaultAppPrompt YES -appearance light -settingsSelectedTab account --demo-unauth
    sleep 7
    pid="$(pgrep -n -f "$DEMO/Contents/MacOS/Swash")"
    osascript -l JavaScript - "$pid" >/dev/null <<'EOF'
function run([pid]) {
  const p = Application('System Events').processes.whose({ unixId: Number(pid) })[0];
  p.frontmost = true;
  for (let i = 0; i < 20 && !p.frontmost(); i++) delay(0.25);
  if (!p.frontmost()) throw new Error("Swash isn't in front; not opening Settings.");
  p.menuBars[0].menuBarItems[1].menus[0].menuItems.byName('Settings…').click();
}
EOF
    sleep 3
    id="$(swift "$ROOT/scripts/get_window_id.swift" "$pid")"
    screencapture -o -l "$id" "$RAW/subscription.png"
    kill "$pid"
    while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
    # App Review wants a store screenshot size (it rejects the bare window: IMAGE_BAD_DIMENSION_SM_LESS_MIN,
    # IMAGE_BAD_ASPECT_RATIO), so the window goes in the middle of a light 2880×1800 canvas.
    sips --resampleHeight 1700 "$RAW/subscription.png" --out "$RAW/subscription-scaled.png" >/dev/null
    sips --padToHeightWidth 1800 2880 --padColor F2F2F7 "$RAW/subscription-scaled.png" --out "$RAW/subscription-padded.png" >/dev/null
    sips -s format jpeg -s formatOptions 90 "$RAW/subscription-padded.png" --out "$OUT/subscription-review.jpg" >/dev/null
    echo "Wrote $OUT/subscription-review.jpg"
fi

compose 1 editor "Tidies up as you type" "Spelling, grammar, punctuation and formatting, fixed as you write."
compose 2 rich "$RICH_HEADLINE" "Mermaid and LaTeX render in place, even offline."
compose 3 focus "Nothing on screen but the sentence" "Focus Mode dims everything but what you're writing."
compose 4 dark "Plain Markdown, the way it looks" "Formatted as you type, with plain .md files underneath."
echo "Done: $OUT"
