<p align="center"><img src="docs/icon.png" width="128" height="128" alt="Lightbox icon"></p>

# Lightbox · 观片台

插上数据线，直接在 Mac 上以原始画质翻看 iPhone 里的照片和视频。
「照片」App 和「图像捕捉」要么把照片收进图库，要么只能一张张看文件名。观片台像「照片」一样浏览，但照片始终留在手机上。
想要哪张再导出到电脑，或者用 `lightbox` 命令让你的 Agent 为你挑选照片。

Plug in the cable and browse the photos and videos on your iPhone at full quality, right on your Mac.
Photos and Image Capture either pull everything into a library or show you a list of file names. Lightbox browses like Photos, but the photos stay on the phone.
Export the ones you want, or let your agent pick photos for you with the `lightbox` command.

![Lightbox main window](docs/screenshot.jpg)

## Install

**Download:** get `Lightbox-x.y.zip` from [Releases](https://github.com/caic99/Lightbox/releases), unzip it and drag the app into Applications. The app isn't notarized, so the first time you open it, right-click it and choose Open.

**Build from source** (needs Xcode 26 / the macOS 26 SDK; no Xcode project):

```bash
./build.sh          # builds build/Lightbox.app
./install-cli.sh    # copies it to ~/Applications and puts the lightbox command on your PATH
```

## Connect your iPhone

Connect the iPhone with a cable, unlock it, and tap Trust This Computer on the phone. Lightbox finds it automatically; keep the phone unlocked while the library is being read. Unplug and plug it back in, and Lightbox reconnects on its own.

## Using the app

**Browse**

- The sidebar filters by media type: Videos, Live Photos, Screenshots, RAW, Slo-mo, Time-lapse, Bursts, Panoramas, Edited, plus the folders on the phone.
- The toolbar groups by year, month or day, or shows all photos (⌘1–⌘4).
- Change the thumbnail size with the −/+ buttons or ⌘− / ⌘+. The View menu can switch to square thumbnails, or also show the originals of edited photos.

**View a photo**

- Click a thumbnail to open it; click the photo again or press Esc to go back.
- Zoom with ⌘+ / ⌘− / ⌘0, a pinch, or the slider in the toolbar.
- Live Photos: hover over the LIVE badge, or press and hold on the photo, to play it.
- ⌘I shows info: capture time and time zone, camera and lens, exposure, file format and size, and location (which you can open in Maps). On HDR-capable displays, photos can be shown in HDR.

**Get photos out**

- Drag thumbnails straight to Finder, Mail or anywhere else; drag a selected photo to take the whole selection. The original is read from the phone when you drop.
- ⌘C to copy, ⌘S to save to Downloads, or send with Share….
- ⇧⌘E exports the selected items: keep the originals, or convert to JPEG, HEIC, PNG or TIFF (adjustable quality and size); choose whether to keep location, Live Photo videos and HDR; name files by original name, capture time or a sequence number. Name clashes get a number added, so nothing is overwritten.

## Command line

`lightbox` is the same program as the app; `install-cli.sh` puts it on your PATH.

```bash
lightbox info                                  # connected device, number of photos and videos
lightbox list -n 20                            # latest 20 items
lightbox get IMG_9723                          # copy the original to the current folder
lightbox get --latest 10 --live -o ~/Desktop/New   # latest 10 items, with their Live Photo videos
lightbox open IMG_9723                         # download to a temp folder and open in the default app
lightbox gui                                   # open the app
```

**Choosing photos**

- By name: `IMG_9723.HEIC`, `IMG_9723` without the extension (matches every file with that name), or `202611_a/IMG_9723.HEIC`. Case-insensitive.
- By date: `--month 2025-03`, `--from 2025-01 --to 2025-03` (dates can be `YYYY`, `YYYY-MM` or `YYYY-MM-DD`, in the Mac's time zone).
- By type: `--photos`, `--videos`. Items with an edited version show only the edit by default; add `--all` to show everything.

**Metadata and thumbnails**, read straight from the phone without downloading the originals:

```bash
lightbox list --month 2025-03 --meta           # one JSON line per item: camera, lens, exposure, GPS, capture time…
lightbox list --json --pretty                  # an indented JSON array
lightbox thumb IMG_9723 -o 9723.jpg            # one thumbnail (longest side 1024 by default; change with --size)
lightbox get --from 2025-01 --to 2025-03 --thumb -o ~/Desktop/Thumbnails
```

`--meta` always outputs the same fields, with `null` for missing values, so it's easy to process with `jq`. The phone's thumbnails carry no EXIF; `thumb` and `get --thumb` write the original's capture time, camera, exposure and GPS into them, and keep the image data exactly as the phone sent it, with no re-compression.

Existing files are skipped; add `-f` to overwrite. See `lightbox help` for full usage; every command also takes `--help`.

## Image analysis

Lightbox can run Apple's Vision and VisionKit analysis on photos on your Mac: aesthetics scores, scene classification, text and documents, barcodes, faces, human and animal poses, saliency, foreground subjects and more. Nothing is uploaded. Requires macOS 26.

- **App:** View → Vision Debugger… (⌥⌘V) runs every analysis on the open or selected photo, lists the key values and overlays the detected regions on the photo; another tab has VisionKit's Live Text, Visual Look Up and subject lifting.
- **Command line:** the same results as JSON. It also works on ordinary image files on the Mac (no phone needed).

```bash
lightbox vision IMG_9723 | jq .results.aesthetics.overallScore
lightbox vision ~/Desktop/*.jpg --only classify,text
```

One JSON line per photo (`--pretty` for an array), with each analysis under `results.<name>` and values kept in their original types; regions use normalized 0–1 coordinates with the origin at the top left. `--raw` outputs every field of each result.

## Development

The project is a set of Swift source files (SwiftUI + ImageCaptureCore) compiled directly with `swiftc`; no Xcode project.

| Folder | Contents |
|---|---|
| `Sources/` | The app, command line (`CLI.swift`), phone access (`Library.swift`), metadata (`Meta.swift`), export, Vision |
| `Resources/` | English and Chinese localizations, app icon, About window credits |
| `Icon/` | The CoreGraphics script that draws the icon; `make-icon.sh` builds `AppIcon.icns` |

GitHub Actions builds every push to `main` and every PR. To publish a release, push a tag; Actions builds, packages and creates the release:

```bash
git tag v1.0 && git push origin v1.0
```
