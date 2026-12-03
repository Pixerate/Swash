---
"swash": patch
---

Switching between Formatted and Source on iOS and iPadOS keeps the keyboard even when the device is busy: the new editor gets it once it is on screen, rather than only within a second of the switch. A quick switch back no longer gives the keyboard to the editor that was left. Folding an iPhone Duo or a slow rebuild of the editor gives the keyboard back the same way, and a newly opened document keeps the keyboard if the device is busy as it opens.
