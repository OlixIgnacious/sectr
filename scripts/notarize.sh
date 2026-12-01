#!/usr/bin/env bash
set -euo pipefail

# Phase 2+ Release/Notarization Pipeline for Sectr (Direct .dmg distribution)
# Usage:
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
#   NOTARY_PROFILE="sectr-notary" \
#   ./scripts/notarize.sh

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="${DERIVED_DATA:-/tmp/sectr-derived}"
ARCHIVE_PATH="${ARCHIVE_PATH:-/tmp/Sectr.xcarchive}"
EXPORT_DIR="${EXPORT_DIR:-/tmp/sectr-export}"
APP_PATH="${EXPORT_DIR}/Sectr.app"
DMG_PATH="${DMG_PATH:-/tmp/Sectr.dmg}"

DEVELOPER_ID="${DEVELOPER_ID:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

echo "==> Building Release archive with Hardened Runtime..."
xcodebuild archive \
  -project "${ROOT_DIR}/Sectr.xcodeproj" \
  -scheme "Sectr" \
  -configuration Release \
  -derivedDataPath "${DERIVED_DATA}" \
  -archivePath "${ARCHIVE_PATH}" \
  ENABLE_HARDENED_RUNTIME=YES \
  ${DEVELOPER_ID:+CODE_SIGN_IDENTITY="${DEVELOPER_ID}"}

mkdir -p "${EXPORT_DIR}"
rm -rf "${APP_PATH}"
cp -R "${ARCHIVE_PATH}/Products/Applications/Sectr.app" "${APP_PATH}"

if [[ -n "${DEVELOPER_ID}" ]]; then
  echo "==> Re-signing with Developer ID + Hardened Runtime + timestamp..."
  codesign --force --deep --options runtime --timestamp \
    --entitlements "${ROOT_DIR}/SectrApp/Sectr.entitlements" \
    --sign "${DEVELOPER_ID}" "${APP_PATH}"
  codesign --verify --deep --strict --verbose=2 "${APP_PATH}"
fi

echo "==> Creating .dmg..."
rm -f "${DMG_PATH}"
hdiutil create -volname "Sectr" -srcfolder "${APP_PATH}" -ov -format UDZO "${DMG_PATH}"

if [[ -n "${DEVELOPER_ID}" ]]; then
  codesign --force --timestamp --sign "${DEVELOPER_ID}" "${DMG_PATH}"
fi

if [[ -n "${NOTARY_PROFILE}" ]]; then
  echo "==> Submitting to Apple Notary Service..."
  xcrun notarytool submit "${DMG_PATH}" --keychain-profile "${NOTARY_PROFILE}" --wait
  echo "==> Stapling notarization ticket..."
  xcrun stapler staple "${DMG_PATH}"
  spctl -a -vvv -t install "${APP_PATH}" || true
else
  echo "NOTARY_PROFILE not set; skipped notarytool submit & stapler."
fi

echo "==> Done: ${DMG_PATH}"
