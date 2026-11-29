#!/bin/bash
# Checks the Pixerate account and store gate (Swash/PixerateAccess.swift, #60, #149) against a fake
# server: nothing is sent while unauthenticated, without Pro or with the feature off, and signed-out
# App Store Pro, account entitlements, rate-limit and sign-out replies.
set -eo pipefail
cd "$(dirname "$0")/.."
source scripts/pixerate_account.sh
OUT="build/account-tests"; mkdir -p "$OUT"
PLATFORM_FRAMEWORKS="$(xcrun --show-sdk-platform-path --sdk macosx)/Developer/Library/Frameworks"
# The app target's concurrency settings: Swift 5 mode, MainActor by default, approachable concurrency
swiftc -O -target arm64-apple-macos14.0 -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
  -F "$PLATFORM_FRAMEWORKS" -framework StoreKitTest -Xlinker -rpath -Xlinker "$PLATFORM_FRAMEWORKS" \
  -swift-version 5 -default-isolation MainActor -D DEBUG \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances \
  $PIXERATE_ACCOUNT \
  Swash/PixerateAccess.swift Tests/PixerateAccount/main.swift -o "$OUT/runner"
"$OUT/runner"
