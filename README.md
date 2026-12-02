# Lightbox · 观片台

[![CI](https://github.com/caic99/Lightbox/actions/workflows/ci.yml/badge.svg)](https://github.com/caic99/Lightbox/actions/workflows/ci.yml)

不导入，直接浏览用数据线连接的 iPhone 上的照片和视频。只读取手机，不会写入「照片」图库，也不会修改手机上的任何内容。

Browse the photos on a USB-connected iPhone without importing them — a macOS app (SwiftUI + ImageCaptureCore) and a `lightbox` command-line tool.

## 安装

从 [Releases](https://github.com/caic99/Lightbox/releases) 下载 `Lightbox-x.y.zip`，解压后拖进「应用程序」。App 没有公证，第一次打开时右键点它选「打开」。

或者从源码编译（需要 macOS 26 SDK / Xcode 26+）：

```bash
./build.sh          # 生成 build/Lightbox.app
./install-cli.sh    # 安装到 ~/Applications，并把 lightbox 命令放进 PATH
```

## 命令行

```bash
lightbox info                    # 设备和照片数量
lightbox list -n 20              # 最新 20 项
lightbox get --latest 10 -o ~/Desktop/新照片
lightbox help                    # 全部用法
```

## 发布新版本

```bash
git tag v1.0 && git push origin v1.0
```

GitHub Actions 会自动编译、打包并创建 Release。每次推送到 `main` 和每个 PR 都会跑一遍编译检查。
