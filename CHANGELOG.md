# swash

## 1.83.7

### Patch Changes

- 536671f: On iPad and iPhone, New Document in an open document now saves the new note in the same folder as the open one, and the note appears in Recents. Before, it always went to On My iPad › Swash without appearing in Recents, so it could look as if it hadn't been saved.

## 1.83.6

### Patch Changes

- bfb470d: Replace the generic sparkles SF Symbol on the macOS Pixie toolbar toggle with a monochrome custom Pixie SF Symbol (`pixie.symbolset`).

## 1.83.5

### Patch Changes

- 9f2da9d: Releases: packaging the Mac disk image tries again, up to three times, when macOS reports "Resource busy", and logs what was holding the volume. Any other packaging error still stops the release at once.

## 1.83.4

### Patch Changes

- ffd6223: Mac: text you select, or a caret you move, right after a new document opens now stays put. On a busy Mac the document could take keyboard focus late and jump the caret to the end, closing the formatting menu and dropping the click on it.

## 1.83.3

### Patch Changes

- 92d0c70: Fix Writing Partner (Ghostwrite and Copyedit) on macOS and iOS and fix iPad document data loss on rename, app switching, and relaunch (#500, #502, #504, #505):
  
  - Omit `feedback` from v1 `POST /api/agent/text-lead` requests (feedback is posted to `/api/agent/text-feedback`) so the server does not route them to v2 and return HTTP 400 after the first suggestion.
  - Give Ghostwrite an 8 s timeout, trigger pauses on rough notes without terminal punctuation, flush finished paragraphs when moving to an empty line (`\n\n`), reset pause revisions on mode or `ghostwriteStyle` changes, preserve inline code/math/links during whole-paragraph `.tone` rewrites, keep `.tone` strictly in Ghostwrite on the `.ghostwrite` layer, and avoid clobbering in-flight inline edits with structural auto-accepts.
  - Run Pixerate and on-device Apple Intelligence concurrently in `leadWithFallback` and merge on-device Copyedit fixes into Pixerate responses (including `unchanged`) so Swash Pro subscribers never receive less Copyediting than free users.
  - Configure `PixerateAccess.shared.isFeatureEnabled` on iOS and post `WritingBandleaderFactory.availabilityDidChange` when entitlements change on macOS and iOS.
  - Probe candidate nouns and two-word proper-name pairs in isolation in `ProperCapitals.defaultNameTagger` so ordinary lowercase words (`character`, `correct`) are not underlined (#504).
  - Flush dirty `UIDocument`s via `autosave()` before renaming off the main thread (`DocumentOpener.renameOpenDocument`), replace stale `fileURL` references in `IOSContentView` with `currentFileURL`, show only `SaveFailureBanner` on save errors (#505), save on `SwashSceneDelegate` deactivation/background/disconnect, clear `LastDocumentReopener.consideredScenes` on disconnect, and wait until the browser window is ready (with security-scoped access) before reopening (#500).
  - Keep feedback on suggestions Apple Intelligence made on the device, use the paragraph's own voice settings when Pixerate answers `unchanged`, drop a Ghostwrite rewrite that is empty or arrives after more was typed, and return rewrites without waiting for the on-device model.
  - Check names in long paragraphs without pausing typing, and remember each iPad window's document when another window closes or disconnects.

## 1.83.2

### Patch Changes

- 19fc7b1: Fix the release build: a failed sticker pack download no longer stops the Mac App Store build.

## 1.83.1

### Patch Changes

- 58f908c: Build from public packages again: the Markdown engine and agent tools come from Pixerate/editor-swift, the public copy of the now private Pixerate/editor, and Flair 0.188.0 no longer depends on the editor.
- 90bf49c: Fix the release build: size the Mac disk image explicitly, and fetch the sticker pack from its renamed repository.

## 1.83.0

### Minor Changes

- a4c05c5: Add an optional **Ghostwrite Style** selector (`General`, `Business`, `Technical`, `Narrative`, `Persuasive`) in Writing Partner settings on macOS and iOS, and send the selected style to `POST /api/agent/text-lead` when Ghostwrite is active. Defaults to `General` and never affects Copyedit or off modes.

## 1.82.1

### Patch Changes

- 655dda6: Mac: File › Open Recent lists recent documents straight after launch. Swash looks again shortly after launching and whenever the menu bar is opened, because AppKit may not have loaded its list yet when Swash first asks.
  
  Mac: File › Open… (and Open… in the menu bar extra) opens its panel directly instead of sending an action up the responder chain, and brings an Open panel that's already on screen, including the one shown at launch, to the front instead of stacking a second one.
  
  Mac: the heading outline in document windows no longer opens by itself, for example after the window is resized or the display wakes. Only the toolbar button and View › Show Outline turn it on. Folder windows now remember whether their sidebar was shown.

## 1.82.0

### Minor Changes

- a3424fa: On iPhone and iPad, the formats on the keyboard bar now stay put. A format you use is added at the end of the bar the first time and keeps its place after that, instead of jumping to the front each time and pushing older ones off. The bar holds up to ten (it scrolls on an iPhone); when it's full, the least-used item makes way. Long-press an item and choose Remove from Bar to take it off, and Settings › Writing › Reset Keyboard Bar puts the defaults back. The bar you had is kept, in the order it was last shown.
  
  With the writing partner on, the keyboard's QuickType suggestions now show in the shortcuts bar again. The partner still turns off inline predictions, which write at the caret.
  
  The Insert panel has a Divider, which inserts a horizontal rule (`---`) with a blank line above it, so it never turns the line above into a heading, and puts the caret on the line below.

### Patch Changes

- a1ff058: CI: retry the Metal toolchain download up to 4 times when Apple's asset catalog refuses it, so a transient error no longer fails the app builds.
- 8ec979f: iPad and iPhone: Undo works again after typing near a table or image (restyling no longer wipes the undo history) and a Backspace that removes list formatting is its own undo step. Undoing a writing-partner spelling fix now leaves the word marked, with Learn Spelling, instead of quietly treating it as a word; and the edit menu offers Add to Dictionary for a misspelt word.
- 9a62d90: Tables in the Mac editor now fit the window: when a table is wider than the text, its widest columns narrow and their cells wrap onto more lines instead of the table scrolling sideways. Cells grow as you type into them, and tables re-fit when the window is resized. A table scrolls sideways only when even narrow columns can't fit.
- 6e84330: Swash's calls to pixerate.com now send `X-Pixerate-Client: swash` (PixerateAccount 0.6.0), so the stats app counts its model calls under Swash rather than Pixerate.

## 1.81.0

### Minor Changes

- 6542861: On iPhone and iPad, images, Mermaid diagrams and display formulas open full screen to zoom and pan. While reading, tap one. While writing, tap an image; a diagram's tap still opens its source, so double-tap it or choose View Full Screen from the edit menu. Pinch or double-tap to zoom, drag to pan, and swipe down, tap Done or press Escape to close. Images are shown at full resolution, and diagrams and formulas are drawn again larger so they stay sharp when zoomed. The viewer follows light and dark mode, reads the image's alt text to VoiceOver, fades instead of sliding with Reduce Motion, and refits when the screen changes size, such as folding or unfolding an iPhone Duo.

## 1.80.0

### Minor Changes

- d18fdfa: On iPhone and iPad, Swash reopens the document you had open when you launch it again. Each iPad window reopens its own document. Closing a document back to the browser means the next launch starts at the browser, and a document that was deleted or can no longer be found is skipped without a message. A link, a shared note or a file opened from another app still opens instead.

## 1.79.5

### Patch Changes

- d67c7b2: CI installs Xcode's Metal toolchain when the runner's Xcode (now 27.3 RC on the `xcode-27` image) comes without it. Without it, the PR, App Store and release builds failed at Flair's shaders with "cannot execute tool 'metal'".

## 1.79.4

### Patch Changes

- 1db49df: CI now runs the editor audit (`Tests/EditorAudit/run_audit.sh all`) on every pull request: rendering, typing and editing commands, the bubble menu, the folder window and the keystroke latency budgets. Its reports are uploaded when it fails.
  
  The interaction runner now keeps macOS's own autocorrect and capitals off for its run, so its writing partner checks don't depend on the Mac's settings (a CI runner has them on). The iOS test that waits for a new Mermaid block's rendering allows 30 seconds instead of 10.
  
  It also animates the writing partner's fixes whatever the Mac's Reduce Motion setting, since its cursor and paste checks time the animation (GOTCHAS #214).
  
  The bubble menu runner now takes each case's window down before the next, so a hidden window's menu can't take the next case's button presses.
  
  On CI the perf checks allow 1.5× their time budgets (`AUDIT_PERF_SCALE`), as the shared runner is slower than a developer Mac; the 300-line code block check gets 50 ms more there (200 ms).
  
  The interaction runner's context-spelling check waits for earlier editors' writing partners to settle before it starts.
- af0cbae: The writing partner now tidies a paragraph you've left the same way whether its fixes play word by word or land at once (Reduce Motion). Typing `dont ` and two Enters to start a list removed the trailing space after "Don't" with Reduce Motion on, but without it left the space until the caret left the list too. A short line is no longer made a heading over a list or paragraph you're still starting below it, which typing at normal speed never did either. The editor audit's Swash Markdown paste check now runs with and without Reduce Motion (GOTCHAS #215).

## 1.79.3

### Patch Changes

- 9614776: Takes PixerateMarkdown 0.143.1. An empty task item saved without a space after its box (`- [ ]`) no longer has the line break inside its marker, and the writing partner waits for the word after a participle before turning "its" into "it's".
- 5f2c113: Writing partner: `its` → `it's` before a past participle (`How its found.`, `its been`, `its done by hand`) and before a closing quote or bracket is now decided by the shared PixerateMarkdown engine, which gained these rules upstream. Swash's own copies are removed; behaviour is unchanged.

## 1.79.2

### Patch Changes

- 3c1d2ea: Writing partner: after an edit in the middle of a sentence, the pause request to Pixerate now says which sentence was edited, so the server can read it with the most care. Until now only the on-device model got this.

## 1.79.1

### Patch Changes

- b7298f6: The editor audit (`Tests/EditorAudit/run_audit.sh`) runs to the end again. Its `hard-break-spaces` render check now expects a trailing-space hard break to keep its spaces, as the editor has done since spaces typed at the end of a line stopped vanishing. The folder window check no longer crashes by adding a second Find button to a toolbar that shows Find by default. The perf runner's keystroke timing no longer includes the writing partner's first-run introduction, which opens as a sheet on the first keystroke, so it measures typing again (about 17 ms against the 50 ms budget).

## 1.79.0

### Minor Changes

- 5329459: The app icon is now a layered Icon Composer icon (`Swash/AppIcon.icon`), built from `brand/swash-avatar-layered.psd`. On macOS 26 and later and iOS 26 and later it gets the system's edge highlight and shadow, follows the Default, Dark, Clear and Tinted icon styles, and shows the S about a third larger, so it no longer looks smaller than other apps in the Dock. Older macOS versions get flat images Xcode renders from the same icon.

### Patch Changes

- 2e015c7: Writing partner: an edit in the middle of a sentence is now checked again on a pause, words the caret leaves and the whole paragraph on idle are checked for typos (with Suggestions on, the system's underlines are hidden, so these were missed), undoing a spelling fix no longer hides that word from checking, `its` before a past participle (`How its found`, `its been`) becomes `it's`, and stray characters after a full stop (`itself./`) are offered for removal.
- a2662dc: The command-line test scripts now work from a checkout whose path contains a space. The PixerateMarkdown, PixerateCore, PixerateAccount, FlairEffects and AppKit extras libraries are found through relative `build/` paths, because the swiftc flags that name them are expanded unquoted.
- 47f9107: Add Nitpick to the marketing site (`swash.pixerate.com`): Option+Shift+N opens the feedback overlay for anyone running a local `uchiage-runners` daemon that accepts the page. The overlay ships in the site's bundle (`@pixerate/nitpick`) and loads only then.

## 1.78.0

### Minor Changes

- e4ea694: The writing partner's mode is now per document: choosing Off, Copyedit or Ghostwrite in one document (toolbar, Edit › Writing Partner, ⌃⌥⌘0/1/2, the iOS picker) no longer changes other open documents, and each document's choice comes back when it's reopened, including after a rename. Settings › Writing › New Documents sets the mode documents start with.

### Patch Changes

- 13cf743: Agent rules: the build-cleanup command now also unregisters apps nested inside other apps (Sparkle's `Updater.app` inside `Swash.app`), which the earlier `-prune` version left registered.
- ea670f6: Writing partner on iPhone Duo, iPad and rotation: when the screen changes size with a mark's choices open, the mark's highlight stays under its word and the choices move with it, instead of being drawn where the text used to be.
- eab3fdd: Formatted view typing: a `#`, `>`, `-`, `*`, `+` or `1.` typed at the start of a line stays visible until a space follows it, and a `-` or `=` typed under a line no longer turns that line into a heading. Typing a space after `-[]` makes it a task (`- [ ] `), the caret can now rest on an empty task item saved without a trailing space, and typing ``` at the start of a line opens a code block with its closing fence already in place.
- 6b6d412: Edit Text: text no longer grows as it's typed. Typing beside a hidden marker (after the `## ` of a heading) took the plain body font, and typing kept whatever font it started with, so each character went in small and grew on the next restyle; typing now takes the styled font and colour at the caret after every pass, on the Mac and on iOS. Code blocks with no language (and Quick Look) no longer show black text in Dark Mode: their text, background and border colours now follow the appearance when drawn instead of being fixed to the one current when they were styled.

## 1.77.0

### Minor Changes

- 5efe9b1: Writing partner: clicking or tapping a marked word now opens its choices (each suggestion, Keep as Written, Learn Spelling) in a small callout beside the word instead of applying the fix; accept with Tab, ⌥⏎ or a choice. Block suggestions such as "Make a heading" appear as a callout pointing at the lines they would change, never over the line you're typing on. The offer to pause the partner now waits until you've undone (or redone) several of its fixes within a couple of minutes, rather than appearing after the first undo.

### Patch Changes

- a443b3d: Mac: Save on a new document now offers the title of its first heading as the file name, and notes made with a `swash://new` link ask where to save instead of saving into a temporary folder. The bubble menu no longer looks like it has an extra border: it's a soft capsule with round highlights.

## 1.76.5

### Patch Changes

- 39afbd7: Agent rules: reuse one build folder per session, delete it (after unregistering its apps) when the work is done, and shut down booted simulators, to stop parallel sessions filling the disk.

## 1.76.4

### Patch Changes

- 6953307: The App Store app preview is now made with Pixerate's shared tools: circus records each scenario, `flair demo render` composes the storyboard with a Swash theme in Apple's fonts, media-core encodes it to circus's Mac App Store preset, and circus uploads it and sets the poster for each locale. `scripts/app_preview/make.mjs` replaces `record.sh`, `render.sh` and `finalize.mjs`.

## 1.76.3

### Patch Changes

- 9d3aee7: Return at the start of a line that opens with bold (or another hidden marker, or in a heading) in Formatted mode now moves the whole line down, instead of leaving the `**` behind.

## 1.76.2

### Patch Changes

- 0a9a965: Fix Markdown thumbnails in Finder drawing small in the bottom-left corner of the page on Retina displays.

## 1.76.1

### Patch Changes

- df17d78: The App Store preview script encodes with media-core 2.1's delivery tools: the preview comes out in limited-range colour (the first one was full range), is checked against the Mac App Store spec, and its poster frame is saved as a picture with the timecode to set in App Store Connect.

## 1.76.0

### Minor Changes

- 0f54a4f: In the Formatted editor, a Mermaid diagram now shows its source as a code box while the caret is in it, with the live diagram drawn below, and collapses back into the diagram once the caret leaves, as display maths does. Clicking or tapping a rendered diagram or formula opens it with the caret on its first line. On the Mac, a formula below a diagram you've opened no longer shows the diagram's image in its place. A diagram or formula being typed at the very end of a document no longer has its live rendering cut off.

### Patch Changes

- ec136c4: Fixes from the clean-Mac check: the widget's New Note no longer opens an empty "Folder" window; the share sheet shows the shared text, suggests a title from it (or the page's title) and shows Swash's icon; Finder thumbnails draw as a white page with the document's headings and text; Format › Insert Table adds a starter table; and Insert Table of Contents explains when the document has no headings instead of only beeping; and spaces typed at the end of a line in the Formatted view show as you type them.
- 97fd2de: Swash Pro's plans are accent-filled buttons, so it's clear they're what you click to subscribe (PixerateAccount 0.5.2).

## 1.75.0

### Minor Changes

- e2ed7b2: Give Mermaid diagrams Swash's own quiet look in the editor and in exports: light grey fills, hairline outlines, rounded corners, system text and Swash's accent used only for highlights (start and end states, critical tasks, the mind map's centre, the first pie slice), in light and dark. Diagrams draw at their natural size instead of stretching to the column, sequence diagrams use the same text size as the rest, pies are shown smaller, Gantt charts are wider and easier to read, and mind maps drop the coloured underlines.

### Patch Changes

- c80fdea: Display maths in the Formatted editor now shows only the typeset formula, on the Mac, iPhone and iPad. A ```` ```math ```` or `$$…$$` block becomes one item, like a Mermaid diagram, rather than a code box of LaTeX with the rendering underneath. Its Markdown is unchanged when you copy, save or switch views. While the caret is in a maths block, such as one you've just inserted or are typing, it shows its source with the rendering below it, and it turns back into the formula when you move away. A formula KaTeX can't typeset shows the error in its place.
- 7ec5527: A Mermaid diagram now fades in over 200ms when its first render replaces the "Mermaid Diagram" placeholder, instead of appearing all at once. Diagrams that re-render while you edit them still update straight away, and with Reduce Motion on the fade is shorter. Labels in sequence diagrams, mind maps and Gantt charts now sit centred in their boxes, and sequence notes on the Mac no longer sit on the top edge of their box.

## 1.74.5

### Patch Changes

- d1a5213: Ghostwrite no longer flashes the words it's replacing when it finishes a rewrite on the Mac: what it typed stays drawn until the edit is on screen.
- 1c7dd5c: Shorter Account settings: before subscribing, Swash Pro is one line with a See Plans… button, and writing partner privacy is one line with its link. The Writing tab uses the same row, and the Swash Pro sheet now says what the writing partner sends.

## 1.74.4

### Patch Changes

- a0bb3b4: Swash Pro bought in the Mac TestFlight build (and anywhere the App Store gives no app transaction) now registers with pixerate.com instead of showing "Couldn't reach the Pixerate store" (PixerateAccount 0.5.1).

## 1.74.3

### Patch Changes

- 99959a6: The privacy manifest now declares the data Swash collects, matching its App Store privacy answers: name and email (the optional Pixerate account), user ID, purchase history and writing-partner interactions, all linked to the user and none used for tracking.

## 1.74.2

### Patch Changes

- 0f280ce: Website: a new social card for link previews (the "Just write." hero over the editor), with its size, type and alt text, and the `en_US` locale in the OpenGraph tags.
- 8cc2139: Help › Swash Support… opens Swash's part of the support page, and Settings › Account now has a Swash Support… button beside the Support ID. Both fill in your Support ID on the page's email form. The website's Support link opens Swash's part too.

## 1.74.1

### Patch Changes

- 72b9c3e: Swash Pro bought on pixerate.com now has a Manage Subscription… button in Settings › Account, which opens your account on pixerate.com, signed in, to change plan, update your card or cancel.

## 1.74.0

### Minor Changes

- 89d9d1a: Mac: Help › Swash Help (⌘?) opens a user guide that ships with the app, read-only, with pictures and links, and Help › Swash Support… opens the support page.

### Patch Changes

- 8f4a78a: The direct download now has a "Get Swash Pro…" button in the Swash Pro sheet and in Settings › Writing and Settings › Account. It opens pixerate.com's pricing page, signed in when you are, since that build can't buy through the App Store.
- 6745f77: The Open panel shown at launch can now choose folders, and folders you open appear in File › Open Recent, after your recent documents.

## 1.73.2

### Patch Changes

- 6656c84: Fix Find on macOS 15 (Sequoia): the toolbar's Find button and ⌘F now open the find bar there, instead of doing nothing.

## 1.73.1

### Patch Changes

- d8f1d7e: Remove complimentary subscription mention from unsubscribed direct-download Swash Pro prompts and writing partner privacy doc.

## 1.73.0

### Minor Changes

- 0aff6dc: Add Quick Look and Share menu extension shortcuts to Settings › General, and add explicit macOS App Sandbox entitlements so the Thumbnail, Share, and Widget extensions register in Developer ID builds.

## 1.72.3

### Patch Changes

- f7f4b16: Set the app category (Productivity) in the Mac app's Info.plist, which the Mac App Store requires.

## 1.72.2

### Patch Changes

- 8808bad: Retry App Store Connect uploads when the connection drops, so a network blip doesn't lose the Mac App Store or TestFlight build.

## 1.72.1

### Patch Changes

- 8025a88: iOS: the app and share extension share the App Group `group.com.pixerate.Swash.shared`, because `group.com.pixerate.Swash` isn't available to register. Signed iOS release builds need it.

## 1.72.0

### Minor Changes

- 05588ec: On the Mac, File › Open… (⌘O) now opens folders as well as Markdown files, replacing File › Open Folder…. Choosing a folder opens it in a folder window, and so does dropping a folder on the Dock icon or opening one from Finder.

### Patch Changes

- 9cd73cd: Add a script and a workspace skill that make the Mac App Store screenshots: the app editing the sample documents on the brand background, with headlines carrying the marketing site’s ribbon curl, for the en-GB and en-US listings. Also add the App Store listing copy (docs/APP_STORE_LISTING.md).
- 32797d7: Sign the app and all of its extensions with the Pixerate organisation team, so signed macOS builds and App Store archives no longer fail embedded-binary validation.
- 4776a4f: Settings › Writing › Partner style now lists every text treatment the adopted Flair release offers from one shared picker on Mac, iPhone and iPad, with ribbon curl the default and first, and a saved style that Flair no longer offers shows and plays as ribbon curl instead of leaving the picker blank.
- 6c8e2bb: Fix a crash when opening a second folder window on the Mac. Each folder window's toolbar now has its own identity, so AppKit no longer tries to keep them in step.
- 90cf4c0: Fix a crash when opening a folder window, or switching its sidebar to Outline (#323). The folder window's sidebar button now has a stable toolbar identity.
- 9e0ad88: Notarize direct-download releases: sign Sparkle's helpers with the Developer ID, add secure timestamps, drop the debugging entitlement from extensions, keep framework symlinks in the update ZIP, and let the sandboxed app install Sparkle updates.
- 4c356ee: Releases no longer time out while Apple notarizes the Mac download. The build job sends the app to Apple and goes on to the App Store uploads, and a separate job waits for Apple, staples the ticket and publishes the release.
- 0c53a99: The Swash Pro screens now say that your vocabulary and house style follow you across devices with a Pixerate account. They no longer suggest this works without one.

## 1.71.0

### Minor Changes

- bf27997: Find now opens a search field right in the toolbar, as in Notes, on the iPad, the open iPhone Duo and the Mac, where Find is now in the default toolbar. Typing highlights every match and shows "3 of 12"; Return, Shift-Return, ⌘G and ⇧⌘G or the arrows move between matches, Esc or the close button ends the search, and the magnifying glass menu opens Find and Replace with the same text. Where the toolbar has no room, such as the closed iPhone Duo, Find opens the find bar as before, and a search in progress moves there when the Duo is closed.

### Patch Changes

- 3806aef: App Store readiness: Swash now ships a privacy manifest (`PrivacyInfo.xcprivacy`) that declares why it uses the APIs Apple requires a reason for (settings, file dates, free disk space and elapsed time). It also declares that it uses no non-exempt encryption, so App Store Connect no longer asks about export compliance on every upload. Nothing changes for users.
- bea159b: Interface that comes and goes now moves the same way, on a short system spring that fades only with Reduce Motion on: the writing-only toolbar items as writing starts, the distraction-free control, the find hint, the export capsule and the empty-line + button.

## 1.70.0

### Minor Changes

- fc17e3c: iOS: the document toolbar uses the system's own overflow instead of a More menu. In compact width everything else is in the system "…"; with room, the writing aids and View sit in the bar's centre and overflowing items fold into the system ».

### Patch Changes

- 2f24a76: iPhone and iPad Settings are grouped like the Mac's: General (Markdown Flavor), Appearance (font, text size, line width, theme and sample), Writing (the writing aids and the writing partner's preferences), Account and About. The writing partner's mode is no longer chosen in Settings, only from the Writing menu; its suggestions, VoiceOver announcements, style, curly quotes and learned rules now sit under Writing instead of behind a separate Writing Partner page, and show only while the partner is on.

## 1.69.1

### Patch Changes

- fab0395: iPhone and iPad: the + on an empty line now sits just after the caret instead of covering it, and it's always available (the setting that turned it off, and the Swash page in the Settings app, are gone). Distraction-free writing still hides it.
- 2118fb6: iPad and the open iPhone Duo: the sidebar footer shows the Markdown flavour's name without the "Aa" icon before it.

## 1.69.0

### Minor Changes

- 83dff56: Add per-conjunction clause-comma rules (`and`, `or`, `so`, `yet`, `for`) from `Pixerate/editor` `0.121.2` with per-conjunction undo learning in Settings › Writing › What It Has Learned.

## 1.68.0

### Minor Changes

- d899688: The writing partner now adds the comma after an opening word ("However, the plan failed", "Of course, it works"), before a name you're addressing ("Sam, please wait") and in greetings ("Hi, Sam and Alex!"). Greeting and name commas wait for the next word, so titles such as "Hey Jude is a song" and "Hello World" are left alone. You can turn greeting commas off separately from the others.

## 1.67.0

### Minor Changes

- 4dd0394: Add typing-tier `it's` → `its` (before `own`, or after a verb or preposition and before a noun) and pause-tier stray plural apostrophes and missing possessives to the writing partner's Apostrophes rule (#265). Idioms like `it's lunch`, `is` contractions like `mom's at the store`, standalone possessives, compounds like `parts list` and quoted text are left alone, and lowercase stray plurals are only suggested.

## 1.66.3

### Patch Changes

- d548f04: Bump `Pixerate/editor` to `0.121.1` and remove the local `PunctuateVoice.terminalPunctuation` override in favor of upstream `TextMechanics.terminalPunctuation` (SWA-116).

## 1.66.2

### Patch Changes

- b7451f1: Focus Mode's unit (Paragraph or Sentence) is only offered while Focus Mode is on, and is labelled "Focus On": in the iPhone and iPad Writing menu and distraction-free control (as a Focus On submenu showing the current unit), in the Mac View menu, and under Start with Focus Mode in Settings on both.

## 1.66.1

### Patch Changes

- 680c743: iPhone and iPad: the distraction-free control's menu (touch and hold) is text only, like the More menu: Focus Mode, Typewriter Scrolling and Exit Distraction-Free Writing no longer show icons.

## 1.66.0

### Minor Changes

- 3c0011d: iPhone and iPad: tapping the writing partner switch opens a sheet (a form sheet on iPad) with a card for each mode and its animated sample, the current mode checked. Choosing a mode applies it and closes the sheet; Ghostwrite opens Swash Pro when you don't have it, and a mode that can't run says why. Pause for This Document (only while the partner is on) and Writing Partner Edits are in the sheet too. With Reduce Motion on, the samples show their finished text. Folding the iPhone Duo with a sheet open no longer puts the keyboard over it.
- efb50d2: iPhone and iPad: the document toolbar now matches the Mac's default. It shows the writing partner switch (while writing) and Share, with a chevron that opens a More menu for everything else. When there's room, as on iPad, New Document, Undo / Redo and Find join them in the bar. Find is a single button, and the find bar offers Find & Replace. The More menu shows text only, and writing-only items appear only while writing.

### Patch Changes

- ec75491: On iPhone and iPad, a table no longer jumps over the text above it when you tap into a document to start writing with typewriter scrolling on.

## 1.65.6

### Patch Changes

- 78033a3: Docs: the reading-and-writing design and plan now say the work is built (docs/READING_AND_WRITING.md, docs/READING_AND_WRITING_PLAN.md).

## 1.65.5

### Patch Changes

- 9553743: Mac: documents with many tables use far less memory to open and preview. A table now builds its own view only when it's shown, and Quick Look needs about a tenth of the memory it did for a large file full of tables.

## 1.65.4

### Patch Changes

- fbc924e: Quick Look on the Mac now shows a Markdown file the way Swash's reading view does, using the same read-only editor. Fonts, sizes, spacing and colours match, and large files preview several times faster with far less memory.

## 1.65.3

### Patch Changes

- c9f60a0: Update PixerateAccount to 0.5.0, and open Manage Account and Delete Account signed in through its `webSignInURL` rather than Swash's own copy of the same request. Behaviour is unchanged: a one-time link when signed in, the plain page otherwise.

## 1.65.2

### Patch Changes

- a5407c7: Quick Look now follows Settings › Appearance (font, text size, line width and theme), shared with the extension through an App Group. A new Quick Look parity suite (`scripts/run_quicklook_parity.sh`) compares Quick Look and reading block by block (font, size, weight, style, line height, spacing and colour), with today's differences listed as expected failures.

## 1.65.1

### Patch Changes

- db356c2: iOS: a keyboard put away just after the editor moved between hosts (a fold, a mode switch) no longer comes back when the editor is rebuilt on a busy device.

## 1.65.0

### Minor Changes

- 5da36ae: Manage Account and Delete Account… in Settings now open pixerate.com already signed in to the Pixerate account Swash uses. Swash swaps its key for a one-time link that works once, for 60 seconds, so the key never goes in a URL. If Swash isn't signed in or the link can't be made, the plain page opens and you sign in there. Deleting the account still asks you to sign in again on the website. Settings now keeps Swash's own items (Swash Pro and the writing partner's privacy) apart from the Pixerate Account section, which shows only account-level items: who is signed in, the team, the Support ID, Manage Account, Delete Account… and Sign Out.

### Patch Changes

- 2eb3540: Copyedit now marks every word the spell checker doesn't know as soon as you finish it, with its guesses, since the system's red underlines are hidden while Suggestions are on. Turning Copyedit on offers suggestions for text you typed before, and a pause reviews the paragraph locally even when Pixerate can't be reached. The Edit Text view no longer wipes the system's spelling underlines where they are shown.
- ebe3eb3: On iOS and iPadOS, folding an iPhone Duo or a slow rebuild of the editor gives the keyboard back even when the device is busy, and a newly opened document keeps the keyboard if the device is busy as it opens.
- 97e845d: Switching between Formatted and Source on iOS and iPadOS keeps the keyboard even when the device is busy: the new editor gets it once it is on screen, rather than only within a second of the switch. A quick switch back no longer gives the keyboard to the editor that was left.
- c22f01a: Update PixerateAccount to 0.4.1. When Swash Pro was bought through the App Store but the store couldn't start its session at launch (for example, offline), Pro features such as the fuller writing check stopped working until the app was relaunched. The store now retries the session on its own.
- ad9a5bf: Folding an iPhone Duo or resizing a window while reading with a hardware keyboard now keeps the same text at the top. Two size-class tests that failed on slow CI runners now open an existing document for reading, put the keyboard away until it stays away, and wait for the layout to settle.
- bbea13d: The writing partner's pause tier now tells Pixerate it understands "unchanged" answers (`acceptsUnchanged` on `POST /api/agent/text-lead`). When Pixerate answers `unchanged: true` because nothing needs changing, the paragraph keeps its voice settings (a poem stays unpunctuated, disabled rules stay off) and no suggestions are shown, instead of being reset to prose.

## 1.64.1

### Patch Changes

- 910f68a: The writing partner follows writing. While a document is being read, the partner does nothing visible: no introduction, sweeps, marks or prompts, and its status items only appear while writing. Edits the person didn't make, such as reloading a change made elsewhere or an agent's edit, don't trigger the introduction. The on-device model now warms up when a document enters writing, not when it opens for reading. System spelling and grammar underlines are off while reading and come back when writing starts.

## 1.64.0

### Minor Changes

- 0bf002a: Writing aids now belong to each document. Focus Mode and Typewriter Scrolling are set per document as it starts writing, copied from what you chose last: turning one on or off (View menu, ⇧⌘D, ⌃⌘T, the toolbar items, or the iOS Writing menu) changes that document and becomes what the next one starts with, while other open documents keep their own. Settings › Writing now shows what writing starts with, on the Mac as well as on iPhone and iPad.
  
  Shortcuts: Set Writing Mode sets what writing starts with and applies it to documents you're writing in, without moving a document you're reading into writing. Open Markdown Document's Focus Mode and Typewriter Scrolling apply to that document only, and a new Open for Writing option opens it ready to write. The Swash Writing Focus filter no longer overwrites your own choice: its aids apply only while the Focus is on, and your choice comes back when it ends.

## 1.63.0

### Minor Changes

- 0473c73: Copyedit now needs Apple Intelligence or Swash Pro. Without either, the writing partner is off, and Copyedit carries a "Swash Pro" badge in the menus, like Ghostwrite: choosing it opens the Swash Pro sheet. The toolbar switch's tooltip and Settings › Writing say why. The saved choice comes back once Apple Intelligence is turned on or Swash Pro is active.
- 7a3a2e5: New documents open ready to type. On iPhone and iPad, a new document now brings up the keyboard (with a hardware keyboard, just the caret). This covers notes made by Create Document, `swash://new`, the Create Note shortcut and the share extension, and empty files too. On the Mac, a new window, a seeded note (Quick Capture, Services, `swash://new`, Import), a folder window's new file and an empty file open with the caret in the text, at the end of any seeded text. A note Swash has just created opens for writing even when it already has text in it. Existing documents and restored windows still open for reading.
- 27016e4: On the Mac, highlighting a writing partner mode in a menu (the toolbar switch or Edit › Writing Partner) plays that mode's demo in a card beside the menu, in place of a plain tooltip.
- 0473c73: The writing partner's modes have their own symbols: a pen nib for Off, the Swash mark for Copyedit, a ghost for Ghostwrite, and the mark with pause bars when paused. Ghostwrite now shows a "Swash Pro" badge in the menus instead of "(Swash Pro)" in its name.
- 0473c73: On the Mac, hovering over the writing partner switch in the toolbar shows the current mode with its demo playing, in place of a plain tooltip. The demo now starts on an empty line and types the sentence before the partner corrects it, here, in Settings and in each mode's introduction, on the Mac, iPhone and iPad.
- 0473c73: The Swash Pro sheet now opens with a Ghostwrite section that plays its demo and lists what it does. Below that it lists Swash Pro's other benefits, worded as what Swash Pro adds beyond Apple Intelligence where the device has Apple Intelligence.

### Patch Changes

- f168cd6: Turning Apple Intelligence on or off in Settings now switches Copyedit on or off straight away, without relaunching Swash. The app checks again when it comes back to the front, and keeps checking while the model downloads.
- 80e3dd8: Without Apple Intelligence, the Swash Pro sheet now leads with a Copyedit section that plays its demo, lists what it does, and notes that Copyedit is also free with Apple Intelligence turned on.
- d9913db: View › Show Pixie no longer appears in builds that don't include Pixie. Settings › Writing no longer has the "When you pause" row, on the Mac or on iPhone and iPad.
- 1ba24a5: Mac windows: the outline and folder sidebars now slide open and closed instead of snapping. Each document window now remembers whether its own outline is shown, so opening it in one document no longer opens it in every window. The status bar no longer says "Formatted"; it still says "Source" when you're looking at the Markdown.

## 1.62.5

### Patch Changes

- 6d6c50f: Switching to Source on iPhone and iPad no longer opens the Insert panel in place of the keyboard. The Source editor is now built so that its settings start at their defaults. As a result, Image and the complex blocks in Source's Insert panel open the picker and setup steps the same way they do in Formatted.

## 1.62.4

### Patch Changes

- 6cb0d8c: Document and folder windows now share one sidebar design. The sidebar button is Swash's own in both, in the same place, and folder windows no longer use the system's. Both sidebars have the same header strip: Files / Search / Outline in a folder window, an "Outline" title in a document window. They also share the same widths, and View › Show Outline opens the sidebar on Outline in both.
- 4c98645: The writing partner's marks, active suggestion and cursor use the Swash accent: fuchsia in light, a lighter pink in dark, and stronger under Increase Contrast. The underline under what it isn't sure of is now a row of small square pixels instead of round dots, so it can't be mistaken for the system's spelling squiggle.
- 3b6c04e: While the writing partner is on with Suggestions, the system's red spelling and green grammar underlines are hidden, so there's only one set of hints. They come back, with your own Spelling and Grammar choices, when the partner is off or paused, or Suggestions is off. This applies on Mac, iPhone and iPad.
- eb0ea0c: The writing partner's Edit menu items on the Mac are disabled when they have nothing to act on. Accept and Dismiss Suggestion need a suggestion. Review What to Check, Next and Previous need a mark. Show Other Choice needs a mark with another candidate. Writing Partner Edits… needs edits this session.
- 36c2e9f: Writing Partner is in the Mac's default toolbar again, now that the mode is switched there and in Edit › Writing Partner rather than in Settings. The first time you choose Copyedit or Ghostwrite, a short introduction shows what the mode does with its animated sample, notes that every fix is its own undo, says what Ghostwrite sends, and links to Writing settings. It appears once per mode: as a popover under the toolbar on the Mac, and as a small sheet on iPhone and iPad. The Partner style preview in Settings now always plays the same sample, so you can see and choose a style with the partner Off.
- 7f5b212: The writing partner never flags or changes a word in your spelling dictionary, whether while you type or when you pause. Its spelling marks and suggestions now offer Learn Spelling, which adds the word to your Mac's dictionary so it's accepted in every document and after relaunch.

## 1.62.3

### Patch Changes

- c199f5d: iOS: the formatting bar no longer squeezes its last button to nothing on iPhones too narrow for all its items, where switching between the formatted and source views with the keyboard up could hang the app. The bar now scrolls its items instead.

## 1.62.2

### Patch Changes

- 33453a4: Folder windows no longer have Search in Folder and New File buttons in the toolbar. Search in Folder is in Edit › Find (⇧⌘F). New File is a + button at the bottom of the file list, in the list's context menu, and in File › New File in Folder (⌥⌘N); the new file goes beside the selected one. The sidebar no longer adds and removes window toolbar items as it shows and hides, which is the likely cause of the crash when switching to Outline. View › Show Outline now reads correctly when the sidebar is hidden.
- adb69d6: The menu bar item now shows the Swash mark (the S, its swash and two pixels) as a template image that follows light, dark and tinted menu bars, instead of a generic pencil icon.
- 3cc7721: iOS: entering writing with Typewriter on no longer moves the text when the keyboard comes up. Typewriter's half-screen inset now follows the editor's new height without shifting the text, and a caret the keyboard would cover is scrolled just into view instead of centred.
- bdcf6b3: Settings › Writing says what it means. Learned rules lists a rule only once the writing partner has used it, and shows "Nothing yet" before then. The Voice row is gone, replaced by a note that appears only for Slack documents. When you pause now says what you get, for example "Grammar suggestions, on this Mac", instead of naming a provider. The privacy link now sits inline in the footer and in Account › Privacy, and opens a new "What the writing partner sends" page on the site instead of the GitHub file. Account › Privacy no longer says the writing partner is only part of Swash Pro. Quick Note settings now say the shortcut works while Swash is open and point to Open Swash at login.

## 1.62.1

### Patch Changes

- 305c7c3: Automatically renew expired security-scoped folder bookmarks on save permission failures and fall back to a window-scoped folder access prompt before reporting an unrecoverable save error.
- a549630: Give the duplicate GOTCHAS entries their own numbers (#142, #143) and point code comments at the right entry.
- fbb0600: Existing documents now open for reading on macOS, iOS and iPadOS (reading and writing plan, PR 6). Click or tap in the text, type, paste, or use a Format command to start writing; new documents (untitled, or with no text yet) still open for writing. Starting to write no longer moves the text: with Typewriter Scrolling on, its extra space above the text is made up by the scroll position in the same pass, and the caret isn't centred until your first edit or caret move after it, which then scrolls smoothly; Focus dimming fades in over 0.2 seconds instead of snapping. Debug builds can open every document for writing with `-startInWriting YES` (which replaces `-startInReading YES`).

## 1.62.0

### Minor Changes

- c651fa6: Add hardware-keyboard shortcuts (⌘1 Formatted, ⌘2 Source) on iPadOS by sharing `ViewModeCommands` across macOS and iPadOS, publishing a stable `viewModeSelection` focused scene value from `IOSContentView`, and preserving raw-Markdown selection and hardware-keyboard focus when switching between Formatted and Source.

### Patch Changes

- 4cd483e: Update `Pixerate/editor` to `0.91.0` and replace the local `MCPServerController`/`MCPToolRouter` settings and target-lifecycle wrapper in `AgentBridge.swift` and `SettingsView.swift` with `PixerateCore`'s `MCPAppBridge` and `PixerateCoreUI`'s `MCPAgentServerSettingsSections`.

## 1.61.0

### Minor Changes

- 86a7dea: Add opt-in customizable toolbar items to the macOS document window (Writing Aids, Writing Partner Edits, Find & Replace, Format, Insert, Export & Share, Statistics, and Markdown Flavor) along with menu-bar parity for Format › Insert Image… and View › Statistic.

### Patch Changes

- b30ee85: CI: App Store Build runs only when started by hand. Each release already archives and checks the Mac App Store build, so running it on every push to main took two more macOS jobs from the shared pool and held up PR builds.
- 6648fec: iOS and iPadOS: what moves a document from reading to writing (reading and writing plan, PR 5). While a document is being read, a tap places the caret at the tap and brings up the keyboard; a key that edits on a hardware keyboard is typed; Paste is offered and pastes; Format commands, ticking a task checkbox, tapping a table cell and Replace in Find & Replace all enter writing first and then do what they did before. A long press, the selection handles, links, scrolling, Find, the outline and folding an iPhone Duo stay in reading. A key or command with no selection to act on puts the caret on the first fully visible line, so nothing scrolls. Documents still open in writing until PR 6; Debug builds start in reading with `-startInReading YES`.

## 1.60.0

### Minor Changes

- eed7fea: Add contextual Indent and Outdent buttons to the iOS Format Panel when the caret is inside a list item.
- c325bd6: Attach a manifest-driven secondary UIMenu variant picker on recent format buttons in the iOS keyboard bar so tapping applies the recent variant immediately while long-pressing switches variants without opening the full Aa format panel.
- 7892963: Require Swash Pro to select Ghostwrite across Settings, the first-run introduction, and VoiceOver actions on macOS, iPhone, and iPad; present the Swash Pro paywall when chosen without Pro, and preserve a saved Ghostwrite preference as Copyedit until Pro returns.
- 46ae4f6: Writing partner: fix run-on sentences and comma splices on pause with a new `punctuation` suggestion kind, `Run-on sentences` rule that learns from Undo, updated on-device bandleader instructions, and run-on eval samples.
- 23bc4cb: Add "Save As…" and 1-click local emergency rescue copy actions to save-failure alerts and persistent top banners across macOS standalone documents, macOS Folder workspaces, and iOS/iPadOS/iPhone Duo document scenes.
- 3f6bb34: Punctuate short prose sentences (such as "Very true." and "I agree.") on pause when bounded by punctuated paragraphs, protect them from premature heading promotion, and route ambiguous single-word replies and bare verb phrases to Suggestions.
- 3f08d35: Switch the writing partner mode (Off, Copyedit, Ghostwrite) directly from the Mac Edit › Writing Partner submenu, a customizable Mac toolbar item, and the iPhone/iPad toolbar Writing menu, with Swash Pro gating on Ghostwrite and removal of the duplicate Settings mode picker.
- 3686538: Add the learned "Capitals in names, days and months" (`.properCapitals`) rule to Writing Partner, with context-disambiguated typing-tier capitalization for English, German (days/months), and Dutch (languages) and local pause-tier proper-noun suggestions via `NLTagger`.
- bcd83d0: Suggest closing unmatched quotes and brackets on pause, and flipping mis-curled closing quotes (`“`/`‘` → `”`/`’`), as quiet dotted marks without auto-editing prose (Pixerate/Swash#267).

### Patch Changes

- df8b121: Debounce `DocumentOpener.saveOpenDocumentsOnBackground()` across transient `.inactive` scene deactivations, cancel pending saves when returning to `.active`, flush immediately on `.background`, coalesce overlapping in-flight saves, and skip `beginBackgroundTask` when no open document has unsaved changes.
- 3e19b84: Automatically pair opening `[` and `(` characters from the iOS keyboard bar with `]` and `)`, positioning the caret inside or wrapping any active selection.
- 9292e0a: On the Mac, a document being read moves into writing when you do something that edits it: a click that places a caret, typing (letters, Return, Tab, Delete), Paste or a drop, a Format or insert command, ticking a task box, editing a table cell, Replace in Find & Replace, or an edit by Pixie or another agent. The keystroke, paste or command then goes ahead as usual. Scrolling, selecting (dragging, double and triple clicks), copying, Find, arrows and other shortcuts stay in reading, and a read-only document ignores all of them. Converting a document to another Markdown flavor while reading now rewrites the text too. Documents still open for writing by default; Debug builds can start in reading with `-startInReading YES`.
- 0a9c07f: Display a dismissible inline notification banner in macOS folder windows when an open file with unsaved edits is deleted externally and recreated on disk.
- e4be384: Fix spacing around punctuation and collapse accidental doubled punctuation in the Writing Partner's Punctuate and Formatting voices.

## 1.59.0

### Minor Changes

- 0331c20: Register `⌘+/` and `Escape` `UIKeyCommand` shortcuts in `MarkdownEditingTextView` to toggle and dismiss the Insert panel on iPadOS when a hardware keyboard is connected.

### Patch Changes

- 4a2ef6f: Fix macOS alerts and document save/revert confirmation sheets showing a blank placeholder icon grid instead of the Swash app icon.
- 98142cd: Website & docs: link Privacy Policy and Terms of Service in the footer and identify Pixerate Limited (`17610585`) in `docs/writing-partner-privacy.md`.

## 1.58.0

### Minor Changes

- 515898c: Add interactive configuration wizards (sheet on compact iOS, popover on iPadOS and macOS) for complex block insertions, allowing customization of table dimensions, headers, and alignment, callout admonition type and optional initial text, and code block language before inserting Markdown into the editor.

## 1.57.5

### Patch Changes

- e16acfb: Docs: reading shows no spelling or grammar underlines, from the system or the writing partner; they appear when a document enters writing (docs/READING_AND_WRITING.md, principle 2, and the plan's section 2, built in PR 9).
- cba2ca7: Marketing site: describe the writing partner as it works today (Off, Copyedit and Ghostwrite modes, suggestions to review, grammar and curly quotes shipped, what Swash Pro sends), and list folder windows, find and replace, the menu bar Quick Note, copy as rich text, the original Markdown flavour and the `list_genui_blocks` agent tool.

## 1.57.4

### Patch Changes

- e366fe6: On an iPhone Duo, leaving Distraction-Free Writing after opening the phone no longer leaves the first line of the document hidden under the navigation bar.

## 1.57.3

### Patch Changes

- 03372cc: Bump `PixerateAccount` to 0.4.0 and delegate `PIXERATE_URL` resolution, entitlement-gated `401`/`402`/`429` requests, cross-platform subscription management, `PixerateProSource` status copy, and debug demo harnesses directly to `PixerateStore` (SWA-97).

## 1.57.2

### Patch Changes

- 49195ea: The macOS account tests no longer run a live StoreKit test session, which aborted the runner on Xcode 27. The iOS tests still cover a live local purchase.
- 0dd18ce: Update `PixerateAccount` to 0.4.0, keep background launch and refresh errors out of `lastError`, handle `PixerateStoreError.customerSessionUnavailable`, and allow local `.storekit` test purchases to unlock Swash Pro in Debug builds (Fixes Pixerate/Swash#295).
- ecd96ab: Reading in the editors (reading and writing, PR 3): while a document is being read, the Formatted and Source editors on macOS and iOS are read-only but still select and copy, with no caret, keyboard, iOS formatting bar, empty-line insert button or Mac bubble menu, and tables are read-only at the same size they have while editable. Entering writing makes the editors editable at once, without moving the text. Documents still open in writing, so nothing changes yet, except that locked documents on the Mac now have a read-only editor; Debug builds can start documents in reading with `-startInReading YES`.
- 3035bff: Website: add the Pixerate Limited copyright notice to the footer.

## 1.57.1

### Patch Changes

- 2a78f13: Keep literal `--`, `---`, and straight quotes in programmatic edits and keyboard-bar insertions on iOS 26.3, and guard iOS 27 SDK symbols so Xcode 26 builds and tests locally.
- 11268b4: Close iOS Writing Partner coordinator parity gaps with macOS: isolate partner undo steps via `breakUndoCoalescing()`, reuse cached `MarkdownDocument` parses in `StyledTextView` and `SourceTextView`, guard `SourceTextView` SwiftUI updates and structural edit offsets, and add iOS tests for `FormattingVoice`, `SourceTextView` parity, and undo isolation.

## 1.57.0

### Minor Changes

- 809771d: Writing aids now belong to writing. On iPhone and iPad, Focus Mode no longer hides the navigation bar, the outline or the toolbar items: it only dims the text around the caret. To hide the interface while you write, use Distraction-Free Writing (in the Writing menu, or ⌃⇧⌘F with a keyboard). Its one floating button leaves distraction-free with a tap, and a touch and hold shows the focus options. Behind the scenes, Focus dimming, Typewriter Scrolling and the Writing menu now follow whether a document is being read or written. Every document still opens for writing, so nothing else changes yet.
- 223e143: Continue and clean up list, task list, blockquote, and heading formatting as a Writing Partner "Formatting" step when pasting text onto formatted blocks on macOS and iOS (Fixes Pixerate/Swash#228).

### Patch Changes

- fcfca26: CI: PRs no longer build the App Store variants, which took 16–20 minutes of each PR job. A new App Store Build workflow builds them (and checks the Mac build leaves out Sparkle) on pushes to main, and can be run on a branch by hand.
- af4a564: Release: leave Pixie out of the Mac App Store build for now (`INCLUDE_PIXIE: 'false'` in the release workflow). The packages token can't read Pixerate/pixie, so every release failed at the Mac App Store archive; that build now ships the open-source stub, which hides Pixie, like every other build.
- ecee5a2: Add the per-document reading and writing state (`DocumentActivityModel`, `WritingTrigger`) that later changes hang the reading view, writing aids and triggers off. The Mac and iOS document screens own one per document and hand it to the editor controllers; every document still starts in writing, so nothing changes yet.
- 02bdc41: iOS: the Insert and format panels come back after an iPhone Duo fold even when the device is slow to settle. The panel showing when the keyboard left was only restored if the restore ran within two seconds; it's now remembered until the restore or until editing starts anew. This also stops `SizeClassContinuityTests.testKeyboardPanelsSurviveSizeClassChanges` failing intermittently on CI.
- e0f0f4f: Fix the iOS document screen staying blank after opening a document, with the app busy in an update loop. The Format menu's handler was published as a bare closure, which Swift re-wraps every time it's passed to `focusedSceneValue`, so SwiftUI saw a new value on every pass. The format and document command handlers are now structs made once (`FormatCommandHandler`, `DocumentCommandHandler`), on iOS and the Mac (GOTCHAS #116).
- 5c9385f: Fix undo on iOS: undoing a writing partner fix in the Edit Text editor no longer clears the rest of the undo and redo history. Pasting in Source view now counts as a paste, so the writing partner continues a pasted list straight away.
- 62d74f4: Tests: the Apple Notes share test no longer runs UIKit's HTML import. WebKit can stall it for minutes on a loaded CI simulator; the share item source now takes its HTML converter as a property (defaulting to `DocumentExporter.attributedString(fromHTML:)`), and the test checks the rendered HTML and the plain-text fallback instead.

## 1.56.0

### Minor Changes

- aa267f5: Detect and repair broken and split list items in the writing partner: auto-tidy missing marker spaces, Unicode bullets, malformed task boxes, dangling empty markers, empty list stubs, stray blank lines, and mismatched ordered delimiters on block leave, and group split lists for pause-tier "Fix list" suggestions (Fixes Pixerate/Swash#227).

### Patch Changes

- d41fca1: Update the brand docs for the recoloured Swash sticker set, which now uses the app's own palette instead of ink and parchment. Add the marketing site's accent for tinted pages, and correct the light and dark accent values in APP_ICON.md.
- be90cdc: Bump Pixerate/editor to 0.90.0 to adopt `FormatCommand: Hashable`, `.checkList`, and `FormatCommandEdits.activeFormats(at:in:)` in `Swash/SlackMarkdown.swift` (SWA-88).
- 600fd6b: Add a "Keep Both" option to iCloud conflict resolution that saves conflicting versions as separate files, and warn users that unchosen versions are permanently deleted.
- 5f284d8: Extend `PunctuateVoice` with `NLTagger`-backed predicate-adjective `itsBefore` restoration, `-s` plural-noun/3sg-verb homograph guarding, and contextual `wont`/`won't` and `lets`/`let's` contraction disambiguation.
- 1c7b4a5: CI: stop rendering iOS preview screenshots in a separate job and committing them to pull requests. PR Build's iOS tests already run `PreviewSnapshotTests`; they now upload the screenshots as the `ios-preview-screenshots` artifact instead.
  
  CI also runs the changeset check on Linux instead of a macOS runner, and skips PR Build for pull requests that only change Markdown, `docs/` or `site/`.
- 4bc82b1: Add callout type sub-options, photo/file picker image insertion with markdown template fallback, and focus restoration to the iOS Insert panel, along with block insertion tests for Formatted and Source modes.
- c2c0904: Pre-warm the on-device `LanguageModelSession` on document open, key-window activation, and scene activation so the first editing pause avoids cold-start latency (SWA-43).
- 39a36cf: Remove redundant partner style description footer from macOS Settings › Writing.

## 1.55.0

### Minor Changes

- 6d95679: Split view is gone on the Mac, iPad and iPhone: the formatted view is editable, so showing the source beside it mostly showed the same text twice. Switch between Formatted and Source from the View menu (⌘1 / ⌘2) or the view switch; a document that was last left in Split opens in Formatted. On the Mac the Formatted/Source switch is no longer in the toolbar by default; add it back with View › Customize Toolbar.

### Patch Changes

- 43ae51d: Docs: an implementation plan for reading and writing (docs/READING_AND_WRITING_PLAN.md): per-document reading and writing state, what switches a document to writing, new documents opening for writing, what reading hides, matching Quick Look without a jump at the switch, migrating the Focus and Typewriter settings and intents, and a sequence of PRs.
- ca03e1e: Document the agreed design principles for reading and writing documents: documents open for reading and switch to writing on the first edit, new documents open for writing, reading matches Quick Look, Split view goes, and writing aids and the writing partner apply only while writing (docs/READING_AND_WRITING.md).

## 1.54.2

### Patch Changes

- 5d8ae75: iOS: the Insert panel (and the format panel) stays open when an iPhone Duo folds or unfolds, or anything else changes the size class, instead of giving way to the keyboard, and the keyboard bar's + keeps its highlight. Insert panel titles such as "Code Block" wrap instead of being cut off at iPhone width, and the grid drops to one scrolling column at accessibility text sizes.

## 1.54.1

### Patch Changes

- 4513ed7: Document why a freshly booted iOS 27.2 simulator keeps Create Document spinning and shows "Folder is Empty" in Browse: the system document browser causes both, not Swash (GOTCHAS #127).

## 1.54.0

### Minor Changes

- 2699299: Find and replace on iPhone and iPad, and safer find and replace in Formatted mode on the Mac (#271). On iOS, the Source and Formatted editors have a find bar with Replace, reached from the More menu (Find, Find and Replace) or with ⌘F, ⌥⌘F, ⌘G and ⇧⌘G on a hardware keyboard. On both platforms, replacing works like typing: the Formatted editor restyles what changed and Replace All is one undo step. In Formatted, matches that would cut through hidden formatting are left alone and counted, and matches inside tables and images are listed with a Show in Source button. Also fixes Swash's own edits on iOS (inserting a table, formatting) picking up smart punctuation after a text field with smart punctuation had the keyboard, which turned a table's `---` into `—`.

## 1.53.0

### Minor Changes

- 2ab5326: The editor's list markers are now native SF Symbols on iOS and macOS: task checkboxes are Reminders-style circles (`circle`, and `checkmark.circle.fill` in the accent colour when ticked), and bullets use `circle.fill`, `circle` and `square.fill` by level. Markers take their size from the line's font, stay centred on the item's first line (empty items included), keep 3:1 contrast (using the label colour under Increase Contrast) and fade in Focus Mode. Numbered items use monospaced digits. On the Mac, a task's checkbox is now a circle instead of a checkbox button; clicking it still ticks the task.

## 1.52.0

### Minor Changes

- a2cb90d: Insert blocks on iPhone and iPad: a "+" in the keyboard bar opens an Insert panel in place of the keyboard, with tables, callouts, code blocks, math, Mermaid diagrams and images. Pausing on an empty line in Edit Text also shows a small "+" at the caret that opens the panel for that line (announced to VoiceOver, and available as the text view's Insert Block action). The block replaces a blank line, or goes below a line with text, with blank lines around it so the paragraphs on either side stay as they were. The "+" doesn't appear inside code, math or front matter, in Slack mrkdwn, or while distraction-free, and can be turned off with Empty-Line Insert Button in Swash's settings or the Settings app (Refs #194).

## 1.51.0

### Minor Changes

- d6d66fb: On iPhone and iPad, Edit Text now draws task checkboxes and list bullets as vector shapes that scale with Dynamic Type and line up with the item's text, in colours that keep at least 3:1 contrast with the page. An empty `- ` or `- [ ] ` item at the end of a document keeps its marker centred on its own line instead of drawing it over the line above, and the checkbox's tap target is worked out from the same geometry it's drawn with.

### Patch Changes

- 6991e00: macOS: Edit › Find is back. Find… (⌘F), Find and Replace… (⌥⌘F), Find Next (⌘G), Find Previous (⇧⌘G) and Use Selection for Find now open and drive the editor's find bar, which had no menu items to reach it.

## 1.50.0

### Minor Changes

- d5da86a: Show the active list type (`list.bullet`, `list.number`, `checklist`), heading level, and inline formats in the iOS keyboard bar, edit menu, and format panel as the caret moves.

### Patch Changes

- 9e98846: Fix NewDocumentSeed race condition by binding seeded text to the specific window and document identity instead of a global queue. Seeds hold their document and window weakly, so a seed left unclaimed (its window closed, or its document gone) is dropped instead of landing in an unrelated later window.
- f990b53: Improve Writing Partner terminal punctuation to inspect the final sentence on multi-sentence lines and disambiguate declarative "When"/"Where" subordinate clauses from questions. Commands after the comma, such as "When in doubt, do the simplest thing" or "Where possible, have the build run tests", now end with a full stop; "do", "don't" and "have" after the comma open a question only when a subject follows them ("When you get there, do you call me?").

## 1.49.1

### Patch Changes

- ed3f4dc: Add Xcode previews for every Swash Pro state in the account settings: free (paywall), Swash Pro, shared by family, included with Pixerate Pro, complimentary, direct download and signed in.

## 1.49.0

### Minor Changes

- 1204dd5: Add Pixie's chat to the Mac App Store version (View › Show Pixie, ⌥⌘I), and archive and upload a Mac App Store build in each release: ask her to draft, restructure or edit with you, and she works with the document's own agent tools, with her own caret and one undo step per edit. Part of Swash Pro. Chats aren't stored on Pixerate; the privacy page lists what she sends.

## 1.48.3

### Patch Changes

- 13a1f03: iOS: the Formatted editor keeps the same text at the top when the size class changes at the same width (opening or closing an iPhone Duo, rotating a Pro Max, resizing an iPad window), instead of jumping to other text on iOS 26.

## 1.48.2

### Patch Changes

- bca860d: Fix coordinate hit-testing on WritingPartnerOverlay to allow buttons and subviews to receive clicks, and present the writing partner first-run introduction prompt as a native macOS sheet with HIG-compliant button placement and key equivalents.

## 1.48.1

### Patch Changes

- 242f1dd: iOS: the editor keeps the keyboard more reliably when an iPhone Duo opens or closes (or the window changes size class), retrying for up to a second if the text view isn't in its new window yet.

## 1.48.0

### Minor Changes

- edd6b2b: Swash is ready for iPhone Duo (#65). Opening or closing the phone (or rotating a Pro Max, or resizing an iPad window) now keeps the editor's caret, scroll position, keyboard and undo history in every mode, and closing it in Split mode falls back to the last single-pane mode (Source or Formatted) instead of always Source. The view-mode control is the last toolbar item to overflow, and Flavor, Settings, Document Info and Writing the first. The Share popover points at the Share button wherever the bar is, and Settings keeps a horizontal bar. Builds now ship from Xcode 27.1 or later. Opening or closing the phone now keeps the same text at the top of the editor when the lines rewrap, the old page folds into the new layout with a Flair mirror fold (a fade with Reduce Motion), and the "/" menu closes and edits are saved as the hinge starts to move. In Split on the inner display, the divider sits on the fold.

### Patch Changes

- 339ffd0: iOS: the document manager's Flair wordmark and pixel speckles now draw on a render thread of their own, so they keep animating while the main thread is busy, such as while a document opens.
- fb07aed: Internal: the iOS editor tests wait for the editor's styling pass after each simulated keystroke instead of a fixed 0.15s, so they no longer fail on a slow CI simulator.
- bbb24cc: Give the Mac document window's menu commands (Format, View mode, Markdown flavour, Export and Copy As, Distraction-Free Writing) closures made once per window instead of on every redraw, so they no longer make the document scene re-evaluate each time the window updates.
- 4147e10: Website: the hero has the same faint pixel speckles as the iPhone and iPad document manager, using Flair's `pixel-speckles` (Flair 0.145.0). They twinkle in the margins around the headline, copy and demo, keep clear of the nav and text, follow light and dark mode, and hold still under Reduce Motion.
- 508b617: Fix the iOS document screen sometimes staying blank, with the app stuck at high CPU, after creating or opening a document (most often on iPhone Duo). The Format and Distraction-Free menu commands were given a new closure on every redraw, which made `DocumentGroup` rebuild the document view in an endless loop. They now get closures made once per document view.

## 1.47.0

### Minor Changes

- e083a9d: The iPhone and iPad document manager now has faint pixel speckles around the "Swash" wordmark: Swash's rounded pixel squares in the brand's pink-to-indigo gradient, twinkling slowly and kept clear of the wordmark and the Create Document button. They use Flair's new `pixel-speckles` effect (FlairEffects 0.145.0), follow light and dark mode, and hold still under Reduce Motion. The wordmark's ribbon no longer draws squashed if its view is resized.

## 1.46.0

### Minor Changes

- bc87432: The "Swash" title on the iPhone and iPad document manager is now the website's hero wordmark: New York Bold with tight tracking in the site's ink colours, with Flair's swash-text ribbon looping through the letters. It follows light and dark mode and Dynamic Type, and shows still under Reduce Motion.

## 1.45.0

### Minor Changes

- ce2d287: The writing partner on iPhone and iPad now draws its edits in the chosen Partner style (Settings › Writing Partner), like the Mac: its cursor, the word it selects and types over, and a Flair treatment on what it changed, in light and dark mode. With Reduce Motion on, each stage holds still and fades.
- 545faa8: Writing partner levels (#229): Off, Copyedit (the default) and Ghostwrite replace Off, Suggest and Automatically, with Suggestions as its own switch for fixes the partner isn't sure of. Spelling, grammar and formatting rules no longer have switches: they're always on and learn from undo, with Curly quotes kept under Typography. Copyedit turns a standalone title line into a heading, Ghostwrite asks Pixerate to rewrite prose in place when you pause, and Edit › Writing Partner Edits lists the partner's Copyedit and Ghostwrite edits this session so you can revert one edit or a whole layer without undoing your typing. Settings on Mac and iPhone/iPad share one five-section layout, and the Partner style preview, now on iOS too, shows the chosen level.

## 1.44.0

### Minor Changes

- 7029114: Ensure the iOS writing partner overlay positions inline notes above the software keyboard inset, refreshes partner cursor and underlines across layout and font-size changes, resets the on-device bandleader session when switching documents, and syncs the active document's Markdown flavor with Writing Partner settings.

### Patch Changes

- 322f33f: Stop opening ordinary GitHub Markdown files as Slack mrkdwn. Flavour detection now counts syntax Slack never uses (`**bold**`, `__bold__`, `[text](url)` links, `#` headings, tables, fenced code with a language) against Slack's signals, ignores anything inside code, and gives the signals Markdown shares with Slack (`*text*`, `<https://…>`, `:emoji:`) less weight. Slack messages with `<url|text>` links, `<@user>` mentions or single-asterisk bold are still detected as Slack.
- 16e630f: Fix iOS keyboard formatting bar and format panel so choosing a list type (bulleted, numbered, or to-do) or heading on an empty line immediately applies and styles the marker with the caret placed after it, and picking the same type again toggles it off (#190).

## 1.43.2

### Patch Changes

- 0a0c557: Shortcuts and AppleScript no longer default to an "Inbox" note: the Inbox template and the "Add to Swash inbox" phrase are gone, and appending needs a document, path or name.

## 1.43.1

### Patch Changes

- 01255c3: Restore the committed build number in Info.plist, which local builds had rewritten during PR merges.

## 1.43.0

### Minor Changes

- f8894eb: iOS: Hide top navigation and toolbar items when Focus Mode is active, showing a compact floating focus control in the top-trailing corner, and hiding the iPad outline sidebar.
- 524f3cb: Add quick-access Markdown character strip (`#`, `*`, `_`, `` ` ``, `>`, `-`, `[`, `]`, `(`, `)`, `|`, `!`, `~`) to the iOS keyboard accessory bar with long-press variants and VoiceOver labels (#191).
- 5e3bb4d: Show the most recently used format commands on the iOS keyboard bar with active selection state, and include all iOS-available format commands in the Aa format panel.
- 04a7ef2: Suggest document titles from headings or first lines when renaming on iPad/iOS and creating notes.
- 32ddc2a: Fold iOS Export menu actions (Export as PDF, Export as HTML, Copy as Rich Text, Copy HTML, and Print) into the document share sheet and remove the separate Export toolbar menu on iPhone and iPad.
- 2c12031: Expand Apple Shortcuts, Siri, Spotlight, Focus Filter, and AppleScript automation with `SwashDocumentEntity` and actions for finding or creating notes, templates, appending under headings or as to-dos, full-text search, HTML and flavor conversion, PDF export, task roll-ups, outlines, and document statistics.

### Patch Changes

- 0ea03a1: Context-spelling eval: list the on-device model's suggestion and confidence for each injected word and for words that weren't injected, and add `--all-candidates` to include corrections below the offer threshold, so the thresholds can be checked against a run (#167).
- 11df6ce: Fix the iPad Swash Pro paywall showing "cancelled" and errors from background refreshes, and say that Quick Note tidy-up is on the Mac.
- 65c0899: Display release version and build number in iOS Settings and keep project MARKETING_VERSION synchronized on release
- 82dae5d: Resolve external file conflicts in folder windows by detecting disk modifications prior to saving and presenting Keep Mine, Keep Theirs, or Save Mine as a Copy options.
- d0b0489: Prevent dropping unsaved edits when saving fails while switching files or renaming in folder windows
- 75ef911: Preserve unsaved edits in folder windows when the selected file is renamed, moved, or deleted externally, tracking renames across the workspace using file resource identifiers and saving unsaved edits back to disk rather than discarding them.
- 4401fc4: iOS and macOS: copy writes semantic HTML and RTF for lists, to-dos, and tables.
- 535319d: Fix iOS insertion cursor collapsing to a dot or stretching unpredictably next to hidden Markdown syntax and headings
- 56b9dee: Ensure unsaved edits in an open iOS document are saved before opening a note from the share extension or external URL, and flush all open documents to disk when the app becomes inactive or enters the background.
- 6bd6ec7: Reorganize iPad document toolbar and sidebar: move Document Info, Settings, and Markdown flavour picker to the sidebar footer, place View Mode in the centre group, and remove the extra trailing Share button.
- 9486b1b: Persist Quick Note drafts to UserDefaults across panel dismissals and app restarts, clearing only upon successful creation or appending.
- a4d3148: Keep source formatting as Markdown when sharing into Swash from Safari, Notes, or Notion.
- 4a6f234: Flush uncommitted Writing Tools edits on window close, app termination, and view dismantle, and clear Writing Tools state that's stuck after AppKit reports the session over.

## 1.42.1

### Patch Changes

- 9758692: Fixes a crash on the iOS Simulator when the editor closed or restyled. Swift 6.2 ran the deinits of main-actor editor classes through `swift_task_deinitOnExecutorImpl`, which aborted. The styler, both editors' coordinators, the preview, the layout manager and the writing partner's classes now have `nonisolated deinit`.

## 1.42.0

### Minor Changes

- e0cbab2: Adds the writing partner to iPhone and iPad. It fixes punctuation, capitals and spelling as you type, in Edit Text and in Source, and each fix is its own undo step that the partner learns from. Suggest mode, marks, the Formatting voice and the pause tier (Pixerate with Swash Pro, or Apple Intelligence on the device) work as on the Mac. Settings › Writing Partner has the same switches as the Mac, and the Writing menu can pause the partner for one document. Suggestions are accepted from the edit menu, or with Tab and Esc on a keyboard. While the partner is on, it turns off the keyboard's own autocorrect, which would fight its fixes. If Pixerate can't be reached within a few seconds, the on-device partner takes the pause, and Pixerate is tried again at the next pause.

## 1.41.0

### Minor Changes

- 7926caf: Adds a Mac App Store build: the `Release-AppStore` configuration and `Swash (App Store)` scheme leave out Sparkle and its update settings, sign with App Store entitlements, and sell Swash Pro through the App Store, so the Mac and iOS apps can ship as one Universal Purchase. PR builds now build and verify it.

## 1.40.0

### Minor Changes

- b1a7aad: Swash Pro can now be bought in the app without a Pixerate account. Settings shows a Support ID for purchases made this way, and signing in to Pixerate is optional. Adds an App Store scheme, entitlements and StoreKit configuration, and moves the store into the PixerateAccount package (0.3.0).

## 1.39.0

### Minor Changes

- 7f4f352: Writing partner: marks what it isn't sure about, to settle when you've finished typing (#128). In Automatically, a correction below its confidence threshold, or with more than one candidate (such as "form" → "from" or "for"), now changes nothing: it leaves a faint dotted underline in the partner's colour, and the status bar shows how many are left ("2 to check"). Typing past a mark neither dismisses it nor counts against it. Review them with Edit › Review What to Check (⌥⌘') or by clicking the count: each shows its candidate in place, Tab or ⌥⏎ accepts it as one undo step, Esc keeps the text as written (and the same word isn't marked again in the document), ⌥⌘] and ⌥⌘[ step between marks and ⇧⌥⌘' shows the other choice. A single mark can be settled by putting the caret in it, from its context menu, or by editing it yourself. Marks come from the on-device and Pixerate spelling (#98, #120), pause-tier grammar (#111) and structure suggestions it isn't sure of (#101), are at most three per paragraph, are never written into the Markdown, and are listed in a "To Check" VoiceOver rotor. Settings › Writing has "Mark what it isn't sure about" (on) and "Announce marks with VoiceOver" (off).

## 1.38.0

### Minor Changes

- 8dac5a1: Writing partner: context-aware spelling on this Mac (#98). When you finish a sentence, Apple's on-device model (macOS 26 with Apple Intelligence) reads that paragraph for misspellings the system spell checker leaves alone and real words used wrongly (form/from, their/there, loose/lose, then/than). Confident corrections play through the partner's cursor without moving your caret, each its own undo step, and undoing one tells the partner the word is right in this document. Less confident ones are only offered, as in Suggest mode, and the least confident are dropped. A word you use more than once in the document is treated as yours and left alone, and case-only changes are left to the Punctuate voice. `scripts/run_context_spelling_eval.sh` scores it on the strip-and-restore corpus with wrong words injected, on a Mac where the model is available.

### Patch Changes

- d7f9388: Product proposal domains: the writing assistant domain now includes `Swash/FormattingVoice.swift` (#113).

## 1.37.0

### Minor Changes

- 0d50d17: Writing partner: a Formatting voice that tidies Markdown once you move on from a block you edited (#113). It renumbers ordered lists, gives a list one bullet and consistent indentation, fixes heading syntax (`#Heading` → `# Heading`, no closing `#`s or full stop), collapses runs of blank lines and spaces, removes trailing spaces (keeping two-space line breaks), puts a blank line around headings, lists, quotes and code blocks, widens code spans and emphasis that split a word (`` `hell`o `` → `` `hello` ``), removes stray spaces inside `** … **`, keeps one emphasis marker per document, normalises task boxes, realigns table columns and turns a bare URL on its own line into an autolink. It never touches the block the caret is in, or code, math, HTML or front matter, and each fix is its own "Formatting" undo step that learns from ⌘Z. Each rule has a switch in Settings › Writing › Formatting; in Source view it's off unless "Also in Source view" is on. The website now lists Formatting as shipped.

## 1.36.0

### Minor Changes

- Agent tools: several MCP agents can edit a document at once. Each agent has its own cursor, drawn in its own colour with its name, which moves with everyone's edits. Positions an agent read before another edit are mapped forward, or refused with a clear conflict error when they overlap it (`revision` in results, optional `baseRevision` argument). Each agent edit is its own undo step, named after the agent.

## 1.35.0

### Minor Changes

- Agent tools: an MCP agent's caret, selection and name tag now show inline in the macOS editor, and the text it changes is briefly tinted. The agent keeps its own insertion cursor (starting at yours), so its edits and `set_selection` no longer move your caret or selection, and your typing keeps the agent's cursor in place.

## 1.34.1

### Patch Changes

- 63dd67d: Share the on-device LanguageModelSession across pauses within the same document to use its session memory and cached context. The session is never shared between documents, is dropped when the document changes or the partner is paused, starts again after a few exchanges or when its context window fills (retrying that pause once), and is never asked to answer two pauses at once.

## 1.34.0

### Minor Changes

- 518431b: iOS editor: the edit menu offers Code Language inside a fenced code block (keeping the selection), code-language badges and "/" block-menu chips get pointer hover effects and an accessibility hint, and on iPad the "/" block-menu popover can be driven from a hardware keyboard (Up/Down to move, Return to insert, Escape to close).
- 1986339: Bring Focus Mode, Typewriter Scrolling, Distraction-Free Writing, iCloud conflict resolution, and folder note navigation to iPhone and iPad (#57).
- 0ba7b39: Adopt SwiftUI dynamic previews (`#Preview` and `@Previewable`) across macOS and iOS views, adding reusable `PreviewModifier` and sample document helpers.
- 0087448: Writing partner: on by default for new installs, introduced in place the first time you edit a document with a sample fix and a choice of Automatically, Suggest or Not now. The partner does nothing until that introduction is answered, and when you're signed in it says that the paragraph you pause on is sent to Pixerate. Upgrading keeps your setting (a partner that was off stays off and isn't asked again). Pause it for the current document with Edit › Pause Writing Partner (⌥⌘P); the first time you undo one of its fixes, a quiet reminder says how.

## 1.33.2

### Patch Changes

- 344bc28: Use PixerateMarkdown 0.82.0, which now provides the Confluence and Jira image paste conversion (`HTMLToMarkdown.convert(_:sourceURL:)`), `FormatCommandEdits.activeLink` and `MarkdownSyntax.url`, and drop Swash's local copies in `PixerateMarkdownExtensions.swift`. The paste checks now run against the package.

## 1.33.1

### Patch Changes

- c2ff25e: Embedded MCP server fixes: `tools/list` always lists every document tool, so agents that connect before a document is open (or while a read-only one is in front) can still edit; tool calls without a `document` go to the most recently active window instead of the last-opened one; write tools on a read-only document explain why they failed; and Copy MCP Config adds `"type": "http"`, which Claude Code needs.
  
  Also: a listener that fails to start (port in use) is released and shows why, and changing settings retries it; Settings flags an out-of-range port; unknown paths return 404 before authentication and a bad token returns 401 with `WWW-Authenticate` (compared in constant time); and the server negotiates MCP 2025-06-18 and checks `MCP-Protocol-Version`.
- b04f208: The embedded MCP server now comes from PixerateCore (editor 0.81.0), shared with other Pixerate apps, instead of Swash's own copy. Agents see the same tools and documents. The default port is now 4478, so it no longer clashes with `pixerate-mcp-bridge` on 4477. If you already turned the server on without choosing a port, Swash keeps 4477 so your copied MCP config still works. `list_documents` now also gives a read-only document's reason.

## 1.33.0

### Minor Changes

- d9b8e5a: Add hybrid GenUI Markdown block support (`stats`, `callout`, `actions`, `chart`, `tree`, `orgchart`, `proposals`, `form`) and permission-gated sandboxed `WKWebView` widgets (`widget` / `genui-widget`) across Edit Text, Preview, and AgentBridge MCP discovery.

## 1.32.0

### Minor Changes

- 739a6d6: Replace the external `pixerate-mcp-bridge` client with an embedded Streamable HTTP MCP server (`http://127.0.0.1:4477/mcp`) in Swash, and update Settings › Agents with a one-click Copy MCP Config button.

## 1.31.0

### Minor Changes

- fece983: Writing partner: a Grammar voice. Doubled words and "a"/"an" are fixed on device as you type; agreement and tense, and missing words, are corrected on a pause through the bandleader (Apple Intelligence or Pixerate). Each rule has a switch in Settings › Writing and learns from ⌘Z, and the pause-tier rules stay off for languages the provider doesn't support.

### Patch Changes

- 5b0a8d9: Contributor guidelines ask for SwiftUI dynamic previews (`#Preview`, `@Previewable`, `PreviewModifier`) on new or changed views.
- 12f3de2: Expand iOS `PreviewSnapshotTests` to render additional SwiftUI views (`FormatPanel`, `IOSOutlineList`, `IOSDocumentInfoView`) into `docs/previews/`.

## 1.30.0

### Minor Changes

- eba8da2: Writing partner (subscription, through jazz): spelling uses your vocabulary and team terms. Certain spelling, wrong-word and team-term suggestions play through the partner's cursor at once; uncertain ones are offered as suggestions. Accepting, editing, undoing or dismissing a suggestion is reported back so the partner learns.

## 1.29.0

### Minor Changes

- 709056f: Swash is scriptable with AppleScript on macOS: create a note, open Quick Note, count words and format Markdown. Automation with AppleScript and Shortcuts is documented in `docs/AUTOMATION.md`.
- 90c25e2: Formalise the `WritingPartner` protocol for the fast-tier text duet and resolve Swift 6 actor-isolation warnings across the writing partner, bandleader, and Slack Markdown parser.

### Patch Changes

- 2c91d18: Compact the Writing settings tab by collapsing learned rules into a disclosure group, shortening verbose section footers, and capping the tab height with scrolling.

## 1.28.2

### Patch Changes

- bee8662: Internal: Dependabot no longer proposes TypeScript major updates for the site until Astro's Svelte integration supports them.

## 1.28.1

### Patch Changes

- dcd83c6: Writing partner: dashes and ellipses are on, and learn from you like the other fixes (undo one straight away and the partner does it less), rather than being switches in Settings. Curly quotes stays a switch, off unless you turn it on.

## 1.28.0

### Minor Changes

- 8bfc78c: Add the Chat voice (`ChatVoice`) for the Slack mrkdwn flavour in the writing partner: fix apostrophes, capital `I` and spelling while leaving lowercase starts, message ends, `ok`, `lol` and other chat conventions, `:emoji:` shortcodes and Slack syntax (`<@user>`, `<#channel>`, `<!here>`, `<url|label>`, `*bold*` / `_italic_` / `~strike~` markers) untouched. Track learning stats separately for Chat and Punctuate, and show the active voice in Settings › Writing.
- 34d817c: iOS: the formatting bar above the keyboard is Liquid Glass and scrolls sideways, so no button is cut off on smaller iPhones. A new Aa button swaps the keyboard for a format panel with text styles, inline formats and block types, as in Notes. Inline formats appear directly in the edit menu instead of under Format. The "/" block menu uses glass chips. On macOS 26 the bubble menu uses Liquid Glass.
- 46f6859: iPad: the document outline is now a system sidebar (a split view column) with the standard sidebar button, full height beside the document, in place of the custom column under the toolbar. iPhone keeps the Outline button and sheet.
- 735e8ec: Writing partner: its fixes are now drawn with Flair's text treatments, and there's a new look. When a fix lands, a thin ribbon sweeps under the changed word and curls up past its end, then dissolves (a soft lilac in Dark Mode). Settings › Writing has a Partner style picker with a live preview, so you can go back to the soft sweep or choose another style. The partner's cursor has no name tag, and a word it's about to fix is no longer swept first and then selected, which looked like the same highlight twice. Under Reduce Motion every style holds still and fades. Swash now uses Pixerate's editor package 0.73 and Flair 0.135.
- acdaf64: Optional Pixerate account sign-in (Settings › Account on the Mac, Settings on iPhone and iPad), for the coming writing partner's server features. Swash still works fully without an account. Nothing is sent unless you're signed in and a feature that uses the server is on, and the README's privacy notes say what is sent.
- b9ab72a: The writing partner's server features are now part of Pixerate Pro instead of using Fuel. Settings shows your plan (Basic, Pro, or Pro granted by Pixerate) instead of a Fuel balance, and on Basic offers Pixerate Pro through the App Store, with Restore Purchases and Manage Subscription. Swash refuses writing-partner requests on Basic before sending anything. App Store purchases use StoreKit 2 and are verified by the Pixerate server. Updates PixerateAccount to 0.2.
- ee4c98d: Quick Note tidy-up, with Pixerate Pro: when you pause or save a Quick Note, Pixerate proposes a tidier version (a list, a heading, tasks, consistent dates), previewed as a diff. Accept it as one undo step, or dismiss it and the note stays as it was. Turn it off in Settings › Writing.
- e826632: Writing partner: "Correct spelling" is now on by default whenever the partner is on, rather than following macOS's "Correct spelling automatically". The partner also fixes more as you type: `ok` → `OK`, `id like` → `I'd like` and `ill be` → `I'll be` (but not "the id field" or "I feel ill"), and a comma before "but" when it starts a new clause ("It works, but it's slow"). Each of these is a rule you can turn off in Settings › Writing.
- 9e7a700: Writing partner: its cursor now types each fix the way a person would. It selects the word, types the new one over it, then highlights what changed for a moment. Each word it changes is its own undo step, so ⌘Z takes back one correction at a time and teaches the partner only about that one. You can keep typing while it works. The playback comes from Pixerate's editor package (0.70), so Swash and the other Pixerate editors show agents' edits the same way.
- ba8dd8f: Writing partner: a limited on-device tier with Apple Intelligence (macOS 26 and later). When you pause and Pixerate isn't answering (signed out, or on the Basic plan), Apple's on-device model reads the paragraph you just finished, holds back punctuation where it would be wrong (a poem, a list of fragments), and may suggest that some lines are a list or a heading. Nothing leaves your Mac, and it reads only that paragraph.
- 8bbe7bb: Writing partner, first part (Mac): turn on "Fix punctuation as I type" in Settings › Writing and Swash fixes small things as you finish each word: `i` → `I`, missing apostrophes (`dont` → `don't`), a capital to start a sentence, and a full stop or question mark when you leave a blank line after a one-line paragraph. Each fix is its own undo step; undoing a kind of fix twice in a row stops it, and Settings shows what it has learned. Code, math, HTML, links' addresses and tables are never changed, and it all runs on your Mac. Off by default.
- 3afceb7: Writing partner: "Correct spelling" (Settings › Writing). While the partner is on, it does the autocorrecting in place of macOS's own: misspellings are fixed the way the system's spell checker would, through the partner's cursor and as part of the same undo step. Undoing a spelling fix leaves that word alone in the document. The switch starts out matching your Mac's "Correct spelling automatically". macOS text replacements keep working, and the partner still adds its capital or apostrophe when a replacement got there first (`teh` → `The`).
- dad4331: Add Suggest mode to the writing partner, offering punctuation and spelling fixes in place without changing the document until accepted by keyboard (Tab or ⌥⏎), pointer click, VoiceOver rotor, or the Edit menu.
- 7715098: Writing partner: curly quotes, dashes and ellipses (Settings › Writing › Typography). In prose only, never in code, math or links: straight quotes and apostrophes become curly, `--` and `---` between words become en and em dashes, and `...` becomes an ellipsis. Each is off unless you turn it on, because it changes the characters in your Markdown file.
- 569685a: Writing partner:
  - `its` becomes `it's` when the next word shows it should (`its really`, `its a`, `its going`), and stays before a noun or adjective (`its colour`, `its own`).
  - A soft sweep shows each word or line being checked.
  - The partner's own purple cursor selects what it fixes just before the change appears, then fades.
  - With Reduce Motion on, fixes appear at once, with no sweep.

### Patch Changes

- 264f35e: Update the Pixerate editor package (the Markdown engine, PixerateMarkdown and PixerateCore) from 0.9.0 to 0.67.0. Among other fixes, it builds with Xcode 26.3, which rejected 0.9.0.
- 8c6e25f: Fix the Build & Release workflow hanging for 6 hours in package resolution: the private sticker pack is now injected only for the iOS App Store archive, after the open-source macOS release is built and published. Also harden the CI signing keychain and add job and build-step timeouts.
- 9ce1d59: - **Links (iOS):** tapping a link while editing places the caret and offers Open Link in the edit menu, instead of the system link menu.
  - **Sheets (iOS):** Settings, Document Info and Outline no longer show a stray back chevron.
  - **Tables (all platforms):** table text follows Settings › Text Size (and Dynamic Type on iOS) and matches the body text on iOS.
- 7746c95: iOS: the document toolbar uses standard controls. The view-mode switch is a glyph button (tap toggles Source and Formatted, hold for every mode) instead of a squashed segmented control, Markdown Flavor is a submenu, and Share sends the document file, so the share sheet shows its thumbnail and name instead of a generic text icon.
- 95ca79d: Swash has a website: swash.pixerate.com, built from the new `site/` folder and published automatically from `main`. It follows your system's light or dark appearance, and its screenshots come straight from the app. In the app itself, the `-appearance light|dark` launch argument now fixes the appearance for one launch, which the screenshot scripts use (the older arguments stopped forcing Dark Mode in macOS 27).
- e6f7b6c: Remove unused legacy `icon.png` from repository root
- 9a6f1a3: Website: the hero demo no longer switches looks part-way through on a first visit (it now waits for the effects library before it starts), the ribbon only appears once a fix has landed and not while the word is still being typed, and the headline shows as plain text while the window is being resized. The app's writing partner gets the same change: its ribbon no longer starts while a word is still being typed (Flair 0.135.2).
- 231450a: Site: Tailwind CSS 4 (through its Vite plugin), with TypeScript kept at 6 until Astro's Svelte integration supports 7.
- 0285c69: Add 1024×1024 social media avatar icon (`brand/swash-avatar-1024.png`) inset for circular crops and document its generation in `docs/APP_ICON.md`.
- 23864a6: Add the writing partner strip-and-restore evaluation (`Tests/WritingPartnerEval`, `scripts/run_writing_partner_eval.sh`) with a Markdown and Slack corpus, deterministic stripper and seeded typo injector, manual-clock typing replay harness, per-rule and overall precision/recall/F1 scorer, Markdown diff report, checked-in baseline (`Tests/WritingPartnerEval/baseline.json`), CI regression check, and unclosed protected-context guards while typing front matter, link/image destinations, reference definitions, and table rows.
- c140abb: Writing partner fixes:
  - Each line is now a sentence: a line starts with a capital, and Return at the end of a line of four or more words adds its full stop or question mark (no blank line needed).
  - Return finishes a word, so the last word on a line is fixed too.
  - Fast typing no longer skips fixes.
  - macOS inline predictions are off while the writing partner is on, because together they could corrupt a word (`dont't`).
  - "Fix punctuation as I type" is a switch.
  
  Also:
  - Sign-in no longer crashes, because PixerateAccount is updated to 0.1.1.
  - The MCP bridge says how to start it when nothing is listening.
- b0cded5: Docs: a "What the writing partner sends" page, for each of its tiers: what leaves your Mac, when, and what Pixerate keeps.
- d1ec6bf: Writing partner: its punctuation, casing, apostrophe and spelling rules now come from Pixerate's editor package, where every Pixerate editor shares them. Nothing changes in what it fixes.

## 1.27.2

### Patch Changes

- 6c5902c: Fix the preview cutting off the start and end of documents with long paragraphs, most visible in Quick Look. The preview now measures its content at the width it is shown, so the whole document scrolls into view with its top and bottom padding.

## 1.27.1

### Patch Changes

- 3bc8302: Releases now archive the iPhone and iPad app after the macOS release, and upload it to TestFlight when App Store Connect API secrets are set (see docs/RELEASING.md). Without them, the archive is an unsigned check that the iOS release build works.
- 605175a: Agent tools now read and format Slack documents as Slack mrkdwn: `format_text` writes `*bold*`, `_italic_`, `~strike~` and `<url|text>` links instead of GitHub Markdown, and `get_text`'s plain text, HTML and blocks parse Slack syntax. Also removes unreachable string-based formatting code from the Mac editor.

## 1.27.0

### Minor Changes

- 39bdfb2: Add the Swash Stickers iMessage app on iOS, with the Pixerate sticker sets listed in Settings. Official App Store builds include the proprietary PixerateStickers artwork; open-source builds use an MIT-safe stub at `Packages/PixerateStickers` that needs no private credentials, and don't ship the sticker pack or show the Settings section.

## 1.26.1

### Patch Changes

- 5e22fad: iOS: documents now scroll under the navigation bar, so the header is transparent with the Liquid Glass scroll-edge effect instead of opaque. The folder-access banner sits in the bar area as a glass panel.

## 1.26.0

### Minor Changes

- 0440cb6: Slack mrkdwn documents get the full editor on iPhone and iPad: Formatted mode is now Edit Text, and the formatting bar and edit-menu formatting write Slack's own syntax (`*bold*`, `_italic_`, `~strike~`, `` `code` ``, code blocks, quotes and `<url|text>` links). Slack text is parsed onto the shared Markdown model, so the Mac's Edit Text, bubble menu and Format menu use the same path, replacing the Mac's separate Slack styling; Slack documents now restyle incrementally while typing.

## 1.25.0

### Minor Changes

- c114839: On iPhone and iPad, the edit menu offers Open Link when the selection or caret is in a link, and table cells are edited in a text view that shows bold, italic, inline code and links formatted as you type, as on the Mac.

## 1.24.0

### Minor Changes

- 9336802: AI agents can now read and edit open documents on macOS through the Pixerate MCP bridge (`pixerate-mcp-bridge`), with the same tools as the Pixerate editor: `get_text`, `find_text`, `insert_text`, `replace_text`, `replace_range`, `replace_selection`, `set_selection`, `format_text` and `set_block_type`. Positions are offsets into the Markdown source, every change is one undo step, and read-only documents only offer the read tools. Turn it on in Settings › Agents (off by default), with the bridge's token; the tab shows the connection status.

### Patch Changes

- 278bfb7: Add `SwashiOSTests`, simulator tests for the iOS Edit Text editor (restyling, raw ↔ storage offsets, structural editing, block decorations and the clipboard), and run them in the PR build.

## 1.23.0

### Minor Changes

- d5cebfa: iPhone and iPad: heading outline (a sheet on iPhone, a sidebar column on iPad), Document Info with word count and reading time, Export as PDF or HTML through the share sheet, Print, Copy as Rich Text and Copy HTML, and Typography and Colours in Settings (font, text size, line width and theme), applied to Formatted, Source and the preview on top of Dynamic Type.

## 1.22.0

### Minor Changes

- edefa31: The iOS and iPadOS formatting bar, edit menu and Format menu now read their commands, labels, order, groups and shortcuts from the shared format manifest, like the Mac's Format and bubble menus. The edit menu's Format submenu offers the bubble-menu commands that apply to the selection, including headings and block formats, and the iPadOS Format menu no longer shows Mac-only commands that did nothing on iPad.

## 1.21.2

### Patch Changes

- 2d06317: Fix `icon_ios_1024.png` in `AppIcon.appiconset` so the iOS app icon renders instead of appearing black.

## 1.21.1

### Patch Changes

- 23d6a93: Update repository URLs, Sparkle appcast feed URL, and release download prefix to `Pixerate/Swash`.

## 1.21.0

### Minor Changes

- 6171810: Update the Swash app icon to align with the Pixerate brand palette and loose pixel motif, add `docs/APP_ICON.md`, and migrate bundle, pasteboard, attachment, and App Group identifiers from `com.surrealroad` to `com.pixerate`.

## 1.20.0

### Minor Changes

- a119514: Formatted mode on iPhone and iPad is now the full Edit Text editor, as on the Mac. You edit the text in place with its Markdown syntax hidden: headings, emphasis, links, quote and alert boxes, lists with bullets and tap-to-toggle checkboxes, code blocks with language badges, rules, images, editable tables and rendered math and Mermaid diagrams. Return, Backspace and Tab work on lists, the formatting bar and edit menu apply formatting in place, and edits restyle only the blocks they change. Slack mrkdwn documents still show the read-only preview in Formatted mode.
- 191cd50: The iPhone and iPad editor gains the rest of the Mac's editing interactions. You can tap a code block's language badge to choose its language. Typing "/" at the start of an empty line offers block types: a menu at the caret on iPad, or a bar above the keyboard on iPhone. Table cells can be edited in place, moving between cells with Tab or the keyboard toolbar. Copying from the editor puts rich text and the Markdown source on the clipboard, and pasting rich text from other apps converts it to Markdown.
- aa38505: Swash on iPhone and iPad now works with the rest of the system. `swash://new` and `swash://open` links, the Quick Note widget and the Create Markdown Document shortcut open their note directly, even with another document open. Other apps can share text or links to Swash with "Save to Swash", and the note opens the next time you switch to Swash. The share button no longer crashes on iPhone. On the Mac, Finder thumbnails for Markdown files no longer crash.
- c03772b: On the Mac, File › Open Folder… (⇧⌘O) opens a folder of Markdown files in one window. The first file opens straight away, and a sidebar lists the others so you can switch between them. Edits are saved automatically. Files that are added, renamed, deleted or changed in other apps show up right away, and the New File button adds a Markdown file to the folder.
- 020e073: Swash now builds for iPhone and iPad as well as the Mac, as a first step towards a universal app (see `docs/UNIVERSAL_PLAN.md`). On iOS and iPadOS you can open and create Markdown documents from the Files browser and switch between Source, Formatted (read-only for now) and, on iPad, Split views with synced scrolling. The Source editor continues lists and handles Backspace and Tab like the Mac editor, has a formatting bar above the keyboard and formatting actions in the edit menu, and supports the Format menu on iPad. The Mac app is unchanged.

### Patch Changes

- 95a0e45: Pasting from Confluence or Jira now keeps images. They paste as links to the page's attachments; the images used to be dropped.
- 629bb6d: Moved folder access (security-scoped bookmarks), the default Markdown app prompt and the editor/preview scroll helpers into a reusable local Swift package, `Packages/MacAppKitExtras`. Folders granted earlier stay granted; the app behaves as before.
- 3b36421: The heading outline is now a proper sidebar. In document windows the toolbar splits at its edge instead of running the title across it, and you can resize it. In folder windows the outline is a third tab in the sidebar, next to Files and Search. View ▸ Show Outline (⌃⌘S) switches to it.
- The iPhone and iPad editor and preview now share the Mac's latest rendering: syntax highlighting for 26 languages, the updated paragraph spacing, and Mermaid diagrams shown as images in Edit Text.

## 1.19.1

### Patch Changes

- f106ab2: The Markdown engine (parser, preview and export renderer, HTML paste conversion, code highlighting, and the formatting and editing commands) now comes from the shared `PixerateMarkdown` package in the Pixerate editor repo instead of Swash's own copy. Editing, the Preview, Quick Look and export behave as before.

## 1.19.0

### Minor Changes

- 7045fa1: Adopt the shared `@pixerate/markdown-conformance` package. The Format menu, keyboard shortcuts, bubble menu labels and code-block languages now come from its format-command manifest (generated into `FormatManifest.generated.swift`), and its editing corpus runs against Swash in `scripts/run_conformance_tests.sh` and the PR build.
  
  Editing fixes found by the corpus:
  - Leaving a list or quote with Return on an empty item now adds a blank line, so the next paragraph no longer joins the list.
  - Tab on a list item that can't be nested no longer inserts a tab character.
  - Nesting a numbered item starts the nested list at 1, and moving it back out renumbers it after its parent.
  - Adding, editing or removing a link keeps the selection on the link text.
  - Format ▸ Code Block (⌥⌘C) on a caret wraps the whole line and keeps the caret; inside a code block it removes the fences. Formatting commands that don't apply inside code (bold, italic, strikethrough) do nothing there.

## 1.18.0

### Minor Changes

- d6f45aa: Add typography settings (Settings › Appearance): a system, serif (New York) or monospaced font, a text size with View › Bigger (⌘+), Smaller (⌘−) and Actual Size (⌘0), a readable centred column or full width, and accent themes (Graphite, Ocean, Forest, Rose and Paper) that follow Light and Dark Mode. Changes apply live to Edit Text, Edit Markdown and the Preview of open documents; Quick Look keeps the standard look.

## 1.17.0

### Minor Changes

- 0e74962: Syntax highlighting for many more code languages. A new built-in tokenizer colours JavaScript, TypeScript, Python, Swift, Go, Rust, Ruby, Java, Kotlin, C, C++, C#, Objective-C, PHP, Scala, Dart, SQL, Bash/shell, HTML, XML, CSS/SCSS, JSON, YAML, TOML/INI, Markdown and diff (with common aliases such as `js`, `ts`, `py`, `sh`, `zsh`, `yml`, `c++` and `cs`), including block comments, multi-line, template and triple-quoted strings, numbers, keywords, types and built-ins. The same colours, adapted for Light and Dark Mode, are used in Edit Text, the Preview and Quick Look, and exported HTML and PDF colour code too. The code-language menus list the new languages.

## 1.16.0

### Minor Changes

- 31f9a14: Folder windows now work like a notes workspace. The sidebar shows subfolders as a collapsible tree, and a filter field narrows it by file name. Search (⇧⌘F) looks through the text of every note in the folder and lists each match with its line. Choosing a match opens the note with the match selected. Clicking a relative link to another Markdown file, or a `[[wiki link]]` naming a note, opens that note in the same window. You can rename a file or folder, move it to the Trash (after confirming) or show it in Finder from the sidebar's context menu. Hidden folders, `.git`, `node_modules` and build folders are skipped, and very large folders are listed only up to a limit, so they stay fast.
- c03772b: On the Mac, File › Open Folder… (⇧⌘O) opens a folder of Markdown files in one window. The first file opens straight away, and a sidebar lists the others so you can switch between them. Edits are saved automatically. Files that are added, renamed, deleted or changed in other apps show up right away, and the New File button adds a Markdown file to the folder.

## 1.15.1

### Patch Changes

- d704ab3: Size table columns to fit their content and only display add row/column controls when focused while preserving layout space

## 1.15.0

### Minor Changes

- 007c708: Add images by dragging them onto a document or pasting them, including screenshots. Swash copies the image into an `assets` folder beside the document and inserts a relative `![](assets/…)` link; images already in the document's folder are linked where they are. The folder can be changed (or left empty to use the document's own folder) in Settings › General › Images. If Swash doesn't have permission to write to the folder, it asks for access first. An untitled document has to be saved before a screenshot can be pasted into it.
- a4d06c7: Export and print documents. File › Export as PDF… and Export as HTML… save the document as it looks in the Preview, with math, Mermaid diagrams, alerts, footnotes and images included. HTML exports are a single self-contained file. File › Print… (⌘P) prints it, and Edit › Copy as Rich Text and Copy as HTML put the whole document on the clipboard for Mail, Pages or Google Docs.
- 52f24eb: New writing modes in the View menu on the Mac. Focus Mode (⇧⌘D) dims everything except the paragraph or sentence you're writing (choose which under Focus On). Typewriter Scrolling (⌃⌘T) keeps the line you're typing in the middle of the window. Distraction-Free Writing (⌃⇧⌘F) goes full screen, hides the toolbar, outline and status bar, and centres the text in a readable column; press Esc to leave it.

### Patch Changes

- db72882: Showing or hiding the outline sidebar now widens or narrows the window by the sidebar's width, so the document keeps its width and stays in place, as it already does when switching to and from Split view.
- cf772aa: The README's screenshot now shows Swash in Light or Dark Mode to match the reader's system, with the outline, a callout, a table, math and a Mermaid diagram, and the feature list covers exporting, printing, writing modes and adding images.

## 1.14.5

### Patch Changes

- d1ca2b6: Rewrite the README for people using Swash rather than building it: it now leads with what Swash does, lists its current features and keyboard shortcuts, explains how to install it, and previews the iPhone and iPad app. Release and code-signing notes moved to `docs/RELEASING.md`.

## 1.14.4

### Patch Changes

- f3af456: Restore the original thin line thickness for horizontal dividers (thematic breaks) in the formatted editor.

## 1.14.3

### Patch Changes

- c166ff3: Fix vertical alignment of checkboxes, bullet/numbered list markers, and alert callout icons to align accurately with the text baseline and cap height.

## 1.14.2

### Patch Changes

- 4e4c975: Improve vertical rhythm and text spacing in formatted editor mode:
  - Add generous paragraph spacing before and after headings
  - Increase line spacing and paragraph spacing for body text and list items
  - Reduce contrast and add balanced padding for horizontal rules (thematic breaks)
  - Refine block quote, alert callout, and code block vertical margins
  - Update GFM editor snapshot baselines

## 1.14.1

### Patch Changes

- 4c92adb: Increase text line height and reduce divider contrast in preview mode for a more comfortable and elegant reading rhythm.

## 1.14.0

### Minor Changes

- fe835ff: Render Mermaid diagrams as inline image attachments and use system accent color for inline code:
  
  - Formatted view collapses Mermaid fenced code blocks into an interactive image attachment showing the rendered diagram (or placeholder while rendering) rather than displaying source code text and fences beneath it.
  - Selecting, cutting, copying, or deleting the diagram operates like inline images, preserving the raw Markdown when copied or edited.
  - Raw mode (Source view) retains direct plain text editing of Mermaid code blocks.
  - Inline code text in formatted mode and preview view now uses the system accent color (`NSColor.controlAccentColor` / `Color.accentColor`) instead of hardcoded purple.

## 1.13.0

### Minor Changes

- ae37e74: Fix editor issues in the shipping version and add missing controls:
  
  - The cursor is an arrow over the bubble menu and the editor margins.
  - Clicking an image in the Formatted view selects it and shows an image bubble menu: alt text, size presets (written as `<img width>`), Replace…, Show in Finder and Copy Path.
  - The View menu lists Formatted (⌘1), Source (⌘2) and Split (⌘3).
  - Callouts get their own bubble menu context with a type menu (Note, Tip, Important, Warning, Caution, Plain Quote, Remove Callout), plus a Format ▸ Callout submenu. Removing the quote from a callout no longer leaves `[!NOTE]` behind.
  - Callouts and quotes in the Split preview draw their bar the full height of the box, and the preview re-measures when the divider moves.
  - Clicking into a table cell clears the editor's text selection, no longer shifts the table, and is faster (measured table height, cached cell parses, fewer notifications, tables kept while typing after them).
  - To-do items in the Formatted view use native macOS checkboxes.
  - Footnotes: Format ▸ Insert Footnote, a "/" menu item and a bubble menu button add a numbered footnote; clicking a reference jumps to its definition and back; the bubble menu can jump to or delete a footnote.

## 1.12.1

### Patch Changes

- 909c90f: Align app icon squircle to standard macOS Human Interface Guidelines (824×824 px on 1024×1024 grid) with subtle drop shadow

## 1.12.0

### Minor Changes

- 93b031e: Math editing: inside `$…$`, `$$` blocks and math code blocks, typing `{` inserts a matching `}` (wrapping any selection), and typing `}` steps over an existing one. After a backslash, the system completion shortcut (Esc or ⌥Esc) lists KaTeX commands such as `\frac`, `\alpha` and `\rightarrow`.
- 93b031e: Translate: the formatting bubble has a Translate button for selected text. It opens the system translation popover, and Replace puts the translation into the document as a single undoable edit. Markdown syntax in the selection isn't sent for translation, and formatting within the replaced text isn't kept.

### Patch Changes

- 93b031e: Performance: formulas waiting to render are typeset together and captured in one snapshot (up to 16 at a time) instead of one snapshot each, so documents with a lot of math show their formulas sooner.
- 93b031e: Performance: the formatting bubble finds code blocks and code spans once per document change, instead of rescanning the document several times each time it updates.
- 93b031e: Performance: while you type, Swash no longer looks for a link under the caret after every keystroke. That check scanned the whole document and was the main cost of typing in Source and Slack modes. The bubble menu for a link now appears once typing pauses.

## 1.11.0

### Minor Changes

- 6b144c8: Editor: the system find bar (⌘F, with incremental search) is now enabled. Writing Tools leaves code, math, HTML, front matter, tables and images untouched, and Swash holds off restyling and saving until a rewrite finishes. VoiceOver gets Headings, Links and Tables rotors for moving around a document.
- 6b144c8: Outline and statistics: a heading outline sidebar (View ▸ Show Outline, ⌃⌘S) follows the caret and jumps to a heading when you click it. The status bar now counts only the text readers see. Click the count to switch between words, characters, characters without spaces, paragraphs and reading time; with text selected it shows "selected of total". Format ▸ Insert Table of Contents adds a linked list of headings. The Edit menu gains Copy Heading Link (⌃⌘C), Copy as Markdown Link and Copy File Path.
- 6b144c8: Quick Note, importing and safer opening:
  
  - **Quick Note:** a floating panel opened with a global shortcut (⌃⌥⌘N by default, changeable in Settings), an optional menu bar item, or the Quick Note shortcut. It saves a note as a new document or appends it to the last document you used. Settings can also turn on Open at Login.
  - **Import:** File ▸ Import… (⇧⌘I) converts Word, RTF, HTML and OpenDocument files into new Markdown documents.
  - **Reopen:** File ▸ Reopen Closed Document (⇧⌘T) brings back recently closed files.
  - **Opening files:** requests are gathered together, and Swash asks before opening more than ten at once. A file that can't be opened gets a specific reason: missing, a folder, no permission, too large, or not text.
  - **File types:** `.mkd`, `.mdwn`, `.mdtext`, `.mdtxt` and `.rmd` now open as Markdown, and UTF-16 and legacy-encoded files are decoded instead of rejected.
  - **iCloud conflicts:** a banner offers to choose which conflicting version to keep, and keeping another version can be undone.

## 1.10.3

### Patch Changes

- 1f0b69a: Performance: typing does less work per keystroke. The editor parses each revision once and shares that parse with styling, link detection, the bubble menu and Backspace/Enter handling, and it skips rebuilding the document when SwiftUI only echoes back its own edit. Tables cache their Markdown. Images are cached by path and modification date instead of being reread and rescaled on every restyle, so typing next to an image is about 4× faster. Backspace in an ordinary paragraph no longer parses the whole document. Saved folder permissions are resolved when first needed, once each, which fixes access handles accumulating with every render. The scroll position is only restored after full restyles, so it no longer fights autoscroll while typing.
- 1f0b69a: Performance: an unsaved window no longer looks up its document on every update.
- 1f0b69a: Performance: the window no longer checks the folder permissions of every linked image on every keystroke (it rechecks once typing pauses, and straight away when the file moves or access is granted), the share icon is drawn once, and finding the document's title stops at its first heading.
- 1f0b69a: Performance: the Split view preview no longer rebuilds and re-measures the whole document on every keystroke. It updates once typing pauses, and only the blocks that changed are re-rendered, which uses about 4.5× less CPU while typing on a 900-line document.
- 1f0b69a: Performance: Quick Look previews read at most the first 256 KB of a file, noting when a preview is cut short, and decode and parse it in the background. They show math and Mermaid source instead of starting WebKit, so the Quick Look extension no longer bundles KaTeX, Mermaid and their fonts (about 6 MB). Finder thumbnails read only the first 4 KB of a file.
- 1f0b69a: Performance: typing inside a formula or Mermaid diagram no longer queues a render of every intermediate state, since each block's newest request replaces its older queued one. Renders for views that have gone away are dropped, and finished renders are announced in batches rather than one at a time, so opening a document with many formulas restyles it a few times instead of once per formula.
- 1f0b69a: Performance: scrolling no longer looks up links or recomputes the selection on every frame; it just moves the bubble menu. In Source and Split modes, typing no longer restyles the whole document on every keystroke.
- 1f0b69a: Performance: Slack-formatted documents are restyled once typing pauses (after about 0.1 s) instead of after every keystroke, since Slack styling always covers the whole document.
- 1f0b69a: Performance: editing a table cell no longer makes the next keystroke restyle the whole document, rebuild every table and reload every image.
- 1f0b69a: Add a performance audit (`docs/PERFORMANCE_AUDIT.md`) covering per-keystroke editor work, the preview, image loading, the Markdown parser, math and Mermaid rendering, and the extensions, with a phased improvement plan.

## 1.10.2

### Patch Changes

- 24168d9: Performance: finding code blocks and code spans, which the editor does on styling passes, is about 20% faster.
- 24168d9: Performance: the Markdown parser is about 20% faster on ordinary documents, and inputs that used to take time proportional to the square of their length (long runs of unmatched `*`, `_`, `&` or `<`, many `[` before links, long lists of reference definitions, deeply nested quotes) now parse in linear time. Checking block formats on a long selection is about 40× faster.
- 24168d9: Performance: tables, HTML blocks, link definitions and image titles are parsed without compiling a regular expression each time, and detecting a document's Markdown flavor when it opens examines only its first 32 KB, with patterns compiled once.

## 1.10.1

### Patch Changes

- 85ea2e0: Remove the "Metadata extraction skipped" build warnings from the QuickLook, Share and Thumbnail extensions by skipping App Intents metadata extraction for targets that don't use App Intents.

## 1.10.0

### Minor Changes

- 0fadaf6: Move Markdown flavor switching from the toolbar dropdown to Format ▸ Markdown Flavor. When switching changes the text, Swash asks whether to keep the formatting (rewriting the Markdown for the new flavor) or keep the raw text unchanged. Switching flavor, including the rewrite, can be undone with Edit ▸ Undo.

## 1.9.0

### Minor Changes

- 9afcba8: Redesign the Settings window in the modern macOS style. It now has General and Updates tabs in the toolbar, and each tab uses grouped form sections with explanatory footers. The Updates tab also shows the current version.

## 1.8.6

### Patch Changes

- 4f04726: Publish releases with an up-to-date GitHub release action, removing the last warning from release builds. The app itself is unchanged.

## 1.8.5

### Patch Changes

- 28ccd83: Clear the warnings from release builds. The Quick Look, Thumbnail, Share and Widget extensions now report the same version number as the app, deprecated APIs have been replaced, and CI now builds with a toolchain that supports Swash's macOS 15.7 minimum.

## 1.8.4

### Patch Changes

- 10ec240: Make the window toolbar match Finder and other system apps. The Source, Formatted and Split buttons are now a single segmented control that marks the current view with a gray highlight instead of a solid blue fill, and the title now sits in the same row as the toolbar, which uses the standard larger controls.

## 1.8.3

### Patch Changes

- b4b1493: Keep scrolling the preview when a scroll starts over a table or code block. Vertical scrolls now move the page instead of getting stuck on the block, while sideways scrolls still pan wide tables and code.

## 1.8.2

### Patch Changes

- 5ac4735: Make scrolling in split view smooth. The editor and preview now stay in step without re-parsing and re-laying out the whole preview on every scroll frame, and the preview reuses its parse when the text has not changed.

## 1.8.1

### Patch Changes

- d2421b9: Inline math in Preview headings now renders at the heading's size instead of body size.

## 1.8.0

### Minor Changes

- 55708a3: Render math and Mermaid diagrams offline with bundled KaTeX and Mermaid. In the Preview and Quick Look, `$$` blocks, inline `$…$` math and ```` ```mermaid ```` code blocks are typeset or drawn as images. Edit Text shows the rendering under the editable source, keeps the last good result while you type, and shows KaTeX or Mermaid errors inline.

## 1.7.0

### Minor Changes

- 67bc3d2: Rendering parity and extensions:
  
  - **Inline HTML** renders in both Edit Text and the Preview:
    - keycaps (`<kbd>`), sub- and superscript (`<sub>` / `<sup>`), highlight (`<mark>`), underline (`<u>`, `<ins>`) and strikethrough (`<s>`, `<del>`);
    - bold, italic, small and code tags.
  
    Paired tags are hidden in Edit Text like Markdown markers. Inline `<img>` tags show as images and respect their `width`, and `<br>` breaks the line in the Preview.
  - **HTML blocks in the Preview**:
    - `<details>` / `<summary>` render as a collapsible disclosure with the Markdown inside it.
    - Image-only HTML (README badges, centred screenshots) renders the images at their `width`, wrapping in rows.
    - Other HTML blocks are converted to Markdown and rendered.
    - Bare wrapper tags and HTML comments are no longer shown as raw text.
  - **Math**: `$…$` inline math and `$$` display-math blocks are recognised, so formulas are no longer mangled by Markdown formatting. A `$` before a digit ("$5 and $10") stays plain text. Edit Text shows the TeX source in a math style with a MATH badge on display blocks, and the Preview shows a readable Unicode rendering (Greek letters, sub- and superscripts, fractions, roots, operators and arrows).
  - **Alerts in Edit Text** show their icon beside the title, as in the Preview.
  - **Code block badges** no longer overlap long first lines of code.
  - **Faster typing in long documents**: Edit Text now restyles only the blocks an edit changes, instead of the whole document. Keystrokes in a 2,250-line document with tables and images take about 20 ms, down from about 70 ms.

## 1.6.0

### Minor Changes

- dd0df18: Notion-style structural editing in the editor:
  
  - **Enter** continues bullet, numbered (following items are renumbered), to-do and quote lines, and splits an item at the caret. Enter on an empty item outdents a nested item, or leaves the list or quote.
  - **Tab / ⇧Tab** nest and un-nest list items under their previous sibling.
  - **Backspace** at the start of a heading, list item or to-do removes its marker, and at the start of a quoted line removes one quote level.
  
  - **Caret movement** skips hidden Markdown markers. ← / → move one visible character per press, and clicking at the start of a heading or list item places the caret on its text rather than inside the hidden marker.
  
  - **Keyboard shortcuts and a new Format menu**:
  
    | Shortcut | Action |
    | --- | --- |
    | ⌘B / ⌘I / ⌘E | Bold / italic / inline code |
    | ⌘⇧X | Strikethrough |
    | ⌘K | Add, edit or remove a link |
    | ⌥⌘1–3 / ⌥⌘0 | Heading 1–3 / paragraph |
    | ⇧⌘8 / ⇧⌘7 / ⇧⌘9 | Bullet / numbered / to-do list |
    | ⇧⌘. | Quote |
    | ⌥⌘C | Code block |
  
    Shortcuts also work with only a caret.
  
  - **Clickable to-do checkboxes**: clicking a checkbox in Edit Text checks or unchecks the item.
  
  - **Rich paste**: in Edit Text, text pasted from web pages, Google Docs, Pages, Word or TextEdit is converted to Markdown, keeping bold, italic, strikethrough, code, links, images, headings, lists, to-dos, quotes, code blocks and tables. Text copied from code editors keeps its indentation, and Paste and Match Style still pastes plain text.
  - **Copy and paste between Swash documents** is exact, tables and images included.
  
  - **"/" block menu**: typing `/` at the start of an empty line or list item in Edit Text opens a menu that inserts a block:
    - text or Heading 1–3;
    - bulleted, numbered or to-do list;
    - quote or callout;
    - code block, divider or table.
  
  - **Code block language badge**: fenced code blocks in Edit Text show their language in the top-right corner. Click the badge to choose another language.
  
  Code blocks are never affected, and every change can be undone.

## 1.5.0

### Minor Changes

- e688b5f: Edit Text, the Preview pane, Quick Look and table cells now all render Markdown from one new CommonMark 0.31.2 + GitHub Flavored Markdown parser (`Swash/Markdown/`), so the editor and the preview agree. The parser records the exact source range of every node and syntax marker.
  
  - Supports nested emphasis, backslash escapes, emphasis spanning lines, reference links, `<…>` autolinks, linked images (README badges), nested and multi-paragraph lists, code blocks inside list items, nested blockquotes, ordered task items, GitHub alert titles, footnote references and YAML front matter.
  - Bold and inline code inside headings keep the heading size, in both panes.
  - The Preview renders soft line breaks as spaces (CommonMark), hides raw inline HTML tags (`<br>` becomes a line break), and shows front matter as a metadata box.
  - Styling large documents is faster.
  - The bubble menu works from the same parse:
    - Removing bold, italic, strikethrough or code deletes exactly that span's markers, even when the caret is inside it or the span is nested.
    - Formatting across an existing span merges into it instead of producing broken markers.
    - Lists and headings inside quotes stay quoted (`> - item`), and quoting a heading keeps it a heading.
    - Reference links, autolinks and nested formatting inside links are detected, edited and removed correctly.
    - Context detection understands lists inside quotes, headings inside quotes and alerts.
  - Slack mrkdwn documents keep their existing styling and bubble-menu behaviour.
  - The parser passes all 652 CommonMark spec examples and all 50 GFM extension examples (`./scripts/run_commonmark_spec.sh`).

### Patch Changes

- a92b58b: Fix the release build on the CI toolchain (macOS 15.2 SDK). The editor no longer overrides `NSTextBlock.drawBackground`, whose signature differs between SDKs; indented code, quote and alert backgrounds are now painted by the layout manager. Pull requests now run an app build on the release toolchain.

## 1.4.2

### Patch Changes

- 8149498: Add a WYSIWYG "Edit Text" mode audit and gap analysis (`docs/WYSIWYG_AUDIT.md`) with a reproducible editor/bubble-menu/performance probe harness (`Tests/EditorAudit/`), and document new testing gotchas.
- 7c357b0: Fix WYSIWYG "Edit Text" data-corruption and performance bugs (audit Phase 0):
  
  - Bubble-menu actions no longer edit the wrong text when an image, table or link appears earlier in the document. Editor selections are now mapped between text-storage and raw-markdown offsets.
  - Bubble-menu actions are applied as minimal edits on the text view, so they can be undone with ⌘Z.
  - An image inside a table cell no longer deletes text after the table.
  - Untouched tables keep their original markdown instead of being re-formatted on every keystroke.
  - Styling is ~500× faster on large documents: code regions are located once per pass instead of once per match.
  - Code spans of any backtick length and indented code blocks render correctly, and their contents are no longer interpreted as markdown.
  - Bubble menu:
    - recognises `~~~` code blocks, `1)` ordered lists and task items;
    - no longer treats prose containing `|` as a table;
    - fixes toggling `_italic_` off;
    - trims whitespace from selections before wrapping;
    - formats multi-line selections per line;
    - places code fences on their own lines;
    - removes duplicate dropdown chevrons.

## 1.4.1

### Patch Changes

- fd4b48d: Add specialized Antigravity workspace skills for build/test workflows, changeset management, headless snapshots, and App Sandbox handling. Deduplicate repository agent guidelines.

## 1.4.0

### Minor Changes

- 3dacd09: Re-enable macOS App Sandbox with runtime folder permission prompts and persistent security-scoped bookmarks for document assets.

## 1.3.3

### Patch Changes

- 67e1f8b: Fix relative inline image preview in formatted editor by disabling App Sandbox on the main Swash target to permit reading sibling directory assets

## 1.3.2

### Patch Changes

- c194542: Fix inline image preview resolution in formatted editor by tracking baseURL updates and window lifecycle representedURL fallbacks

## 1.3.1

### Patch Changes

- d2a5ccd: Improve headless test snapshot renderer to capture full height of AppKit NSTextView attachments and content

## 1.3.0

### Minor Changes

- eaae2a8: Support GitHub Flavored Markdown (GFM) footnotes and images across the block parser, Formatted mode editor, preview pane, and Quick Look plugin.
  
  - **Footnotes**:
    - Parsed multi-line continuation footnote definitions and inline references `[^label]`.
    - Hoisted footnote definition blocks to the bottom of the document in Preview and Quick Look with visual separator, anchor targets, and return links `↩`.
    - Styled footnote definitions and references with hanging indents and subtle muted typography in Formatted mode.
  - **Images**:
    - Implemented `ImageTextAttachment` with reverse markdown serialization in Formatted editor mode (`NSTextView`).
    - Added strict document-relative and local path resolution without recursive directory scanning.
    - Implemented aspect ratio scaling, tooltip alt/title display, and placeholder badges for missing or remote resources.
    - Added full GFM spec test suites and automated snapshot rendering for footnotes and images.

## 1.2.1

### Patch Changes

- cfdbf0a: docs: update sample preview to showcase task lists and thematic breaks

## 1.2.0

### Minor Changes

- 9dadde2: Achieve full feature parity with GitHub Flavored Markdown (GFM) Specification:
  - Parser: Add support for link reference definitions, arbitrary fence lengths (backticks and tildes), ATX closing hashes, Setext headings, thematic breaks with mixed characters/spaces, list marker variations (`-`, `*`, `+`, numbered), and pipe handling inside code spans in tables.
  - Formatted Editor: Render continuous alert callout blocks, Setext headings with hidden delimiter lines, thematic break divider rules, interactive checkbox markers with custom tint, and expanded underscore-based inline emphasis.
  - Preview & Quick Look: Add base URL resolution for document-relative assets and hide link reference definition blocks.
  - Test Suite: Add comprehensive GFM compliance fixture suite and headless snapshot renderer covering 40 spec cases across 7 categories.

## 1.1.3

### Patch Changes

- a7be6b4: Add automated GFM spec compliance testing and headless visual snapshot test harness for Tables and Task Lists.

## 1.1.2

### Patch Changes

- b5be2cf: Update AGENTS.md to mandate maintaining and checking GOTCHAS.md for issues, pitfalls, solutions, and workarounds.

## 1.1.1

### Patch Changes

- e346b21: Refine release workflow sequence to commit and push version bumps and assets prior to creating GitHub releases.

## 1.1.0

### Minor Changes

- d1de8bb: Mandate and configure Changesets for versioning and change tracking across the repository.
