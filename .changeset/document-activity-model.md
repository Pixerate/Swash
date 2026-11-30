---
"swash": patch
---

Add the per-document reading and writing state (`DocumentActivityModel`, `WritingTrigger`) that later changes hang the reading view, writing aids and triggers off. The Mac and iOS document screens own one per document and hand it to the editor controllers; every document still starts in writing, so nothing changes yet.
