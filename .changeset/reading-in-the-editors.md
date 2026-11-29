---
"swash": patch
---

Reading in the editors (reading and writing, PR 3): while a document is being read, the Formatted and Source editors on macOS and iOS are read-only but still select and copy, with no caret, keyboard, iOS formatting bar, empty-line insert button or Mac bubble menu, and tables are read-only at the same size they have while editable. Entering writing makes the editors editable at once, without moving the text. Documents still open in writing, so nothing changes yet, except that locked documents on the Mac now have a read-only editor; Debug builds can start documents in reading with `-startInReading YES`.
