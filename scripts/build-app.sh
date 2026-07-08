#!/usr/bin/env bash
# build-app.sh -- release-build Dictation OS, assemble the .app bundle, render Info.plist,
# codesign with the stable self-signed identity, and install to /Applications.
#
# TCC ties granted permissions to (signing identity + bundle id + install path). Keeping all three
# fixed across rebuilds is what stops macOS re-asking for permissions on every build. See
# scripts/make-cert.md for the one-time certificate, and PRD.md for why.
set -euo pipefail

# --- config (frozen) --------------------------------------------------------
BUNDLE_ID="com.olli.dictation-os"
SIGN_IDENTITY="dictation-dev"
EXECUTABLE="DictationApp"
APP_NAME="Dictation"
SHORT_VERSION="0.1.0"
BUILD_VERSION="$(date +%Y%m%d%H%M 2>/dev/null || echo 1)"
INSTALL_DIR="/Applications"

# --- paths ------------------------------------------------------------------
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
RELEASE_DIR="$ROOT/.build/release"
APP="$ROOT/.build/${APP_NAME}.app"
TEMPLATE="$ROOT/Resources/Info.plist.template"

echo "==> swift build -c release --arch arm64"
swift build -c release --arch arm64 --product "$EXECUTABLE"

echo "==> assembling ${APP_NAME}.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$RELEASE_DIR/$EXECUTABLE" "$APP/Contents/MacOS/$EXECUTABLE"

echo "==> rendering Info.plist"
sed -e "s/__EXECUTABLE__/${EXECUTABLE}/g" \
    -e "s/__SHORT_VERSION__/${SHORT_VERSION}/g" \
    -e "s/__BUILD_VERSION__/${BUILD_VERSION}/g" \
    "$TEMPLATE" > "$APP/Contents/Info.plist"

# Copy any app resources (icons etc.) if present.
if [ -d "$ROOT/Resources/app" ]; then
  cp -R "$ROOT/Resources/app/." "$APP/Contents/Resources/"
fi

echo "==> codesign as '${SIGN_IDENTITY}' (identifier ${BUNDLE_ID})"
# Strip extended attributes (FinderInfo/provenance) first; codesign rejects them as "detritus".
xattr -cr "$APP"
codesign --force --deep --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP"
codesign --verify --verbose=2 "$APP"

echo "==> installing to ${INSTALL_DIR}/${APP_NAME}.app"
rm -rf "${INSTALL_DIR:?}/${APP_NAME}.app"
cp -R "$APP" "${INSTALL_DIR}/${APP_NAME}.app"

echo "==> done: ${INSTALL_DIR}/${APP_NAME}.app"
echo "    signed by: $(codesign -dvv "${INSTALL_DIR}/${APP_NAME}.app" 2>&1 | grep -i 'Authority=' | head -1 || true)"
