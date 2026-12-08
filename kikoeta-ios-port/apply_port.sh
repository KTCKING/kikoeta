#!/usr/bin/env bash
# Kikoeta iOS 移植骨架应用脚本（幂等，可重复执行）
#
# 用法:
#   ./apply_port.sh /path/to/kikoeta/app
#   SKIP_POD=1 ./apply_port.sh /path/to/kikoeta/app      # CI 环境下跳过 pod install
#
# 做四件事：
#   1. 生成 app/ios 骨架（仅在缺失时）
#   2. 落地本地插件 kikoeta_ios_audio 与 Dart 桥接层
#   3. 合并 Info.plist（后台音频 / ATS / 文件共享 / 局域网权限）
#   4. 统一 iOS 13.0 部署目标并装 Pod

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_ARG="${1:-}"

if [[ -z "$APP_ARG" ]]; then
  echo "用法: $0 /path/to/kikoeta/app"
  exit 1
fi

APP="$(cd "$APP_ARG" && pwd)"
echo "==> 目标工程: $APP"

command -v flutter >/dev/null 2>&1 || { echo "[x] 未找到 flutter"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "[x] 未找到 python3"; exit 1; }

# ---------------------------------------------------------------------------
# 1. iOS 骨架
# ---------------------------------------------------------------------------
if [[ -f "$APP/ios/Runner/Info.plist" ]]; then
  echo "[=] ios/ 已存在，跳过 flutter create"
else
  echo "==> 生成 ios 平台骨架"
  (cd "$APP" && flutter create --platforms=ios --org com.kikoeta .)
fi

# ---------------------------------------------------------------------------
# 2. 本地插件 + Dart 桥接层
# ---------------------------------------------------------------------------
echo "==> 落地插件 kikoeta_ios_audio / kikoeta_ios_files"
mkdir -p "$APP/plugins"
rm -rf "$APP/plugins/kikoeta_ios_audio"
cp -R "$HERE/plugins/kikoeta_ios_audio" "$APP/plugins/kikoeta_ios_audio"
rm -rf "$APP/plugins/kikoeta_ios_files"
cp -R "$HERE/plugins/kikoeta_ios_files" "$APP/plugins/kikoeta_ios_files"

echo "==> 落地 Dart 桥接层"
cp "$HERE/dart/lib/services/platform_caps.dart" "$APP/lib/services/platform_caps.dart"
cp "$HERE/dart/lib/services/ios_now_playing_bridge.dart" "$APP/lib/services/ios_now_playing_bridge.dart"

# ---------------------------------------------------------------------------
# 3. Info.plist
# ---------------------------------------------------------------------------
echo "==> 合并 Info.plist"
python3 "$HERE/tool/merge_ios_plist.py" "$APP/ios/Runner/Info.plist"

# ---------------------------------------------------------------------------
# 4. 部署目标 / Podfile
# ---------------------------------------------------------------------------
PBX="$APP/ios/Runner.xcodeproj/project.pbxproj"
if [[ -f "$PBX" ]]; then
  perl -pi -e 's/IPHONEOS_DEPLOYMENT_TARGET = [0-9.]+;/IPHONEOS_DEPLOYMENT_TARGET = 13.0;/g' "$PBX"
  echo "[+] IPHONEOS_DEPLOYMENT_TARGET -> 13.0"
fi

if [[ -f "$APP/ios/Podfile" ]]; then
  perl -pi -e "s/^#\s*platform :ios, '[0-9.]+'/platform :ios, '13.0'/g" "$APP/ios/Podfile"
  perl -pi -e "s/^platform :ios, '[0-9.]+'/platform :ios, '13.0'/g" "$APP/ios/Podfile"
  echo "[+] Podfile platform -> :ios, '13.0'"
fi

# ---------------------------------------------------------------------------
# 5. 依赖
# ---------------------------------------------------------------------------
echo "==> 写入 pubspec 依赖"
python3 "$HERE/tool/patch_pubspec.py" "$APP/pubspec.yaml"

echo "==> flutter pub get"
(cd "$APP" && flutter pub get)

if command -v rustup >/dev/null 2>&1; then
  echo "==> 补充 Rust iOS 目标"
  rustup target add aarch64-apple-ios >/dev/null 2>&1 || true
  rustup target add aarch64-apple-ios-sim >/dev/null 2>&1 || true
  rustup target list --installed | grep -E 'apple-ios' || true
else
  echo "[!] 未找到 rustup：若在 CI 上，请先安装 Rust stable"
fi

if [[ "$(uname -s)" == "Darwin" && "${SKIP_POD:-0}" != "1" ]]; then
  echo "==> pod install"
  (cd "$APP/ios" && pod install --repo-update)
elif [[ "${SKIP_POD:-0}" == "1" ]]; then
  echo "[=] SKIP_POD=1，跳过 pod install"
else
  echo "[!] 非 macOS：跳过 pod install（需要在 macOS 或 CI 上完成）"
fi

cat <<'EOT'

--------------------------------------------------------------------
完成。下一步：
  1) 应用 Dart 补丁（按编号顺序）：
       for p in kikoeta-ios-port/patches/*.patch; do git apply -p1 "$p"; done
     细节见 patches/README.md
  2) 接锁屏（S2）：本脚本已落地 kikoeta_ios_audio 插件与 Dart 桥，
     锁屏同步已包含在 0001 补丁里（_bindIosNowPlaying）
  3) 出包：
       flutter build ios --release --no-codesign
       bash package_ipa.sh build/ios/iphoneos/Runner.app out/Kikoeta-unsigned.ipa
  4) 侧载安装：Sideloadly / AltStore / SideStore
--------------------------------------------------------------------
EOT
