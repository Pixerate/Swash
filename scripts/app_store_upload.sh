#!/bin/bash
# Exports an archive to App Store Connect (destination: upload), retrying when the
# connection drops. See GOTCHAS #187.
#
#   scripts/app_store_upload.sh <archive> <export-options.plist> <export-path>
#
# Needs API_KEY_PATH, APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID.
# ATTEMPTS (default 3) and RETRY_DELAY (seconds, default 60) can be overridden.
set -uo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: $0 <archive> <export-options.plist> <export-path>" >&2
  exit 64
fi
ARCHIVE="$1"
OPTIONS="$2"
EXPORT_PATH="$3"
ATTEMPTS="${ATTEMPTS:-3}"
RETRY_DELAY="${RETRY_DELAY:-60}"
: "${API_KEY_PATH:?}" "${APP_STORE_CONNECT_KEY_ID:?}" "${APP_STORE_CONNECT_ISSUER_ID:?}"

LOG="$(mktemp)"
trap 'rm -f "$LOG"' EXIT

for attempt in $(seq 1 "$ATTEMPTS"); do
  rm -rf "$EXPORT_PATH"
  xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$OPTIONS" \
    -exportPath "$EXPORT_PATH" \
    -allowProvisioningUpdates \
    -authenticationKeyPath "$API_KEY_PATH" \
    -authenticationKeyID "$APP_STORE_CONNECT_KEY_ID" \
    -authenticationKeyIssuerID "$APP_STORE_CONNECT_ISSUER_ID" 2>&1 | tee "$LOG"
  status=${PIPESTATUS[0]}
  [ "$status" -eq 0 ] && exit 0

  # A dropped connection can hide an upload that Apple did receive, so on a retry
  # Apple's "already uploaded" answer means the earlier attempt got through.
  if [ "$attempt" -gt 1 ] && grep -qiE "Redundant Binary Upload|already (been )?uploaded a build|bundle version must be higher than the previously uploaded" "$LOG"; then
    echo "An earlier attempt reached App Store Connect; this build is already there."
    exit 0
  fi

  if [ "$attempt" -lt "$ATTEMPTS" ] && grep -qiE "Internet connection appears to be offline|network connection was lost|timed out|could not connect|connection reset|NSURLErrorDomain|status code 5[0-9][0-9]" "$LOG"; then
    echo "::warning::Upload attempt $attempt of $ATTEMPTS lost its connection. Retrying in ${RETRY_DELAY}s."
    sleep "$RETRY_DELAY"
    continue
  fi
  exit "$status"
done
