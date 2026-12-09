#!/usr/bin/env bash
set -euo pipefail

# sign_for_notarization.sh
# Re-signs what Xcode leaves ad hoc inside a Developer ID build of Swash.app, so Apple's notary
# service accepts it (GOTCHAS #182). The Sparkle Swift package ships its helpers (Autoupdate,
# Updater.app and the Downloader and Installer XPC services) signed ad hoc, and Xcode only re-signs
# the framework itself, not the code nested inside it. Following Sparkle's documentation, each
# helper is signed inside out with the hardened runtime and a secure timestamp, then the framework,
# then the app, which keeps its own entitlements.
#
# Usage: sign_for_notarization.sh <path-to-Swash.app> <signing identity> [keychain]

APP_PATH="${1:-}"
IDENTITY="${2:-}"
KEYCHAIN="${3:-}"

if [ -z "${APP_PATH}" ] || [ -z "${IDENTITY}" ]; then
  echo "Usage: $0 <path-to-Swash.app> <signing identity> [keychain]" >&2
  exit 1
fi

SIGN=(codesign --force --options runtime --timestamp --sign "${IDENTITY}")
if [ -n "${KEYCHAIN}" ]; then
  SIGN+=(--keychain "${KEYCHAIN}")
fi

SPARKLE="${APP_PATH}/Contents/Frameworks/Sparkle.framework"
if [ -d "${SPARKLE}" ]; then
  VERSION_DIR="${SPARKLE}/Versions/Current"
  "${SIGN[@]}" "${VERSION_DIR}/XPCServices/Installer.xpc"
  # The Downloader keeps its network-client entitlement.
  "${SIGN[@]}" --preserve-metadata=entitlements "${VERSION_DIR}/XPCServices/Downloader.xpc"
  "${SIGN[@]}" "${VERSION_DIR}/Autoupdate"
  "${SIGN[@]}" "${VERSION_DIR}/Updater.app"
  "${SIGN[@]}" "${SPARKLE}"
fi

# The framework's new signature breaks the app's seal, so sign the app again, keeping the
# entitlements Xcode gave it. The extensions in PlugIns are unchanged and keep their signatures.
"${SIGN[@]}" --preserve-metadata=entitlements,requirements,flags "${APP_PATH}"

codesign --verify --deep --strict --verbose=2 "${APP_PATH}"

# Every Mach-O in the bundle must now carry a secure timestamp and the hardened runtime.
FAILED=0
while IFS= read -r -d '' FILE; do
  if file -b "${FILE}" | grep -q 'Mach-O'; then
    INFO=$(codesign -dvv "${FILE}" 2>&1 || true)
    if ! grep -q '^Timestamp=' <<<"${INFO}" || ! grep -q 'flags=.*runtime' <<<"${INFO}"; then
      echo "Missing secure timestamp or hardened runtime: ${FILE#"${APP_PATH}"/}" >&2
      FAILED=1
    fi
    if codesign -d --entitlements - --xml "${FILE}" 2>/dev/null | grep -q 'get-task-allow'; then
      echo "Has the get-task-allow entitlement: ${FILE#"${APP_PATH}"/}" >&2
      FAILED=1
    fi
  fi
done < <(find "${APP_PATH}" -type f -perm -u+x -print0)

# Every embedded app extension must carry com.apple.security.app-sandbox, or macOS pkd rejects
# it at registration time ("plug-ins must be sandboxed") when CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
# suppresses Xcode's synthesized base entitlements.
for APPEX in "${APP_PATH}/Contents/PlugIns/"*.appex; do
  [ -d "${APPEX}" ] || continue
  if ! codesign -d --entitlements - --xml "${APPEX}" 2>/dev/null | grep -q 'com.apple.security.app-sandbox'; then
    echo "Missing com.apple.security.app-sandbox entitlement: ${APPEX#"${APP_PATH}"/}" >&2
    FAILED=1
  fi
done

if [ "${FAILED}" -ne 0 ]; then
  exit 1
fi
echo "Every binary in ${APP_PATH##*/} is ready for notarization."
