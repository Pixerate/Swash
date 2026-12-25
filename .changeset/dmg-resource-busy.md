---
"swash": patch
---

Releases: packaging the Mac disk image tries again, up to three times, when macOS reports "Resource busy", and logs what was holding the volume. Any other packaging error still stops the release at once.
