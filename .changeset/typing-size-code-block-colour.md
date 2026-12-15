---
"swash": patch
---

Edit Text: text no longer grows as it's typed. Typing beside a hidden marker (after the `## ` of a heading) took the plain body font, and typing kept whatever font it started with, so each character went in small and grew on the next restyle; typing now takes the styled font and colour at the caret after every pass, on the Mac and on iOS. Code blocks with no language (and Quick Look) no longer show black text in Dark Mode: their text, background and border colours now follow the appearance when drawn instead of being fixed to the one current when they were styled.
