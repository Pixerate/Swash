# Reading and Writing: Implementation Plan

How to build principles 1, 2, 3, 5 and 6 of [READING_AND_WRITING.md](READING_AND_WRITING.md) (PR #290) on macOS and iOS. Principle 4 (Source/Formatted in both states, no Split) is separate work; this plan assumes Split is removed first or alongside, and says where the two meet.

**Status:** built. PRs 1–11 are merged (#293, #303, #338, #339, #349, #355, #359, #360, #362, #365, #369, #372 and #373). The items marked out of scope below are still open.

## Where things stand

| Area | macOS | iOS |
| --- | --- | --- |
| Document screen | `ContentView` (one per `DocumentGroup` window; `FolderWindowView` swaps files through `documentID`) | `IOSContentView` (one per `DocumentGroup` scene) |
| Formatted editor | `SwashTextView` (`NSTextView`, `isStyled: true`) | `StyledTextView` / `StyledUITextView` (`MarkdownEditingTextView`) |
| Source editor | `SwashTextView` (`isStyled: false`) | `SourceTextView` |
| Styling | `MarkdownEditorStyler`, shared by both platforms | same |
| Quick Look, Split, export | `MarkdownPreviewView` (SwiftUI blocks); export and print go through HTML (`DocumentExporter`, `swash-export.*`) | `MarkdownPreviewView` in Split only; no Quick Look preview extension |
| Writing aids | `focusMode`, `focusUnit`, `typewriterScrolling` are `@AppStorage` (`WritingDefaults`); distraction-free is `@State` per window | same keys; Focus Mode also hides the navigation bar, the outline and most toolbar items (`.toolbar(distractionFree \|\| focusMode ? .hidden : .visible …)`, `if !focusMode` in `IOSContentView` and `IOSDocumentToolbar`) |
| Formatting bar | `BubbleMenuView` over a selection (`bubbleMenuOverlay`) | `GlassAccessoryBar` as the text view's `inputAccessoryView` (`installFormattingBar(enabled:)`) |
| Writing partner | `WritingPartnerSession` driven by `textDidChange`; introduction on the first edit (#112) | same session through `IOSWritingPartnerHost` |
| New documents | `DocumentGroup(newDocument: SwashDocument())`; `NewDocumentSeed` (Quick Capture, services, `swash://new`); `FolderWorkspace` creates `Untitled.md` | `DocumentGroup(newDocument:)`; `DocumentOpener.createDocument` (`swash://new`, Create Note, share-extension inbox) |

There is no `DocumentCreation` type on `main`; creation is spread over the paths in the last row. Step 1.3 proposes one.

The Formatted view in the app is already the TextKit editor on both platforms (the default `ViewMode` is `.preview`, which shows the styled editor). So the reading view inside the app can be the editor itself, made read-only, and the switch to writing becomes a flag change rather than a change of renderer. That is the core of the plan.

## 1. Reading and writing state (principle 1)

### 1.1 The model

```swift
enum DocumentActivity: Equatable { case reading, writing }

enum WritingTrigger { case caret, typing, paste, drop, command, checkbox, tableCell, newDocument, agentEdit }

@Observable @MainActor
final class DocumentActivityModel {
    private(set) var activity: DocumentActivity
    /// Read-only documents (a locked file, a version being browsed) never enter writing.
    let canWrite: Bool
    /// The writing aids for this document while it's being written (section 4).
    var aids: WritingAids

    var isWriting: Bool { activity == .writing }

    /// One way only: there is no `enterReading()`.
    @discardableResult func enterWriting(_ trigger: WritingTrigger) -> Bool
}
```

- New file `Swash/DocumentActivity.swift`, compiled for both platforms.
- **Owner:** `ContentView` and `IOSContentView` hold it as `@State`. It isn't `@SceneStorage` or `@AppStorage`: closing and reopening a document starts again in reading, and so does a scene that the system restores after the app was terminated (the caret and keyboard aren't restored either).
- **Reaching the editors:** the content views already hand a controller to the text views (`SwashEditorController`, `IOSEditorController`). The controller gets a reference to the model, so the text views can ask `isWriting` and call `enterWriting` without new bindings through `SwashTextView`/`StyledTextView`.
- **Folder windows:** `ContentView` gets a new model when `documentID` changes, since switching files there is opening another document.
- **Folding an iPhone Duo, size-class changes, rotating:** the model lives in `IOSContentView`, above `EditorViewRetainer`, so it survives the text view moving between hosts (#65). `SizeClassContinuityTests` gains an assertion for this.
- **Read-only documents:** `ContentView(isEditable: false)` creates the model with `canWrite: false`; triggers do nothing there, as typing into a locked document does today.

### 1.2 What switches reading to writing

Every trigger calls `enterWriting` first and then does what it would have done anyway, so the keystroke, paste or command isn't lost.

| Trigger | macOS | iOS |
| --- | --- | --- |
| Placing a caret | In reading the `NSTextView` is `isEditable = false` (selection still works). `mouseDown`/`mouseUp` in `SwashTextView`: a single click that ends without a drag, not on a link or attachment, enters writing, sets `isEditable = true` and puts the insertion point at `characterIndexForInsertion(at:)`. Drags, double and triple clicks select and stay in reading. | `isEditable = false`, `isSelectable = true`. A tap recogniser on `MarkdownEditingTextView`, active only while reading, maps the tap to `closestPosition(to:)`, enters writing, sets `isEditable = true`, sets the selection and calls `becomeFirstResponder()`. Long press and the selection handles stay in reading. Link taps keep opening links. |
| Typing on a hardware keyboard | `keyDown` in reading: printable characters, Return, Tab and Delete enter writing and are passed on through `interpretKeyEvents`; arrows, Page Up/Down, Home/End and ⌘-shortcuts behave as they do in a read-only view. | `pressesBegan` on the text view: the same split. The read-only text view must be first responder to get presses; spike whether a non-editable `UITextView` keeps first responder without a selection, and if not, add a `UIKeyCommand` catcher on the hosting controller. |
| Paste, drop | `NSTextView` disables Paste when not editable: validate `paste:`/`pasteAsPlainText:` as enabled in reading, and enter writing before calling `super`. Dropping text into the view is the same. | `canPerformAction(#selector(paste(_:)))` returns true in reading when the pasteboard has text or images; `paste(_:)` enters writing first. Drops through `UITextDropDelegate`. |
| Format and insert commands | All of them go through `handleFormatCommand(_:)` (`ContentView` and `IOSContentView`), reached from the Format menu (`formatCommandHandler`), keyboard shortcuts and the editor's own `onFormatCommand`. That one function enters writing, makes the editor first responder and keeps the selection. | same |
| Ticking a task checkbox | It edits the file, so it enters writing, without raising the keyboard (see open question 6). | same |
| Editing a table cell | Enters writing as the cell takes focus (`InteractiveTableView(isEditable:)` is false while reading). | same |
| Replace in Find & Replace | Enters writing; Find alone doesn't. | same |
| An edit by Pixie or another agent | Enters writing without focusing the editor (open question 4). | n/a |

Where a trigger has no selection to act on (a keystroke or an insert command after only scrolling), the caret goes to the start of the first fully visible line, so nothing scrolls. Typing over a selection replaces it, as in any editor.

**Not triggers:** scrolling, selecting, copying, Look Up, Find, the outline, following a link, opening or closing a Duo, switching between Source and Formatted (the state carries over), Settings changes, and an external change to the file being reloaded.

### 1.3 New documents open for writing, with the editor focused

Add `Swash/DocumentCreation.swift` as the one place that knows a document was just created, folding in what `NewDocumentSeed` does on the Mac.

- **macOS**
  - `DocumentGroup` untitled documents: `fileURL == nil` when `ContentView` first appears means new, so the model starts in writing. Restored untitled windows count as new as well, which is right: there is nothing saved to read.
  - `NewDocumentSeed` (Quick Capture, Services, `swash://new`) creates untitled documents, so it's covered by the same rule; its seed claim (`claimSeededTextIfNeeded`) stays.
  - `FolderWorkspace`'s new `Untitled.md` registers its URL with `DocumentCreation`; `ContentView` claims it once by `documentID`.
  - Focus: when `WindowAccessor` reports the window, `window.makeFirstResponder(textView)` with the caret at the end of any seeded text.
- **iOS**
  - `DocumentGroup(newDocument: SwashDocument.new())`: `SwashDocument` gets a stored `isNew` flag that isn't encoded, set by `new()` and false from `init(configuration:)`. **Spike first:** whether `DocumentGroup` on iOS hands the view the in-memory new value, or writes the file and reads it back (in which case `isNew` is lost). If it's lost, open question 2's recommendation (empty documents open for writing) covers the case on its own. *Spike result (PR 7):* it writes the file first: `IOSContentView` gets `Documents/Untitled.md` with empty text, so the empty-document rule covers it and there is no `isNew` flag (GOTCHAS #147).
  - `DocumentOpener.createDocument` (`swash://new`, the Create Note shortcut, share-extension notes) registers the file URL with `DocumentCreation` before `open(_:)`. `IOSContentView` claims it by `fileURL`, once, and registrations expire after a minute so a stale one can't make a later reopen start in writing.
  - Focus: `becomeFirstResponder()` once the text view is in a window and the scene is foreground-active (`didMoveToWindow` plus `scenePhase == .active`), so the keyboard comes up. With a hardware keyboard only the caret shows. On iPad with several scenes, only the scene that opened the document takes focus.

## 2. Reading keeps to a minimum (principles 2 and 6)

| Element | While reading | Where |
| --- | --- | --- |
| Caret and keyboard | Editors are read-only (`isEditable = false`, still selectable), so there is no insertion point and no keyboard. Same in Source. | `SwashTextView`, `StyledTextView`, `SourceTextView` |
| Formatting bar (iOS) | `installFormattingBar(enabled: formattingEnabled && isWriting)`, so an iPad with a hardware keyboard doesn't float the bar either. The empty-line insert affordance (`StyledTextView` `showEmptyLineInsertAffordance && parent.formattingEnabled …`) also requires writing. | `MarkdownEditingTextView`, `StyledTextView` |
| Bubble menu (macOS) | `bubbleMenuOverlay` shows only while writing. Selecting text in reading shows no menu; the context menu keeps Copy, Look Up, Share, and its Format items enter writing. | `ContentView` |
| Focus dimming, typewriter scrolling | `WritingOptions` is built from the model: `focus` and `typewriter` are nil/false while reading. The readable column from Settings › Appearance applies in both states, so it never reflows at the switch. | `ContentView.writingOptions`, `IOSTypographySettings.writingOptions(…)` |
| Writing partner | `WritingPartnerHost` gains `isWriting`; `WritingPartnerSession` does nothing (no introduction, sweeps, marks or suggestion prompts) unless it's true. Its status items (the Mac's paused and marks buttons, iOS `partnerPaused`) and Partner Edits are writing-only. Changes the person didn't make (reloading an external change, agent tools, AppleScript, intents) never count as the first edit for the introduction. | `WritingPartnerSession`, `WritingPartnerHost`, `IOSWritingPartnerHost`, `ContentView` status bar, `IOSDocumentToolbar` |
| Spelling and grammar marks | The system's checking is off while reading, and any underlines already drawn are cleared: on the Mac `isContinuousSpellCheckingEnabled` and `isGrammarCheckingEnabled` (today `SwashTextView` turns spelling on unconditionally); on iOS `spellCheckingType = .no`, with a redraw so existing marks go. Entering writing turns checking back on as the settings say. Underlines change colour, not layout, so they can appear at the switch (principle 3). The writing partner's own marks follow the row above. Which marks show while writing is decided separately: the system's marks only when the writing partner is Off. | `SwashTextView`, `MarkdownEditingTextView` (`StyledTextView`, `SourceTextView`) |
| Writing menu (Focus, Typewriter, Distraction-Free) | Disabled, showing the state it will start with. | `WritingModeCommands`, the iOS Writing menu |
| Toolbar | Reading keeps the title, outline, find, share, the Source/Formatted switch and the overflow. On iOS, writing-only items (the Writing menu, partner pause, insert) appear when writing starts; the bar's height must not change. On the Mac, writing-only items stay in the toolbar but are disabled while reading, so the toolbar doesn't reshuffle under the first click. | `IOSContentView.toolbar`, `IOSDocumentToolbar`, `ContentView` toolbar |

### Distraction-free replaces "Focus Mode hides the bar" on iOS

- `.toolbar(distractionFree || focusMode ? .hidden : .visible, for: .navigationBar)` becomes `.toolbar(activity.isWriting && distractionFree ? .hidden : .visible, …)`.
- The outline gates (`outlineVisible && !distractionFree && !focusMode`) drop `focusMode`.
- `if !focusMode` comes out of `IOSContentView.toolbar` and `IOSDocumentToolbar`: Focus dimming no longer changes the toolbar at all.
- The floating control at the top right shows only in distraction-free, and merges today's two controls: Exit Distraction-Free plus the focus options menu (`focusControl`).
- Distraction-free is only offered while writing (the command's `DistractionFreeToggle` is disabled in reading on both platforms).

## 3. Reading looks like Quick Look, and the switch doesn't jump (principle 3)

### Options

| | Option | Parity with Quick Look | Jump at the switch | Cost |
| --- | --- | --- | --- | --- |
| A | Reading is the TextKit editor, read-only. Quick Look moves onto the same styler (a read-only text view styled by `MarkdownEditorStyler`). | By construction: one renderer. | None from rendering: the switch is `isEditable`. | Quick Look extension work: memory and time for large files (the 256 KB cap helps), attachments (tables, images), the same math and Mermaid fallback as today (no WebKit in the extension). The extension already compiles most of the `Swash` folder (synchronized group with exceptions), so the styler is likely available; to confirm. |
| B | Reading is `MarkdownPreviewView`; writing is TextKit. Make the two match, and map the scroll position at the switch. | Quick Look already uses it. | Unavoidable for wrapped paragraphs: SwiftUI `Text` and TextKit break lines and space paragraphs differently. A crossfade only hides it. | Every styling change made twice, forever; anchor mapping; still visible jumps. |
| C | One SwiftUI renderer for everything. | Yes | n/a | Not editable; rewrite of the editor. Out of scope. |
| D | A's in-app half now (reading is the read-only editor), Quick Look moved later; in between, parity tests hold Quick Look to the editor. | Converges, with a measured gap meanwhile. | None. | A, in stages. |

**Recommendation: D, ending at A.** The switch is free of reflow as soon as reading is the read-only editor (PR 3), which is where most of the value is. Quick Look then follows in its own PRs, behind a spike. Split removal (principle 4) takes `MarkdownPreviewView` out of the app; it stays for export only until HTML export is matched to the styler too (out of scope here).

### Typography in Quick Look

Quick Look can't read the app's Settings › Appearance (GOTCHAS #43). Give the app and the Quick Look extension a shared App Group suite; the app mirrors the `EditorTypography.Keys` values into it whenever they change, and the extension reads them, falling back to `EditorTypography()`. That decides "how reading follows Settings › Appearance": reading in the app and in Quick Look both follow it.

### What can still move at the switch, with one renderer

1. **`isEditable` on `UITextView`** can reset the selection and scroll a range into view. Save `contentOffset` before the change and restore it after; the spike in PR 3 measures whether it's needed.
2. **Typewriter insets.** Typewriter adds half a screen above and below the text (`updateWritingInsets` on the Mac; content insets on iOS). Turning it on at the switch would move the text by that inset. Adjust the scroll origin by the inset change in the same pass, and don't centre the caret on entry: centring starts with the first edit or caret move after it, scrolling smoothly.
3. **Focus dimming** changes only colour, not layout. Fade it in over about 0.2 s (`CATransition` fade on the Mac, a cross-dissolve on iOS) rather than snapping.
4. **The keyboard** (iOS) changes the bottom inset; the system scrolls only if the caret would be hidden, which is expected.
5. **Toolbar items** must not change the bar's height (iOS) or reshuffle the toolbar (Mac): see section 2.
6. **Tables** must lay out the same size whether `InteractiveTableView` is editable or not.
7. **Markers**: the styled editor hides syntax markers whatever the caret does. If it ever reveals them around the caret, that must not happen at the moment of entry.

Distraction-free hides the bar and so moves the text, but only when the person asks for it. That's why it isn't applied automatically on entry (section 4).

## 4. Writing aids belong to writing (principle 5)

- **Per document, seeded from the last choice.** `DocumentActivityModel.aids` (focus unit or none, typewriter) is copied from `WritingDefaults` when the document enters writing. Turning an aid on or off changes this document and writes the default, so it's the starting point next time. Other open documents keep their own state.
- **Quick to change while writing:** the existing shortcuts stay (⇧⌘D Focus, ⌃⌘T Typewriter, ⌃⇧⌘F Distraction-Free) on the Mac and on iPad with a keyboard; on iOS, the Writing menu in the toolbar (writing only) and the overflow.
- **Distraction-free is not applied on entry.** It hides the interface and moves the text, and on the Mac enters full screen, so applying it on the first click would break principle 3. It stays per window, chosen while writing.
- **Settings › Writing** keeps the Focus and Typewriter switches, relabelled as what writing starts with.

### Migration

- **Defaults:** keep the keys `focusMode`, `focusUnit` and `typewriterScrolling`; their meaning becomes "what writing starts with". No data migration. Someone with Focus Mode on now reads undimmed and gets dimming on their first edit, which is the intent.
- **iOS:** Focus Mode no longer hides the bar or the outline. The changeset for that PR says so, and points to Distraction-Free Writing.
- **Intents** (`docs/AUTOMATION.md`, `SwashAppIntents.swift`). Parameter names and `SwashFocusUnitOption` raw values stay as they are, since saved shortcuts refer to them.
  - `SetWritingModeIntent` sets the starting point and applies it to open documents that are being written; it doesn't move a document from reading to writing.
  - `OpenDocumentIntent`: `focusMode` and `typewriterScrolling` become options for that document's writing aids, applied when it enters writing, instead of overwriting the defaults. Add an optional `startWriting` parameter ("Open for Writing", default off) for shortcuts that open a document to write in it.
  - `SwashFocusFilterIntent` (Focus Filter): today it overwrites the person's own choice and never restores it. Store its values in separate keys that override the starting point while the Focus is on, and clear them when it ends. Check what the system passes when a Focus ends (it may call `perform()` with default values) before relying on it.
  - Update the tables in `docs/AUTOMATION.md` and the writing-modes row of `docs/UNIVERSAL_PLAN.md`.

## 5. Open questions, with recommendations

1. **How the writing aids group together.** Keep three switches (Focus dimming with its unit, Typewriter, Distraction-Free), grouped in one Writing menu, each with its own shortcut. Drafting, revising and checking use different combinations, and one switch with options adds a step to each change. Revisit once the per-document state has been used for a while.
2. **Empty existing documents.** Open for writing, with the editor focused. There is nothing to read, and it also covers new documents on iOS if `DocumentGroup` reads them back from disk (step 1.3). "Empty" means no characters other than whitespace.
3. **Reading on the Mac.** No insertion point. Selection, Copy, Find, Look Up, Services and dragging text out all work. A plain click enters writing at the click; a drag, double click or triple click selects and stays in reading; typing over a selection replaces it and enters writing.
4. **Pixie.** Stays available while reading: asking about a document is part of reading. When Pixie (or another agent) changes the text, the document enters writing, because edits are writing, but the editor isn't focused and the keyboard doesn't come up.
5. **Automation.** As in section 4: `SetWritingModeIntent` sets the starting point, `OpenDocumentIntent` options apply when that document starts writing plus a new optional `startWriting`, and the Focus Filter becomes a temporary override that doesn't overwrite the person's choice.

Raised by this plan:

6. **Checkboxes.** Ticking a task box is an edit, so the document enters writing, without the keyboard (dismissing the keyboard doesn't send a document back to reading either, so writing without a keyboard is already a state).
7. **Read-only documents** (locked files, versions being browsed) stay in reading; editing triggers do nothing, as today.
8. **Restored scenes** start in reading; only a new or empty document starts in writing.

## 6. Overlapping issues and PRs

| Item | What it assumes | Decision for this plan |
| --- | --- | --- |
| PR #279: pre-warm the on-device `LanguageModelSession` on document open and window or scene activation | Every open document is about to be written in. | Warm when a document **enters writing**, and on window or scene activation only if that document is already being written. Opening a document to read never warms the model. If #279 lands first, PR 9 moves its document-open hook to `enterWriting`; if PR 9 lands first, #279 hooks `enterWriting` instead of document open. Its existing checks (mode not Off, not paused, introduction answered, supported language) stay. |
| Issue #269: the writing partner's mode in the Mac's default toolbar and the iOS Writing menu | Partner controls are always on screen. | The mode belongs with the other writing controls. On iOS, the Writing menu only appears while writing, so the mode can go there as proposed. On the Mac, the mode goes in Edit › Writing Partner (disabled while reading) and is available as a toolbar item through Customise Toolbar, but isn't in the default toolbar: reading's toolbar stays minimal, as principle 4 already does for the view switch. #269's rule that Settings and the menus don't duplicate each other is unaffected. |
| Issue #271 section 4: Find without Replace in a read-only "Preview" mode | There's a read-only Preview mode. There isn't: Formatted is editable today, and reading is a state, not a mode. | Find works while reading, in Source and Formatted, and doesn't switch anything. The find bar can show its Replace field while reading; doing a replace (one or all) enters writing first, as in section 1.2. #271's section 4 should be replaced by this. |
| Issue #65: a two-pane inner display on the iPhone Duo, built on Split | Split stays. | Split is removed (principle 4). On the inner display the second pane is the outline sidebar, which the regular-width `NavigationSplitView` already gives, beside one editor. #65's other parts stand, and gain one more thing to keep across folds: the reading or writing state (PRs 1 and 5 test it). |
| Issue #154: selection-anchored inline comments | Comments are added in the editor. | Commenting is a reading and reviewing activity, and comments don't change the Markdown (they're stored beside it). So selecting text and adding, reading, replying to or resolving a comment works while reading and doesn't switch to writing. Comment highlights look the same in both states, so they don't move at the switch. Accepting a comment's suggested change is an edit and enters writing. |
| Issues #59 and #39: iOS Quick Look | iOS will have Quick Look extensions. Today it has none (dropped, GOTCHAS #35). | Until #59 is settled, principle 3 on iOS means the in-app reading view only, and that's met by construction (it's the editor). If #59 brings the iOS extensions back, build the preview on the TextKit styler from PR 11, not on `MarkdownPreviewView`, so the two platforms don't end up with different Quick Look renderers. Thumbnails are out of scope. |
| Split removal keeping `MarkdownPreviewView` "for the reading view" | The reading view will be `MarkdownPreviewView`. | That type isn't the reading view in this plan: reading is the read-only TextKit editor (section 3, option D). Keeping the type is still right for now, because the Mac's Quick Look extension and export (`DocumentExporter` parses through `MarkdownPreviewView.parse`) use it until PR 11. Split removal should just not build anything new on it. |

## 7. Sequence of PRs

Each PR has a changeset and follows AGENTS.md: the Mac build, the iOS tests, and the iPhone, iPad and iPhone Duo checks (closed, open, half open, and across opening and closing) for anything visible. Until PR 6, every document still starts in writing, so the earlier PRs change no behaviour except where stated.

| # | PR | Behaviour change | Tests |
| --- | --- | --- | --- |
| 1 | `DocumentActivityModel` and `WritingTrigger`; the content views own one and hand it to the editor controllers; it starts in writing everywhere. | None | Unit tests: one-way transitions, `canWrite: false` ignores triggers, a new model on `documentID` change; `SizeClassContinuityTests` checks the state survives a fold. |
| 2 | Writing aids and the iOS interface follow the model: `WritingOptions` from the model, distraction-free replaces Focus hiding the bar and outline, `if !focusMode` toolbar gates removed, merged top-right control, Writing menu disabled while reading. | iOS: Focus Mode stops hiding the bar and outline. | `FocusModeToolbarTests` rewritten for the new gates; `WritingOptions` is plain while reading; the Mac `WritingModeCommands` disabled state. |
| 3 | Reading in the editors: `isEditable` off, formatting bar, bubble menu and empty-line affordance off, read-only tables. Spikes: `UITextView` offset across `isEditable`, first responder for presses. | None yet (still starts in writing); can be tried with a debug default. | iOS `EditorHarness`: no first responder, no accessory view while reading. Mac `InteractionRunner`: a read-only view selects and copies. |
| 4 | Triggers on the Mac: click, keys, paste, drop, format and insert commands, checkbox, table cell, Replace. | None by default | `InteractionRunner`: a click enters writing at the click; a drag selection doesn't; ⌘V in reading pastes; a Format command enters writing and keeps the selection; arrows and Find don't switch; Replace does. |
| 5 | Triggers on iOS: tap, presses, paste, drop, commands, checkbox, table cell. | None by default | `EditorHarness`: a tap enters writing, becomes first responder with the caret at the tap; a long press doesn't; hardware key insertion; paste. `SizeClassContinuityTests`: writing survives folding. |
| 6 | No jump at the switch: inset compensation for typewriter, no centring on entry, focus fade-in, offset restore. Then existing documents open for reading. | **Existing documents open for reading.** | `ReadingWritingSwitchTests` on both platforms: scroll a long fixture to the middle with Focus and Typewriter on, enter writing by click/tap, and assert the scroll offset and the frames of the visible lines are unchanged within 0.5 pt. |
| 7 | `DocumentCreation`: new and empty documents open for writing with the editor focused; `DocumentOpener` and `FolderWorkspace` registrations; spike for `DocumentGroup` on iOS. | New documents focus the editor and bring up the keyboard. | `DocumentOpenerTests`: a registered URL is claimed once and expires; Mac `NewDocumentSeed` tests extended; harness: a new document's text view is first responder; an empty existing file opens for writing. |
| 8 | Per-document writing aids seeded from the defaults; Settings › Writing copy; intents and the Focus Filter override; `docs/AUTOMATION.md` and `docs/UNIVERSAL_PLAN.md`. | Aids are per document; Focus Filter no longer overwrites the person's choice. | Unit tests for seeding and remembering; `Tests/Shortcuts`: `SetWritingModeIntent`, `OpenDocumentIntent(startWriting:)`, filter override set and cleared. |
| 9 | Writing partner follows writing: no introduction, sweeps, marks or prompts while reading; system spelling and grammar underlines off while reading; status items writing-only; edits the person didn't make don't count; the on-device model warms on entering writing, not on opening (PR #279). | Partner never appears while reading; opening a document to read doesn't warm the model. | `WritingPartnerTests`: an external reload or agent edit in reading shows no introduction; the first typed edit after entering writing does; `StubWritingBandleader.prewarmCount` is 0 after opening for reading and 1 after entering writing. iOS `EditorHarness` and Mac `InteractionRunner`: while reading, spelling and grammar checking are off and no misspelling is marked; after entering writing, checking is back on. |
| 10 | Quick Look parity checks: render fixtures through the Quick Look path and the read-only editor and compare per-block metrics (font, size, line height, paragraph spacing, colours), not pixels (GOTCHAS #44). App Group typography for Quick Look. | Quick Look follows Settings › Appearance. | The parity suite, with today's differences listed as expected failures to burn down. |
| 11 | Quick Look on the TextKit styler (after a spike on memory and time with the 256 KB cap), retiring `MarkdownPreviewView` from it. | Quick Look matches reading. | Parity suite passes with no expected failures; Quick Look snapshot of the GFM fixtures; a timing check on a 256 KB file. |

PRs 4 and 5 can run in parallel, and so can 8 and 9 once 6 has landed. PR 2 and Split removal both touch `IOSContentView.content` and the toolbar, so whichever lands second rebases onto the other.
