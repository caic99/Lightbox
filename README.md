# 观片台 · Lightbox

插上数据线，直接在 Mac 上以原始画质翻看 iPhone 里的照片和视频。
「照片」App 和「图像捕捉」要么把照片收进图库，要么只能一张张看文件名。观片台像「照片」一样浏览，但照片始终留在手机上。
想要哪张再导出到电脑，或者用 `lightbox` 命令让你的 Agent 为你挑选照片。

Lightbox browses the photos and videos on a USB-connected iPhone without importing them. Browse by year, month or day, filter by media type, play Live Photos, inspect EXIF and location, and drag or export the originals you want. The same binary is the `lightbox` command-line tool: list and copy items by name or date range, dump EXIF as JSON Lines straight from the phone, save thumbnails that keep the original's metadata, and run on-device Vision analysis.

![观片台主界面](docs/screenshot.jpg)

## 安装

**下载：** 从 [Releases](https://github.com/caic99/Lightbox/releases) 下载 `Lightbox-x.y.zip`，解压后拖进「应用程序」。App 没有经过公证，第一次打开时请右键点它，选「打开」。

**从源码编译**（需要 Xcode 26 / macOS 26 SDK，不需要 Xcode 工程）：

```bash
./build.sh          # 生成 build/Lightbox.app
./install-cli.sh    # 复制到 ~/Applications，并把 lightbox 命令放进 PATH
```

## 连接手机

用数据线连接 iPhone，解锁，在手机上点「信任此电脑」。观片台会自动找到它；读取目录期间手机需要保持解锁。拔掉后再插上会自动重新连接。

## 使用 App

**浏览**

- 左侧边栏按媒体类型筛选：视频、实况照片、截屏、RAW、慢动作、延时摄影、连拍快照、全景照片、已编辑，以及手机上的文件夹。
- 工具栏按年 / 月 / 日分组，或显示全部照片（⌘1–⌘4）。
- 用 −/+ 按钮或 ⌘− / ⌘+ 调整缩略图大小。「显示」菜单里可以改成正方形缩略图，或同时显示编辑前的原图。

**查看单张**

- 点一下缩略图打开，再点一下照片或按 Esc 返回。
- ⌘+ / ⌘− / ⌘0、双指捏合或工具栏的滑块缩放。
- 实况照片：把鼠标移到「实况」标记上，或在照片上按住不放即可播放。
- ⌘I 显示信息：拍摄时间和时区、相机和镜头、曝光参数、文件格式和大小、位置（可在「地图」中打开）。支持 HDR 的屏幕上可以显示 HDR。

**取出照片**

- 把缩略图直接拖到访达、邮件等任何地方，松手时才从手机读取原图。
- ⌘C 拷贝，⌘S 存到「下载」文件夹，或通过「共享…」发送。
- ⇧⌘E 导出选中的项目：可以保留原件，或转成 JPEG、HEIC、PNG、TIFF（质量、尺寸可调），选择是否保留位置信息、实况照片的视频和 HDR，按原文件名、拍摄时间或顺序编号命名。重名文件自动加编号，不会覆盖。

## 命令行

`lightbox` 和 App 是同一个程序，由 `install-cli.sh` 放进 PATH。

```bash
lightbox info                                  # 连接的设备，照片和视频数量
lightbox list -n 20                            # 最新 20 项
lightbox get IMG_9723                          # 复制原图到当前文件夹
lightbox get --latest 10 --live -o ~/Desktop/新照片   # 最新 10 项，连同实况照片的视频
lightbox open IMG_9723                         # 下载到临时文件夹并用默认 App 打开
lightbox gui                                   # 打开 App
```

**选择照片**

- 按名字：`IMG_9723.HEIC`、不带扩展名的 `IMG_9723`（匹配所有同名文件），或 `202611_a/IMG_9723.HEIC`。不区分大小写。
- 按时间：`--month 2025-03`、`--from 2025-01 --to 2025-03`（日期可以写 `YYYY`、`YYYY-MM` 或 `YYYY-MM-DD`，按本机时区）。
- 按类型：`--photos`、`--videos`。默认有编辑版的只出现编辑版，加 `--all` 显示全部。

**元数据和缩略图**——不下载原图，直接从手机读取：

```bash
lightbox list --month 2025-03 --meta           # 每项一行 JSON：相机、镜头、曝光、GPS、拍摄时间…
lightbox list --json --pretty                  # 输出带缩进的 JSON 数组
lightbox thumb IMG_9723 -o 9723.jpg            # 一张缩略图（默认最长边 1024，--size 调整）
lightbox get --from 2025-01 --to 2025-03 --thumb -o ~/Desktop/缩略图
```

`--meta` 的字段是固定的，缺失的值是 `null`，方便用 `jq` 处理。手机给的缩略图本身不带 EXIF，`thumb` 和 `get --thumb` 会把原图的拍摄时间、相机、曝光和 GPS 写进去，图像数据保持手机给的原样，不会重新压缩。

已存在的文件会被跳过，加 `-f` 覆盖。全部用法见 `lightbox help`，每个命令后面也可以加 `--help`。

## 图像识别

观片台可以在本机对照片运行 Apple 的 Vision 和 VisionKit 识别：美学评分、场景分类、文字和文档、条码、人脸、人体和动物姿态、显著区域、前景主体等。不上传任何数据。需要 macOS 26。

- **App：**「显示 → Vision 调试器…」（⌥⌘V）对当前打开或选中的照片运行全部识别，列出关键数值，并把识别框叠加在照片上；另一页是 VisionKit 的实况文本、视觉查询和拷贝主体。
- **命令行：** 同样的结果输出成 JSON，也可以分析 Mac 上的普通图片文件（不需要连接手机）。

```bash
lightbox vision IMG_9723 | jq .results.aesthetics.overallScore
lightbox vision ~/Desktop/*.jpg --only classify,text
```

每张照片一行 JSON（`--pretty` 输出数组），每项识别放在 `results.<名称>` 下，数值保持原始类型；识别框是 0–1 的归一化坐标，原点在左上角。`--raw` 输出每项结果的全部字段。

## 开发

整个项目是一组 Swift 源文件（SwiftUI + ImageCaptureCore），用 `swiftc` 直接编译，不需要 Xcode 工程。

| 目录 | 内容 |
|---|---|
| `Sources/` | App、命令行（`CLI.swift`）、读取手机（`Library.swift`）、元数据（`Meta.swift`）、导出、Vision |
| `Resources/` | 中英文本地化、App 图标 |
| `Icon/` | 用 CoreGraphics 画图标的脚本，`make-icon.sh` 生成 `AppIcon.icns` |

每次推送到 `main` 和每个 PR，GitHub Actions 都会编译一遍。发布新版本只需打一个标签，Actions 会编译、打包并创建 Release：

```bash
git tag v1.0 && git push origin v1.0
```
