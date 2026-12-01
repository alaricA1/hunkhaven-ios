#!/bin/bash
# ============================================================
# Hunk Haven → IPA 构建脚本（在 macOS 上运行）
# 用法：
#   ./build-ipa.sh                      # 未签名 .xcarchive → 导出未签名 IPA
#   ./build-ipa.sh "iPhone Distribution: xxx" "TEAMID"  # 直接签名导出
# ============================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"          # ios/
OUT="$ROOT/build"
PROJ="$ROOT/HunkHaven.xcodeproj"
SCHEME="HunkHaven"
SIGN_ID="${1:-}"
TEAM_ID="${2:-}"

echo "==> 1/6 检查环境"
command -v xcodebuild >/dev/null || { echo "缺少 Xcode 命令行工具"; exit 1; }
xcodebuild -version

echo "==> 2/6 检查 www 资源"
if [ ! -f "$ROOT/HunkHaven/www/world-1113/index.html" ]; then
  echo "www 资源不存在，先从 Windows 跑：python ios/scripts/sync_www.py"
  exit 1
fi
WWW_SIZE=$(du -sm "$ROOT/HunkHaven/www" | cut -f1)
echo "www 体积: ${WWW_SIZE} MB"
if [ "$WWW_SIZE" -lt 200 ]; then
  echo "警告：www 偏小，可能同步不完整"
fi

echo "==> 3/6 生成 Xcode 工程"
if [ ! -d "$PROJ" ]; then
  if command -v xcodegen >/dev/null; then
    (cd "$ROOT" && xcodegen generate)
  else
    echo "需要 XcodeGen：brew install xcodegen"
    echo "或者用 Xcode 手动新建 App 工程，把 HunkHaven/*.swift 和 HunkHaven/www 拖进去"
    exit 1
  fi
fi

mkdir -p "$OUT"

echo "==> 4/6 归档编译"
if [ -n "$SIGN_ID" ] && [ -n "$TEAM_ID" ]; then
  echo "使用证书签名：$SIGN_ID (team $TEAM_ID)"
  xcodebuild archive \
    -project "$PROJ" -scheme "$SCHEME" \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$OUT/HunkHaven.xcarchive" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="$SIGN_ID" \
    DEVELOPMENT_TEAM="$TEAM_ID" \
    PROVISIONING_PROFILE_SPECIFIER="" \
    -allowProvisioningUpdates
else
  echo "先归档，签名交给 Windows 侧或 Sideloadly 完成"
  xcodebuild archive \
    -project "$PROJ" -scheme "$SCHEME" \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$OUT/HunkHaven.xcarchive" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    PROVISIONING_PROFILE_SPECIFIER=""
fi

APP="$OUT/HunkHaven.xcarchive/Products/Applications/HunkHaven.app"
[ -d "$APP" ] || { echo "归档里没找到 .app"; exit 1; }

echo "==> 5/6 校验 bundle 内容"
echo "  app 体积: $(du -sm "$APP" | cut -f1) MB"
for f in world-1113/index.html homestead-hd2d-1113/index.html interiors-hd2d-1114/index.html; do
  if [ -f "$APP/www/$f" ]; then echo "  OK   www/$f"; else echo "  MISS www/$f"; fi
done
if [ ! -f "$APP/www/world-1113/index.html" ]; then
  echo "www 没有被打进 app，检查 project.yml 里 www 的 buildPhase: resources"
  exit 1
fi

echo "==> 6/6 打成 IPA"
STAGE="$OUT/Payload"
rm -rf "$STAGE" "$OUT/HunkHaven.ipa"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
(cd "$OUT" && zip -qry HunkHaven.ipa Payload)
rm -rf "$STAGE"

ls -lh "$OUT/HunkHaven.ipa"
echo ""
echo "完成：$OUT/HunkHaven.ipa"
echo "未签名 IPA 需要重签名后才能装到设备（见 ios/scripts/resign-windows.ps1）"
