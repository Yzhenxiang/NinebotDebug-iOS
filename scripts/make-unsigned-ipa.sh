#!/usr/bin/env bash
# 生成未签名 .ipa（供 Sideloadly / AltStore / TrollStore 自签名安装），
# 若本机存在 iCloud「自研ipa」目录，则同步最新版本与说明文档并清理旧版同名包。
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="${1:-Release}"
VERSION="$(awk -F': *' '/MARKETING_VERSION:/ {print $2; exit}' project.yml | tr -d "'\"")"
BUILD_NUM="$(awk -F': *' '/CURRENT_PROJECT_VERSION:/ {print $2; exit}' project.yml | tr -d "'\"")"
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
BUILD_DIR=".work/${CONFIG}"
STAGE_DIR=".work/包"
APP="NinebotDebug.app"
IPA_NAME="九号调试-${VERSION}-iOS-未签名.ipa"
OUT="交付/${IPA_NAME}"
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

SIZE="$(du -h "$OUT" | awk '{print $1}')"
SHA="$(shasum -a 256 "$OUT" | awk '{print $1}')"
NOW="$(date '+%Y-%m-%d %H:%M:%S %z')"

echo "==> done: $(pwd)/$OUT ($SIZE)"
echo "    SHA-256: $SHA"

if [ -d "$ICLOUD_DIR" ]; then
  echo "==> syncing to iCloud: $ICLOUD_DIR"
  rm -f "$ICLOUD_DIR"/九号调试*.ipa "$ICLOUD_DIR"/NinebotDebug*.ipa
  cp -f "$OUT" "$ICLOUD_DIR/$IPA_NAME"
  cat > "$ICLOUD_DIR/九号调试.md" <<EOF
# 九号调试（NinebotDebug iOS）

九号（Ninebot）车辆仪表蓝牙/Wi-Fi 调试与固件维护工具的 iOS 原生移植版，对应上游 Android 版 [NinebotDebug v${VERSION}](https://github.com/EVWD1337/NinebotDebug)。

## 当前安装包信息

| 项目 | 内容 |
| --- | --- |
| 文件名 | \`${IPA_NAME}\` |
| 版本 | \`${VERSION} (${BUILD_NUM})\` |
| Bundle ID | \`com.yaozhenxiang.ninebotdebug.ios\` |
| 系统要求 | iOS 17.0+（iPhone / iPad，arm64） |
| 签名状态 | 未签名（已移除 \`_CodeSignature\`，需自签名或巨魔安装） |
| 构建配置 | \`${CONFIG}\`（提交 \`${COMMIT}\`） |
| 打包时间 | ${NOW} |
| 文件大小 | ${SIZE} |
| SHA-256 | \`${SHA}\` |
| 源码仓库 | https://github.com/Yzhenxiang/NinebotDebug-iOS |

> 本目录同名安装包及本说明文件仅保留最新版本，重新打包时会自动替换旧版。

## 主要功能

- **蓝牙连接与认证**：支持九号与 Nordic 串口、Encryption2 实体按键 60 秒临时配对、钥匙串保存密钥免配对直连，以及扫描诊断日志（\`[SCAN]\`）。
- **内置固件库**：内置 13 款车型方案、19 个车架代号前缀、31 个经 SHA-256 校验的固件包，并支持导入本地自定义 \`.bin\`（内置禁用 3 个问题开机动画摘要拦截）。
- **固件刷写**：
  - DIS：蓝牙 128B 标准模式与 224B 扇区对齐高速模式。
  - TFT：蓝牙窗口传输与车机 Wi-Fi 热点高速 TCP 传输（断点续传、有限重传、校验失败不发送重启指令）。
- **灯光与诊断**：两区（P 档灯 / 行车灯）五种灯效、功率原始值诊断与峰值触发灯效、25 km/h 显示上限开关、MZ3 30 可控速度显示及旧版兼容工具。

## 安装与签名说明

1. **TrollStore（巨魔）**：直接在 iPhone「文件」App 中找到本 IPA 分享到 TrollStore 安装即可。
2. **Sideloadly / AltStore / 自签工具**：使用自己的 Apple ID 重签后安装；首次打开需前往 **设置 > 通用 > VPN 与设备管理** 信任开发者证书（免费账号签名有效期 7 天）。
3. **权限说明**：
   - 蓝牙后台模式（\`bluetooth-central\`）在免费 Apple ID 下可用，写入期间切后台不易中断。
   - 车机 Wi-Fi 热点自动连接（\`HotspotConfiguration\`）需要付费苹果开发者证书；若使用免费 Apple ID 重签时提示该能力受限，可在签名工具中移除热点能力（仅使用蓝牙连接与刷写）。

## 注意事项

- 首次接车建议仅做身份识别与只读诊断；写入前务必核对车型方案、目标板卡（DIS / TFT）及文件 SHA-256。
- 刷写全程请保持车辆停车通电、手机屏幕常亮并在前台运行；校验通过并发送重启后，请等待仪表重启完成再重连核对版本。
EOF
  echo "==> synced: $ICLOUD_DIR/$IPA_NAME"
  echo "==> doc:    $ICLOUD_DIR/九号调试.md"
fi
