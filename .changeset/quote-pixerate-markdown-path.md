---
"swash": patch
---

The command-line test scripts now work from a checkout whose path contains a space. The PixerateMarkdown, PixerateCore, PixerateAccount, FlairEffects and AppKit extras libraries are found through relative `build/` paths, because the swiftc flags that name them are expanded unquoted.
