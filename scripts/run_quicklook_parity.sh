#!/bin/bash
# Quick Look parity (reading and writing plan, PR 10): renders Tests/QuickLookParity/Fixtures through
# the Quick Look extension and through reading (the read-only editor) and compares per-block metrics.
# Known differences go in Tests/QuickLookParity/expected-failures.txt (empty since PR 11). Also snapshots
# the GFM spec fixtures through Quick Look and times a preview of a file over the 256 KB cap.
# Usage: scripts/run_quicklook_parity.sh [--update-expected]
set -eo pipefail
cd "$(dirname "$0")/.."
source scripts/pixerate_markdown.sh
source scripts/pixerate_core.sh
source scripts/flair_effects.sh
OUT="build/quicklook-parity"; mkdir -p "$OUT"
SDK="$(xcrun --show-sdk-path --sdk macosx)"
EXTRAS="$(scripts/build_mac_appkit_extras.sh)"
CORE="$PIXERATE_MARKDOWN $PIXERATE_CORE Swash/SlackMarkdown.swift Swash/PlatformTypes.swift Swash/EditorSupport.swift Swash/RichContentRenderer.swift Swash/GenUIBlock.swift Swash/WidgetTrustManager.swift Swash/GenUIBlockView.swift Swash/MarkdownEditorStyler.swift Swash/CodeHighlightTheme.swift Swash/FormatCommands.swift Swash/MarkdownFlavor.swift Swash/FolderAccessManager.swift Swash/MarkdownParser.swift Swash/MarkdownPreviewView.swift Swash/DetectedLink.swift Swash/InteractiveTableView.swift Swash/SwashTextView.swift Swash/HiddenMarkerCaret.swift Swash/TypingShortcuts.swift Swash/RichPreviewFade.swift Swash/DocumentActivity.swift Swash/WritingPartnerDocumentModes.swift Swash/WritingAids.swift Swash/DocumentCreation.swift Swash/EditorFind.swift Swash/EditorTextFinder.swift Swash/InlineFind.swift Swash/WritingPartner.swift Swash/EditLayers.swift Swash/FormattingVoice.swift Swash/WritingPartnerSession.swift Swash/WritingPartnerHost.swift Swash/WritingPartnerMacHost.swift Swash/PartnerMarks.swift Swash/WritingPartnerOverlay.swift Swash/WritingBandleader.swift Swash/FolderIndex.swift Swash/WritingModes.swift Swash/EditorTypography.swift Swash/ImageAssetStore.swift Swash/ImageInsertion.swift Swash/AlertTypeSymbol.swift Swash/BlockConfigurationWizard.swift Swash/BubbleMenuView.swift Swash/DocumentExporter.swift"
swiftc $EXTRAS -O -target arm64-apple-macos15.0 -sdk "$SDK" $CORE SwashQuickLookExtension/PreviewViewController.swift Tests/QuickLookParity/ParityRunner.swift -o "$OUT/runner"
"$OUT/runner" Tests/QuickLookParity/Fixtures Tests/QuickLookParity/expected-failures.txt "$OUT" Tests/GFMSpec/fixtures "$@"
