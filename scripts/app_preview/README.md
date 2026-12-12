# App Store app previews

One Mac app preview for the App Store listing, made from real recordings of Swash with Pixerate's
shared tools:

- **circus** (`@pixerate/circus`) records the app (`recordMacApp`), holds the App Store's delivery
  spec (the `mac-app-store-preview` destination preset, with its source) and uploads the preview
  (`uploadAppPreview`).
- **flair** (`@pixerate/flair`) renders the storyboard with `flair demo render`, which compiles it
  into a scene (`demoVideoScene`) with the Swash theme and draws it in headless Chromium.
- **media-core** (`@pixerate/media-core`) encodes the result to the spec, checks it
  (`transcodeToSpec`) and writes the poster frame (`extractFrame`).

What stays in Swash is what's particular to it:

| File | What it is |
|---|---|
| `scenarios/<name>.json` | What to record, as a circus `DemoScenario`: the document (`launch.document`), launch arguments for the mode, appearance and text size, the window, where to click, and the typing and key presses with their marks. `partner` is Swash's own: the scripted writing partner's answers, passed as `-demoPartnerScript` (`Swash/DemoScriptedBandleader.swift`, Debug builds only), so Ghostwrite and Copyedit record with no account or network. |
| `scenarios/<name>.md` | The documents typed into, exactly as they start. Keep the blank line at the end: an extra one is tidied away by the writing partner mid-recording and the text jumps up a line. The Markdown recording opens `scripts/app_store_samples/en-US/Launch Plan.md`. |
| `previews/swash.json` | The storyboard, a flair `DemoVideo`: the stage, the theme, each recording's framings (regions of the 1280×800-point window for the camera), the timeline and the `poster`. |
| `swash-theme.json` | The Swash theme: flair's `apple` theme with the brand's colours (`docs/BRAND.md`), its fonts, the window's size on the stage, and the brand effects with their colours. |
| `make.mjs` | Runs it all. |

## Apple's rules these follow

- 1920×1080, 15–30 seconds, at most 30 fps, H.264 with an AAC stereo track (silent here): circus's
  `mac-app-store-preview` preset, checked by `transcodeToSpec`. The preset names Apple's
  [app preview specifications](https://developer.apple.com/help/app-store-connect/reference/app-preview-specifications)
  and the day it was checked: check the page again before uploading.
- Up to three previews per language. They autoplay muted, so every point is made in on-screen text.
- Footage is captured from the app itself. Captions, titles and transitions go around it; nothing
  shows a feature the app doesn't have, and there are no prices or dated references.
- Features that need a subscription say so: the end card says "Some features need a subscription."
- The poster frame is the storyboard's `poster` (the first frame, the title card). App Store Connect
  replaces a poster sent with the upload, so `uploadAppPreview` sets it once the file is processed
  and reads it back, for each localization. Changing it on an approved preview needs a new app
  version.

## The preview (`previews/swash.json`, 28.7 s)

Three chapters that build on each other, recorded in Light Mode to match the screenshots. It
plays the `markdown`, `copyedit` and `ghostwrite` recordings.

| Time | Shot | On screen |
|---|---|---|
| 0–3 | Opening | "Swash" ignites (`neon-splash-burst`, the brand's one-off reveal), and the burst plays out before the first cut |
| 3–11 | Markdown | The Launch Plan sample. Camera glides onto the Mermaid diagram, the table and the LaTeX, holding about a second on each. Caption: "Your Markdown, rendered: diagrams, tables and maths." |
| 11–18 | Copyedit | A sentence typed fast with slips ("Teh", "friday", "its", "their", "Lets", "recieve"), each fixed a few words later. It opens framed on the line, follows it, then pulls back and holds on the corrected sentence. Caption: "Type fast. Copyedit crosses the t’s and dots the i’s." |
| 18–25 | Ghostwrite | Rough notes typed fast; on the pause the partner's cursor rewrites them, and the finished paragraph holds for about 3 s. Opens framed on the paragraph, then a slow Ken Burns. Caption: "Jot notes. Ghostwrite writes them up." |
| 25–29 | End card | App icon, **Just write.** with the ribbon curl (`swash-text`) · "Some features need a subscription." |

The theme draws `comet-wand-sweep` over every cut (entering off-screen left, mid-frame on the cut,
leaving off-screen right) and `neon-square-drift` behind everything, both in the brand's violet,
indigo and magenta. flair's rules keep it tidy: each card's effect comes to rest before the cut
out of it, a camera move waits for the one before it and for the cut into its shot, and
`demoVideoScene` warns when a move would still run under the cut out or when the poster isn't a
still.

## Making it

```bash
node scripts/app_preview/make.mjs                          # → build/app-preview/swash-preview.mp4
node scripts/app_preview/make.mjs --stills 2,8,14,20,27    # PNGs and a contact sheet, in build/app-preview/swash/stills
node scripts/app_preview/make.mjs --record                 # record every scenario again first
```

The first run installs circus, flair, media-core and playwright-core into
`build/app-preview/tools` (not the repository's packages), and Playwright's Chromium if flair finds
no Chrome. It needs `ffmpeg` and `ffprobe` on the `PATH`.

1. **Record.** Each recording the storyboard plays that has no `build/app-preview/<name>/footage.mov`
   is recorded with `recordMacApp` (`--record` records them all). It launches a Debug build of
   Swash (`--app <Swash.app>`, or one it builds into `build/DerivedData-app-preview`) with a copy
   of the scenario's document and arguments that change nothing of yours: this launch only, the
   writing partner's introductions already seen, the default toolbar, no update check. The
   terminal running it needs Screen Recording and Accessibility permission. It takes over the
   keyboard and mouse for about 30 s a recording: don't touch them until it says it's done.
2. **Render.** The storyboard is written out as the plan flair takes,
   `build/app-preview/swash/plan.json`: the theme merged onto `apple`, and each recording's
   footage, marks and window size. `flair demo render` compiles it, prints its shots, warnings and
   poster (errors stop it), and renders a master at 30 fps. To try a change to the plan by hand:
   `node build/app-preview/tools/node_modules/@pixerate/flair/dist/cli.js demo render build/app-preview/swash/plan.json --check`.
3. **Finalize.** `transcodeToSpec` encodes it to the `mac-app-store-preview` preset (limited-range
   yuv420p, H.264 High, a silent stereo AAC track), checks it and exits 1 if it misses. The poster
   is written as `swash-preview-poster.png`, and its timecode to `swash-preview.json`.
4. **Upload**, only when asked:

   ```bash
   APP_STORE_CONNECT_KEY_ID=… APP_STORE_CONNECT_ISSUER_ID=… APP_STORE_CONNECT_API_KEY_PATH=AuthKey.p8 \
     node scripts/app_preview/make.mjs --upload --version <appStoreVersions id>
   ```

   `uploadAppPreview` uploads `swash-preview.mp4` to the version's en-GB (primary) and en-US
   localizations (`--locales` for others), waits for Apple to process it, sets the poster and reads
   it back. A set that already has a preview of the same name fails unless you pass `--replace`.
   `APP_STORE_CONNECT_API_KEY` (the `.p8` in Base64, as in `docs/RELEASING.md`) works in place of
   the path.

Chromium has no Apple fonts, so the theme names macOS's own New York and SF Pro files
(`/System/Library/Fonts/NewYork.ttf`, `SFNS.ttf`) in `fonts.files`, and flair embeds them in the
words it draws. The repository holds no font files; render on a Mac (GOTCHAS #204).

## Changing it

Edit `previews/swash.json`. A footage shot's `source` names the recording it plays. Marks such as
`"p1-typed+0.4"` are seconds into that recording, from the scenario's `mark` actions; `open` and
camera `frame`s name the recording's framings. Clip `rate` speeds up typing. Keep it near 2: System
Events types about 12 characters a second one key at a time, so above that circus types a word per
keystroke call (about 22 a second), and a much faster playback catches the partner's fix
animations mid-change.

To change what's recorded, edit the scenario and run `make.mjs --record`. Typing speed is
randomised a little, so marks after typing move between recordings: check the stills again.
