---
name: app-store-screenshots
description: >-
  Make the Mac App Store screenshots for Swash's listing: capture the app editing the sample
  documents, then compose each window onto the brand background with a headline carrying the
  marketing site's Flair ribbon curl, at 2880×1800 with no alpha. Use when the listing's
  screenshots need making or changing, when a caption or headline changes, or when the app's look
  changes enough that the shots are out of date.
---

# Mac App Store screenshots

One command makes all of them:

```bash
scripts/generate_app_store_screenshots.sh
```

It writes `build/app-store-screenshots/<n>-<name>.png` (the composed shots to upload) and
`build/app-store-screenshots/raw/` (the bare window captures and the rendered headlines).
`build/` is ignored, so the shots are never committed: make them again when you need them.

`ONLY="focus dark" scripts/generate_app_store_screenshots.sh` recaptures just those shots and
composes the rest from their last capture. `RIBBON=0.5` changes how far through its swash the
ribbon is drawn (default 0.6, the whole curl before it frosts away).

## What it's made of

| Piece | Does |
| --- | --- |
| `scripts/generate_app_store_screenshots.sh` | Builds the app if needed, captures each shot, renders the headlines, composes. The shot list and captions are at the bottom. |
| `scripts/render_app_store_headline.swift` | Loads `scripts/app_store_headline/index.html` in an offscreen `WKWebView` and saves one frame of the headline as a transparent PNG at twice size. |
| `scripts/app_store_headline/index.html` | Draws the words with Flair's `swash-text` shader (`ShaderFrames`, `uAnimate: false`, `uProgress`), in the site's headline font (New York bold, tight) and its dark-theme ribbon colours, as in `site/src/components/SwashHeadline.svelte`. It imports Flair from `site/node_modules`, so the site's dependencies have to be installed (the script runs `npm ci` in `site/` if they aren't). |
| `scripts/compose_app_store_screenshot.swift` | The brand background (obsidian page to surface gradient, pink, fuchsia, violet and indigo glows, rounded pixel-square speckles; see `docs/BRAND.md`), the headline picture, the subhead and the window with a shadow. Flattens to RGB, since App Store Connect refuses screenshots with an alpha channel. |

## Which build, and why

The script captures a **Debug** build of the `Swash (App Store)` scheme, signed ad hoc, in
`build/DerivedData-appstore-shots`, and launches it with `--demo-unauth`:

- An ad hoc build can't read the signed app's saved sign-in, so without `--demo-unauth` it stops
  at a keychain prompt ("Swash wants to use your confidential information…") before any window
  opens. Never answer that prompt for the script; quit the copy instead. `--demo-unauth` only
  works in Debug builds (`PixerateAccess.make`).
- `--demo-unauth` must come **after** the other launch arguments. Put first, it makes the app treat
  the arguments after it as files to open ("“NO” can't be opened").
- Documents open for reading, and Focus dimming only shows while writing, so the Focus shot passes
  `-startInWriting YES` (Debug only too).
- Nothing Debug-only shows in the document window, and Sparkle (left out of App Store builds) has
  no UI there either.

## Driving the window

The AppleScript driver in the script talks only to the copy of Swash it launched, found by
process id:

- It waits until that copy is frontmost and stops with an error otherwise, so keys can't land in
  another app.
- Show Outline and Focus Mode are toggled with that copy's **View** menu items, not shortcuts.
  The outline is per window (`SceneStorage`), so a launch argument can't set it.
- Focus Mode is a saved preference (`focusMode`) shared with your own copy of Swash (same bundle
  ID). The script clicks it again before quitting. A menu click toggles, so if Focus Mode is
  already on in your own Swash, the Focus shot comes out undimmed: turn it off first.
- The terminal running the script needs **Screen Recording** and **Accessibility** permission.
  The script takes over the screen for about a minute, so don't type while it runs.

## Checking and uploading

1. Look at every composed shot. The headline ribbon should be whole, the outline should show in
   shots 1 and 4, everything but the paragraph with the caret should be dimmed in shot 3, and no
   alert or sheet should be in any window.
2. Check the size and that there's no alpha:
   `sips -g pixelWidth -g pixelHeight -g hasAlpha build/app-store-screenshots/*.png`
   (2880 × 1800, `hasAlpha: no`).
3. Upload in App Store Connect (the version's Mac screenshots, up to ten, in order), or through the
   API's `appScreenshotSets` (`APP_DESKTOP`) on the version's localisation. Ask the person before
   uploading: it changes the live listing draft.

## Changing the shots

- Captions: the `compose` lines at the bottom of the script. Keep headlines short (about 35
  characters fits at 120 pt) and in the listing's voice (`docs/APP_STORE_LISTING.md`). Don't say
  "AI".
- Documents: `site/sample/` and `docs/images/`. A shot is
  `capture <name> <document> <outline yes|no> <focus yes|no> <launch arguments…>` followed by a
  `compose <n> <name> <headline> <subhead>` line.
- Window size: 1280 × 800 points in the driver. Larger makes the text too small to read in the
  store.
