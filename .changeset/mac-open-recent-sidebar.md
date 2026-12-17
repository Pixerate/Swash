---
"swash": patch
---

Mac: File › Open Recent lists recent documents straight after launch. Swash looks again shortly after launching and whenever the menu bar is opened, because AppKit may not have loaded its list yet when Swash first asks.

Mac: File › Open… (and Open… in the menu bar extra) opens its panel directly instead of sending an action up the responder chain, and brings an Open panel that's already on screen, including the one shown at launch, to the front instead of stacking a second one.

Mac: the heading outline in document windows no longer opens by itself, for example after the window is resized or the display wakes. Only the toolbar button and View › Show Outline turn it on. Folder windows now remember whether their sidebar was shown.
