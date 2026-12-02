// 信息检查器（单张照片的拍摄信息、位置、地图），版式参照 macOS「照片」的信息窗口。

import SwiftUI
import MapKit

// MARK: - Info inspector

struct InfoPanel: View {
    @EnvironmentObject var lib: Library
    @ObservedObject var item: PhotoItem
    let live: PhotoItem?
    let original: PhotoItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header

                if let m = item.meta {
                    cameraCard(m)
                    locationSection(m)
                    details(m)
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Reading…").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .textSelection(.enabled)
        .onAppear { lib.loadMeta(item) }
        .onChange(of: item.id) { lib.loadMeta(item) }
    }

    // MARK: Header: name, date + time

    var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: item.name)
                .font(.headline)
                .lineLimit(2)
            Text(verbatim: takenText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    var takenText: String {
        guard let d = item.meta?.taken ?? item.file.creationDate else { return L("Unknown") }
        var date = Date.FormatStyle(date: .complete, time: .omitted).locale(appLocale)
        var time = Date.FormatStyle(date: .omitted, time: .shortened).locale(appLocale)
        // Show the clock time where the photo was taken, as Photos does.
        if let tz = timeZone(item.meta?.takenOffset) { date.timeZone = tz; time.timeZone = tz }
        return d.formatted(date) + "  " + d.formatted(time)
    }

    // MARK: Camera card

    func cameraCard(_ m: MediaMeta) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let cam = cameraName(m) {
                        Text(verbatim: cam).font(.callout.weight(.semibold)).lineLimit(2)
                    } else {
                        Text(item.isVideo ? "Video" : "No Camera Information")
                            .font(.callout.weight(.semibold))
                    }
                    Spacer(minLength: 4)
                    if m.isHDR { Badge(text: item.isVideo ? (m.hdrFormat ?? "HDR") : "HDR") }
                    if !item.ext.isEmpty { Badge(text: item.ext) }
                }
                if item.isVideo {
                    if let v = videoLine(m) { secondaryLine(v) }
                    secondaryLine(item.sizeText)
                } else {
                    if let lens = lensLine(m) { secondaryLine(lens) }
                    secondaryLine(photoSizeLine(m))
                }
            }
            .padding(10)

            if !item.isVideo, let cells = exposureCells(m) {
                Divider()
                HStack(spacing: 0) {
                    ForEach(Array(cells.enumerated()), id: \.offset) { i, c in
                        if i > 0 { Divider().frame(height: 14) }
                        Text(verbatim: c)
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity)
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, 7)
                .padding(.horizontal, 4)
            }
        }
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    func secondaryLine(_ s: String) -> some View {
        Text(verbatim: s).font(.caption).foregroundStyle(.secondary).lineLimit(2)
    }

    /// "Apple iPhone 16 Pro Max"
    func cameraName(_ m: MediaMeta) -> String? {
        guard let model = m.model, !model.isEmpty else { return nil }
        guard let make = m.make, !make.isEmpty, !model.lowercased().hasPrefix(make.lowercased()) else { return model }
        return "\(make) \(model)"
    }

    /// "Main Camera — 24 mm ƒ1.78"
    func lensLine(_ m: MediaMeta) -> String? {
        let kind: String?
        if let lens = m.lens, lens.lowercased().contains("front") { kind = L("Front Camera") }
        else if let f = m.focal35 {
            kind = f <= 16 ? L("Ultra Wide Camera") : f <= 35 ? L("Main Camera") : L("Telephoto Camera")
        } else { kind = nil }

        var optics: [String] = []
        if let f = m.focal35 { optics.append("\(f) mm") }
        else if let f = m.focal { optics.append("\(number(f)) mm") }
        if let a = m.aperture { optics.append("ƒ" + number(a, digits: 2)) }
        let o = optics.isEmpty ? nil : optics.joined(separator: " ")

        switch (kind, o) {
        case let (k?, o?): return "\(k) — \(o)"
        case let (k?, nil): return k
        case let (nil, o?): return m.lens.map { "\($0) — \(o)" } ?? o
        default: return m.lens
        }
    }

    /// "24 MP   5712 × 4284   4.1 MB"
    func photoSizeLine(_ m: MediaMeta) -> String {
        var parts: [String] = []
        let w = m.width ?? (item.file.width > 0 ? item.file.width : nil)
        let h = m.height ?? (item.file.height > 0 ? item.file.height : nil)
        if let w, let h {
            let mp = Double(w * h) / 1e6
            parts.append((mp >= 10 ? String(Int(mp.rounded())) : number(mp, digits: 1)) + " MP")
            parts.append("\(w) × \(h)")
        }
        parts.append(item.sizeText)
        return parts.joined(separator: "   ")
    }

    /// "1920 × 1080 · 0:15 · HEVC"
    func videoLine(_ m: MediaMeta) -> String? {
        var parts: [String] = []
        let w = m.width ?? (item.file.width > 0 ? item.file.width : nil)
        let h = m.height ?? (item.file.height > 0 ? item.file.height : nil)
        if let w, let h { parts.append("\(w) × \(h)") }
        if let d = m.duration { parts.append(durationString(d)) }
        if let c = m.codec { parts.append(c) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// ["ISO 64", "24 mm", "0 ev", "ƒ1.8", "1/254 s"]
    func exposureCells(_ m: MediaMeta) -> [String]? {
        var c: [String] = []
        if let iso = m.iso { c.append("ISO \(iso)") }
        if let f = m.focal35 { c.append("\(f) mm") } else if let f = m.focal { c.append("\(number(f)) mm") }
        if let b = m.exposureBias {
            let r = (b * 10).rounded() / 10
            c.append((r > 0 ? "+" : "") + (r == 0 ? "0" : number(r, digits: 1)) + " ev")
        }
        if let a = m.aperture { c.append("ƒ" + number(a, digits: 1)) }
        if let e = m.exposure, e > 0 { c.append(e >= 1 ? "\(number(e, digits: 1)) s" : "1/\(Int((1 / e).rounded())) s") }
        return c.isEmpty ? nil : c
    }

    // MARK: Location

    @ViewBuilder
    func locationSection(_ m: MediaMeta) -> some View {
        if let lat = m.latitude, let lon = m.longitude {
            let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            VStack(alignment: .leading, spacing: 8) {
                if let p = item.place, !p.isEmpty {
                    Text(verbatim: p).font(.callout.weight(.medium))
                } else if item.place == nil {
                    Text("Looking up place…").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(verbatim: String(format: "%.5f, %.5f", lat, lon)).font(.callout)
                }
                Map(initialPosition: .region(MKCoordinateRegion(center: c, latitudinalMeters: 1500, longitudinalMeters: 1500))) {
                    Marker(item.name, coordinate: c)
                }
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
                .id(item.id)
                Button("Open in Maps") {
                    let p = MKMapItem(placemark: MKPlacemark(coordinate: c))
                    p.name = item.place?.isEmpty == false ? item.place : item.name
                    p.openInMaps()
                }
                .controlSize(.small)
            }
        } else {
            Text("No location information").font(.callout).foregroundStyle(.secondary)
        }
    }

    // MARK: Details

    func details(_ m: MediaMeta) -> some View {
        var rows: [(LocalizedStringKey, String)] = []
        if let tz = m.takenOffset { rows.append(("Time Zone", "UTC\(tz)")) }
        if let live { rows.append(("Live Photo", "\(live.name) · \(live.sizeText)")) }
        if let original { rows.append(("Edited", L("Original: \(original.name)"))) }
        if let f = item.folder { rows.append(("Folder", f)) }
        if let s = m.software, !s.isEmpty { rows.append(("Software", s)) }
        if let lat = m.latitude, let lon = m.longitude {
            rows.append(("Coordinates", String(format: "%.5f, %.5f", lat, lon)))
        }
        if let alt = m.altitude { rows.append(("Altitude", L("\(Int(alt.rounded())) m"))) }

        return Group {
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                            GridRow {
                                Text(r.0)
                                    .foregroundStyle(.secondary)
                                    .gridColumnAlignment(.trailing)
                                Text(verbatim: r.1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .font(.caption)
                }
            }
        }
    }

    // MARK: Helpers

    func timeZone(_ offset: String?) -> TimeZone? {
        // "+08:00" / "-05:30"
        guard let o = offset, o.count >= 6, let sign = o.first, sign == "+" || sign == "-" else { return nil }
        let p = o.dropFirst().split(separator: ":")
        guard p.count == 2, let h = Int(p[0]), let mm = Int(p[1]) else { return nil }
        return TimeZone(secondsFromGMT: (sign == "-" ? -1 : 1) * (h * 3600 + mm * 60))
    }

    /// 1.78 → "1.78", 1.8 → "1.8", 24.0 → "24"
    func number(_ v: Double, digits: Int = 1) -> String {
        var s = String(format: "%.\(digits)f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }

    func durationString(_ d: Double) -> String {
        let s = Int(d.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Small outlined tag ("HDR", "HEIC") like the ones in Photos' Info window.
private struct Badge: View {
    let text: String
    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            .fixedSize()
    }
}
