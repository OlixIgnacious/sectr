#!/usr/bin/env bash
set -euo pipefail

# Builds the Mac App Store submission package: build/mas/Sectr.app signed with
# App Store entitlements + Sectr_MAS.provisionprofile, wrapped in a signed
# installer .pkg ready for Transporter or `xcrun altool --upload-app`.
#
# Requires locally installed:
#   - "Apple Distribution: Ashwini Sharma (CDDA5PPCPS)"
#   - "3rd Party Mac Developer Installer: Ashwini Sharma (CDDA5PPCPS)"
#   - ~/Library/MobileDevice/Provisioning Profiles/Sectr_MAS.provisionprofile

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="${DERIVED_DATA:-/tmp/sectr-derived}"
BUILD_DIR="${ROOT_DIR}/build"
# The bundle must be named Sectr.app: productbuild installs it under this exact
# name in /Applications. It lives in build/mas/ so it stays apart from the
# direct-download build.
APP_DIR="${BUILD_DIR}/mas/Sectr.app"
VERSION="${VERSION:-1.0.0}"
BUILD_NUM="${BUILD_NUM:-3}"
PKG_PATH="${BUILD_DIR}/Sectr-${VERSION}-MAS.pkg"
PROFILES_DIR="$HOME/Library/MobileDevice/Provisioning Profiles"
if [[ -n "${MAS_PROVISIONING_PROFILE:-}" ]]; then
  PROFILE="${MAS_PROVISIONING_PROFILE}"
elif [[ -f "${PROFILES_DIR}/Sectr_MAS.provisionprofile" ]]; then
  PROFILE="${PROFILES_DIR}/Sectr_MAS.provisionprofile"
else
  PROFILE="${PROFILES_DIR}/Sectr.provisionprofile"
fi

echo "==> Building Sectr App Store (${VERSION} build ${BUILD_NUM})..."
xcodebuild \
  -project "${ROOT_DIR}/Sectr.xcodeproj" \
  -scheme "Sectr App Store" \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "${DERIVED_DATA}" \
  CODE_SIGNING_ALLOWED=NO \
  MARKETING_VERSION="${VERSION}" \
  CURRENT_PROJECT_VERSION="${BUILD_NUM}" \
  build

mkdir -p "$(dirname "${APP_DIR}")"
rm -rf "${APP_DIR}"
cp -R "${DERIVED_DATA}/Build/Products/Release-appstore/Sectr.app" "${APP_DIR}"

if [[ ! -f "${PROFILE}" ]]; then
  echo "ERROR: Provisioning profile not found at: ${PROFILE}" >&2
  echo "Download 'Sectr MAS' from developer.apple.com and place it there." >&2
  exit 1
fi

echo "==> Embedding provisioning profile..."
cp "${PROFILE}" "${APP_DIR}/Contents/embedded.provisionprofile"

# Strip browser quarantine / xattrs before signing (prevents ITMS-91109).
echo "==> Stripping extended attributes..."
xattr -cr "${APP_DIR}"

APP_IDENTITY="${MAS_APP_SIGNING_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | grep 'Apple Distribution' | head -1 | awk -F'"' '{print $2}')}"
if [[ -z "${APP_IDENTITY}" ]]; then
  echo "ERROR: No 'Apple Distribution' signing identity found in Keychain." >&2
  exit 1
fi

echo "==> Signing with: ${APP_IDENTITY}"
codesign --force --deep --options runtime --timestamp \
  --entitlements "${ROOT_DIR}/SectrApp/Sectr-AppStore.entitlements" \
  --sign "${APP_IDENTITY}" \
  "${APP_DIR}"
codesign --verify --deep --strict --verbose=2 "${APP_DIR}"

INSTALLER_IDENTITY="${MAS_INSTALLER_SIGNING_IDENTITY:-$(security find-identity -v 2>/dev/null | grep '3rd Party Mac Developer Installer' | head -1 | awk -F'"' '{print $2}')}"
if [[ -z "${INSTALLER_IDENTITY}" ]]; then
  echo "ERROR: No '3rd Party Mac Developer Installer' signing identity found in Keychain." >&2
  exit 1
fi

echo "==> Packaging signed installer .pkg..."
rm -f "${PKG_PATH}"
productbuild --component "${APP_DIR}" /Applications \
  --sign "${INSTALLER_IDENTITY}" \
  "${PKG_PATH}"

echo "==> Ready for App Store Connect:"
echo "    App: ${APP_DIR}"
echo "    PKG: ${PKG_PATH}"
echo "    Upload via Transporter or: xcrun altool --upload-app -f \"${PKG_PATH}\" -t macos ..."
