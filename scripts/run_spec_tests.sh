#!/bin/bash
set -e

# Script to build and run the GFM spec compliance & snapshot runner
cd "$(dirname "$0")/.."
source scripts/pixerate_markdown.sh
source scripts/pixerate_core.sh
source scripts/flair_effects.sh

BUILD_DIR="build/spec-runner"
mkdir -p "$BUILD_DIR"
BIN="$BUILD_DIR/gfm-spec-runner"

EXTRAS="$(scripts/build_mac_appkit_extras.sh)"

echo "Compiling GFM Spec Runner..."
swiftc $EXTRAS \
  -O \
  -target arm64-apple-macos14.0 \
  -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
  Swash/PlatformTypes.swift \
  Swash/EditorSupport.swift \
  Swash/MarkdownFlavor.swift \
  Swash/FolderAccessManager.swift \
  Swash/MarkdownParser.swift \
  $PIXERATE_MARKDOWN $PIXERATE_CORE \
  Swash/SlackMarkdown.swift \
  Swash/MarkdownEditorStyler.swift \
  Swash/CodeHighlightTheme.swift \
  Swash/RichContentRenderer.swift \
  Swash/GenUIBlock.swift \
  Swash/WidgetTrustManager.swift \
  Swash/GenUIBlockView.swift \
  Swash/FormatCommands.swift \
  Swash/MarkdownPreviewView.swift \
  Swash/DetectedLink.swift \
  Swash/BubbleMenuView.swift Swash/AlertTypeSymbol.swift Swash/BlockConfigurationWizard.swift \
  Swash/InteractiveTableView.swift \
  Swash/DocumentExporter.swift \
  Swash/SwashTextView.swift Swash/HiddenMarkerCaret.swift Swash/TypingShortcuts.swift Swash/RichPreviewFade.swift Swash/DocumentActivity.swift Swash/WritingPartnerDocumentModes.swift Swash/WritingAids.swift Swash/DocumentCreation.swift Swash/EditorFind.swift Swash/EditorTextFinder.swift Swash/InlineFind.swift Swash/WritingPartner.swift Swash/EditLayers.swift Swash/FormattingVoice.swift Swash/WritingPartnerSession.swift Swash/WritingPartnerHost.swift Swash/WritingPartnerMacHost.swift Swash/PartnerMarks.swift Swash/WritingPartnerOverlay.swift Swash/WritingBandleader.swift Swash/FolderIndex.swift Swash/WritingModes.swift Swash/EditorTypography.swift Swash/ImageAssetStore.swift Swash/ImageInsertion.swift \
  Tests/GFMSpec/GFMSpecRunner.swift \
  -o "$BIN"

echo "Running GFM Spec Tests..."
"$BIN"
