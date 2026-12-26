#!/bin/bash
# Verifies an exported iOS .ipa (or .app bundle) for SwashStickers.appex embedding,
# assets, Info.plist metadata, and (when signed) code signature & provisioning profile.
#
# Usage:
#   scripts/verify_ios_ipa.sh (--ipa <path.ipa> | --app <path/to/Swash.app>) (--expect-stickers | --no-stickers) [--require-signed]
set -euo pipefail

usage() {
  echo "usage: $0 (--ipa <path.ipa> | --app <path/to/Swash.app>) (--expect-stickers | --no-stickers) [--require-signed]" >&2
  exit 64
}

IPA_PATH=""
APP_PATH=""
EXPECT_STICKERS=""
REQUIRE_SIGNED=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --ipa)
      [ "$#" -ge 2 ] || usage
      IPA_PATH="$2"
      shift 2
      ;;
    --app)
      [ "$#" -ge 2 ] || usage
      APP_PATH="$2"
      shift 2
      ;;
    --expect-stickers)
      EXPECT_STICKERS="yes"
      shift
      ;;
    --no-stickers)
      EXPECT_STICKERS="no"
      shift
      ;;
    --require-signed)
      REQUIRE_SIGNED=1
      shift
      ;;
    *)
      usage
      ;;
  esac
done

if [ -z "$EXPECT_STICKERS" ]; then
  usage
fi
if [ -n "$IPA_PATH" ] && [ -n "$APP_PATH" ]; then
  usage
fi
if [ -z "$IPA_PATH" ] && [ -z "$APP_PATH" ]; then
  usage
fi

TMP_DIR=""
cleanup() {
  if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

IPA_ROOT=""
if [ -n "$IPA_PATH" ]; then
  if [ ! -f "$IPA_PATH" ]; then
    echo "::error::IPA not found at $IPA_PATH" >&2
    exit 1
  fi
  TMP_DIR="$(mktemp -d)"
  unzip -q "$IPA_PATH" -d "$TMP_DIR"
  IPA_ROOT="$TMP_DIR"
  APP_PATH="$TMP_DIR/Payload/Swash.app"
fi

if [ ! -d "$APP_PATH" ]; then
  echo "::error::Swash.app not found at $APP_PATH" >&2
  exit 1
fi

APPEX="$APP_PATH/PlugIns/SwashStickers.appex"

if [ "$EXPECT_STICKERS" = "no" ]; then
  if [ -e "$APPEX" ]; then
    echo "::error::SwashStickers.appex must not be embedded in open-source stub builds ($APPEX)" >&2
    exit 1
  fi
  echo "OK: SwashStickers.appex is absent (open-source stub build)."
  exit 0
fi

# --expect-stickers checks
if [ ! -d "$APPEX" ]; then
  echo "::error::SwashStickers.appex is missing from $APP_PATH/PlugIns" >&2
  ls -la "$APP_PATH/PlugIns" >&2 || true
  exit 1
fi

if [ ! -s "$APPEX/SwashStickers" ]; then
  echo "::error::SwashStickers executable is missing or empty in $APPEX" >&2
  exit 1
fi

PLIST="$APPEX/Info.plist"
if [ ! -f "$PLIST" ]; then
  echo "::error::SwashStickers.appex Info.plist is missing" >&2
  exit 1
fi

plist_get() {
  /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true
}

EXT_POINT="$(plist_get "NSExtension:NSExtensionPointIdentifier")"
if [ "$EXT_POINT" != "com.apple.message-payload-provider" ]; then
  echo "::error::Unexpected NSExtensionPointIdentifier: '$EXT_POINT' (expected com.apple.message-payload-provider)" >&2
  exit 1
fi

PRINCIPAL_CLASS="$(plist_get "NSExtension:NSExtensionPrincipalClass")"
if [ -z "$PRINCIPAL_CLASS" ]; then
  echo "::error::NSExtensionPrincipalClass is missing in $PLIST" >&2
  exit 1
fi

BUNDLE_ID="$(plist_get "CFBundleIdentifier")"
if [ "$BUNDLE_ID" != "com.pixerate.Swash.Stickers" ]; then
  echo "::error::Unexpected CFBundleIdentifier: '$BUNDLE_ID' (expected com.pixerate.Swash.Stickers)" >&2
  exit 1
fi

HAS_ICONS="$(plist_get "CFBundleIcons")"
HAS_IPAD_ICONS="$(plist_get "CFBundleIcons~ipad")"
if [ -z "$HAS_ICONS" ] && [ -z "$HAS_IPAD_ICONS" ]; then
  echo "::error::CFBundleIcons and CFBundleIcons~ipad are both missing in $PLIST" >&2
  exit 1
fi

APPEX_CAR="$APPEX/PixerateStickers_PixerateStickers.bundle/Assets.car"
if [ ! -s "$APPEX_CAR" ]; then
  echo "::error::Sticker Assets.car is missing or empty in $APPEX" >&2
  exit 1
fi

APP_CAR="$APP_PATH/PixerateStickers_PixerateStickers.bundle/Assets.car"
if [ ! -s "$APP_CAR" ]; then
  echo "::error::Sticker Assets.car is missing or empty in $APP_PATH (needed for Swash Settings > Stickers)" >&2
  exit 1
fi

ASSET_INFO="$(xcrun --sdk iphoneos assetutil --info "$APPEX_CAR" 2>/dev/null || true)"
if ! grep -q '"AssetType" : "Image"' <<< "$ASSET_INFO"; then
  echo "::error::No compiled Image assets found in $APPEX_CAR" >&2
  exit 1
fi

if [ -n "$IPA_ROOT" ]; then
  if [ -f "$IPA_ROOT/MessagesApplicationExtensionSupport/MessagesApplicationExtensionSupportStub" ]; then
    echo "OK: MessagesApplicationExtensionSupportStub is present in IPA."
  else
    echo "::warning::MessagesApplicationExtensionSupport/MessagesApplicationExtensionSupportStub is not present in IPA."
  fi
fi

PROFILE="$APPEX/embedded.mobileprovision"
if [ "$REQUIRE_SIGNED" -eq 1 ] || [ -f "$PROFILE" ]; then
  if ! codesign --verify --strict --verbose=2 "$APPEX"; then
    echo "::error::Code signature verification failed for $APPEX" >&2
    exit 1
  fi
  if [ ! -f "$PROFILE" ]; then
    echo "::error::embedded.mobileprovision is missing in $APPEX" >&2
    exit 1
  fi
  DECODED_PROFILE="$(security cms -D -i "$PROFILE" 2>/dev/null)"
  APP_IDENTIFIER="$(printf '%s' "$DECODED_PROFILE" | plutil -extract Entitlements.application-identifier raw -o - - 2>/dev/null || true)"
  case "$APP_IDENTIFIER" in
    *.com.pixerate.Swash.Stickers) ;;
    *)
      echo "::error::Provisioning profile application-identifier '$APP_IDENTIFIER' does not match *.com.pixerate.Swash.Stickers" >&2
      exit 1
      ;;
  esac
  GET_TASK_ALLOW="$(printf '%s' "$DECODED_PROFILE" | plutil -extract Entitlements.get-task-allow raw -o - - 2>/dev/null || true)"
  if [ "$GET_TASK_ALLOW" = "true" ]; then
    echo "::error::Provisioning profile has get-task-allow=true (expected distribution profile)" >&2
    exit 1
  fi
  echo "OK: SwashStickers.appex is properly signed ($APP_IDENTIFIER)."
fi

echo "OK: SwashStickers.appex and sticker assets verified in $APP_PATH."
