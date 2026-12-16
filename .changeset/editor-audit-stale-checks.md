---
"swash": patch
---

The editor audit (`Tests/EditorAudit/run_audit.sh`) runs to the end again. Its `hard-break-spaces` render check now expects a trailing-space hard break to keep its spaces, as the editor has done since spaces typed at the end of a line stopped vanishing. The folder window check no longer crashes by adding a second Find button to a toolbar that shows Find by default. The perf runner's keystroke timing no longer includes the writing partner's first-run introduction, which opens as a sheet on the first keystroke, so it measures typing again (about 17 ms against the 50 ms budget).
