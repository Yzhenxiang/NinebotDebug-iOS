#!/usr/bin/env bash
# Build an UNSIGNED .ipa you can feed to Sideloadly / AltStore / TrollStore and
# sign with your own Apple ID. Nothing here touches your developer account.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="${1:-Release}"
BUILD_DIR="build"
APP="NinebotDebug.app"
OUT="NinebotDebug-unsigned.ipa"

echo "==> xcodegen"
command -v xcodegen >/dev/null || { echo "xcodegen missing: brew install xcodegen"; exit 1; }
xcodegen generate

echo "==> xcodebuild ($CONFIG, device, unsigned)"
rm -rf "$BUILD_DIR"
xcodebuild \
  -project NinebotDebug.xcodeproj \
  -scheme NinebotDebug \
  -configuration "$CONFIG" \
  -sdk iphoneos \
  -derivedDataPath "$BUILD_DIR" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

SRC="$BUILD_DIR/Build/Products/$CONFIG-iphoneos/$APP"
[ -d "$SRC" ] || { echo "missing $SRC"; exit 1; }

echo "==> packaging $OUT"
rm -rf "$BUILD_DIR/Payload" "$OUT"
mkdir -p "$BUILD_DIR/Payload"
cp -R "$SRC" "$BUILD_DIR/Payload/"
# A stale signature inside the bundle makes most signers refuse the ipa.
rm -rf "$BUILD_DIR/Payload/$APP/_CodeSignature"
(cd "$BUILD_DIR" && zip -qry "../$OUT" Payload)

echo "==> done: $(pwd)/$OUT ($(du -h "$OUT" | cut -f1))"
echo "    sideload with: Sideloadly / AltStore / iOS App Signer using your own Apple ID"
