---
"swash": patch
---

iOS: the Insert and format panels come back after an iPhone Duo fold even when the device is slow to settle. The panel showing when the keyboard left was only restored if the restore ran within two seconds; it's now remembered until the restore or until editing starts anew. This also stops `SizeClassContinuityTests.testKeyboardPanelsSurviveSizeClassChanges` failing intermittently on CI.
