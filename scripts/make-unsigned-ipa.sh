#!/usr/bin/env bash
# 生成未签名 .ipa（供 Sideloadly / AltStore / TrollStore 自签名安装）。
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="${1:-Release}"
BUILD_DIR=".work/${CONFIG}"
STAGE_DIR=".work/包"
APP="NinebotDebug.app"
OUT="交付/九号调试-2.8.7-iOS-未签名.ipa"

echo "==> xcodegen"
command -v xcodegen >/dev/null || { echo "缺少 xcodegen：请先运行 brew install xcodegen"; exit 1; }
xcodegen generate

echo "==> xcodebuild ($CONFIG, generic/platform=iOS, unsigned)"
xcodebuild \
  -project NinebotDebug.xcodeproj \
  -scheme NinebotDebug \
  -configuration "$CONFIG" \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$BUILD_DIR" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

SRC="$BUILD_DIR/Build/Products/${CONFIG}-iphoneos/$APP"
[ -d "$SRC" ] || { echo "未找到构建产物：$SRC"; exit 1; }

echo "==> packaging $OUT"
rm -rf "$STAGE_DIR/Payload" "$OUT"
mkdir -p "$STAGE_DIR/Payload" "$(dirname "$OUT")"
ditto "$SRC" "$STAGE_DIR/Payload/$APP"
rm -rf "$STAGE_DIR/Payload/$APP/_CodeSignature"
ditto -c -k --norsrc --keepParent "$STAGE_DIR/Payload" "$OUT"

echo "==> done: $(pwd)/$OUT ($(du -h "$OUT" | cut -f1))"
shasum -a 256 "$OUT"
