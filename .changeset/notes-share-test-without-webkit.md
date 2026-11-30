---
"swash": patch
---

Tests: the Apple Notes share test no longer runs UIKit's HTML import. WebKit can stall it for minutes on a loaded CI simulator; the share item source now takes its HTML converter as a property (defaulting to `DocumentExporter.attributedString(fromHTML:)`), and the test checks the rendered HTML and the plain-text fallback instead.
