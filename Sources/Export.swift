// 导出（仿"照片"App 的"导出照片"面板）：可选原件 / JPEG / HEIC / PNG / TIFF、质量、尺寸、
// 是否包含位置信息、实况照片视频、HDR，以及文件命名方式。

import SwiftUI
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Options

struct ExportOptions: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case original, jpeg, heic, png, tiff }
    enum Quality: String, Codable, CaseIterable { case low, medium, high, maximum }
    enum Size: String, Codable, CaseIterable { case full, large, medium, small }
    enum Naming: String, Codable, CaseIterable { case original, date, sequential }

    var kind: Kind = .original
    var quality: Quality = .high
    var size: Size = .full
    var includeLocation = true
    var includeLiveVideo = true
    var keepHDR = true
    var naming: Naming = .original
    var prefix = "Photo"

    static let defaultsKey = "exportOptions"

    static func load() -> ExportOptions {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let o = try? JSONDecoder().decode(ExportOptions.self, from: data) else { return ExportOptions() }
        return o
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }
}

extension ExportOptions.Kind {
    var usesQuality: Bool { self == .jpeg || self == .heic }
    var usesSize: Bool { self != .original }
    /// HDR (gain map) can be kept when converting to JPEG/HEIC. Originals are never altered, so the
    /// toggle doesn't apply to them (they always keep whatever HDR data they have).
    var supportsHDR: Bool { self == .jpeg || self == .heic }
    /// File extension for converted kinds; nil = keep the original's.
    var fileExtension: String? {
        switch self {
        case .original: return nil
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .png: return "png"
        case .tiff: return "tiff"
        }
    }
    var utType: UTType? {
        switch self {
        case .original: return nil
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .png: return .png
        case .tiff: return .tiff
        }
    }
}

extension ExportOptions.Quality {
    var value: Double {
        switch self { case .low: 0.5; case .medium: 0.7; case .high: 0.85; case .maximum: 1.0 }
    }
}

extension ExportOptions.Size {
    /// Longest side in pixels; nil = full size.
    var maxPixel: Int? {
        switch self { case .full: nil; case .large: 2048; case .medium: 1280; case .small: 640 }
    }
}

// MARK: - Sheet

struct ExportSheet: View {
    let count: Int
    let onExport: (ExportOptions) -> Void
    let onCancel: () -> Void
    @State private var options = ExportOptions.load()

    init(count: Int, onExport: @escaping (ExportOptions) -> Void, onCancel: @escaping () -> Void) {
        self.count = count
        self.onExport = onExport
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Export \(count) Items")
                .font(.headline)
                .padding(.top, 18)

            Form {
                Section {
                    Picker("Photo Kind", selection: $options.kind) {
                        Text("Unmodified Original").tag(ExportOptions.Kind.original)
                        Divider()
                        Text("JPEG").tag(ExportOptions.Kind.jpeg)
                        Text("HEIC").tag(ExportOptions.Kind.heic)
                        Text("PNG").tag(ExportOptions.Kind.png)
                        Text("TIFF").tag(ExportOptions.Kind.tiff)
                    }
                    Picker("Quality", selection: $options.quality) {
                        Text("Low").tag(ExportOptions.Quality.low)
                        Text("Medium").tag(ExportOptions.Quality.medium)
                        Text("High").tag(ExportOptions.Quality.high)
                        Text("Maximum").tag(ExportOptions.Quality.maximum)
                    }
                    .disabled(!options.kind.usesQuality)
                    Picker("Size", selection: $options.size) {
                        Text("Full Size").tag(ExportOptions.Size.full)
                        Text("Large").tag(ExportOptions.Size.large)
                        Text("Medium").tag(ExportOptions.Size.medium)
                        Text("Small").tag(ExportOptions.Size.small)
                    }
                    .disabled(!options.kind.usesSize)
                }
                Section {
                    Toggle("Include Location Information", isOn: $options.includeLocation)
                    Toggle("Include Live Photo Videos", isOn: $options.includeLiveVideo)
                    Toggle("Keep HDR", isOn: Binding(
                        get: { options.kind == .original || (options.kind.supportsHDR && options.keepHDR) },
                        set: { options.keepHDR = $0 }))
                        .disabled(!options.kind.supportsHDR)
                }
                Section {
                    Picker("File Name", selection: $options.naming) {
                        Text("Use File Name").tag(ExportOptions.Naming.original)
                        Text("Date and Time").tag(ExportOptions.Naming.date)
                        Text("Sequential").tag(ExportOptions.Naming.sequential)
                    }
                    if options.naming == .sequential {
                        TextField("Prefix", text: $options.prefix)
                    }
                } footer: {
                    Text("Videos are always copied unchanged. Removing location information only applies to photos.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Export…") {
                    var o = options
                    o.prefix = o.prefix.trimmingCharacters(in: .whitespacesAndNewlines)
                    if o.prefix.isEmpty { o.prefix = "Photo" }
                    o.save()
                    onExport(o)
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 420)
    }
}

// MARK: - Conversion core (no dependency on Library / PhotoItem, so it can be tested on plain files)

enum ExportEngine {
    enum Failure: LocalizedError {
        case decode, write
        var errorDescription: String? {
            switch self {
            case .decode: return L("Couldn’t decode this image")
            case .write: return L("Couldn’t write the file")
            }
        }
    }

    /// Writes `src` to `dst` according to `options`. `dst` must not exist yet.
    /// Videos are always copied unchanged. `date` (capture date) becomes the file's creation and
    /// modification date; permissions are set to 0644.
    static func write(_ src: URL, isVideo: Bool, options: ExportOptions, to dst: URL, date: Date?) throws {
        let fm = FileManager.default
        do {
            if isVideo || (options.kind == .original && options.includeLocation) {
                try fm.copyItem(at: src, to: dst)
            } else if options.kind == .original {
                try stripLocation(src, to: dst)
            } else {
                try convert(src, options: options, to: dst)
            }
        } catch {
            try? fm.removeItem(at: dst)
            throw error
        }
        var attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o644]
        if let date, date != .distantPast { attrs[.creationDate] = date; attrs[.modificationDate] = date }
        try? fm.setAttributes(attrs, ofItemAtPath: dst.path)
    }

    /// Output file extension for a source file name.
    static func fileExtension(for name: String, isVideo: Bool, kind: ExportOptions.Kind) -> String {
        if isVideo { return (name as NSString).pathExtension }
        return kind.fileExtension ?? (name as NSString).pathExtension
    }

    /// Lossless rewrite of the original without GPS. Keeps the container type, the coded image
    /// data and auxiliary images (HDR gain map, depth, mattes) untouched.
    static func stripLocation(_ src: URL, to dst: URL) throws {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil),
              let type = CGImageSourceGetType(source) else { throw Failure.decode }
        guard let dest = CGImageDestinationCreateWithURL(dst as CFURL, type, 1, nil) else { throw Failure.write }
        // ShouldExcludeGPS alone is unreliable: for HEIC it's ignored (GPS stays), for plain JPEG it drops
        // the whole EXIF block (incl. orientation → portrait shots turn sideways). Handing the source's
        // own metadata back with merge=true keeps everything except GPS, for both formats.
        var opts: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true]
        if let meta = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
            opts[kCGImageDestinationMetadata] = meta
            opts[kCGImageDestinationMergeMetadata] = true
        }
        guard CGImageDestinationCopyImageSource(dest, source, opts as CFDictionary, nil) else { throw Failure.write }
    }

    static func hasGainMap(_ source: CGImageSource) -> Bool {
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil { return true }
        if #available(macOS 15, *),
           CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil { return true }
        return false
    }

    /// Decode → (resize, rotate upright) → encode as JPEG/HEIC/PNG/TIFF.
    /// Pixels are rotated per EXIF orientation and the output's orientation is set to 1.
    static func convert(_ src: URL, options: ExportOptions, to dst: URL) throws {
        guard let type = options.kind.utType,
              let source = CGImageSourceCreateWithURL(src as CFURL, nil) else { throw Failure.decode }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longest = max(w, h)
        let target = min(longest > 0 ? longest : Int.max, options.size.maxPixel ?? Int.max)

        let wantHDR = options.keepHDR && options.kind.supportsHDR && hasGainMap(source)
        var hdr = false
        var decode: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if target != Int.max { decode[kCGImageSourceThumbnailMaxPixelSize] = target }
        var image: CGImage?
        if wantHDR, #available(macOS 15, *) {
            var d = decode
            d[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, d as CFDictionary)
            hdr = image != nil
        }
        if image == nil { image = CGImageSourceCreateThumbnailAtIndex(source, 0, decode as CFDictionary) }
        guard let image else { throw Failure.decode }

        // Metadata: keep EXIF/TIFF/IPTC/Apple maker notes (Live Photo pairing id), GPS only if wanted.
        var out: [CFString: Any] = [:]
        var keys: [CFString] = [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary,
                                kCGImagePropertyIPTCDictionary]
        if options.kind == .jpeg || options.kind == .heic { keys.append(kCGImagePropertyMakerAppleDictionary) }
        if options.includeLocation { keys.append(kCGImagePropertyGPSDictionary) }
        for k in keys { if let v = props[k] { out[k] = v } }
        var exif = out[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension] = image.width
        exif[kCGImagePropertyExifPixelYDimension] = image.height
        out[kCGImagePropertyExifDictionary] = exif
        var tiff = out[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        // HEIC sources carry 512×512 tile sizes; copied into a TIFF they make it tiled and uncompressed.
        tiff[kCGImagePropertyTIFFTileWidth] = nil
        tiff[kCGImagePropertyTIFFTileLength] = nil
        if options.kind == .tiff { tiff[kCGImagePropertyTIFFCompression] = 5 }   // LZW
        out[kCGImagePropertyTIFFDictionary] = tiff
        out[kCGImagePropertyOrientation] = 1
        // HEIC decodes to premultiplied RGBA even when opaque; don't write a useless alpha channel.
        out[kCGImagePropertyHasAlpha] = (props[kCGImagePropertyHasAlpha] as? Bool) ?? false
        if options.kind.usesQuality { out[kCGImageDestinationLossyCompressionQuality] = options.quality.value }
        if hdr, #available(macOS 15, *) {
            out[kCGImageDestinationEncodeRequest] = kCGImageDestinationEncodeToISOGainmap
        }

        guard let dest = CGImageDestinationCreateWithURL(dst as CFURL, type.identifier as CFString, 1, nil)
        else { throw Failure.write }
        CGImageDestinationAddImage(dest, image, out as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure.write }
    }

    // MARK: Naming

    static let dateNameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f
    }()

    /// Base name (without extension) before conflict resolution.
    static func stem(originalName: String, date: Date, number: Int, options: ExportOptions) -> String {
        switch options.naming {
        case .original: return (originalName as NSString).deletingPathExtension
        case .date: return dateNameFormatter.string(from: date)
        case .sequential:
            let p = options.prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(p.isEmpty ? "Photo" : p) \(String(format: "%03d", number))"
        }
    }

    /// Picks "stem", "stem (2)", "stem (3)"… so that no `stem.ext` (for every ext of the group) exists in
    /// `dir` or is in `used` (upper-cased names already taken in this batch). Reserves the names.
    static func uniqueStem(_ stem: String, extensions: [String], in dir: URL, used: inout Set<String>) -> String {
        let fm = FileManager.default
        var candidate = stem
        var k = 2
        func taken(_ s: String) -> Bool {
            extensions.contains { e in
                let n = e.isEmpty ? s : "\(s).\(e)"
                return used.contains(n.uppercased()) || fm.fileExists(atPath: dir.appendingPathComponent(n).path)
            }
        }
        while taken(candidate) { candidate = "\(stem) (\(k))"; k += 1 }
        for e in extensions { used.insert((e.isEmpty ? candidate : "\(candidate).\(e)").uppercased()) }
        return candidate
    }

    static let queue = DispatchQueue(label: "Lightbox.export", qos: .userInitiated)
}

// MARK: - Library export with conversion

extension Library {
    /// Exports `items` (plus each photo's Live Photo video when `options.includeLiveVideo`) into `dir`,
    /// converting photos per `options`. One file at a time; callbacks run on the main queue.
    /// `progress` is called before each file is processed (index is 0-based; total counts Live videos).
    func exportConverted(_ items: [PhotoItem], options: ExportOptions, to dir: URL,
                         progress: @escaping (_ index: Int, _ total: Int, _ item: PhotoItem) -> Void,
                         completion: @escaping (ExportResult) -> Void) {
        exportCancelled = false
        var result = ExportResult()

        // Groups: a primary item and (optionally) its Live Photo video, which shares the stem.
        var groups: [(PhotoItem, PhotoItem?)] = []
        var seen = Set<ObjectIdentifier>()
        for item in items where seen.insert(item.id).inserted {
            var live: PhotoItem?
            if options.includeLiveVideo, !item.isVideo, let v = liveVideo(for: item), seen.insert(v.id).inserted {
                live = v
            }
            groups.append((item, live))
        }
        // A Live video selected on its own (not via its photo) that is also paired later is already deduped.
        let total = groups.reduce(0) { $0 + ($1.1 == nil ? 1 : 2) }
        var used = Set<String>()
        var index = 0

        func exportOne(_ item: PhotoItem, stem: String, then next: @escaping () -> Void) {
            if exportCancelled { result.cancelled = true; completion(result); return }
            progress(index, total, item)
            index += 1
            download(item) {
                guard let src = item.localURL else {
                    result.failed.append("\(item.path)：\(item.error ?? L("Download failed"))")
                    next()
                    return
                }
                let ext = ExportEngine.fileExtension(for: item.name, isVideo: item.isVideo, kind: options.kind)
                let dst = dir.appendingPathComponent(ext.isEmpty ? stem : "\(stem).\(ext)")
                let isVideo = item.isVideo, date = item.date
                ExportEngine.queue.async {
                    var err: Error?
                    do { try ExportEngine.write(src, isVideo: isVideo, options: options, to: dst, date: date) }
                    catch { err = error }
                    DispatchQueue.main.async {
                        if let err { result.failed.append("\(item.path)：\(err.localizedDescription)") }
                        else { result.saved.append(dst) }
                        next()
                    }
                }
            }
        }

        func step(_ g: Int) {
            if exportCancelled { result.cancelled = true; completion(result); return }
            guard g < groups.count else { completion(result); return }
            let (item, live) = groups[g]
            var exts = [ExportEngine.fileExtension(for: item.name, isVideo: item.isVideo, kind: options.kind)]
            if let live { exts.append(ExportEngine.fileExtension(for: live.name, isVideo: true, kind: options.kind)) }
            let base = ExportEngine.stem(originalName: item.name, date: item.date, number: g + 1, options: options)
            let stem = ExportEngine.uniqueStem(base, extensions: exts, in: dir, used: &used)
            exportOne(item, stem: stem) {
                if let live { exportOne(live, stem: stem) { step(g + 1) } }
                else { step(g + 1) }
            }
        }
        step(0)
    }
}
