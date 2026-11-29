---
"swash": patch
---

CI: stop rendering iOS preview screenshots in a separate job and committing them to pull requests. PR Build's iOS tests already run `PreviewSnapshotTests`; they now upload the screenshots as the `ios-preview-screenshots` artifact instead.

CI also runs the changeset check on Linux instead of a macOS runner, and skips PR Build for pull requests that only change Markdown, `docs/` or `site/`.
