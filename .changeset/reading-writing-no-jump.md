---
"swash": patch
---

Existing documents now open for reading on macOS, iOS and iPadOS (reading and writing plan, PR 6). Click or tap in the text, type, paste, or use a Format command to start writing; new documents (untitled, or with no text yet) still open for writing. Starting to write no longer moves the text: with Typewriter Scrolling on, its extra space above the text is made up by the scroll position in the same pass, and the caret isn't centred until your first edit or caret move after it, which then scrolls smoothly; Focus dimming fades in over 0.2 seconds instead of snapping. Debug builds can open every document for writing with `-startInWriting YES` (which replaces `-startInReading YES`).
