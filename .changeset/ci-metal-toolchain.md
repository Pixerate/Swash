---
"swash": patch
---

CI installs Xcode's Metal toolchain when the runner's Xcode (now 27.3 RC on the `xcode-27` image) comes without it. Without it, the PR, App Store and release builds failed at Flair's shaders with "cannot execute tool 'metal'".
