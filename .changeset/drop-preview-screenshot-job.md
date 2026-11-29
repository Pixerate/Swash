---
"swash": patch
---

CI: stop rendering iOS preview screenshots in a separate job and committing them to pull requests. PR Build's iOS tests already run `PreviewSnapshotTests`; they now upload the screenshots as the `ios-preview-screenshots` artifact instead.
