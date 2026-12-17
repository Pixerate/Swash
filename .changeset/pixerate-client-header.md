---
"swash": patch
---

Swash's calls to pixerate.com now send `X-Pixerate-Client: swash` (PixerateAccount 0.6.0), so the stats app counts its model calls under Swash rather than Pixerate.
