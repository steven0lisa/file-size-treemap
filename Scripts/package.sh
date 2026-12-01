#!/usr/bin/env bash
# 构建 DiskTreemap.app，并生成 DMG 与 PKG 安装包。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# 版本号唯一来源：仓库根目录 VERSION 文件；可用环境变量覆盖
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION" 2>/dev/null || true)"
VERSION="${VERSION:-0.0.0}"
# build 号取 git 提交数，每次提交自动递增；无 git 时回退为 1
if [ -n "${BUILD_NUMBER:-}" ]; then
  : # 外部指定优先
else
  BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
  [ -z "$BUILD_NUMBER" ] && BUILD_NUMBER=1
fi
IDENTIFIER="com.zichao.disktreemap"
BUILD_DIR="$ROOT/build"
DIST_DIR="$ROOT/dist"
APP="$BUILD_DIR/DiskTreemap.app"
CONTENTS="$APP/Contents"

echo "==> 构建 Release 二进制（版本 $VERSION / build ${BUILD_NUMBER}）"
swift build -c release --disable-sandbox
BIN_DIR="$(swift build -c release --show-bin-path --disable-sandbox)"
test -x "$BIN_DIR/DiskTreemap" || { echo "找不到可执行文件"; exit 1; }

echo "==> 组装 App Bundle"
rm -rf "$BUILD_DIR" "$DIST_DIR"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$DIST_DIR"
cp "$BIN_DIR/DiskTreemap" "$CONTENTS/MacOS/DiskTreemap"
chmod +x "$CONTENTS/MacOS/DiskTreemap"

cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleExecutable</key><string>DiskTreemap</string>
  <key>CFBundleIdentifier</key><string>$IDENTIFIER</string>
  <key>CFBundleName</key><string>DiskTreemap</string>
  <key>CFBundleDisplayName</key><string>磁盘树图</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>子超</string>
</dict>
</plist>
EOF

echo "==> 生成应用图标"
python3 "$ROOT/Scripts/make_icon.py" "$BUILD_DIR/icon.png" >/dev/null
ICONSET="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 64 128 256 512; do
  sips -s format png -z "$size" "$size" "$BUILD_DIR/icon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -s format png -z "$double" "$double" "$BUILD_DIR/icon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$CONTENTS/Resources/AppIcon.icns"

echo "==> 清理 AppleDouble 文件并签名"
find "$BUILD_DIR" -name '._*' -delete
find "$APP" -exec xattr -c {} + 2>/dev/null || true
codesign --force --deep --sign - "$APP"

echo "==> 生成 DMG"
hdiutil create -volname "DiskTreemap" -srcfolder "$APP" -ov -format UDZO "$DIST_DIR/DiskTreemap.dmg" >/dev/null

echo "==> 生成 PKG"
PKG_ROOT="$BUILD_DIR/pkgroot"
mkdir -p "$PKG_ROOT"
cp -R "$APP" "$PKG_ROOT/"
pkgbuild --root "$PKG_ROOT" --identifier "$IDENTIFIER" --version "$VERSION" \
  --install-location /Applications "$DIST_DIR/DiskTreemap.pkg" >/dev/null

echo "==> 完成"
ls -lh "$APP/Contents/MacOS/DiskTreemap" "$DIST_DIR/DiskTreemap.dmg" "$DIST_DIR/DiskTreemap.pkg"
