---
"swash": patch
---

Fix Writing Partner (Ghostwrite and Copyedit) on macOS and iOS and fix iPad document data loss on rename, app switching, and relaunch (#500, #502, #504, #505):

- Omit `feedback` from v1 `POST /api/agent/text-lead` requests (feedback is posted to `/api/agent/text-feedback`) so the server does not route them to v2 and return HTTP 400 after the first suggestion.
- Give Ghostwrite an 8 s timeout, trigger pauses on rough notes without terminal punctuation, flush finished paragraphs when moving to an empty line (`\n\n`), reset pause revisions on mode or `ghostwriteStyle` changes, preserve inline code/math/links during whole-paragraph `.tone` rewrites, keep `.tone` strictly in Ghostwrite on the `.ghostwrite` layer, and avoid clobbering in-flight inline edits with structural auto-accepts.
- Run Pixerate and on-device Apple Intelligence concurrently in `leadWithFallback` and merge on-device Copyedit fixes into Pixerate responses (including `unchanged`) so Swash Pro subscribers never receive less Copyediting than free users.
- Configure `PixerateAccess.shared.isFeatureEnabled` on iOS and post `WritingBandleaderFactory.availabilityDidChange` when entitlements change on macOS and iOS.
- Probe candidate nouns and two-word proper-name pairs in isolation in `ProperCapitals.defaultNameTagger` so ordinary lowercase words (`character`, `correct`) are not underlined (#504).
- Flush dirty `UIDocument`s via `autosave()` before renaming off the main thread (`DocumentOpener.renameOpenDocument`), replace stale `fileURL` references in `IOSContentView` with `currentFileURL`, show only `SaveFailureBanner` on save errors (#505), save on `SwashSceneDelegate` deactivation/background/disconnect, clear `LastDocumentReopener.consideredScenes` on disconnect, and wait until the browser window is ready (with security-scoped access) before reopening (#500).
- Keep feedback on suggestions Apple Intelligence made on the device, use the paragraph's own voice settings when Pixerate answers `unchanged`, drop a Ghostwrite rewrite that is empty or arrives after more was typed, and return rewrites without waiting for the on-device model.
- Check names in long paragraphs without pausing typing, and remember each iPad window's document when another window closes or disconnects.
