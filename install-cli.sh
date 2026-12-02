#!/bin/zsh
# 安装 lightbox 命令：把 Lightbox.app 复制到 ~/Applications，并在 PATH 里放一个指向它的软链接。
set -euo pipefail
cd "$(dirname "$0")"
[[ -d build/Lightbox.app ]] || ./build.sh

mkdir -p ~/Applications
rm -rf ~/Applications/Lightbox.app
cp -R build/Lightbox.app ~/Applications/

# 选一个已在 PATH 里、且当前用户可写的目录
for d in /opt/homebrew/bin /usr/local/bin ~/.local/bin; do
  if [[ -d $d && -w $d && ":$PATH:" == *":$d:"* ]]; then BIN=$d; break; fi
done
BIN=${BIN:-~/.local/bin}
mkdir -p "$BIN"
ln -sf ~/Applications/Lightbox.app/Contents/MacOS/Lightbox "$BIN/lightbox"
echo "已安装：$BIN/lightbox -> ~/Applications/Lightbox.app"
[[ ":$PATH:" == *":$BIN:"* ]] || echo "注意：$BIN 不在 PATH 里，请把它加入 PATH"
