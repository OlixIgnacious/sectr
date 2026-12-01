#!/usr/bin/env bash
set -euo pipefail

# Build, Developer ID sign, notarize, staple, and package Sectr.app (.zip + .dmg).
# Mirrors keyholder's signing/notarization flow:
#   - Auto-detects installed "Developer ID Application" identity unless DEVELOPER_ID is set.
#   - Notarizes via either NOTARY_PROFILE (keychain profile) or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="${DERIVED_DATA:-/tmp/sectr-derived}"
EXPORT_DIR="${EXPORT_DIR:-/tmp/sectr-export}"
APP_PATH="${EXPORT_DIR}/Sectr.app"
VERSION="${VERSION:-1.0.0}"
ZIP_PATH="${ZIP_PATH:-/tmp/Sectr-macOS-v${VERSION}.zip}"
DMG_PATH="${DMG_PATH:-/tmp/Sectr-macOS-v${VERSION}.dmg}"

DEVELOPER_ID="${DEVELOPER_ID:-$(security find-identity -v -p codesigning 2>/dev/null | grep 'Developer ID Application' | head -1 | awk -F'"' '{print $2}')}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
APPLE_ID="${APPLE_ID:-}"
APPLE_TEAM_ID="${APPLE_TEAM_ID:-}"
APPLE_APP_PASSWORD="${APPLE_APP_PASSWORD:-}"

echo "==> Building Release Sectr.app with Hardened Runtime..."
xcodebuild \
  -project "${ROOT_DIR}/Sectr.xcodeproj" \
  -scheme "Sectr" \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "${DERIVED_DATA}" \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_HARDENED_RUNTIME=YES \
  build

mkdir -p "${EXPORT_DIR}"
rm -rf "${APP_PATH}"
cp -R "${DERIVED_DATA}/Build/Products/Release/Sectr.app" "${APP_PATH}"

if [[ -z "${DEVELOPER_ID}" ]]; then
  echo "ERROR: No 'Developer ID Application' certificate found in Keychain." >&2
  exit 1
fi

echo "==> Signing with: ${DEVELOPER_ID}"
codesign --force --deep --options runtime --timestamp \
  --entitlements "${ROOT_DIR}/SectrApp/Sectr.entitlements" \
  --sign "${DEVELOPER_ID}" "${APP_PATH}"
codesign --verify --deep --strict --verbose=2 "${APP_PATH}"

NOTARIZE_ZIP="/tmp/sectr-notarize.zip"
rm -f "${NOTARIZE_ZIP}"
ditto -c -k --keepParent "${APP_PATH}" "${NOTARIZE_ZIP}"

if [[ -n "${NOTARY_PROFILE}" ]]; then
  echo "==> Submitting to Apple Notary Service (keychain profile: ${NOTARY_PROFILE})..."
  xcrun notarytool submit "${NOTARIZE_ZIP}" --keychain-profile "${NOTARY_PROFILE}" --wait
  xcrun stapler staple "${APP_PATH}"
elif [[ -n "${APPLE_ID}" && -n "${APPLE_TEAM_ID}" && -n "${APPLE_APP_PASSWORD}" ]]; then
  echo "==> Submitting to Apple Notary Service (Apple ID: ${APPLE_ID})..."
  xcrun notarytool submit "${NOTARIZE_ZIP}" \
    --apple-id "${APPLE_ID}" \
    --team-id "${APPLE_TEAM_ID}" \
    --password "${APPLE_APP_PASSWORD}" \
    --wait
  xcrun stapler staple "${APP_PATH}"
else
  echo "WARNING: Neither NOTARY_PROFILE nor APPLE_ID/APPLE_TEAM_ID/APPLE_APP_PASSWORD set; skipping notarization."
fi
rm -f "${NOTARIZE_ZIP}"

echo "==> Packaging stapled .zip and .dmg..."
rm -f "${ZIP_PATH}" "${DMG_PATH}"
ditto -c -k --keepParent "${APP_PATH}" "${ZIP_PATH}"
hdiutil create -volname "Sectr" -srcfolder "${APP_PATH}" -ov -format UDZO "${DMG_PATH}"
codesign --force --timestamp --sign "${DEVELOPER_ID}" "${DMG_PATH}"

if [[ -n "${NOTARY_PROFILE}" ]]; then
  xcrun notarytool submit "${DMG_PATH}" --keychain-profile "${NOTARY_PROFILE}" --wait
  xcrun stapler staple "${DMG_PATH}"
elif [[ -n "${APPLE_ID}" && -n "${APPLE_TEAM_ID}" && -n "${APPLE_APP_PASSWORD}" ]]; then
  xcrun notarytool submit "${DMG_PATH}" \
    --apple-id "${APPLE_ID}" \
    --team-id "${APPLE_TEAM_ID}" \
    --password "${APPLE_APP_PASSWORD}" \
    --wait
  xcrun stapler staple "${DMG_PATH}"
fi

spctl -a -vvv -t exec "${APP_PATH}" || true
echo "==> Ready:"
echo "    App: ${APP_PATH}"
echo "    Zip: ${ZIP_PATH} ($(shasum -a 256 "${ZIP_PATH}" | cut -d' ' -f1))"
echo "    DMG: ${DMG_PATH} ($(shasum -a 256 "${DMG_PATH}" | cut -d' ' -f1))"
