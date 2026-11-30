---
"swash": patch
---

Fix the iOS document screen staying blank after opening a document, with the app busy in an update loop. The Format menu's handler was published as a bare closure, which Swift re-wraps every time it's passed to `focusedSceneValue`, so SwiftUI saw a new value on every pass. The format and document command handlers are now structs made once (`FormatCommandHandler`, `DocumentCommandHandler`), on iOS and the Mac (GOTCHAS #116).
