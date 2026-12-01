---
"swash": patch
---

Debounce `DocumentOpener.saveOpenDocumentsOnBackground()` across transient `.inactive` scene deactivations, cancel pending saves when returning to `.active`, flush immediately on `.background`, coalesce overlapping in-flight saves, and skip `beginBackgroundTask` when no open document has unsaved changes.
