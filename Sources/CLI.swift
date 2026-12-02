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
    var since: Date?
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
    var showEmpty = false    // vision: also list requests that found nothing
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
            case "--json": json = true
            case "--raw": raw = true
            case "--empty": showEmpty = true
            case "--only":
                only = Set(value(a).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
            case "-n", "--limit":
                guard let n = Int(value(a)), n > 0 else { CLI.fail(L("\(a) needs a positive number"), code: 64) }
                limit = n
            case "--latest":
                guard let n = Int(value(a)), n > 0 else { CLI.fail(L("\(a) needs a positive number"), code: 64) }
                latest = n
            case "--since":
                let s = value(a)
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "yyyy-MM-dd"
                guard let d = f.date(from: s) else { CLI.fail(L("--since expects a date like YYYY-MM-DD"), code: 64) }
                since = d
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

    /// Items after filters / --since / --limit.
    func selection() -> [PhotoItem] {
        var list = filter.apply(lib)
        if let since { list = list.filter { $0.date >= since } }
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
        if json {
            let iso = ISO8601DateFormatter()
            printJSON(items.map { i -> [String: Any] in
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
            })
        } else {
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm"
            for i in items {
                let date = i.file.creationDate.map { df.string(from: $0) } ?? "                "
                let size = ByteCountFormatter.string(fromByteCount: Int64(i.file.fileSize), countStyle: .file)
                let pad = String(repeating: " ", count: max(0, 9 - size.count))
                let kind = i.isVideo ? "video" : (lib.liveVideo(for: i) != nil ? "live " : "photo")
                print("\(date)  \(pad)\(size)  \(kind)  \(i.path)")
            }
        }
        finish()
    }

    func get() {
        let items: [PhotoItem]
        if !names.isEmpty { items = resolve(names) }
        else if latest != nil || since != nil || limit != nil { items = selection() }
        else { CLI.fail(L("Name the files to copy, or pick them with --latest N / --since DATE"), code: 64) }
        if items.isEmpty { finish(1) }

        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: outDir.path, isDirectory: &isDir) {
            do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }
            catch { CLI.fail(L("Can’t create folder \(outDir.path): \(error.localizedDescription)")) }
        } else if !isDir.boolValue {
            CLI.fail(L("\(outDir.path) is not a folder"))
        }
        download(live ? lib.withLiveVideos(items) : items, to: outDir) { [weak self] result in
            self?.finish(result.failed.isEmpty ? 0 : 1)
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
        item.file.requestThumbnailData(options: [.imageSourceThumbnailMaxPixelSize: thumbSize]) { data, err in
            DispatchQueue.main.async {
                guard let data else { CLI.fail(L("Couldn’t get the thumbnail: \(err?.localizedDescription ?? L("Unknown error"))")) }
                do { try data.write(to: dst) } catch { CLI.fail(error.localizedDescription) }
                print(dst.path)
                self.finish()
            }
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
            let path = (n as NSString).expandingTildeInPath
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
        var reports: [[String: Any]] = []

        func next(_ i: Int) {
            guard i < targets.count else {
                if json { printJSON(reports) }
                finish()
            }
            let t = targets[i]
            if !json { CLI.note(L("[\(i + 1)/\(targets.count)] Analyzing \(t.path)…")) }
            t.fetch { [self] url, err in
                guard let url else {
                    CLI.note(L("[\(i + 1)/\(targets.count)] Failed \(t.path): \(err ?? L("Unknown error"))"))
                    missing = true
                    next(i + 1)
                    return
                }
                Task { @MainActor in
                    await engine.run(url, name: t.name, only: only)
                    if json { reports.append(visionJSON(t, engine)) } else { printVision(t, engine) }
                    next(i + 1)
                }
            }
        }
        next(0)
    }

    @available(macOS 26, *)
    @MainActor
    func printVision(_ item: VisionTarget, _ engine: VisionEngine) {
        func bar(_ f: Double?) -> String {
            guard let f else { return "" }
            let n = Int((min(max(f, 0), 1) * 10).rounded())
            return String(repeating: "█", count: n) + String(repeating: "░", count: 10 - n)
        }
        func pad(_ s: String, _ w: Int) -> String { s.count >= w ? s : s + String(repeating: " ", count: w - s.count) }
        func metricLine(_ m: VisionMetric, indent: String) -> String {
            "\(indent)\(pad(m.label, 26)) \(pad(m.value, 22)) \(bar(m.fraction))"
        }
        print("== \(item.path)")
        if !engine.highlights.isEmpty {
            print(L("Highlights"))
            engine.highlights.forEach { print(metricLine($0, indent: "  ")) }
        }
        for r in engine.results where showEmpty || r.card.hit || r.failed {
            let name = r.name.replacingOccurrences(of: "Request", with: "")
            print(String(format: "%@ [%@] %.0f ms — %@", name, r.key, r.ms, r.card.summary))
            r.card.metrics.forEach { print(metricLine($0, indent: "    ")) }
            r.card.decoded.flatMap { $0.components(separatedBy: "\n") }.forEach { print("    | \($0)") }
            if raw { print(r.detail.split(separator: "\n").map { "      " + $0 }.joined(separator: "\n")) }
        }
        print("")
    }

    @available(macOS 26, *)
    @MainActor
    func visionJSON(_ item: VisionTarget, _ engine: VisionEngine) -> [String: Any] {
        func metric(_ m: VisionMetric) -> [String: Any] {
            var d: [String: Any] = ["label": m.label, "value": m.value]
            if let f = m.fraction { d["fraction"] = (f * 1000).rounded() / 1000 }
            return d
        }
        let results: [[String: Any]] = engine.results.filter { showEmpty || $0.card.hit || $0.failed }.map { r in
            var d: [String: Any] = [
                "key": r.key, "request": r.name, "ms": Int(r.ms.rounded()),
                "summary": r.card.summary, "hit": r.card.hit, "failed": r.failed,
                "metrics": r.card.metrics.map(metric), "decoded": r.card.decoded,
                // 归一化坐标，左下角为原点（Vision 的约定）
                "boxes": r.boxes.map { b in
                    ["kind": b.kind.rawValue, "label": b.label,
                     "x": (b.rect.minX * 1000).rounded() / 1000, "y": (b.rect.minY * 1000).rounded() / 1000,
                     "width": (b.rect.width * 1000).rounded() / 1000, "height": (b.rect.height * 1000).rounded() / 1000] as [String: Any]
                },
            ]
            if raw { d["raw"] = r.detail }
            return d
        }
        return ["file": item.name, "path": item.path, "highlights": engine.highlights.map(metric), "results": results]
    }

    func printJSON(_ obj: Any) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: d, encoding: .utf8) else { CLI.fail(L("JSON encoding failed")) }
        print(s)
    }
}
