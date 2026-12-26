---
"swash": minor
---

Add paste-continuation support for fenced code blocks (stripping redundant outer fences and adopting the snippet's language when the host block is empty) and Markdown table cells (converting plain multi-line text to `<br>` and splitting TSV/pipe-delimited rows without overwriting existing cells or dropping extra columns) across Source mode and `InteractiveTableView` on macOS and iOS.
