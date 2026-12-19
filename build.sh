#!/bin/zsh
# 编译并打包成 build.noindex/Claude Usage.app；加 --install 则装到 /Applications 并启动
set -euo pipefail
cd "$(dirname "$0")"
APP_NAME="Claude Usage"
APP="build.noindex/$APP_NAME.app"
rm -rf build.noindex   # .noindex 后缀让 Spotlight 跳过构建产物
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swift tools/make_icon.swift build.noindex/AppIcon.iconset
iconutil -c icns build.noindex/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

swiftc -O -o "$APP/Contents/MacOS/ClaudeUsageBar" Sources/main.swift -framework AppKit -framework SwiftUI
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
  <key>CFBundleShortVersionString</key><string>0.2</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "built: $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x ClaudeUsageBar || true
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" /Applications/
  open "/Applications/$APP_NAME.app"
  echo "installed: /Applications/$APP_NAME.app"
fi
