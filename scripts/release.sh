#!/bin/bash
# Publishes a new CLMM release, in-app update included, in one go:
#   ./scripts/release.sh            -> next patch version (1.0.0 -> 1.0.1)
#   ./scripts/release.sh minor      -> 1.0.3 -> 1.1.0   (or: major)
#   ./scripts/release.sh 1.2.0      -> that version
# Options: -y (don't ask before publishing), --skip-tests, --no-notes (publish without docs/release-notes/<version>.md),
#   --dry-run (do and check everything up to publishing, then put Info.plist back and stop).
#
# It checks the repository and the signing key, raises the version and build number, runs the tests, packs the
# universal and Apple silicon builds, signs the update feed (build/appcast.xml) and checks it, then commits
# "CLMM <version>", tags v<version>, pushes, and creates the GitHub release with every file the update needs.
# Nothing leaves this Mac before the confirmation; if a step fails before it, Info.plist is put back.
set -Eeuo pipefail
cd "$(dirname "$0")/.."

REPO="huydang9/CLMM"
PLIST="Resources/Info.plist"
ASK=1
TESTS=1
NOTES_REQUIRED=1
DRY_RUN=0
TARGET=""
for arg in "$@"; do
  case "$arg" in
    -y|--yes) ASK=0 ;;
    --skip-tests) TESTS=0 ;;
    --no-notes) NOTES_REQUIRED=0 ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,12p' "$0" | grep '^#'; exit 0 ;;
    -*) echo "Unknown option: $arg" >&2; exit 1 ;;
    *) TARGET="$arg" ;;
  esac
done

step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
fail() { printf '\033[1;31mError: %s\033[0m\n' "$*" >&2; exit 1; }

# --- The version ------------------------------------------------------------------------------------------------
CURRENT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
IFS=. read -r MAJOR MINOR PATCH <<< "$CURRENT"
case "${TARGET:-patch}" in
  patch) VERSION="$MAJOR.$MINOR.$((PATCH + 1))" ;;
  minor) VERSION="$MAJOR.$((MINOR + 1)).0" ;;
  major) VERSION="$((MAJOR + 1)).0.0" ;;
  *) VERSION="$TARGET" ;;
esac
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "\"$VERSION\" is not a version like 1.2.3"
[ "$(printf '%s\n%s\n' "$CURRENT" "$VERSION" | sort -V | tail -1)" = "$VERSION" ] && [ "$VERSION" != "$CURRENT" ] \
  || fail "$VERSION is not newer than the current $CURRENT"
TAG="v$VERSION"
NOTES="docs/release-notes/$VERSION.md"

# --- Checks, before anything changes ----------------------------------------------------------------------------
step "Checking CLMM $CURRENT -> $VERSION"
[ "$(git branch --show-current)" = "main" ] || fail "switch to main first"
# The release notes for this version may be new; nothing else may be uncommitted.
DIRTY="$(git status --porcelain | grep -v " $NOTES\$" || true)"
if [ -n "$DIRTY" ]; then
  [ "$DRY_RUN" = 1 ] && echo "Uncommitted changes (fine for a dry run):"$'\n'"$DIRTY" || fail "commit or stash these first:
$DIRTY"
fi
gh auth status >/dev/null 2>&1 || fail "gh is not logged in (gh auth login)"
git fetch --quiet origin main --tags
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || fail "main is not the same as origin/main (pull or push first)"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && fail "tag $TAG already exists"
gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 && fail "release $TAG already exists on GitHub"
if [ ! -f "$NOTES" ]; then
  [ "$NOTES_REQUIRED" = 1 ] && fail "write the release notes first: $NOTES (Markdown, shown in the update window;
see docs/release-notes/$CURRENT.md), or pass --no-notes"
  echo "No $NOTES: the update window shows no notes."
fi

swift package resolve >/dev/null
SPARKLE_BIN="$(dirname "$(find .build/artifacts -path '*Sparkle/bin/generate_appcast' | head -1)")"
APP_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$PLIST")"
KEYCHAIN_KEY="$("$SPARKLE_BIN/generate_keys" --account CLMM -p 2>/dev/null)" \
  || fail "no update signing key in the Keychain (account CLMM); import your backup with:
$SPARKLE_BIN/generate_keys --account CLMM -f <backup file>"
[ "$KEYCHAIN_KEY" = "$APP_KEY" ] || fail "the Keychain's signing key doesn't match SUPublicEDKey in $PLIST"
echo "Signing key OK, gh OK, main up to date, $TAG is free."

# --- Build -----------------------------------------------------------------------------------------------------
PUBLISHED=0
restore() { [ "$PUBLISHED" = 1 ] || { git checkout -- "$PLIST" 2>/dev/null; echo "Put $PLIST back to $CURRENT."; }; }
trap 'restore' ERR
trap 'restore; exit 130' INT

step "Version"
./scripts/bump-version.sh "$VERSION"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"

if [ "$TESTS" = 1 ]; then
  step "Tests"
  mkdir -p build
  if swift test > build/release-tests.log 2>&1; then
    grep -E "Test run with|Executed [0-9]+ tests" build/release-tests.log | tail -2
  else
    grep -E "✘|error:" build/release-tests.log | head -20
    restore; fail "tests failed (build/release-tests.log; --skip-tests to release anyway)"
  fi
fi

step "Apple silicon build"
ARCH=arm64 ./scripts/package-release.sh
step "Universal build and update feed"
./scripts/package-release.sh

# --- Check what will be published --------------------------------------------------------------------------
step "Checking the update feed"
ZIP="build/CLMM-$VERSION.zip"
FILES=("build/CLMM-$VERSION.dmg" "$ZIP" "build/CLMM-$VERSION-arm64.dmg" "build/CLMM-$VERSION-arm64.zip" "build/appcast.xml")
for f in "${FILES[@]}"; do [ -s "$f" ] || { restore; fail "missing $f"; }; done
FEED="build/appcast.xml"
grep -q "<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>" "$FEED" || { restore; fail "appcast.xml is not for $VERSION"; }
grep -q "<sparkle:version>$BUILD</sparkle:version>" "$FEED" || { restore; fail "appcast.xml doesn't have build $BUILD"; }
grep -q "url=\"https://github.com/$REPO/releases/download/$TAG/CLMM-$VERSION.zip\"" "$FEED" || { restore; fail "appcast.xml links elsewhere"; }
grep -q "length=\"$(stat -f %z "$ZIP")\"" "$FEED" || { restore; fail "appcast.xml's size doesn't match $ZIP"; }
SIGNATURE="$(grep -o 'sparkle:edSignature="[^"]*"' "$FEED" | head -1 | cut -d'"' -f2)"
# Checked with the public key the app holds, the way Sparkle will check it.
CHECKER="$(mktemp -d)/verify.swift"
cat > "$CHECKER" <<'SWIFT'
import CryptoKit
import Foundation
let a = CommandLine.arguments
guard let key = Data(base64Encoded: a[1]), let signature = Data(base64Encoded: a[2]),
      let file = FileManager.default.contents(atPath: a[3]),
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else { exit(2) }
exit(publicKey.isValidSignature(signature, for: file) ? 0 : 1)
SWIFT
swift "$CHECKER" "$APP_KEY" "$SIGNATURE" "$ZIP" || { restore; fail "the zip's signature doesn't match SUPublicEDKey"; }
lipo -archs "build/CLMM.app/Contents/MacOS/DonDep" | grep -q x86_64 || { restore; fail "build/CLMM.app is not universal"; }
echo "appcast.xml: CLMM $VERSION (build $BUILD), signature valid, size and link match."

# --- Publish -----------------------------------------------------------------------------------------------
echo
echo "Ready to publish CLMM $VERSION (build $BUILD):"
echo "  commit \"CLMM $VERSION\" on main, tag $TAG, push to GitHub"
echo "  release $TAG with: ${FILES[*]}"
if [ "$DRY_RUN" = 1 ]; then
  restore; echo "Dry run: nothing published; the builds stay in build/."; exit 0
fi
if [ "$ASK" = 1 ]; then
  read -r -p "Publish now? [y/N] " answer
  [[ "$answer" =~ ^[Yy]$ ]] || { restore; echo "Not published; the builds stay in build/."; exit 1; }
fi

step "Commit, tag and push"
PUBLISHED=1
git add "$PLIST"
[ -f "$NOTES" ] && git add "$NOTES"
git commit -m "CLMM $VERSION"
git tag "$TAG"
git push origin main
git push origin "$TAG"

step "GitHub release"
if [ -f "$NOTES" ]; then NOTES_ARG=(--notes-file "$NOTES"); else NOTES_ARG=(--notes "CLMM $VERSION"); fi
gh release create "$TAG" "${FILES[@]}" --repo "$REPO" --title "CLMM $VERSION" --verify-tag "${NOTES_ARG[@]}"

step "Checking what installed copies will see"
LIVE=""
for _ in 1 2 3 4 5 6; do
  LIVE="$(curl -fsL "https://github.com/$REPO/releases/latest/download/appcast.xml" 2>/dev/null || true)"
  grep -q "<sparkle:shortVersionString>$VERSION<" <<< "$LIVE" && break
  sleep 5
done
if grep -q "<sparkle:shortVersionString>$VERSION<" <<< "$LIVE"; then
  echo "The live feed offers $VERSION."
else
  echo "Warning: the live feed doesn't show $VERSION yet (GitHub may still be catching up); check
https://github.com/$REPO/releases/latest/download/appcast.xml in a few minutes."
fi
printf '\n\033[1;32mCLMM %s is out: https://github.com/%s/releases/tag/%s\033[0m\n' "$VERSION" "$REPO" "$TAG"
