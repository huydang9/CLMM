#!/bin/bash
# Sets the version for the next release and raises the build number by one:
#   ./scripts/bump-version.sh 1.1.0
# The build number (CFBundleVersion) is what in-app updates compare, so it must go up with every release.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: $0 <version>, e.g. 1.1.0}"
PLIST="${PLIST:-Resources/Info.plist}"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $((BUILD + 1))" "$PLIST"
echo "CLMM $VERSION (build $((BUILD + 1)))"
