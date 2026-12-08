#!/usr/bin/env bash
# 把未签名的 Runner.app 打成可侧载的 .ipa
#
# 用法:
#   bash package_ipa.sh <Runner.app 路径> [输出 .ipa 路径]
#
# 说明：
#   - 结构必须是 Payload/Runner.app，Sideloadly / AltStore / ESign 才能识别
#   - .ipa 本质是 zip；未签名 IPA 由侧载工具在现场重新签名
set -euo pipefail

APP_PATH="${1:-build/ios/iphoneos/Runner.app}"
OUT_PATH="${2:-out/Kikoeta-unsigned.ipa}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "[x] 找不到 $APP_PATH"
  exit 1
fi

# 输出路径转绝对，避免 zip 在子 shell 里拿到相对路径
OUT_DIR="$(dirname "$OUT_PATH")"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
OUT_PATH="$OUT_DIR/$(basename "$OUT_PATH")"
rm -f "$OUT_PATH"

WORK="$(mktemp -d)"
mkdir -p "$WORK/Payload"
cp -R "$APP_PATH" "$WORK/Payload/"

# 未签名构建不应带签名残留，清掉避免侧载工具误判
find "$WORK/Payload" -name "_CodeSignature" -type d -prune -exec rm -rf {} + 2>/dev/null || true
find "$WORK/Payload" -name "embedded.mobileprovision" -delete 2>/dev/null || true

(cd "$WORK" && zip -qry "$OUT_PATH" Payload)
rm -rf "$WORK"

SIZE="$(du -h "$OUT_PATH" | cut -f1)"
echo "[+] 已生成 $OUT_PATH ($SIZE)"
echo "    结构: unzip -l \"$OUT_PATH\" | head -5"
