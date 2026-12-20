#!/bin/bash
# Builds a universal release of CLMM and packs it for download:
#   build/CLMM-<version>.dmg  (drag CLMM into Applications)
#   build/CLMM-<version>.zip
#   build/appcast.xml         (the in-app update feed: the zip above, signed with the EdDSA key in your Keychain)
# Release notes for the update window: docs/release-notes/<version>.md, if it exists.
# ARCH=arm64 ./scripts/package-release.sh packs an Apple silicon only build instead, as CLMM-<version>-arm64.dmg/.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ -n "${ARCH:-}" ]; then ARCH="$ARCH" ./scripts/build-app.sh; else UNIVERSAL=1 ./scripts/build-app.sh; fi
APP="build/CLMM.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
SUFFIX="${ARCH:+-$ARCH}"
DMG="build/CLMM-$VERSION$SUFFIX.dmg"
ZIP="build/CLMM-$VERSION$SUFFIX.zip"

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG" "$ZIP"
hdiutil create -volname "CLMM $VERSION" -srcfolder "$STAGING" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
ditto -c -k --keepParent "$APP" "$ZIP"

lipo -archs "$APP/Contents/MacOS/DonDep"
echo "Packed $DMG and $ZIP"

# The update feed lists only the universal zip, so an Intel Mac is never offered an Apple silicon build.
if [ -z "${ARCH:-}" ]; then
  SPARKLE_BIN="$(dirname "$(find .build/artifacts -path '*Sparkle/bin/generate_appcast' | head -1)")"
  UPDATES="build/updates"
  rm -rf "$UPDATES"
  mkdir -p "$UPDATES"
  cp "$ZIP" "$UPDATES/"
  NOTES="docs/release-notes/$VERSION.md"
  [ -f "$NOTES" ] && cp "$NOTES" "$UPDATES/CLMM-$VERSION.md"
  # Signs the zip with the private key stored in the Keychain as "CLMM" (made once by generate_keys --account CLMM).
  "$SPARKLE_BIN/generate_appcast" --account CLMM --embed-release-notes \
    --download-url-prefix "https://github.com/huydang9/CLMM/releases/download/v$VERSION/" "$UPDATES"
  cp "$UPDATES/appcast.xml" build/appcast.xml
  echo "Wrote build/appcast.xml"
fi
