#!/bin/bash
# Build the personal "Ehcast Hardened.app" into build/Hardened/. See docs/development.md.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
IDENTITY="Ehcast Self-Signed"
BUNDLE_ID="io.github.andriitech.ehcast.hardened"
OUT="build/Hardened"
DERIVED="$OUT/DerivedData"
APP="$OUT/Ehcast Hardened.app"

if ! security find-identity -p codesigning | grep -q "$IDENTITY"; then
    echo "✗ '$IDENTITY' code-signing identity not found — create it once (docs/signing.md)." >&2
    exit 1
fi

echo "▸ Building Ehcast Hardened.app (Release + Config/Hardened.xcconfig)…"
xcodebuild -project Tinycast.xcodeproj -scheme Tinycast -configuration Release \
    -derivedDataPath "$DERIVED" -xcconfig Config/Hardened.xcconfig \
    ${1:+MARKETING_VERSION="$1"} \
    build

rm -rf "$APP"
ditto "$DERIVED/Build/Products/Release/Ehcast Hardened.app" "$APP"

echo "▸ Verifying ${APP}"
codesign --verify --deep --strict "$APP"
SIGNATURE="$(codesign -dv --verbose=4 "$APP" 2>&1)"
grep -q "^Identifier=${BUNDLE_ID}$" <<<"$SIGNATURE" || { echo "✗ wrong identifier" >&2; exit 1; }
grep -q "flags=.*(runtime)" <<<"$SIGNATURE" || { echo "✗ hardened runtime is off" >&2; exit 1; }
SCHEMES="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleURLTypes:0:CFBundleURLSchemes' "$APP/Contents/Info.plist")"
if grep -qi "raycast" <<<"$SCHEMES"; then
    echo "✗ the app still claims a Raycast URL scheme" >&2
    exit 1
fi

echo "✓ $APP"
