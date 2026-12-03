// Lightbox — 不导入，直接浏览 iPhone 上的照片和视频
// 原图按需下载到临时目录，退出时自动删除；不会写入"照片"图库，也不会改动手机上的任何内容。

import SwiftUI
import AppKit
import AVKit
import ImageCaptureCore
import ImageIO
import CoreImage
import UniformTypeIdentifiers

// MARK: - Model

final class PhotoItem: ObservableObject, Identifiable {
    let id: ObjectIdentifier
    let file: ICCameraFile
    @Published var thumbnail: NSImage?
    @Published var localURL: URL?
    @Published var downloading = false
    @Published var error: String?
    @Published var fullReady = 0          // bumped when a decoded full image lands in the cache
    @Published var meta: MediaMeta?
    @Published var place: String?
    var metaRequested = false
    var thumbRequested = false
    var preparing = false
    var onDownloaded: [() -> Void] = []

    init(_ file: ICCameraFile) {
        self.file = file
        self.id = ObjectIdentifier(file)
    }

    var name: String { file.name ?? L("Untitled") }
    var date: Date { file.creationDate ?? file.modificationDate ?? .distantPast }
    var baseName: String { (name as NSString).deletingPathExtension.uppercased() }
    /// e.g. "100APPLE/IMG_9717.HEIC" — file numbers wrap around, so names alone aren't unique.
    var path: String { file.parentFolder?.name.map { "\($0)/\(name)" } ?? name }

    var isVideo: Bool {
        if let uti = file.uti, let t = UTType(uti) { return t.conforms(to: .movie) }
        return ["MOV", "MP4", "M4V"].contains((name as NSString).pathExtension.uppercased())
    }

    var folder: String? { file.parentFolder?.name }
    var ext: String { (name as NSString).pathExtension.uppercased() }

    // 媒体类型（用于边栏）。只用目录里就有的信息，不需要下载文件。
    var isScreenshot: Bool { !isVideo && ext == "PNG" }
    var isRAW: Bool {
        if ext == "DNG" { return true }
        if let u = file.uti, let t = UTType(u) { return t.conforms(to: .rawImage) }
        return false
    }
    var isPanorama: Bool {
        guard !isVideo, file.width > 0, file.height > 0 else { return false }
        let r = Double(max(file.width, file.height)) / Double(min(file.width, file.height))
        return r >= 2.2
    }
    var isSlomo: Bool { isVideo && file.highFramerate }
    var isTimelapse: Bool { isVideo && file.timeLapse }
    var isBurst: Bool { !isVideo && file.burstUUID != nil }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(file.fileSize), countStyle: .file) }
    var durationText: String? {
        guard isVideo, file.duration > 0 else { return nil }
        let s = Int(file.duration.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// What the info sidebar shows; read from the downloaded file.
struct MediaMeta {
    var width: Int?, height: Int?
    var taken: Date?
    var takenOffset: String?          // e.g. "+08:00"
    var make: String?, model: String?, lens: String?, software: String?
    var focal: Double?, focal35: Int?, aperture: Double?, exposure: Double?, iso: Int?
    var exposureBias: Double?
    var isHDR = false                 // HDR gain map (photos) or HDR transfer function (videos)
    var hdrFormat: String?            // e.g. "Dolby Vision", "HLG"
    var latitude: Double?, longitude: Double?, altitude: Double?
    var duration: Double?
    var codec: String?

    var hasLocation: Bool { latitude != nil && longitude != nil }
}

/// Shared by the GUI and the CLI.
struct ItemFilter {
    enum Kind: Int { case all = 0, photos = 1, videos = 2 }
    var hideEditedOriginals = true
    var hideLiveVideos = true
    var kind: Kind = .all

    func apply(_ lib: Library) -> [PhotoItem] {
        var list = lib.items
        if hideEditedOriginals { list = list.filter { !lib.editedOriginalIDs.contains($0.id) } }
        if hideLiveVideos { list = list.filter { !lib.liveVideoIDs.contains($0.id) } }
        switch kind {
        case .photos: return list.filter { !$0.isVideo }
        case .videos: return list.filter { $0.isVideo }
        case .all: return list
        }
    }
}

// MARK: - Device / ImageCaptureCore

final class Library: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    @Published var status = L("Looking for iPhone…")
    /// True while the status needs the user to do something (unlock, trust) or reports a failure.
    @Published var statusIsWarning = false
    @Published var deviceName: String?
    @Published var items: [PhotoItem] = []
    @Published var ready = false
    @Published var locked = false

    private let browser = ICDeviceBrowser()
    private var camera: ICCameraDevice?
    private var known: [ObjectIdentifier: PhotoItem] = [:]
    private var flushScheduled = false

    let cacheDir: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("Lightbox-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    func start() {
        Library.purgeOldCaches()
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(
            rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
    }

    func stop() {
        camera?.requestCloseSession()
        browser.stop()
        try? FileManager.default.removeItem(at: cacheDir)
    }

    static func purgeOldCaches() {
        let tmp = FileManager.default.temporaryDirectory
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        // 只清理已经退出的进程留下的缓存（GUI 和 CLI 可能同时在跑）
        for e in entries where e.hasPrefix("Lightbox-") {
            guard let pid = Int32(e.dropFirst("Lightbox-".count)) else { continue }
            if kill(pid, 0) != 0 && errno == ESRCH {
                try? FileManager.default.removeItem(at: tmp.appendingPathComponent(e))
            }
        }
    }

    // Thumbnails — throttled LIFO queue so off-screen cells don't clog the device's request pipe
    private var thumbPending: [PhotoItem] = []
    private var thumbInFlight = 0
    private let thumbMaxInFlight = 4
    var paused = false { didSet { if !paused { pumpThumbs() } } }
    static let debug = ProcessInfo.processInfo.environment["LB_DEBUG"] != nil

    func loadThumbnail(_ item: PhotoItem) {
        guard item.thumbnail == nil, !item.thumbRequested else { return }
        item.thumbRequested = true
        thumbPending.append(item)
        pumpThumbs()
    }

    func cancelThumbnail(_ item: PhotoItem) {
        guard item.thumbnail == nil, let i = thumbPending.firstIndex(where: { $0 === item }) else { return }
        thumbPending.remove(at: i)
        item.thumbRequested = false
    }

    private func pumpThumbs() {
        while !paused, thumbInFlight < thumbMaxInFlight, let item = thumbPending.popLast() {
            thumbInFlight += 1
            item.file.requestThumbnailData(options: [.imageSourceThumbnailMaxPixelSize: 400]) { [weak self] data, err in
                if Self.debug { NSLog("thumb %@ bytes=%d err=%@", item.name, data?.count ?? -1, String(describing: err)) }
                let decoded = data.flatMap { Self.decode(data: $0, maxPixel: 400) }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.thumbInFlight -= 1
                    var img = decoded
                    // A RAW with a camera JPEG/HEIC already gets a thumbnail in the camera's look
                    if let i = img, item.isRAW, self.rawCompanion(of: item) == nil { img = Self.correctRAWThumbnail(i) }
                    if let img { item.thumbnail = img } else { item.thumbRequested = false }
                    self.pumpThumbs()
                }
            }
        }
    }

    // Decoded full-size images (original resolution), kept in memory so flipping back is instant
    private let fullCache: NSCache<ICCameraFile, NSImage> = {
        let c = NSCache<ICCameraFile, NSImage>()
        c.countLimit = 30
        c.totalCostLimit = 2_000_000_000
        return c
    }()

    /// The screen can show HDR (EDR headroom > 1).
    static var screenSupportsHDR: Bool {
        NSScreen.screens.contains { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 }
    }
    /// Decode photos with their HDR gain map applied (View → Show HDR). Changing it clears the cache.
    var hdrEnabled = UserDefaults.standard.object(forKey: "showHDR") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(hdrEnabled, forKey: "showHDR")
            fullCache.removeAllObjects()
            items.forEach { $0.fullReady += 1 }
        }
    }
    private let decodeQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()

    func cachedFull(_ item: PhotoItem) -> NSImage? { fullCache.object(forKey: item.file) }

    func prepareFull(_ item: PhotoItem, urgent: Bool) {
        if item.isVideo { download(item); return }
        if cachedFull(item) != nil || item.preparing { return }
        // RAW+JPEG capture: show the camera's own JPEG/HEIC (its look, and far smaller to fetch than the RAW)
        let source = rawCompanion(of: item) ?? item
        guard let url = source.localURL else {
            download(source) { [weak self] in
                if source.localURL != nil { self?.prepareFull(item, urgent: urgent) } else if source !== item { item.error = source.error }
            }
            return
        }
        item.preparing = true
        let hdr = hdrEnabled && Self.screenSupportsHDR
        let op = BlockOperation { [weak self] in
            let t = Date()
            let img = Self.decode(url: url, maxPixel: nil, hdr: hdr)   // 原始分辨率
            if Self.debug { NSLog("decode %@ %.0f ms", item.name, -t.timeIntervalSinceNow * 1000) }
            DispatchQueue.main.async {
                guard let self else { return }
                item.preparing = false
                if let img {
                    let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    let cost = cg.map { $0.bytesPerRow * $0.height } ?? Int(img.size.width * img.size.height * 4)
                    self.fullCache.setObject(img, forKey: item.file, cost: cost)
                    item.fullReady += 1
                } else {
                    item.error = L("Couldn’t decode this image")
                }
            }
        }
        op.queuePriority = urgent ? .veryHigh : .normal
        decodeQueue.addOperation(op)
    }

    // Full-size file → temp dir
    func download(_ item: PhotoItem, then: (() -> Void)? = nil) {
        if item.localURL != nil { then?(); return }
        if let then { item.onDownloaded.append(then) }
        guard !item.downloading else { return }
        item.downloading = true
        item.error = nil
        let dir = cacheDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if Self.debug { NSLog("download start %@", item.name) }
        item.file.requestDownload(options: [.downloadsDirectoryURL: dir, .overwrite: true]) { name, err in
            if Self.debug { NSLog("download done %@ -> %@ err=%@", item.name, name ?? "nil", String(describing: err)) }
            DispatchQueue.main.async {
                item.downloading = false
                let callbacks = item.onDownloaded
                item.onDownloaded = []
                if let name {
                    item.localURL = dir.appendingPathComponent(name)
                } else {
                    item.error = err?.localizedDescription ?? L("Download failed")
                }
                callbacks.forEach { $0() }   // 失败时也回调（localURL 为 nil），等待方不会一直挂着
            }
        }
    }

    static func decode(data: Data, maxPixel: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decode(src, maxPixel: maxPixel, hdr: false)
    }

    /// maxPixel nil = original resolution. hdr = apply the HDR gain map (10-bit, ITU-R 2100 output).
    static func decode(url: URL, maxPixel: Int?, hdr: Bool = false) -> NSImage? {
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true,
           let img = developRAW(url: url, maxPixel: maxPixel) { return img }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return decode(src, maxPixel: maxPixel, hdr: hdr)
    }

    static func decode(_ src: CGImageSource, maxPixel: Int?, hdr: Bool = false) -> NSImage? {
        var opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // 按 EXIF 方向转正
            kCGImageSourceThumbnailMaxPixelSize: maxPixel ?? 1_000_000,
            kCGImageSourceShouldCacheImmediately: true, // decode now (background), not lazily at first draw on main
        ]
        if hdr { opts[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR }
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    // MARK: RAW development

    private static let rawContext = CIContext()

    /// Develops a RAW file with Core Image. Apple's default development is neutral and flat (lifted blacks,
    /// low contrast); these settings were tuned against the iPhone's own JPEG of the same shot.
    static func developRAW(url: URL, maxPixel: Int?) -> NSImage? {
        guard let f = CIRAWFilter(imageURL: url) else { return nil }
        let longest = max(f.nativeSize.width, f.nativeSize.height)
        if let maxPixel, longest > CGFloat(maxPixel) { f.scaleFactor = Float(CGFloat(maxPixel) / longest) }
        f.boostShadowAmount = 0.5
        f.shadowBias = 2
        f.exposure = 0.25
        f.localToneMapAmount = 0
        guard let out = f.outputImage,
              let cg = rawContext.createCGImage(out, from: out.extent, format: .RGBA8,
                                                colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// The phone's thumbnail of a lone RAW is Apple's flat default development. This curve maps it close to
    /// `developRAW`'s look (fitted on pairs of the two renderings), so the grid matches the viewer.
    static func correctRAWThumbnail(_ img: NSImage) -> NSImage {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return img }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let px = data.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * cg.height)
        for y in 0..<cg.height {
            let row = px + y * ctx.bytesPerRow
            for x in 0..<cg.width { for c in 0..<3 { row[x * 4 + c] = rawThumbCurve[Int(row[x * 4 + c])] } }
        }
        guard let out = ctx.makeImage() else { return img }
        return NSImage(cgImage: out, size: img.size)
    }

    private static let rawThumbCurve: [UInt8] = {
        let pts: [(Double, Double)] = [(0, 0), (0.10, 0.02), (0.20, 0.11), (0.30, 0.28), (0.40, 0.46), (0.50, 0.62),
                                       (0.60, 0.76), (0.70, 0.87), (0.80, 0.94), (0.90, 0.985), (1, 1)]
        return (0...255).map { i in
            let v = Double(i) / 255
            let k = min(pts.count - 2, Int(v * 10))
            let (x0, y0) = pts[k], (x1, y1) = pts[k + 1]
            return UInt8((y0 + (v - x0) / (x1 - x0) * (y1 - y0)) * 255 + 0.5)
        }
    }()

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            self.rebuildItems()
            if !self.ready { self.status = L("Reading library… \(self.items.count) found") }
        }
    }

    private func rebuildItems() {
        let sorted = known.values.sorted {
            $0.date != $1.date ? $0.date > $1.date : $0.name > $1.name
        }
        computePairs(sorted)
        items = sorted
    }

    // MARK: Pairing (Live Photo video ↔ photo, edited IMG_E ↔ original)

    /// photo id → its Live Photo video
    private(set) var livePairs: [ObjectIdentifier: PhotoItem] = [:]
    /// edited item id → the original it replaces
    private(set) var originals: [ObjectIdentifier: PhotoItem] = [:]
    private(set) var liveVideoIDs = Set<ObjectIdentifier>()
    private var sidecarItems: [ObjectIdentifier: PhotoItem] = [:]
    private(set) var editedOriginalIDs = Set<ObjectIdentifier>()

    /// RAW id → the JPEG/HEIC the camera saved alongside it (RAW+JPEG capture)
    private(set) var rawCompanions: [ObjectIdentifier: PhotoItem] = [:]

    func liveVideo(for item: PhotoItem) -> PhotoItem? { livePairs[item.id] }
    func rawCompanion(of item: PhotoItem) -> PhotoItem? { rawCompanions[item.id] }
    func original(of item: PhotoItem) -> PhotoItem? { originals[item.id] }

    private func computePairs(_ all: [PhotoItem]) {
        // 文件编号只有 4 位，IMG_9999 之后回到 IMG_0001，所以同名文件可能来自不同年份。
        // 配对时优先选同一个 DCIM 子文件夹里的；没有的话选拍摄时间最接近的。
        let byBase = Dictionary(grouping: all, by: \.baseName)
        func find(_ base: String, video: Bool, near item: PhotoItem) -> PhotoItem? {
            let cands = (byBase[base] ?? []).filter { $0.isVideo == video && $0 !== item }
            if let f = item.folder, let same = cands.first(where: { $0.folder == f }) { return same }
            return cands.min { abs($0.date.timeIntervalSince(item.date)) < abs($1.date.timeIntervalSince(item.date)) }
        }
        // iPhone 把实况照片的视频作为照片的附属文件（sidecar）提供，不单独列出
        func sidecarMovie(_ i: PhotoItem) -> PhotoItem? {
            let files = (i.file.sidecarFiles ?? []).compactMap { $0 as? ICCameraFile }
            guard let f = files.first(where: { f in
                if let u = f.uti, let t = UTType(u), t.conforms(to: .movie) { return true }
                return ["MOV", "MP4"].contains(((f.name ?? "") as NSString).pathExtension.uppercased())
            }) else { return nil }
            let key = ObjectIdentifier(f)
            if let existing = sidecarItems[key] { return existing }
            let p = PhotoItem(f)
            sidecarItems[key] = p
            return p
        }
        var live: [ObjectIdentifier: PhotoItem] = [:], orig: [ObjectIdentifier: PhotoItem] = [:]
        var companions: [ObjectIdentifier: PhotoItem] = [:]
        for item in all {
            if item.isRAW {
                let cands = (byBase[item.baseName] ?? []).filter { !$0.isVideo && !$0.isRAW }
                if let c = cands.first(where: { $0.folder == item.folder }) { companions[item.id] = c }
            }
            let b = item.baseName
            let unedited = b.hasPrefix("IMG_E") ? "IMG_" + b.dropFirst(5) : nil
            let o = unedited.flatMap { find($0, video: item.isVideo, near: item) }
            if let o { orig[item.id] = o }
            if !item.isVideo {
                // 先找附属文件；编辑版用原图的；老系统可能单独列出同名 MOV（只有几秒的才算）
                var v = sidecarMovie(item) ?? o.flatMap(sidecarMovie)
                if v == nil, let s = find(b, video: true, near: item) ?? unedited.flatMap({ find($0, video: true, near: item) }),
                   s.file.duration < 6 { v = s }
                if let v { live[item.id] = v }
            }
        }
        livePairs = live
        originals = orig
        rawCompanions = companions
        liveVideoIDs = Set(live.values.map(\.id))
        editedOriginalIDs = Set(orig.values.map(\.id))
    }

    // MARK: Metadata for the info sidebar

    func loadMeta(_ item: PhotoItem) {
        guard item.meta == nil, !item.metaRequested else { return }
        item.metaRequested = true
        download(item) { [weak self] in
            guard let url = item.localURL else { return }
            Task.detached(priority: .utility) {
                let meta = item.isVideo ? await MetaReader.video(url) : MetaReader.photo(url)
                await MainActor.run {
                    item.meta = meta
                    self?.geocode(item)
                }
            }
        }
    }

    private var geocodeQueue: [PhotoItem] = []
    private var geocoding = false

    /// Reverse-geocode with Apple's service (same as the Photos app). One request at a time.
    func geocode(_ item: PhotoItem) {
        guard item.place == nil, item.meta?.hasLocation == true else { return }
        geocodeQueue.append(item)
        pumpGeocode()
    }

    private func pumpGeocode() {
        guard !geocoding, let item = geocodeQueue.popLast() else { return }
        guard let lat = item.meta?.latitude, let lon = item.meta?.longitude, item.place == nil else { pumpGeocode(); return }
        geocoding = true
        MetaReader.placeName(latitude: lat, longitude: lon) { [weak self] name in
            DispatchQueue.main.async {
                item.place = name ?? ""
                self?.geocoding = false
                self?.pumpGeocode()
            }
        }
    }

    // MARK: Export (GUI multi-select, viewer "save", CLI get/open)

    enum Conflict { case skip, rename, overwrite }
    enum ExportOutcome { case saved(URL), skipped(String), failed(String) }
    struct ExportResult { var saved: [URL] = []; var skipped = 0; var failed: [String] = []; var cancelled = false }

    /// Adds each photo's Live Photo video right after it.
    func withLiveVideos(_ items: [PhotoItem]) -> [PhotoItem] {
        var out: [PhotoItem] = [], seen = Set<ObjectIdentifier>()
        for i in items {
            if seen.insert(i.id).inserted { out.append(i) }
            if let v = liveVideo(for: i), seen.insert(v.id).inserted { out.append(v) }
        }
        return out
    }

    var exportCancelled = false
    func cancelExport() { exportCancelled = true }

    /// Copies originals from the phone into `dir`, one at a time. Callbacks run on the main queue.
    func export(_ items: [PhotoItem], to dir: URL, conflict: Conflict,
                progress: @escaping (_ index: Int, _ total: Int, _ item: PhotoItem, _ outcome: ExportOutcome) -> Void,
                completion: @escaping (ExportResult) -> Void) {
        exportCancelled = false
        var result = ExportResult()
        var used = Set<String>()          // names taken in this batch (same name in different DCIM folders)
        let fm = FileManager.default

        func step(_ i: Int) {
            if exportCancelled { result.cancelled = true; completion(result); return }
            guard i < items.count else { completion(result); return }
            let item = items[i]
            let ext = (item.name as NSString).pathExtension
            let stem = (item.name as NSString).deletingPathExtension
            var fileName = item.name
            var k = 2
            func taken(_ n: String) -> Bool {
                used.contains(n.uppercased()) || (conflict == .rename && fm.fileExists(atPath: dir.appendingPathComponent(n).path))
            }
            while taken(fileName) { fileName = "\(stem) (\(k)).\(ext)"; k += 1 }
            used.insert(fileName.uppercased())
            let dst = dir.appendingPathComponent(fileName)

            if conflict == .skip && fm.fileExists(atPath: dst.path) {
                result.skipped += 1
                progress(i, items.count, item, .skipped(fileName))
                step(i + 1)
                return
            }
            item.file.requestDownload(options: [
                .downloadsDirectoryURL: dir, .saveAsFilename: fileName, .overwrite: true,
            ]) { name, err in
                DispatchQueue.main.async {
                    if name != nil {
                        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dst.path)
                        result.saved.append(dst)
                        progress(i, items.count, item, .saved(dst))
                    } else {
                        let msg = err?.localizedDescription ?? L("Unknown error")
                        result.failed.append("\(item.path)：\(msg)")
                        progress(i, items.count, item, .failed(msg))
                    }
                    step(i + 1)
                }
            }
        }
        step(0)
    }

    /// Called once the full catalog is loaded (used by the CLI).
    var onReady: (() -> Void)?

    private func add(_ newItems: [ICCameraItem]) {
        for case let f as ICCameraFile in newItems {
            let id = ObjectIdentifier(f)
            if known[id] == nil { known[id] = PhotoItem(f) }
        }
        scheduleFlush()
    }

    // ICDeviceBrowserDelegate
    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard camera == nil, let cam = device as? ICCameraDevice else { return }
        camera = cam
        cam.delegate = self
        deviceName = cam.name
        status = L("Connecting to \(cam.name ?? "iPhone")… Tap Trust on the iPhone and keep it unlocked.")
        statusIsWarning = true
        cam.requestOpenSession()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        guard device === camera else { return }
        camera = nil
        known.removeAll()
        items = []
        ready = false
        deviceName = nil
        status = L("iPhone disconnected. Waiting for it to reconnect…")
        statusIsWarning = false
    }

    // ICDeviceDelegate
    func didRemove(_ device: ICDevice) {}

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if let error { status = L("Couldn’t open the iPhone: \(error.localizedDescription)"); statusIsWarning = true }
        else { status = L("Reading library…"); statusIsWarning = false }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}

    // ICCameraDeviceDelegate
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) { add(items) }

    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {
        for i in items { known.removeValue(forKey: ObjectIdentifier(i)) }
        scheduleFlush()
    }

    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        add(device.mediaFiles ?? [])
        rebuildItems()
        ready = true
        onReady?()
        onReady = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.status = L("\(self.items.count) items")
            self.statusIsWarning = false
        }
    }

    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        locked = false
        status = L("Reading library…")
        statusIsWarning = false
    }

    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        locked = true
        status = L("iPhone is locked. Unlock it to continue.")
        statusIsWarning = true
    }

}
