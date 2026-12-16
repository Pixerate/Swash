---
"swash": patch
---

CI now runs the editor audit (`Tests/EditorAudit/run_audit.sh all`) on every pull request: rendering, typing and editing commands, the bubble menu, the folder window and the keystroke latency budgets. Its reports are uploaded when it fails.

The interaction runner now keeps macOS's own autocorrect and capitals off for its run, so its writing partner checks don't depend on the Mac's settings (a CI runner has them on). The iOS test that waits for a new Mermaid block's rendering allows 30 seconds instead of 10.

It also animates the writing partner's fixes whatever the Mac's Reduce Motion setting, since its cursor and paste checks time the animation (GOTCHAS #214).
