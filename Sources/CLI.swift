// Lightbox 命令行模式：和 GUI 是同一个可执行文件，带子命令运行时走这里。

import AppKit
import Combine
import Foundation
import ImageCaptureCore

@main
enum Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }
        let invokedAs = (CommandLine.arguments.first.map { ($0 as NSString).lastPathComponent }) ?? ""
        if let cmd = args.first, CLI.commands.contains(cmd) {
            CLI(args: args).run()               // never returns
        } else if args.isEmpty && invokedAs == "lightbox" {
            CLI.printHelp(); exit(0)            // 从终端敲 lightbox 不带参数：显示帮助
        } else if args.first?.hasPrefix("-") == false {
            CLI.fail(L("Unknown command: \(args[0])\nRun “lightbox help” for usage."), code: 64)
        } else {
            LightboxApp.main()                  // 双击 / open 启动：图形界面
        }
    }
}

final class CLI {
    static let commands: Set<String> = ["list", "ls", "get", "open", "thumb", "info", "vision", "gui", "help", "--help", "-h"]

    let args: [String]
    let lib = Library()
    var cancellables = Set<AnyCancellable>()

    // options
    var json = false
    var limit: Int?
    var from: Date?          // --from / --since / --month: taken on or after
    var to: Date?            // --to / --month: taken before (exclusive)
    var filter = ItemFilter()
    var outDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var outFile: String?
    var force = false
    var latest: Int?
    var thumbSize = 1024
    var names: [String] = []
    var live = false      // get: also copy each Live Photo's video
    var only: Set<String>?   // vision: run only these requests
    var raw = false          // vision: include every field of every result
    var pretty = false       // vision: one indented JSON array instead of JSON Lines
    var meta = false         // list: read each item's EXIF from the phone
    var thumbs = false       // get: thumbnails (with the original's EXIF) instead of originals
    var missing = false   // some NAME didn't match → exit 1

    init(args: [String]) { self.args = args }

    static func printHelp() {
        print(L("CLI_HELP"))
    }

    static func fail(_ msg: String, code: Int32 = 1) -> Never {
        FileHandle.standardError.write(Data("lightbox: \(msg)\n".utf8))
        exit(code)
    }

    static func note(_ msg: String) {
        FileHandle.standardError.write(Data("\(msg)\n".utf8))
    }

    // MARK: arg parsing

    func parseOptions() {
        var i = 1
        func value(_ flag: String) -> String {
            i += 1
            guard i < args.count else { CLI.fail(L("\(flag) needs a value"), code: 64) }
            return args[i]
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--help", "-h": CLI.printHelp(); exit(0)   // lightbox info --help 等
            case "--json": json = true
            case "--raw": raw = true
            case "--pretty": pretty = true
            case "--only":
                only = Set(value(a).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
            case "-n", "--limit":
                guard let n = Int(value(a)), n > 0 else { CLI.fail(L("\(a) needs a positive number"), code: 64) }
                limit = n
            case "--latest":
                guard let n = Int(value(a)), n > 0 else { CLI.fail(L("\(a) needs a positive number"), code: 64) }
                latest = n
            case "--since", "--from":
                from = CLI.period(value(a), flag: a).start
            case "--to":
                to = CLI.period(value(a), flag: a).end
            case "--month":
                let s = value(a)
                guard s.count == 7 else { CLI.fail(L("--month expects a month like YYYY-MM"), code: 64) }
                (from, to) = CLI.period(s, flag: a)
            case "--meta": meta = true
            case "--thumb", "--thumbs": thumbs = true
            case "--live": live = true
            case "--photos": filter.kind = .photos
            case "--videos": filter.kind = .videos
            case "--all": filter.hideEditedOriginals = false; filter.hideLiveVideos = false
            case "-o", "--output":
                let p = (value(a) as NSString).expandingTildeInPath
                outFile = p
                outDir = URL(fileURLWithPath: p, isDirectory: true)
            case "-f", "--force": force = true
            case "--size":
                guard let n = Int(value(a)), n > 0 else { CLI.fail(L("\(a) needs a positive number"), code: 64) }
                thumbSize = n
            case _ where a.hasPrefix("-Apple") || a.hasPrefix("-NS"):
                i += 1   // 系统的偏好设置参数（如 -AppleLanguages '(en)'），交给 Foundation 处理
            default:
                if a.hasPrefix("-") { CLI.fail(L("Unknown option: \(a)"), code: 64) }
                names.append(a)
            }
            i += 1
        }
    }

    /// "2025" / "2025-03" / "2025-03-15" → that year / month / day, in local time. `end` is exclusive.
    static func period(_ s: String, flag: String) -> (start: Date, end: Date) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        let formats: [(String, Calendar.Component)] = [("yyyy-MM-dd", .day), ("yyyy-MM", .month), ("yyyy", .year)]
        for (fmt, unit) in formats where s.count == fmt.count {
            f.dateFormat = fmt
            if let d = f.date(from: s), let end = Calendar.current.date(byAdding: unit, value: 1, to: d) { return (d, end) }
        }
        CLI.fail(L("\(flag) expects a date like YYYY-MM-DD, YYYY-MM or YYYY"), code: 64)
    }

    // MARK: run

    func run() -> Never {
        let cmd = args[0]
        switch cmd {
        case "help", "--help", "-h":
            CLI.printHelp(); exit(0)
        case "gui":
            // 通过软链接调用时 Bundle.main 不是 .app，用解析过软链接的 Bundle.app
            let bundle = Bundle.app.bundleURL
            if bundle.pathExtension == "app" {
                NSWorkspace.shared.openApplication(at: bundle, configuration: .init()) { _, err in
                    if let err { CLI.fail(err.localizedDescription) }
                    exit(0)
                }
                RunLoop.main.run()
            }
            CLI.fail(L("Can’t find Lightbox.app"))
        default: break
        }

        parseOptions()

        // `lightbox vision` 的参数都是 Mac 上的图片文件时，不需要连接手机
        if cmd == "vision", !names.isEmpty,
           names.allSatisfy({ FileManager.default.fileExists(atPath: ($0 as NSString).expandingTildeInPath) }) {
            if #available(macOS 26, *) {
                MainActor.assumeIsolated { visionFiles() }
                RunLoop.main.run()
            }
            CLI.fail(L("lightbox vision needs macOS 26 or later."))
        }

        // 连接中的状态提示（锁屏、等待信任等）写到 stderr，不污染 stdout
        // 连接时会短暂出现"已锁定"等状态，只有卡住 2 秒以上才提示
        lib.$status.removeDuplicates().sink { [weak self] s in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let self, !self.lib.ready, self.lib.status == s else { return }
                if self.lib.statusIsWarning { CLI.note(s) }
            }
        }.store(in: &cancellables)

        lib.onReady = { [weak self] in self?.ready(cmd) }
        lib.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.lib.deviceName == nil else { return }
            CLI.fail(L("No iPhone found. Connect it with a cable, tap “Trust This Computer”, and keep it unlocked."), code: 2)
        }
        RunLoop.main.run()
        exit(0)
    }

    func finish(_ code: Int32 = 0) -> Never {
        lib.stop()
        exit(code == 0 && missing ? 1 : code)
    }

    /// Items after filters / --from / --to / --limit.
    func selection() -> [PhotoItem] {
        var list = filter.apply(lib)
        if let from { list = list.filter { $0.date >= from } }
        if let to { list = list.filter { $0.date < to } }
        if let latest { list = Array(list.prefix(latest)) }
        if let limit { list = Array(list.prefix(limit)) }
        return list
    }

    /// Resolve NAME arguments against *all* items (so a hidden original can still be fetched by name).
    func resolve(_ names: [String]) -> [PhotoItem] {
        var out: [PhotoItem] = []
        var seen = Set<ObjectIdentifier>()
        for n in names {
            let u = n.uppercased()
            let hits = u.contains("/")
                ? lib.items.filter { $0.path.uppercased() == u }
                : lib.items.filter { $0.name.uppercased() == u }
            let matched = hits.isEmpty ? lib.items.filter { $0.baseName == u } : hits
            if matched.isEmpty { CLI.note(L("Not found: \(n)")); missing = true }
            for m in matched where seen.insert(m.id).inserted { out.append(m) }
        }
        return out
    }

    func ready(_ cmd: String) {
        switch cmd {
        case "info": info()
        case "list", "ls": list()
        case "get": get()
        case "open": openFiles()
        case "thumb": thumb()
        case "vision":
            // CLI 的回调都在主线程上
            if #available(macOS 26, *) { MainActor.assumeIsolated { vision() } } else { CLI.fail(L("lightbox vision needs macOS 26 or later.")) }
        default: finish()
        }
    }

    // MARK: commands

    func info() {
        let all = lib.items
        let photos = all.filter { !$0.isVideo }.count
        let shown = filter.apply(lib).count
        let bytes = all.reduce(Int64(0)) { $0 + Int64($1.file.fileSize) }
        if json {
            printJSON([
                "device": lib.deviceName ?? "",
                "total": all.count, "photos": photos, "videos": all.count - photos,
                "visible": shown, "bytes": bytes,
            ])
        } else {
            print(L("Device:     \(lib.deviceName ?? "?")"))
            print(L("Files:      \(all.count) (\(photos) photos, \(all.count - photos) videos)"))
            print(L("Shown:      \(shown) (edited versions replace their originals)"))
            print(L("Live:       \(lib.liveVideoIDs.count) Live Photos"))
            print(L("Total size: \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"))
        }
        finish()
    }

    func list() {
        let items = names.isEmpty ? selection() : resolve(names)
        if json || meta || pretty {
            listJSON(items)
            return
        }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        for i in items {
            let date = i.file.creationDate.map { df.string(from: $0) } ?? "                "
            let size = ByteCountFormatter.string(fromByteCount: Int64(i.file.fileSize), countStyle: .file)
            let pad = String(repeating: " ", count: max(0, 9 - size.count))
            let kind = i.isVideo ? "video" : (lib.liveVideo(for: i) != nil ? "live " : "photo")
            print("\(date)  \(pad)\(size)  \(kind)  \(i.path)")
        }
        finish()
    }

    /// JSON Lines (one object per item) or, with --pretty, one array. --meta adds "meta" read off the phone, one item at a time.
    func listJSON(_ items: [PhotoItem]) {
        let iso = ISO8601DateFormatter()
        let interactive = meta && isatty(STDERR_FILENO) != 0
        var records: [[String: Any]] = []

        func base(_ i: PhotoItem) -> [String: Any] {
            [
                "name": i.name,
                "path": i.path,
                "date": i.file.creationDate.map { iso.string(from: $0) } ?? NSNull(),
                "bytes": i.file.fileSize,
                "type": i.isVideo ? "video" : "photo",
                "width": i.file.width, "height": i.file.height,
                "live": lib.liveVideo(for: i)?.path ?? NSNull(),
                "original": lib.original(of: i)?.path ?? NSNull(),
            ]
        }
        func emit(_ r: [String: Any]) {
            if pretty { records.append(r) } else { printLine(r) }
        }
        func next(_ k: Int) {
            guard k < items.count else {
                if pretty { printJSON(records) }
                finish()
            }
            let i = items[k]
            var r = base(i)
            guard meta else { emit(r); next(k + 1); return }
            if interactive { CLI.note(L("[\(k + 1)/\(items.count)] Reading \(i.path)…")) }
            fetchProperties(i) { [self] props, err in
                r["meta"] = metaRecord(i, props)
                if let err { r["error"] = err }
                emit(r)
                next(k + 1)
            }
        }
        next(0)
    }

    /// The original's ImageIO property dictionary, read off the phone without downloading the file. Calls back on main.
    func fetchProperties(_ item: PhotoItem, done: @escaping ([CFString: Any]?, String?) -> Void) {
        item.file.requestMetadataDictionary(options: nil) { dict, err in
            let props = dict.map { d in
                Dictionary(uniqueKeysWithValues: d.compactMap { k, v in (k as? String).map { ($0 as CFString, v) } })
            }
            DispatchQueue.main.async {
                done(props, props == nil ? (err?.localizedDescription ?? L("Unknown error")) : nil)
            }
        }
    }

    /// Typed, fixed-shape metadata (null when unknown).
    func metaRecord(_ item: PhotoItem, _ props: [CFString: Any]?) -> [String: Any] {
        let m = props.map { MetaReader.photo(properties: $0) } ?? MediaMeta()
        let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        func n(_ v: Double?, _ digits: Double = 1000) -> Any {
            v.map { Decimal(($0 * digits).rounded()) / Decimal(digits) } ?? NSNull()
        }
        // 拍摄时间按相机记录的当地时间输出，带时区（如 2026-12-02T12:15:03+08:00）
        var taken: Any = NSNull()
        if let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String, s.count >= 19 {
            var t = Array(s.prefix(19))
            t[4] = "-"; t[7] = "-"; t[10] = "T"
            taken = String(t) + (m.takenOffset ?? "")
        } else if let d = item.file.creationDate {
            // 视频（以及没有 EXIF 拍摄时间的照片）：用手机记录的创建时间，按本机时区输出
            let f = ISO8601DateFormatter()
            f.timeZone = .current
            taken = f.string(from: d)
        }
        return [
            "taken": taken,
            "make": m.make ?? NSNull(), "model": m.model ?? NSNull(),
            "lens": m.lens ?? NSNull(), "software": m.software ?? NSNull(),
            "focalLength": n(m.focal, 100), "focalLength35mm": m.focal35 ?? NSNull(),
            "aperture": n(m.aperture, 100), "exposureTime": n(m.exposure, 1_000_000),
            "iso": m.iso ?? NSNull(), "exposureBias": n(m.exposureBias, 100),
            "latitude": n(m.latitude, 1_000_000), "longitude": n(m.longitude, 1_000_000),
            "altitude": n(m.altitude, 10),
            "width": m.width ?? (item.isVideo ? item.file.width : nil) ?? NSNull(),
            "height": m.height ?? (item.isVideo ? item.file.height : nil) ?? NSNull(),
            "duration": item.isVideo ? n(item.file.duration, 1000) : NSNull(),
        ]
    }

    func get() {
        let items: [PhotoItem]
        if !names.isEmpty { items = resolve(names) }
        else if latest != nil || from != nil || to != nil || limit != nil { items = selection() }
        else { CLI.fail(L("Name the files to copy, or pick them with --latest N / --month YYYY-MM / --from DATE"), code: 64) }
        if items.isEmpty { finish(1) }

        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: outDir.path, isDirectory: &isDir) {
            do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }
            catch { CLI.fail(L("Can’t create folder \(outDir.path): \(error.localizedDescription)")) }
        } else if !isDir.boolValue {
            CLI.fail(L("\(outDir.path) is not a folder"))
        }
        if thumbs { exportThumbs(items, to: outDir); return }
        download(live ? lib.withLiveVideos(items) : items, to: outDir) { [weak self] result in
            self?.finish(result.failed.isEmpty ? 0 : 1)
        }
    }

    /// get --thumb: NAME.thumb.jpg for each item, longest side --size, with the original's EXIF.
    func exportThumbs(_ items: [PhotoItem], to dir: URL) {
        var used = Set<String>()
        var failed = false
        func next(_ k: Int) {
            guard k < items.count else { finish(failed ? 1 : 0) }
            let item = items[k], tag = "[\(k + 1)/\(items.count)]"
            let stem = (item.name as NSString).deletingPathExtension
            var fileName = "\(stem).thumb.jpg", n = 2
            while !used.insert(fileName.uppercased()).inserted { fileName = "\(stem) (\(n)).thumb.jpg"; n += 1 }
            let dst = dir.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: dst.path) && !force {
                CLI.note(L("\(tag) Skipped \(fileName) (already exists; use -f to overwrite)"))
                next(k + 1); return
            }
            writeThumb(item, to: dst) { err in
                if let err { failed = true; CLI.note(L("\(tag) Failed \(item.path): \(err)")) }
                else { print(dst.path); CLI.note("\(tag) \(item.path)") }
                next(k + 1)
            }
        }
        next(0)
    }

    /// Thumbnail from the phone + the original's metadata → JPEG file. Calls back on main with an error message, or nil.
    func writeThumb(_ item: PhotoItem, to dst: URL, done: @escaping (String?) -> Void) {
        item.file.requestThumbnailData(options: [.imageSourceThumbnailMaxPixelSize: thumbSize]) { [self] data, err in
            DispatchQueue.main.async { [self] in
                guard let data else { done(L("Couldn’t get the thumbnail: \(err?.localizedDescription ?? L("Unknown error"))")); return }
                let finish = { (props: [CFString: Any]?) in
                    let jpeg = MetaReader.thumbnailJPEG(data, original: props, date: item.file.creationDate) ?? data
                    do { try jpeg.write(to: dst); done(nil) } catch { done(error.localizedDescription) }
                }
                if item.isVideo { finish(nil) } else { fetchProperties(item) { props, _ in finish(props) } }
            }
        }
    }

    /// Shared exporter + progress lines: paths on stdout, progress on stderr.
    func download(_ items: [PhotoItem], to dir: URL, done: @escaping (Library.ExportResult) -> Void) {
        lib.export(items, to: dir, conflict: force ? .overwrite : .skip) { i, total, item, outcome in
            let tag = "[\(i + 1)/\(total)]"
            switch outcome {
            case .saved(let url):
                print(url.path)
                CLI.note("\(tag) \(item.path)  \(item.sizeText)")
            case .skipped(let name):
                CLI.note(L("\(tag) Skipped \(name) (already exists; use -f to overwrite)"))
            case .failed(let msg):
                CLI.note(L("\(tag) Failed \(item.path): \(msg)"))
            }
        } completion: { done($0) }
    }

    func openFiles() {
        guard !names.isEmpty else { CLI.fail(L("Name the files to open"), code: 64) }
        let items = resolve(names)
        if items.isEmpty { finish(1) }
        // 放在不会被自动清理的临时目录里，打开它的 App 还需要读这个文件
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Lightbox-open", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        force = true
        download(items, to: dir) { [weak self] result in
            result.saved.forEach { NSWorkspace.shared.open($0) }
            self?.finish(result.failed.isEmpty ? 0 : 1)
        }
    }

    func thumb() {
        guard names.count == 1 else { CLI.fail(L("thumb takes exactly one file name"), code: 64) }
        guard let item = resolve(names).first else { finish(1) }
        let dst = URL(fileURLWithPath: outFile ?? ((item.baseName as NSString).appendingPathExtension("thumb.jpg") ?? "thumb.jpg"))
        if FileManager.default.fileExists(atPath: dst.path) && !force {
            CLI.fail(L("\(dst.path) already exists; use -f to overwrite"))
        }
        writeThumb(item, to: dst) { err in
            if let err { CLI.fail(err) }
            print(dst.path)
            self.finish()
        }
    }

    // MARK: vision

    /// Runs the same analysis as the Vision Debugger on each named photo (one at a time).
    /// One thing to analyze: a photo on the phone or an image file on the Mac.
    struct VisionTarget {
        let name: String
        let path: String
        let fetch: (@escaping (URL?, String?) -> Void) -> Void   // local URL, or an error message
    }

    /// Photos on the phone, by NAME (same matching as get / list).
    @available(macOS 26, *)
    @MainActor
    func vision() {
        guard !names.isEmpty else { CLI.fail(L("Name the photos to analyze"), code: 64) }
        let items = resolve(names).filter { !$0.isVideo }
        if items.isEmpty { finish(1) }
        runVision(items.map { item in
            VisionTarget(name: item.name, path: item.path) { [lib] done in
                lib.download(item) { done(item.localURL, item.error ?? L("Download failed")) }
            }
        })
    }

    /// Image files on the Mac (no phone needed).
    @available(macOS 26, *)
    @MainActor
    func visionFiles() {
        runVision(names.map { n in
            let path = URL(fileURLWithPath: (n as NSString).expandingTildeInPath).standardizedFileURL.path   // 绝对路径
            return VisionTarget(name: (path as NSString).lastPathComponent, path: path) { done in
                done(URL(fileURLWithPath: path), nil)
            }
        })
    }

    /// Runs the same analysis as the Vision Debugger on each target, one at a time.
    @available(macOS 26, *)
    @MainActor
    func runVision(_ targets: [VisionTarget]) {
        if let only {
            let unknown = only.subtracting(VisionEngine.allKeys)
            if !unknown.isEmpty {
                CLI.fail(L("Unknown request: \(unknown.sorted().joined(separator: ", ")). Choose from: \(VisionEngine.allKeys.joined(separator: ", "))"), code: 64)
            }
        }
        let engine = VisionEngine()
        var records: [[String: Any]] = []
        // 进度只在终端里显示（stderr），被管道或程序调用时 stdout 只有 JSON
        let interactive = isatty(STDERR_FILENO) != 0

        /// JSON Lines by default (one object per photo, written as soon as it's done); --pretty: one array at the end.
        func emit(_ record: [String: Any]) {
            if pretty { records.append(record); return }
            guard let d = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let line = String(data: d, encoding: .utf8) else { CLI.fail(L("JSON encoding failed")) }
            print(line)
            fflush(stdout)
        }

        func next(_ i: Int) {
            guard i < targets.count else {
                if pretty { printJSON(records) }
                finish()
            }
            let t = targets[i]
            if interactive { CLI.note(L("[\(i + 1)/\(targets.count)] Analyzing \(t.path)…")) }
            let started = Date()
            t.fetch { [self] url, err in
                guard let url else {
                    missing = true
                    emit(["file": t.name, "path": t.path, "error": err ?? L("Unknown error")])
                    next(i + 1)
                    return
                }
                Task { @MainActor in
                    await engine.run(url, name: t.name, only: only)
                    emit(visionRecord(t, engine, ms: -started.timeIntervalSinceNow * 1000))
                    next(i + 1)
                }
            }
        }
        next(0)
    }

    /// One photo: {file, path, ms, coordinates, results: {key: {…typed fields…, ms[, error][, raw]}}}.
    @available(macOS 26, *)
    @MainActor
    func visionRecord(_ t: VisionTarget, _ engine: VisionEngine, ms: Double) -> [String: Any] {
        var results: [String: Any] = [:]
        for r in engine.results {
            var d = r.data
            d["ms"] = Int(r.ms.rounded())
            if r.failed { d["error"] = r.card.summary }
            if raw { d["raw"] = r.detail }
            results[r.key] = d
        }
        return ["file": t.name, "path": t.path, "ms": Int(ms.rounded()),
                "coordinates": "normalized 0-1, origin top-left", "results": results]
    }

    /// One compact JSON object per line, flushed (JSON Lines).
    func printLine(_ obj: Any) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: d, encoding: .utf8) else { CLI.fail(L("JSON encoding failed")) }
        print(s)
        fflush(stdout)
    }

    func printJSON(_ obj: Any) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: d, encoding: .utf8) else { CLI.fail(L("JSON encoding failed")) }
        print(s)
    }
}
