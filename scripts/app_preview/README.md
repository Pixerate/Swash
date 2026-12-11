# App Store app previews

One Mac app preview for the App Store listing (`previews/swash.json`), made from real recordings of
Swash with Flair's brand effects and camera moves around them. It cuts between three recordings,
each defined by its own JSON file in `previews/` (`ghostwrite`, `copyedit`, `markdown`): what to
record (the document, the writing partner mode, a scripted partner, the typing and key presses), and
the framings the camera can use. Those files also hold a standalone cut of their own recording, but
three previews came out too alike, so the listing uses the single one.

## Apple's rules these follow

- 1920×1080, 15–30 seconds, at most 30 fps, H.264 with an AAC stereo track (silent here).
- Up to three previews per language. They autoplay muted, so every point is made in on-screen text.
- Footage is captured from the app itself. Captions, titles and transitions go around it; nothing
  shows a feature the app doesn't have, and there are no prices or dated references.
- Features that need a subscription say so: the end card says "Some features need a subscription."
- The poster frame is chosen in App Store Connect (default 5 seconds in, which here is mid-chapter).
  Set it to the preview's `poster` (the first frame, the title card): `PATCH /v1/appPreviews/{id}`
  with `previewFrameTimeCode` once `assetDeliveryState` is `COMPLETE`, for each localization (a
  timecode sent with the upload is replaced), then read it back. Changing it on an approved preview
  needs a new app version.

Check Apple's current [app preview specifications](https://developer.apple.com/help/app-store-connect/reference/app-preview-specifications)
before uploading.

## The preview (`previews/swash.json`, 28.8 s)

Three chapters that build on each other, recorded in Light Mode to match the screenshots.

| Time | Shot | On screen |
|---|---|---|
| 0–3 | Opening | "Swash" ignites (Flair `neon-splash-burst`, the brand's one-off reveal), and the burst plays out before the first cut |
| 3–11 | Markdown | The Launch Plan sample. Camera glides onto the Mermaid diagram, the table and the LaTeX, holding about a second on each. Caption: "Your Markdown, rendered: diagrams, tables and maths." |
| 11–18 | Copyedit | A sentence typed fast with slips ("Teh", "friday", "its", "their", "Lets", "recieve"), each fixed a few words later. It opens framed on the line, follows it, then pulls back and holds on the corrected sentence. Caption: "Type fast. Copyedit crosses the t’s and dots the i’s." |
| 18–25 | Ghostwrite | Rough notes typed fast; on the pause the partner's cursor rewrites them, and the finished paragraph holds for about 3 s. Opens framed on the paragraph, then a slow Ken Burns. Caption: "Jot notes. Ghostwrite writes them up." |
| 25–29 | End card | App icon, **Just write.** with the ribbon curl (`swash-text`) · "Some features need a subscription." |

A footage shot's `open` names the framing it starts on, under the sweep into it, so a cut from one
close-up to the next keeps its scale. Captions fade as one layer (pill and text together).

Every cut has Flair's `comet-wand-sweep` across it, the head entering off-screen left, mid-frame
on the cut and leaving off-screen right; each shot's own effect finishes before the sweep out of
it, and a camera move never starts before the one ahead of it ends or the sweep into its shot has
passed (`render.sh` warns when a move would still be running under the sweep out). Effects are
driven frame by frame with `update()`, which keeps their set-up values: Flair's `setValues` replaces
them all, so `uAnimate` would go back to `true` and the effect would run on its own clock
(Pixerate/flair#289 adds `updateValues` for this). `neon-square-drift` floats behind
everything, recoloured to the brand's violet, indigo and magenta (docs/BRAND.md swaps the effects'
cyan and ice blue for these).

## Making them

```bash
scripts/app_preview/record.sh ghostwrite   # each takes over the screen for about 30 s
scripts/app_preview/record.sh copyedit
scripts/app_preview/record.sh markdown
scripts/app_preview/render.sh swash        # → build/app-preview/swash-preview.mp4
```

`record.sh` launches a Debug build of Swash with launch arguments that set the preview's mode and
text size, skip the first-run introductions and use the default toolbar, so nothing of yours
changes. It also passes `-demoPartnerScript`: in Debug builds, `Swash/DemoScriptedBandleader.swift`
answers the partner's pauses from the preview's `partner` steps, so Ghostwrite and Copyedit can be
recorded with no account or network. It drives the window with `drive.js` (System Events) and
records it with `screencapture -v`. The terminal running it needs Screen Recording and
Accessibility permission. Don't touch the keyboard or mouse until it says it's done.

`render.sh` installs Flair 0.157 and media-core into `build/app-preview`, splits the footage into
frames, and renders `compose.html` in an offscreen WKWebView (`render.swift`), one frame at a time
into ffmpeg. Then `finalize.mjs` encodes the result to the Mac App Store spec with media-core 2.1
(`transcodeToSpec`: limited-range yuv420p, H.264 High, a silent stereo AAC track), checks it
against the rules above, and writes the poster frame (the preview's `poster`, in seconds) as
`<name>-preview-poster.png` with the timecode to set in App Store Connect.
`render.sh <name> --stills 2,8,20` writes single frames to look at instead.

To change the preview, edit `previews/swash.json`. A footage shot's `source` names the recording it
plays, and its marks and `frames` come from that recording's JSON. Marks such as `"p1-typed+0.4"` are seconds into the recording,
from the `mark` actions. `frames` are regions of the 1280×800-point window for the camera to frame.
Clip `rate` speeds up typing. Keep it near 2: System Events types about 12 characters a second
one key at a time, so above that `drive.js` types a word per keystroke call (about 22 a second), and
a much faster playback catches the partner's fix animations mid-change. `record.sh` writes the
preview's `doc` exactly as given; an extra blank line at the end is one the writing partner tidies
away during the recording, and the text jumps up a line.
