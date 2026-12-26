---
"swash": patch
---

Disambiguate the remaining real-word homograph contractions (`well` → `we'll`, `were` → `we're`, `shell` → `she'll`, `hell` → `he'll`, `wed` → `we'd`) in `PunctuateVoice` using candidate-line `NLTagger` tagging and left/right clause-context guards.
