#!/bin/zsh
# 编译并打包成 build.noindex/Claude Usage.app；加 --install 则装到 /Applications 并启动；
# 加 --package 则再打成 zip，用于拷到其他 Mac
set -euo pipefail
cd "$(dirname "$0")"
APP_NAME="Claude Usage"
VERSION="0.3"
MIN_MACOS="13.0"   # 编译目标和 Info.plist 共用，避免两边不一致
APP="build.noindex/$APP_NAME.app"
REPOSITORY_URL="https://github.com/Sherlockedb/claude-usage-bar"   # GitHub 仓库地址（https://…），显示在关于窗口；留空则不显示
COPYRIGHT="© 2027 Sherlockedb · MIT License"
# 关于窗口里的提交号；有未提交的改动时加 +，不是 git 仓库（如下载的源码包）时留空
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || true)"
if [[ -n "$COMMIT" && -n "$(git status --porcelain)" ]]; then COMMIT="$COMMIT+"; fi
rm -rf build.noindex   # .noindex 后缀让 Spotlight 跳过构建产物
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swift tools/make_icon.swift build.noindex/AppIcon.iconset
iconutil -c icns build.noindex/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# 通用二进制：Apple 芯片和 Intel 都能运行
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos$MIN_MACOS" -o "build.noindex/ClaudeUsageBar-$arch" Sources/main.swift -framework AppKit -framework SwiftUI
done
lipo -create build.noindex/ClaudeUsageBar-arm64 build.noindex/ClaudeUsageBar-x86_64 -output "$APP/Contents/MacOS/ClaudeUsageBar"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>local.claude-usage-bar</string>
  <key>CFBundleExecutable</key><string>ClaudeUsageBar</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
  <key>NSHumanReadableCopyright</key><string>$COPYRIGHT</string>
  <key>GitCommit</key><string>$COMMIT</string>
  <key>RepositoryURL</key><string>$REPOSITORY_URL</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"   # 临时签名；没有签名的程序在 Apple 芯片上无法运行
echo "built: $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x ClaudeUsageBar || true
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" /Applications/
  open "/Applications/$APP_NAME.app"
  echo "installed: /Applications/$APP_NAME.app"
fi

if [[ "${1:-}" == "--package" ]]; then
  ZIP="build.noindex/Claude-Usage-$VERSION.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  echo "packaged: $PWD/$ZIP"
fi
