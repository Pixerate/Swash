---
"swash": patch
---

CI: retry the Metal toolchain download up to 4 times when Apple's asset catalog refuses it, so a transient error no longer fails the app builds.
