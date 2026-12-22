#!/bin/bash
# Builds a distributable dist/Arrowclip-<version>.zip.
#
#   scripts/release.sh 0.3.0
#
# Signing:
#   DEVELOPER_ID   "Developer ID Application: Name (TEAMID)". Signs with the hardened runtime.
#                  Without it the app is ad-hoc signed and users must clear quarantine to open it.
#   NOTARIZE_WITH_ASC=1 uses the authenticated App Store Connect CLI profile.
#   NOTARY_PROFILE notarytool keychain profile (xcrun notarytool store-credentials). Notarizes and staples.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version>}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD)}"

SKIP_INSTALL=1 SIGN_IDENTITY=- ./build.sh

# Sign and package outside the checkout so synced folders cannot add Finder attributes.
STAGE=$(mktemp -d /tmp/arrowclip-release.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Arrowclip.app"
ditto --norsrc build/Arrowclip.app "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  codesign --force --timestamp --options runtime --entitlements Arrowclip.entitlements --sign "$DEVELOPER_ID" "$APP"
else
  codesign --force --sign - "$APP"
fi
codesign --verify --strict "$APP"

mkdir -p dist
ZIP="dist/Arrowclip-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

if [[ "${NOTARIZE_WITH_ASC:-0}" == "1" || -n "${NOTARY_PROFILE:-}" ]]; then
  : "${DEVELOPER_ID:?Notarization requires a Developer ID identity}"
  if [[ "${NOTARIZE_WITH_ASC:-0}" == "1" ]]; then
    asc notarization submit --file "$ZIP" --wait
  else
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  fi
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute -vv "$APP"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
fi

(cd dist && shasum -a 256 "${ZIP##*/}") | tee "$ZIP.sha256"
