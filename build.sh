#!/bin/zsh
# 编译并打包成 Lightbox.app（无需 Xcode 工程）
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Lightbox.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -parse-as-library \
  -target arm64-apple-macosx14.0 \
  -framework ImageCaptureCore -framework AVKit \
  Sources/*.swift -o "$APP/Contents/MacOS/Lightbox"
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
codesign --force --sign - "$APP"
echo "Built $PWD/$APP"
