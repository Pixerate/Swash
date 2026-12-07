---
"swash": patch
---

Fix a crash when opening a second folder window on the Mac. Each folder window's toolbar now has its own identity, so AppKit no longer tries to keep them in step.
