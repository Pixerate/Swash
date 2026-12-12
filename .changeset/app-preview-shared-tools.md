---
"swash": patch
---

The App Store app preview is now made with Pixerate's shared tools: circus records each scenario, flair's demo-video scene composes the storyboard with a Swash theme, media-core encodes it to circus's Mac App Store preset, and circus uploads it and sets the poster for each locale. `scripts/app_preview/make.mjs` replaces `record.sh`, `render.sh` and `finalize.mjs`.
