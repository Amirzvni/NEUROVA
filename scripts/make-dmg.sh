#!/bin/bash
# Builds NEUROVA in Release and packages it as a shareable DMG in dist/.
# No paid Apple Developer account needed: the app is ad-hoc signed.
# Recipients see a one-time "Apple could not verify" prompt (see "Read me first.txt" inside the DMG).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(grep -E '^\s+MARKETING_VERSION:' project.yml | head -1 | sed -E 's/.*"([^"]+)".*/\1/')
DERIVED=build/DerivedData
APP="$DERIVED/Build/Products/Release/NEUROVA.app"
STAGE=$(mktemp -d)
OUT="dist/NEUROVA-$VERSION.dmg"

echo "› Running core tests"
(cd Packages/NeurovaKit && swift test 2>&1 | grep -E "Test run|✘|error:" )
if (cd Packages/NeurovaKit && swift test 2>&1 | grep -q "✘"); then echo "Tests failed; not packaging."; exit 1; fi

echo "› Checking strings"
./scripts/check-strings.sh

echo "› Generating project and building Release"
xcodegen generate -q
xcodebuild -project NEUROVA.xcodeproj -scheme NEUROVA -configuration Release \
  -derivedDataPath "$DERIVED" -destination "generic/platform=macOS" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" build -quiet

echo "› Verifying signature"
codesign --verify --deep --strict "$APP"

echo "› Packaging $OUT"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Read me first.txt" <<'TXT'
NEUROVA — install
1. Drag NEUROVA into Applications.
2. Open it. macOS will say Apple could not verify it (NEUROVA is a personal app, not sold on the App Store).
3. Open System Settings → Privacy & Security, scroll down, click "Open Anyway" next to NEUROVA, and confirm.
   (Or in Terminal: xattr -dr com.apple.quarantine /Applications/NEUROVA.app)
You only need to do this once.

CORTANA's AI features need Claude Code installed and logged in with your own Claude account:
https://docs.claude.com/claude-code
Requires macOS 15 or later.

Created by Amir Rezvani ❤️
TXT
mkdir -p dist
rm -f "$OUT"
hdiutil create -volname "NEUROVA" -srcfolder "$STAGE" -format UDZO -ov "$OUT" -quiet
rm -rf "$STAGE"
shasum -a 256 "$OUT"
echo "✓ $OUT"
