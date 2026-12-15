---
"swash": patch
---

Agent rules: the build-cleanup command now also unregisters apps nested inside other apps (Sparkle's `Updater.app` inside `Swash.app`), which the earlier `-prune` version left registered.
