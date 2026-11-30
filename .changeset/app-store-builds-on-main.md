---
"swash": patch
---

CI: PRs no longer build the App Store variants, which took 16–20 minutes of each PR job. A new App Store Build workflow builds them (and checks the Mac build leaves out Sparkle) on pushes to main, and can be run on a branch by hand.
