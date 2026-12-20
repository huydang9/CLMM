#!/bin/bash
# Builds DonDep and wraps it in an ad-hoc signed app bundle.
#   ./scripts/build-app.sh          -> "build/CLMM.app" (release)
#   ./scripts/build-app.sh debug    -> build/DonDep-Debug.app (supports --preview <module>:<state>)
#   UNIVERSAL=1 ./scripts/build-app.sh -> runs on both Apple silicon and Intel Macs (needs Xcode)
#   ARCH=arm64 ./scripts/build-app.sh  -> Apple silicon only (or ARCH=x86_64 for Intel only)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
ARCHS=()
[ "${UNIVERSAL:-0}" = "1" ] && ARCHS=(--arch arm64 --arch x86_64)
[ -n "${ARCH:-}" ] && ARCHS=(--arch "$ARCH")
swift build -c "$CONFIG" --product DonDep ${ARCHS[@]+"${ARCHS[@]}"}
BIN_DIR="$(swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"
APP="build/CLMM.app"
[ "$CONFIG" = "debug" ] && APP="build/DonDep-Debug.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/DonDep" "$APP/Contents/MacOS/DonDep"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Regenerate with: swift scripts/make-icon.swift
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# English and Vietnamese strings (Localizable.strings/.stringsdict, InfoPlist.strings); see docs/DEVELOPMENT.md "Localization".
plutil -lint -s Resources/*.lproj/*
cp -R Resources/*.lproj "$APP/Contents/Resources/"
# Mona Sans (SIL OFL) and Tabler Icons (MIT), licences beside the fonts; registered by ATSApplicationFontsPath in Info.plist.
cp -R Resources/Fonts "$APP/Contents/Resources/"
# Sparkle (in-app updates), loaded through the @executable_path/../Frameworks rpath set in Package.swift. ditto keeps
# its symbolic links and the signature Sparkle ships it with.
mkdir -p "$APP/Contents/Frameworks"
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --sign - "$APP"

echo "Built $APP"
