# Lightbox · 观片台

[![CI](https://github.com/caic99/Lightbox/actions/workflows/ci.yml/badge.svg)](https://github.com/caic99/Lightbox/actions/workflows/ci.yml)

不导入，直接浏览用数据线连接的 iPhone 上的照片和视频。只读取手机，不会写入「照片」图库，也不会修改手机上的任何内容。

Browse the photos on a USB-connected iPhone without importing them — a macOS app (SwiftUI + ImageCaptureCore) and a `lightbox` command-line tool.

![Lightbox 主界面 / main window](docs/screenshot.jpg)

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
lightbox list --month 2025-03 --meta                              # 这个月每张照片一行 JSON，带 EXIF 和 GPS
lightbox get --from 2025-01 --to 2025-03 --thumb -o ~/Desktop/缩略图  # 只存缩略图，保留原图的 EXIF
lightbox vision IMG_9723 | jq .results.aesthetics.overallScore   # 本机图像识别，输出 JSON
lightbox vision ~/Desktop/*.jpg --only classify,text             # 每张照片一行（JSON Lines）
lightbox help                    # 全部用法
```

## 图像识别

菜单栏「显示 → Vision 调试器…」（⌥⌘V）打开调试器窗口：对当前打开或选中的照片运行全部 Vision 识别，突出显示美学评分等关键数值、解码出的文字和条码，并把识别框叠加在照片上；另一页是 VisionKit 的实况文本、视觉查询和拷贝主体。命令行 `lightbox vision` 把同样的结果输出成 JSON（默认每张照片一行，`--pretty` 输出带缩进的数组），每项识别放在 `results.<名称>` 下，数值保持原始类型，识别框是 0–1 的归一化坐标、原点在左上角；也可以直接分析 Mac 上的图片文件。需要 macOS 26。

## 发布新版本

```bash
git tag v1.0 && git push origin v1.0
```

GitHub Actions 会自动编译、打包并创建 Release。每次推送到 `main` 和每个 PR 都会跑一遍编译检查。
