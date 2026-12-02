# Lightbox · 观片台

不导入，直接浏览、取出用数据线连接的 iPhone 上的照片和视频。原图按需从手机读取到临时目录，退出时自动删除；不会写入「照片」图库，也不会修改或删除手机上的任何内容。

基于 SwiftUI + ImageCaptureCore，不需要 Xcode 工程。界面参考 macOS「照片」，支持中文和英文（跟随系统语言）。

## 功能

- 按年 / 月 / 日分组的照片网格，方形或原始比例缩略图
- 边栏：所有照片、媒体类型（视频、实况照片、截屏、RAW、慢动作、连拍、全景、已编辑）、DCIM 文件夹
- 大图：原始分辨率、HDR 显示、缩放和平移、实况照片播放、和缩略图之间的过渡动画
- 信息面板：拍摄时间、相机和镜头、曝光参数、位置和地图
- 多选（⌘ / Shift 单击）、共享、拷贝、拖出、存储到「下载」、导出（原件 / JPEG / HEIC / PNG / TIFF，可去掉位置信息、保留 HDR）
- 命令行 `lightbox`：列出、复制、打开、导出缩略图

## 编译和安装

需要 macOS 14 或更新版本，以及 Xcode 命令行工具。

```bash
./build.sh         # 生成 build/Lightbox.app
./install-cli.sh   # 安装到 ~/Applications，并把 lightbox 命令放进 PATH
```

## 命令行

```bash
lightbox info                       # 设备、照片和视频数量
lightbox list -n 20                 # 最新 20 项
lightbox get --latest 10 -o ~/Desktop/新照片
lightbox get IMG_9723 --live        # 连同实况照片的视频一起复制
lightbox help                       # 全部用法
```

## 目录结构

| 路径 | 内容 |
|---|---|
| `Sources/Library.swift` | 设备连接、照片目录、缩略图和原图加载、配对（实况 / 编辑版）、导出 |
| `Sources/AppState.swift` | 界面状态和动作、键盘 |
| `Sources/Views.swift` | 边栏、网格、大图查看器 |
| `Sources/Inspector.swift`、`Sources/Meta.swift` | 信息面板、EXIF / GPS / 视频元数据 |
| `Sources/Export.swift` | 导出选项和格式转换 |
| `Sources/Commands.swift` | 菜单栏 |
| `Sources/CLI.swift` | 命令行和程序入口 |
| `Resources/*.lproj` | 中英文翻译 |

## 调试

`LB_DEBUG=1` 输出下载、解码等日志；`LB_OPEN_FIRST=1` 启动后自动打开第一张照片（方便截图检查查看器）。
