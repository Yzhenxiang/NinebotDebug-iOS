#!/usr/bin/env bash
# 生成未签名 .ipa（供 Sideloadly / AltStore / TrollStore 自签名安装），
# 若本机存在 iCloud「自研ipa」目录，则同步最新版本、清理旧版同名包并更新目录内 README.md 的九号调试条目。
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="${1:-Release}"
VERSION="$(awk -F': *' '/MARKETING_VERSION:/ {print $2; exit}' project.yml | tr -d "'\"")"
BUILD_NUM="$(awk -F': *' '/CURRENT_PROJECT_VERSION:/ {print $2; exit}' project.yml | tr -d "'\"")"
BUILD_DIR=".work/${CONFIG}"
STAGE_DIR=".work/包"
APP="NinebotDebug.app"
LOCAL_IPA="九号调试-${VERSION}-iOS-未签名.ipa"
ICLOUD_IPA="九号调试_${VERSION}_未签名.ipa"
OUT="交付/${LOCAL_IPA}"
ICLOUD_DIR="${ICLOUD_IPA_DIR:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/自研ipa}"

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
rm -rf "$STAGE_DIR/Payload" 交付/九号调试*.ipa
mkdir -p "$STAGE_DIR/Payload" "$(dirname "$OUT")"
ditto "$SRC" "$STAGE_DIR/Payload/$APP"
rm -rf "$STAGE_DIR/Payload/$APP/_CodeSignature"
ditto -c -k --norsrc --keepParent "$STAGE_DIR/Payload" "$OUT"

BYTES="$(stat -f%z "$OUT")"
MB="$(awk -v b="$BYTES" 'BEGIN {printf "%.2f", b/1048576}')"
SHA="$(shasum -a 256 "$OUT" | awk '{print $1}')"
TODAY="$(date '+%Y-%m-%d')"

echo "==> done: $(pwd)/$OUT (${MB} MB)"
echo "    SHA-256: $SHA"

if [ -d "$ICLOUD_DIR" ]; then
  echo "==> syncing to iCloud: $ICLOUD_DIR"
  rm -f "$ICLOUD_DIR"/九号调试*.ipa "$ICLOUD_DIR"/NinebotDebug*.ipa
  cp -f "$OUT" "$ICLOUD_DIR/$ICLOUD_IPA"
  README="$ICLOUD_DIR/README.md"
  if [ -f "$README" ]; then
    python3 - "$README" "$VERSION" "$BUILD_NUM" "$ICLOUD_IPA" "$BYTES" "$MB" "$SHA" "$TODAY" <<'PY'
import re, sys, pathlib
p = pathlib.Path(sys.argv[1])
ver, bnum, ipa, bsize, mb, sha, today = sys.argv[2:9]
text = p.read_text(encoding="utf-8")
bsize_fmt = f"{int(bsize):,}"
row = f"| 九号调试 | `{ver}` | `{bnum}` | `{ipa}` | 未签名（需自签或巨魔安装） | iOS 17.0 | {today} |"
if re.search(r"^\| 九号调试 \|.*$", text, re.M):
    text = re.sub(r"^\| 九号调试 \|.*$", row, text, count=1, flags=re.M)
text = re.sub(
    r"(## 九号调试（NinebotDebug iOS）[\s\S]*?- \*\*安装包\*\*：)`[^`]+`",
    rf"\g<1>`{ipa}`", text, count=1
)
text = re.sub(
    r"(## 九号调试（NinebotDebug iOS）[\s\S]*?- \*\*大小\*\*：)`[^`]+` 字节（约 [^）]+）",
    rf"\g<1>`{bsize_fmt}` 字节（约 {mb} MB）", text, count=1
)
text = re.sub(
    r"(## 九号调试（NinebotDebug iOS）[\s\S]*?- \*\*SHA256\*\*：)`[^`]+`",
    rf"\g<1>`{sha}`", text, count=1
)
p.write_text(text, encoding="utf-8")
PY
  fi
  echo "==> synced: $ICLOUD_DIR/$ICLOUD_IPA"
fi
