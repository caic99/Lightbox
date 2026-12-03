#!/bin/zsh
# 编译并打包成 Lightbox.app（无需 Xcode 工程）
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Lightbox.app
TARGET=arm64-apple-macosx14.0   # Vision 调试器部分用 @available(macOS 26) 隔开
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -parse-as-library \
  -target "$TARGET" \
  -framework ImageCaptureCore -framework AVKit \
  Sources/*.swift -o "$APP/Contents/MacOS/Lightbox"
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP"
echo "Built $PWD/$APP"
