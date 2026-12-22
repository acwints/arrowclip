#!/bin/bash
# Builds Arrowclip.app and installs it to ~/Applications (or INSTALL_DIR).
#   BUNDLE_ID     override CFBundleIdentifier
#   SIGN_IDENTITY codesign identity (default: first Apple Development certificate, else ad-hoc "-")
#   INSTALL_DIR   install destination (default: ~/Applications); SKIP_INSTALL=1 only builds build/Arrowclip.app
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

# Stage and sign outside iCloud-synced folders so FileProvider extended attributes never break codesign.
STAGE=$(mktemp -d /tmp/arrowclip-build.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Arrowclip.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Arrowclip.icns "$APP/Contents/Resources/Arrowclip.icns"
cp Resources/Assets.car "$APP/Contents/Resources/Assets.car"
cp Resources/Presets/*.png "$APP/Contents/Resources/"
cp -R Resources/Fonts "$APP/Contents/Resources/"
cp .build/release/Arrowclip "$APP/Contents/MacOS/Arrowclip"
cp Info.plist "$APP/Contents/Info.plist"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"

if [[ -n "${BUNDLE_ID:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
fi

xattr -cr "$APP"

# A stable signing identity keeps macOS permissions across rebuilds.
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/{print $2; exit}' || true)
fi
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/{print $2; exit}' || true)
fi
if [[ "${SIGN_IDENTITY:-}" == "Developer ID Application:"* ]]; then
  codesign --force --timestamp --options runtime --entitlements Arrowclip.entitlements --sign "$SIGN_IDENTITY" "$APP"
else
  codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
fi

if [[ "${SKIP_INSTALL:-0}" == "1" ]]; then
  # Only release builds keep a copy in the repo; replacing it repeatedly inside an iCloud-synced
  # folder leaves "Arrowclip 2.app"-style duplicates that macOS then lists in Privacy settings.
  mkdir -p build
  rm -rf build/Arrowclip.app
  ditto "$APP" build/Arrowclip.app
  echo "Built build/Arrowclip.app (signed: ${SIGN_IDENTITY:-ad-hoc})"
  exit 0
fi

DEST="${INSTALL_DIR:-$HOME/Applications}"
mkdir -p "$DEST"
pkill -x Arrowclip 2>/dev/null || true
rm -rf "$DEST/Arrowclip.app"
ditto "$APP" "$DEST/Arrowclip.app"
echo "Installed $DEST/Arrowclip.app (signed: ${SIGN_IDENTITY:-ad-hoc})"
