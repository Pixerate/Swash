---
"swash": patch
---

Pre-warm the on-device `LanguageModelSession` on document open, key-window activation, and scene activation so the first editing pause avoids cold-start latency (SWA-43).
