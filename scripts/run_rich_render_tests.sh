#!/bin/bash
# Headless KaTeX / Mermaid rendering checks for RichContentRenderer.
set -eo pipefail
cd "$(dirname "$0")/.."
source scripts/pixerate_markdown.sh
source scripts/pixerate_core.sh
source scripts/flair_effects.sh
OUT="build/rich-render"; mkdir -p "$OUT"
SDK="$(xcrun --show-sdk-path --sdk macosx)"
EXTRAS="$(scripts/build_mac_appkit_extras.sh)"
CORE="$PIXERATE_MARKDOWN $PIXERATE_CORE Swash/SlackMarkdown.swift Swash/PlatformTypes.swift Swash/EditorSupport.swift Swash/RichContentRenderer.swift Swash/GenUIBlock.swift Swash/WidgetTrustManager.swift Swash/GenUIBlockView.swift Swash/MarkdownEditorStyler.swift Swash/CodeHighlightTheme.swift Swash/FormatCommands.swift Swash/MarkdownFlavor.swift Swash/FolderAccessManager.swift Swash/MarkdownParser.swift Swash/MarkdownPreviewView.swift Swash/DetectedLink.swift Swash/InteractiveTableView.swift Swash/SwashTextView.swift Swash/HiddenMarkerCaret.swift Swash/TypingShortcuts.swift Swash/RichPreviewFade.swift Swash/DocumentActivity.swift Swash/WritingPartnerDocumentModes.swift Swash/WritingAids.swift Swash/DocumentCreation.swift Swash/EditorFind.swift Swash/EditorTextFinder.swift Swash/InlineFind.swift Swash/DocumentExporter.swift Swash/WritingPartner.swift Swash/EditLayers.swift Swash/FormattingVoice.swift Swash/WritingPartnerSession.swift Swash/WritingPartnerHost.swift Swash/WritingPartnerMacHost.swift Swash/PartnerMarks.swift Swash/WritingPartnerOverlay.swift Swash/WritingBandleader.swift Swash/FolderIndex.swift Swash/WritingModes.swift Swash/EditorTypography.swift Swash/ImageAssetStore.swift Swash/ImageInsertion.swift Swash/BubbleMenuView.swift Swash/AlertTypeSymbol.swift Swash/BlockConfigurationWizard.swift"
swiftc $EXTRAS -O -target arm64-apple-macos14.0 -sdk "$SDK" $CORE Tests/RichRender/main.swift -o "$OUT/runner"
SWASH_RENDER_RESOURCES="$PWD/Swash/Rendering" "$OUT/runner" "$OUT"
