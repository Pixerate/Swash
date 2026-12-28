#!/bin/bash
# Reproduces the WYSIWYG editor audit (see docs/WYSIWYG_AUDIT.md).
# Usage: ./Tests/EditorAudit/run_audit.sh [render|interact|bubble|folder|perf|all]
# AUDIT_BUBBLE_RUNS=20 runs the bubble audit 20 times (for a check that fails now and then) and
# fails if any run did.
set -eo pipefail
cd "$(dirname "$0")/../.."
source scripts/pixerate_markdown.sh
source scripts/pixerate_core.sh
source scripts/flair_effects.sh
OUT="build/editor-audit"; mkdir -p "$OUT"
SDK="$(xcrun --show-sdk-path --sdk macosx)"
EXTRAS="$(scripts/build_mac_appkit_extras.sh)"
CORE="$PIXERATE_MARKDOWN $PIXERATE_CORE Swash/SlackMarkdown.swift Swash/PlatformTypes.swift Swash/EditorSupport.swift Swash/RichContentRenderer.swift Swash/GenUIBlock.swift Swash/WidgetTrustManager.swift Swash/GenUIBlockView.swift Swash/MarkdownEditorStyler.swift Swash/CodeHighlightTheme.swift Swash/FormatCommands.swift Swash/MarkdownFlavor.swift Swash/FolderAccessManager.swift Swash/InlineFind.swift Swash/MarkdownParser.swift Swash/MarkdownPreviewView.swift Swash/DetectedLink.swift Swash/InteractiveTableView.swift Swash/SwashTextView.swift Swash/HiddenMarkerCaret.swift Swash/TypingShortcuts.swift Swash/RichPreviewFade.swift Swash/DocumentActivity.swift Swash/WritingPartnerDocumentModes.swift Swash/WritingAids.swift Swash/DocumentCreation.swift Swash/EditorFind.swift Swash/EditorTextFinder.swift Swash/WritingPartner.swift Swash/EditLayers.swift Swash/FormattingVoice.swift Swash/WritingPartnerSession.swift Swash/WritingPartnerHost.swift Swash/WritingPartnerMacHost.swift Swash/PartnerMarks.swift Swash/WritingPartnerOverlay.swift Swash/WritingBandleader.swift Swash/FolderIndex.swift Swash/WritingModes.swift Swash/EditorTypography.swift Swash/ImageAssetStore.swift Swash/ImageInsertion.swift Swash/AlertTypeSymbol.swift Swash/BlockConfigurationWizard.swift"
what="${1:-all}"

if [[ $what == render || $what == all ]]; then
  swiftc $EXTRAS -O -target arm64-apple-macos14.0 -sdk "$SDK" $CORE Swash/BubbleMenuView.swift Swash/DocumentExporter.swift Tests/EditorAudit/AuditRunner.swift -o "$OUT/render"
  "$OUT/render" "$OUT/render-out" | sed -n "/^RENDER/,\$p"; echo "Rendering report: $OUT/render-out/report.md (side-by-side PNGs in shots/)"
fi
if [[ $what == interact || $what == all ]]; then
  swiftc $EXTRAS -O -target arm64-apple-macos15.0 -sdk "$SDK" $CORE Swash/BubbleMenuView.swift Swash/DocumentExporter.swift Swash/SwashDocument.swift Swash/ViewMode.swift Swash/PreviewModifiers.swift Swash/WritingPartnerStyleSettings.swift Swash/WritingPartnerStyles.swift Tests/EditorAudit/InteractionRunner.swift -o "$OUT/interact"
  "$OUT/interact" "$OUT/interaction.md" | sed -n "/^INTERACTION/,\$p"; echo "Interaction report: $OUT/interaction.md"
fi
if [[ $what == bubble || $what == all ]]; then
  # Inject a hook into a copy of BubbleMenuView so the harness can invoke the exact closures the buttons call.
  python3 - "$OUT/BubbleMenuView.hooked.swift" <<'PY'
import sys
s = open("Swash/BubbleMenuView.swift").read()
body = "    var body: some View {\n        HStack(spacing: 4) {"
assert body in s, "BubbleMenuView's body changed: update the hook in run_audit.sh"
s = s.replace(body,
 "    @Environment(\\.auditDocument) var auditDocument\n    var body: some View {\n        let _ = TestHooks.register(document: auditDocument, onAction: onAction, onCode: onSelectCodeFormat, onHeading: onSelectHeadingLevel, onLink: onApplyLink, context: context, formats: activeFormats, heading: activeHeadingLevel, code: activeCodeFormat, link: activeLink)\n        HStack(spacing: 4) {", 1)
s += '''
enum TestHooks {
    static var onAction: ((FormatAction) -> Void)?
    static var onCode: ((CodeFormat) -> Void)?
    static var onHeading: ((Int) -> Void)?
    static var onLink: ((String) -> Void)?
    static var state: String = ""
    /// The case whose document the closures above belong to (`auditDocument`), and how many times a
    /// menu has registered since the last `reset()`.
    static var document: String = "-"
    static var registrations = 0
    static func reset() {
        onAction = nil; onCode = nil; onHeading = nil; onLink = nil
        state = "NO MENU"; document = "-"; registrations = 0
    }
    static func register(document: String, onAction: @escaping (FormatAction) -> Void, onCode: @escaping (CodeFormat) -> Void, onHeading: @escaping (Int) -> Void, onLink: @escaping (String) -> Void, context: BubbleMenuContext, formats: Set<FormatAction>, heading: Int?, code: CodeFormat?, link: DetectedLink?) -> Int {
        self.onAction = onAction; self.onCode = onCode; self.onHeading = onHeading; self.onLink = onLink
        self.document = document; registrations += 1
        state = "context=\\(context) active=\\(formats.map{"\\($0)"}.sorted()) heading=\\(heading.map{"H\\($0)"} ?? "-") code=\\(code.map{"\\($0)"} ?? "-") link=\\(link?.url ?? "-")"
        return 0
    }
}

/// Set by the runner to the case's id, so a menu can say which document it belongs to.
nonisolated struct AuditDocumentKey: EnvironmentKey { static let defaultValue = "unknown" }
extension EnvironmentValues {
    nonisolated var auditDocument: String {
        get { self[AuditDocumentKey.self] }
        set { self[AuditDocumentKey.self] = newValue }
    }
}
'''
open(sys.argv[1], "w").write(s)
PY
  swiftc $EXTRAS -O -swift-version 5 -default-isolation MainActor -target arm64-apple-macos15.0 -sdk "$SDK" $CORE "$OUT/BubbleMenuView.hooked.swift" Swash/SwashDocument.swift Swash/ViewMode.swift Swash/ContentView.swift Swash/DocumentToolbar.swift Swash/MarkdownTitleSuggestion.swift $PIXERATE_CORE Swash/MarkdownAgentTools.swift Swash/AgentBridge.swift Swash/DocumentCommands.swift Swash/DocumentOutlineView.swift Swash/DocumentOpening.swift Swash/WritingPartnerStyleSettings.swift Swash/WritingPartnerStyles.swift Swash/SwashMotion.swift Swash/QuickCapture.swift Swash/ConflictResolution.swift Swash/SaveRecovery.swift Swash/DocumentExporter.swift Swash/ExportCommands.swift Swash/PreviewModifiers.swift Swash/WritingPartnerEditsView.swift Swash/FolderWorkspace.swift Swash/FolderWindowView.swift Tests/EditorAudit/BubbleRunner.swift -o "$OUT/bubble"
  bubble_runs="${AUDIT_BUBBLE_RUNS:-1}"; bubble_failed=0
  for ((run = 1; run <= bubble_runs; run++)); do
    if (( bubble_runs > 1 )); then echo "Bubble run $run of $bubble_runs"; fi
    "$OUT/bubble" "$OUT/bubble-out" | sed -n "/^NOTE: /p;/^BUBBLE/,\$p" || bubble_failed=$((bubble_failed + 1))
  done
  echo "Bubble menu report: $OUT/bubble-out/bubble.md"
  if (( bubble_failed > 0 )); then echo "Bubble audit failed in $bubble_failed of $bubble_runs run(s)"; exit 1; fi
fi
if [[ $what == folder || $what == all ]]; then
  swiftc $EXTRAS -O -swift-version 5 -default-isolation MainActor -target arm64-apple-macos15.0 -sdk "$SDK" $CORE Swash/BubbleMenuView.swift Swash/SwashDocument.swift Swash/ViewMode.swift Swash/ContentView.swift Swash/DocumentToolbar.swift Swash/MarkdownTitleSuggestion.swift $PIXERATE_CORE Swash/MarkdownAgentTools.swift Swash/AgentBridge.swift Swash/DocumentCommands.swift Swash/DocumentOutlineView.swift Swash/DocumentOpening.swift Swash/WritingPartnerStyleSettings.swift Swash/WritingPartnerStyles.swift Swash/SwashMotion.swift Swash/QuickCapture.swift Swash/ConflictResolution.swift Swash/SaveRecovery.swift Swash/DocumentExporter.swift Swash/ExportCommands.swift Swash/PreviewModifiers.swift Swash/WritingPartnerEditsView.swift Swash/FolderWorkspace.swift Swash/FolderWindowView.swift Tests/EditorAudit/FolderRunner.swift -o "$OUT/folder"
  "$OUT/folder" "$OUT/folder-out" | grep -E "^(PASS|FAIL|FOLDER|Folder)"
fi
if [[ $what == perf || $what == all ]]; then
  swiftc $EXTRAS -O -target arm64-apple-macos14.0 -sdk "$SDK" $CORE Swash/BubbleMenuView.swift Swash/DocumentExporter.swift Tests/EditorAudit/PerfRunner.swift -o "$OUT/perf"
  "$OUT/perf" 2>/dev/null | grep "lines\|PERF"
fi
