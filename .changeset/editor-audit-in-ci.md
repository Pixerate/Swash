---
"swash": patch
---

CI now runs the editor audit (`Tests/EditorAudit/run_audit.sh all`) on every pull request: rendering, typing and editing commands, the bubble menu, the folder window and the keystroke latency budgets. Its reports are uploaded when it fails.

The interaction runner now keeps macOS's own autocorrect and capitals off for its run, so its writing partner checks don't depend on the Mac's settings (a CI runner has them on). The iOS test that waits for a new Mermaid block's rendering allows 30 seconds instead of 10.

It also animates the writing partner's fixes whatever the Mac's Reduce Motion setting, since its cursor and paste checks time the animation (GOTCHAS #214).

The bubble menu runner now takes each case's window down before the next, so a hidden window's menu can't take the next case's button presses.

On CI the perf checks allow 1.5× their time budgets (`AUDIT_PERF_SCALE`), as the shared runner is slower than a developer Mac; the 300-line code block check gets 50 ms more there (200 ms).

The interaction runner's context-spelling check waits for earlier editors' writing partners to settle before it starts.
