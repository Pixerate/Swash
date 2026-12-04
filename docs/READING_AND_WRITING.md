# Reading and Writing

Swash is used to read documents as well as to write them. This document records the design principles for how the app tells the two apart and what each looks like. It's the reference for decisions about view modes, focus aids, toolbars and the writing partner.

**Status:** built, through PRs 1–11 of [the plan](READING_AND_WRITING_PLAN.md). The "Today" notes describe the app before that work; they stay to explain the reasoning.

## The problem

Today's modes answer how the text is shown (Formatted, Source, Split) and how much is dimmed or hidden (Focus Mode, Typewriter Scrolling, Distraction-Free Writing). None of them answers whether the person is reading or writing, so people have to put the right combination together themselves. Focus Mode is app-wide, so a document opened just to read can come up dimmed and, on iOS, without its title bar.

## Principles

### 1. Two states: reading and writing

- Every open document is either being **read** or **written**. The app works this out from what the person does; there is no mode switch to manage.
- **An existing document opens for reading.** No caret, no keyboard, no formatting bar.
- **A new document opens for writing**, with the editor focused and the keyboard up, ready to type.
- **Reading becomes writing** when the person does something that edits: places a caret (tap or click in the text), types on a hardware keyboard, pastes, uses a format or insert command.
- **Once a document is in writing, it stays in writing for as long as it's open.** Dismissing the keyboard, scrolling or folding an iPhone Duo doesn't send it back to reading. Closing and reopening the document starts again in reading.

### 2. Reading is free of distraction by default

- There is no separate "distraction-free reading" mode. The reading state itself keeps the interface to a minimum: the text, the title, and a way to get around (outline, find).
- Nothing in reading is a writing aid: no Focus dimming, no typewriter scrolling, no formatting bar, no writing partner.
- Reading shows no marks on the text: no spelling or grammar underlines, whether they come from the system or from the writing partner. They appear when the document enters writing. Which of the two shows while writing is a separate decision (the system's marks only when the writing partner is Off).

### 3. Reading looks like Quick Look, and moving to writing doesn't jump

- The reading view and the Quick Look preview render documents the same way. A change to one is a change to the other.
- Moving from reading to writing must not distract: no reflow, no jump in scroll position, no change in fonts, sizes or spacing that the eye notices. If the reading and writing renderers differ (they do today), the differences must be invisible at the moment of the switch, or the renderers must converge.

Today: Quick Look and export use `MarkdownPreviewView` (SwiftUI blocks); the editor uses the TextKit styler (`MarkdownEditorStyler` on the Mac, `StyledTextView` on iOS). They aren't guaranteed to match. Quick Look can't read the app's typography settings either (it always uses `EditorTypography()`, GOTCHAS #43), so "match" includes deciding how reading follows Settings › Appearance.

### 4. Source and Formatted, in both states; no Split

- Showing the Markdown source or the formatted text is available while reading and while writing, from the View menu (⌘1 / ⌘2) and from the view switch.
- **Split view is removed.** The formatted view is editable, so Split mostly shows the same text twice, and it costs a lot to keep working across window sizes and folds.
- On the Mac, the Formatted/Source switch is **no longer in the toolbar by default**. People can add it by customising the toolbar.

Today: `ViewMode` has `edit` ("Source"), `preview` ("Formatted") and `split`; the `viewMode` picker is a default toolbar item on the Mac.

### 5. Writing aids belong to writing, and are quick to change

- Focus dimming (paragraph or sentence), typewriter scrolling and hiding the interface only ever apply while writing.
- One person moves between drafting, revising and checking within a single session, so these aids must be quick to switch on and off while writing (keyboard shortcuts, the writing menu), not buried in Settings. The last choice is remembered as the starting point.
- Hiding the interface is part of distraction-free writing, never a side effect of Focus dimming.

Today: Focus Mode and Typewriter Scrolling are app-wide `@AppStorage` settings that apply whenever a document is open; on iOS Focus Mode also hides the navigation bar and outline (`IOSContentView`). Distraction-free is per window (`@State`).

### 6. The writing partner is part of writing

- Copyedit and Ghostwrite, and their prompts and options, are shown only while writing. Reading a document never offers them.

Today: the "Swash can tidy up behind you as you type" prompt appears after the first typing in a document, so it already follows writing on iOS.

## Still open

- **How the writing aids group together.** Whether Focus dimming, typewriter scrolling and hiding the interface stay three separate switches or become one "focus while writing" switch with options. Principle 5 holds either way.
- **Empty existing documents.** Whether a document with no text opens for writing, like a new one.
- **Reading on the Mac.** What "no caret" means with a pointer: probably no insertion point until the person clicks into the text, with selection and copy still working.
- **Pixie.** Whether the Mac's Pixie inspector (toolbar item `pixie`) counts as a writing aid that's hidden while reading, or stays available for asking about a document.
- **Automation.** How the Focus Filter (`SwashFocusFilterIntent`), `SetWritingModeIntent` and `OpenDocumentIntent` map onto writing aids that only apply while writing.

## Related

- [UNIVERSAL_PLAN.md](UNIVERSAL_PLAN.md): Mac and iOS feature parity, including writing modes.
- [AUTOMATION.md](AUTOMATION.md): the intents that set writing modes.
- [writing-partner-privacy.md](writing-partner-privacy.md): the writing partner.
