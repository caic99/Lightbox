// 读取照片 / 视频的拍摄信息（EXIF、GPS、QuickTime 元数据）以及反查地名。

import AVFoundation
import CoreLocation
import Foundation
import ImageIO

enum MetaReader {
    /// 日期和地名使用与界面相同的语言
    static var locale: Locale { appLocale }

    static func photo(_ url: URL) -> MediaMeta {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return MediaMeta() }
        var m = photo(properties: p)
        // HDR photo = has an HDR gain map (Apple's own, or the ISO 21496-1 one)
        m.isHDR = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil
        if !m.isHDR, #available(macOS 15.0, *) {
            m.isHDR = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil
        }
        return m
    }

    /// From an ImageIO property dictionary (a file's, or the one ImageCaptureCore reads off the phone).
    static func photo(properties p: [CFString: Any]) -> MediaMeta {
        var m = MediaMeta()
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]

        // 显示方向修正后的宽高
        let w = p[kCGImagePropertyPixelWidth] as? Int, h = p[kCGImagePropertyPixelHeight] as? Int
        let orient = p[kCGImagePropertyOrientation] as? Int ?? 1
        (m.width, m.height) = orient >= 5 ? (h, w) : (w, h)

        m.make = tiff[kCGImagePropertyTIFFMake] as? String
        m.model = tiff[kCGImagePropertyTIFFModel] as? String
        m.software = tiff[kCGImagePropertyTIFFSoftware] as? String
        m.lens = exif[kCGImagePropertyExifLensModel] as? String
        m.focal = exif[kCGImagePropertyExifFocalLength] as? Double
        m.focal35 = exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Int
        m.aperture = exif[kCGImagePropertyExifFNumber] as? Double
        m.exposure = exif[kCGImagePropertyExifExposureTime] as? Double
        m.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
        m.exposureBias = exif[kCGImagePropertyExifExposureBiasValue] as? Double

        if let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
            m.taken = parseExifDate(s, offset: offset)
            m.takenOffset = offset
        }

        if var lat = gps[kCGImagePropertyGPSLatitude] as? Double,
           var lon = gps[kCGImagePropertyGPSLongitude] as? Double {
            if (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" { lat = -lat }
            if (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" { lon = -lon }
            m.latitude = lat
            m.longitude = lon
            if var alt = gps[kCGImagePropertyGPSAltitude] as? Double {
                if (gps[kCGImagePropertyGPSAltitudeRef] as? Int) == 1 { alt = -alt }
                m.altitude = alt
            }
        }
        return m
    }

    static func video(_ url: URL) async -> MediaMeta {
        var m = MediaMeta()
        let asset = AVURLAsset(url: url)
        if let d = try? await asset.load(.duration) { m.duration = d.seconds }
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let (size, t) = try? await track.load(.naturalSize, .preferredTransform) {
                let r = CGRect(origin: .zero, size: size).applying(t)
                m.width = Int(abs(r.width)); m.height = Int(abs(r.height))
            }
            if let descs = try? await track.load(.formatDescriptions), let d = descs.first {
                let code = CMFormatDescriptionGetMediaSubType(d)
                m.codec = code == kCMVideoCodecType_HEVC ? "HEVC" : code == kCMVideoCodecType_H264 ? "H.264" : fourCC(code)
                m.hdrFormat = hdrFormat(d)
                m.isHDR = m.hdrFormat != nil
            }
            if !m.isHDR, let ch = try? await track.load(.mediaCharacteristics), ch.contains(.containsHDRVideo) {
                m.isHDR = true
            }
        }
        let items = ((try? await asset.load(.metadata)) ?? [])
        for item in items {
            guard let id = item.identifier else { continue }
            switch id {
            case .quickTimeMetadataLocationISO6709, .commonIdentifierLocation:
                if let s = try? await item.load(.stringValue), let c = parseISO6709(s) {
                    (m.latitude, m.longitude, m.altitude) = c
                }
            case .quickTimeMetadataMake: m.make = try? await item.load(.stringValue)
            case .quickTimeMetadataModel: m.model = try? await item.load(.stringValue)
            case .quickTimeMetadataSoftware: m.software = try? await item.load(.stringValue)
            case .quickTimeMetadataCreationDate:
                if let d = try? await item.load(.dateValue) { m.taken = d }
            default: break
            }
        }
        return m
    }

    /// HDR flavour of a video track: Dolby Vision (dvh1/dvhe or a DV config atom), HLG or HDR10 (PQ).
    static func hdrFormat(_ d: CMFormatDescription) -> String? {
        let sub = fourCC(CMFormatDescriptionGetMediaSubType(d))
        let ext = CMFormatDescriptionGetExtensions(d) as? [String: Any] ?? [:]
        let atoms = ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any] ?? [:]
        if ["dvh1", "dvhe", "dva1", "dvav"].contains(sub) || atoms.keys.contains(where: { ["dvcC", "dvvC", "dvwC"].contains($0) }) {
            return "Dolby Vision"
        }
        let tf = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        if tf == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) { return "HLG" }
        if tf == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) { return "HDR10" }
        return nil
    }

    /// Reverse-geocodes with Apple's service, in the UI language. Short, like Photos:
    /// "Zhangjiang, Shanghai, China" (district or town, city or province, country).
    static func placeName(latitude: Double, longitude: Double, completion: @escaping (String?) -> Void) {
        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: latitude, longitude: longitude), preferredLocale: locale) { marks, _ in
            guard let p = marks?.first else { completion(nil); return }
            let first = p.subLocality ?? p.locality
            let second = p.subLocality != nil ? (p.locality ?? p.administrativeArea) : p.administrativeArea
            var parts: [String] = []
            for s in [first, second, p.country] {
                if let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty, !parts.contains(s) { parts.append(s) }
            }
            let sep = locale.language.languageCode == .chinese ? "，" : ", "
            completion(parts.isEmpty ? nil : parts.joined(separator: sep))
        }
    }

    static func parseExifDate(_ s: String, offset: String?) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        if let offset {
            f.dateFormat = "yyyy:MM:dd HH:mm:ssXXXXX"
            if let d = f.date(from: s + offset) { return d }
        }
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f.date(from: s)
    }

    /// "+31.2304+121.4737+012.000/" → (lat, lon, alt)
    static func parseISO6709(_ s: String) -> (Double?, Double?, Double?)? {
        var nums: [Double] = []
        var cur = ""
        for ch in s {
            if ch == "+" || ch == "-" || ch == "/" {
                if let v = Double(cur) { nums.append(v) }
                cur = ch == "/" ? "" : String(ch)
            } else { cur.append(ch) }
        }
        if let v = Double(cur) { nums.append(v) }
        guard nums.count >= 2 else { return nil }
        return (nums[0], nums[1], nums.count > 2 ? nums[2] : nil)
    }

    static func fourCC(_ c: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((c >> $0) & 0xff) }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "\(c)"
    }
}

// MARK: - Thumbnails with the original's metadata

extension MetaReader {
    /// Re-encodes a thumbnail from the phone as JPEG with the original's EXIF / TIFF / GPS metadata
    /// (the phone's own thumbnails carry none), so other apps see when, where and with what it was taken.
    /// `original` is the original's ImageIO property dictionary, if known; `date` fills in when it has no capture date.
    static func thumbnailJPEG(_ data: Data, original: [CFString: Any]?, date: Date?, quality: Double = 0.9) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else { return nil }
        let own = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]

        var props: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyGPSDictionary,
                    kCGImagePropertyExifAuxDictionary, kCGImagePropertyIPTCDictionary] {
            if let d = original?[key] { props[key] = d }
        }

        var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        // 尺寸改成缩略图自己的；主体区域等坐标是相对原图的，去掉
        exif[kCGImagePropertyExifPixelXDimension] = own[kCGImagePropertyPixelWidth]
        exif[kCGImagePropertyExifPixelYDimension] = own[kCGImagePropertyPixelHeight]
        exif.removeValue(forKey: kCGImagePropertyExifSubjectArea)
        if exif[kCGImagePropertyExifDateTimeOriginal] == nil, let date {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            exif[kCGImagePropertyExifDateTimeOriginal] = f.string(from: date)
            f.dateFormat = "xxx"
            exif[kCGImagePropertyExifOffsetTimeOriginal] = f.string(from: date)
        }
        props[kCGImagePropertyExifDictionary] = exif

        // 手机给的缩略图已经是正的
        var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        tiff.removeValue(forKey: kCGImagePropertyTIFFTileWidth)    // HEIC 的分块大小，对 JPEG 没意义
        tiff.removeValue(forKey: kCGImagePropertyTIFFTileLength)
        props[kCGImagePropertyTIFFDictionary] = tiff
        props[kCGImagePropertyOrientation] = 1
        props[kCGImageDestinationLossyCompressionQuality] = quality

        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(dst, src, 0, props as CFDictionary)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }
}
