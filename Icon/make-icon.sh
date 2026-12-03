#!/bin/zsh
# 重新生成 App 图标：Icon/icon.swift → Resources/AppIcon.icns
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
swift Icon/icon.swift "$tmp/1024.png"
set=$tmp/AppIcon.iconset
mkdir -p $set
for s in 16 32 128 256 512; do
  sips -z $s $s "$tmp/1024.png" --out "$set/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) "$tmp/1024.png" --out "$set/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns $set -o Resources/AppIcon.icns
cp "$tmp/1024.png" Icon/AppIcon-1024.png
rm -rf $tmp
echo "Resources/AppIcon.icns"
