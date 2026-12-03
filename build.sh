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
# 本地编译：版本号取最近的 v* 标签，构建号是提交的短哈希（关于窗口显示「版本 0.3 (9ab8b12)」）。
# 发布时 Actions 已经把标签写进 Info.plist（不再是 1.0），这里就不动。
PLIST="$APP/Contents/Info.plist"
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")" == "1.0" ]] \
   && tag=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null); then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${tag#v}" "$PLIST"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-parse --short HEAD)" "$PLIST"
fi
mkdir -p "$APP/Contents/Resources"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/Credits.rtf "$APP/Contents/Resources/"   # 关于窗口里的 GitHub 链接
codesign --force --sign - "$APP"
echo "Built $PWD/$APP"
