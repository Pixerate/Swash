---
"swash": patch
---

The writing partner's pause tier now tells Pixerate it understands "unchanged" answers (`acceptsUnchanged` on `POST /api/agent/text-lead`). When Pixerate answers `unchanged: true` because nothing needs changing, the paragraph keeps its voice settings (a poem stays unpunctuated, disabled rules stay off) and no suggestions are shown, instead of being reset to prose.
