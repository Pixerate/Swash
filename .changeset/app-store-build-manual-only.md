---
"swash": patch
---

CI: App Store Build runs only when started by hand. Each release already archives and checks the Mac App Store build, so running it on every push to main took two more macOS jobs from the shared pool and held up PR builds.
