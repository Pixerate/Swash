---
"swash": patch
---

Release: leave Pixie out of the Mac App Store build for now (`INCLUDE_PIXIE: 'false'` in the release workflow). The packages token can't read Pixerate/pixie, so every release failed at the Mac App Store archive; that build now ships the open-source stub, which hides Pixie, like every other build.
