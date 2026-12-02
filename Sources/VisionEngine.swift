// 共享的 Vision / VisionKit 分析：Vision 调试器窗口和 `lightbox vision` 命令都用它。
// 对一张照片跑所有 Vision 请求，整理成「要点」、每项的关键数值、解码出的内容、识别框和原始数据。

import SwiftUI
import AppKit
import ImageIO
import Vision
import VisionKit

// MARK: - Model

struct VisionBox: Identifiable {
    enum Kind: String, CaseIterable, Identifiable {
        case text = "Text", face = "Faces", human = "Humans", animal = "Animals", barcode = "Barcodes",
             attention = "Attention", objectness = "Objectness", rectangle = "Rectangles", document = "Document"
        var id: String { rawValue }
        var color: Color {
            switch self {
            case .text: return .blue
            case .face: return .yellow
            case .human: return .green
            case .animal: return .orange
            case .barcode: return .purple
            case .attention: return .red
            case .objectness: return .pink
            case .rectangle: return .cyan
            case .document: return .teal
            }
        }
    }
    let id = UUID()
    let kind: Kind
    /// Normalized, lower-left origin (Vision's convention).
    let rect: CGRect
    let label: String
}

/// One highlighted number: a label, its value, and optionally a 0…1 bar.
struct VisionMetric: Identifiable {
    let id = UUID()
    let label: String
    let value: String
    var fraction: Double? = nil
    var tint: Color = .accentColor
}

/// What a request produced, shaped for reading: headline, highlighted numbers, decoded content, raw dump.
struct VisionCard {
    var summary = ""
    var metrics: [VisionMetric] = []
    var decoded: [String] = []
    var hit = true          // false: nothing found (shown dimmed)
}

struct VisionResult: Identifiable {
    let id = UUID()
    let key: String          // short name used by `lightbox vision --only`
    let name: String
    let ms: Double
    let card: VisionCard
    let detail: String
    let failed: Bool
    var boxes: [VisionBox] = []
}

@available(macOS 26.0, *)
@MainActor
final class VisionEngine {
    private(set) var results: [VisionResult] = []
    private(set) var highlights: [VisionMetric] = []
    private(set) var analysis: ImageAnalysis?
    /// Name and feature print of the previously analyzed photo, for the similarity distance.
    private var lastPrint: (name: String, print: FeaturePrintObservation)?
    private var currentName = ""

    /// Short request names (for `--only`), in the order they run.
    nonisolated static let keys: [String: String] = [
        "CalculateImageAestheticsScoresRequest": "aesthetics",
        "DetectLensSmudgeRequest": "smudge",
        "ClassifyImageRequest": "classify",
        "RecognizeTextRequest": "text",
        "RecognizeDocumentsRequest": "document",
        "DetectTextRectanglesRequest": "textrects",
        "DetectDocumentSegmentationRequest": "docedges",
        "DetectFaceRectanglesRequest": "faces",
        "DetectFaceLandmarksRequest": "landmarks",
        "DetectFaceCaptureQualityRequest": "facequality",
        "DetectHumanRectanglesRequest": "people",
        "DetectHumanBodyPoseRequest": "bodypose",
        "DetectHumanHandPoseRequest": "handpose",
        "RecognizeAnimalsRequest": "animals",
        "DetectAnimalBodyPoseRequest": "animalpose",
        "DetectBarcodesRequest": "barcodes",
        "GenerateAttentionBasedSaliencyImageRequest": "attention",
        "GenerateObjectnessBasedSaliencyImageRequest": "objectness",
        "DetectHorizonRequest": "horizon",
        "DetectRectanglesRequest": "rectangles",
        "DetectContoursRequest": "contours",
        "GenerateForegroundInstanceMaskRequest": "foreground",
        "GeneratePersonInstanceMaskRequest": "personmask",
        "GenerateImageFeaturePrintRequest": "featureprint",
    ]
    nonisolated static var allKeys: [String] { keys.values.sorted() + ["visionkit"] }

    var boxes: [VisionBox] { results.flatMap(\.boxes) }

    // MARK: Formatting helpers

    static func pct(_ f: Float) -> String { String(format: "%.0f%%", f * 100) }
    static func degrees(_ m: Measurement<UnitAngle>) -> String { String(format: "%.1f°", m.converted(to: .degrees).value) }
    /// Green / yellow / red for a 0…1 "goodness" value.
    static func tone(_ f: Double) -> Color { f >= 0.66 ? .green : (f >= 0.4 ? .yellow : .red) }
    static func bars(_ labels: [ClassificationObservation], min: Float = 0.1, max n: Int = 8, tint: Color = .blue) -> [VisionMetric] {
        labels.filter { $0.confidence >= min }.prefix(n).map {
            VisionMetric(label: $0.identifier, value: pct($0.confidence), fraction: Double($0.confidence), tint: tint)
        }
    }

    /// Runs every request (or only those in `only`) on the file. `onUpdate` fires after each one.
    func run(_ url: URL, name: String, only: Set<String>? = nil, onUpdate: () -> Void = {}) async {
        results = []
        highlights = []
        analysis = nil
        currentName = name
        let orientation = Self.orientation(of: url)
        var hl: [VisionMetric] = []

        func step<R>(_ name: String, _ run: () async throws -> R,
                     card: (R) -> VisionCard, boxes makeBoxes: (R) -> [VisionBox] = { _ in [] }) async {
            guard !Task.isCancelled else { return }
            let key = Self.keys[name] ?? name
            if let only, !only.contains(key) { return }
            let t = Date()
            do {
                let r = try await run()
                let ms = -t.timeIntervalSinceNow * 1000
                results.append(VisionResult(key: key, name: name, ms: ms, card: card(r), detail: Self.dumped(r), failed: false, boxes: makeBoxes(r)))
                highlights = hl          // 每完成一项就更新「要点」
                onUpdate()
            } catch {
                results.append(VisionResult(key: key, name: name, ms: -t.timeIntervalSinceNow * 1000,
                                            card: VisionCard(summary: error.localizedDescription, hit: false),
                                            detail: String(describing: error), failed: true))
                onUpdate()
            }
        }
        func box<O: BoundingBoxProviding>(_ kind: VisionBox.Kind, _ o: O, _ label: String = "") -> VisionBox {
            VisionBox(kind: kind, rect: o.boundingBox.cgRect, label: label)
        }
        func count(_ n: Int, _ what: String) -> VisionCard { VisionCard(summary: "\(n) \(what)", hit: n > 0) }

        // 美学 / 质量
        await step("CalculateImageAestheticsScoresRequest", { try await CalculateImageAestheticsScoresRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       let f = (Double(r.overallScore) + 1) / 2          // −1…1 → 0…1
                       let m = VisionMetric(label: "Aesthetics", value: String(format: "%+.2f", r.overallScore), fraction: f, tint: Self.tone(f))
                       hl.append(m)
                       if r.isUtility { hl.append(VisionMetric(label: "Utility image", value: "yes", tint: .orange)) }
                       return VisionCard(summary: r.isUtility ? "utility image (screenshot / receipt / document…)" : "regular photo",
                                         metrics: [m, VisionMetric(label: "isUtility", value: r.isUtility ? "yes" : "no", tint: .orange)])
                   })
        await step("DetectLensSmudgeRequest", { try await DetectLensSmudgeRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       let m = VisionMetric(label: "Smudge", value: Self.pct(r.confidence), fraction: Double(r.confidence),
                                            tint: Self.tone(1 - Double(r.confidence)))
                       if r.confidence > 0.5 { hl.append(m) }
                       return VisionCard(summary: r.confidence > 0.5 ? "lens looks smudged" : "lens looks clean", metrics: [m], hit: r.confidence > 0.5)
                   })
        // 分类
        await step("ClassifyImageRequest", { try await ClassifyImageRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       let top = Self.bars(r.sorted { $0.confidence > $1.confidence })
                       if let first = top.first { hl.append(VisionMetric(label: "Top label", value: "\(first.label) \(first.value)", fraction: first.fraction, tint: .blue)) }
                       return VisionCard(summary: "\(r.count) labels, \(top.count) above 10%", metrics: top, hit: !top.isEmpty)
                   })
        // 文字
        await step("RecognizeTextRequest", {
            var q = RecognizeTextRequest()
            q.recognitionLanguages = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
            return try await q.perform(on: url, orientation: orientation)
        }, card: { (r: [RecognizedTextObservation]) -> VisionCard in
            let lines: [RecognizedText] = r.compactMap { $0.topCandidates(1).first }
            let avg = lines.isEmpty ? 0 : lines.map { Double($0.confidence) }.reduce(0, +) / Double(lines.count)
            if !lines.isEmpty { hl.append(VisionMetric(label: "Text", value: "\(lines.count) lines", fraction: avg, tint: .blue)) }
            return VisionCard(summary: "\(lines.count) lines",
                              metrics: lines.isEmpty ? [] : [VisionMetric(label: "avg confidence", value: String(format: "%.0f%%", avg * 100), fraction: avg, tint: Self.tone(avg))],
                              decoded: lines.map { String(format: "%3.0f%%  ", $0.confidence * 100) + $0.string },
                              hit: !lines.isEmpty)
        }, boxes: { r in r.map { box(.text, $0, $0.topCandidates(1).first?.string ?? "") } })
        await step("RecognizeDocumentsRequest", { try await RecognizeDocumentsRequest().perform(on: url, orientation: orientation) },
                   card: { (r: [DocumentObservation]) -> VisionCard in
                       guard let d = r.first?.document else { return VisionCard(summary: "no document", hit: false) }
                       var decoded: [String] = []
                       if let title = d.title?.transcript, !title.isEmpty { decoded.append("# " + title) }
                       let body = d.text.transcript
                       if !body.isEmpty { decoded.append(body) }
                       let data = d.text.detectedData.map { String(describing: $0.match) }
                       if !data.isEmpty { decoded.append("— detected data —"); decoded += data }
                       let metrics = [
                           VisionMetric(label: "paragraphs", value: "\(d.paragraphs.count)"),
                           VisionMetric(label: "tables", value: "\(d.tables.count)"),
                           VisionMetric(label: "lists", value: "\(d.lists.count)"),
                           VisionMetric(label: "barcodes", value: "\(d.barcodes.count)"),
                           VisionMetric(label: "detected data", value: "\(d.text.detectedData.count)"),
                       ]
                       return VisionCard(summary: "\(d.paragraphs.count) paragraphs, \(d.tables.count) tables",
                                         metrics: metrics, decoded: decoded, hit: !body.isEmpty)
                   })
        await step("DetectTextRectanglesRequest", { try await DetectTextRectanglesRequest().perform(on: url, orientation: orientation) },
                   card: { r in count(r.count, "text regions") })
        await step("DetectDocumentSegmentationRequest", { try await DetectDocumentSegmentationRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       guard let r else { return VisionCard(summary: "no document edges", hit: false) }
                       return VisionCard(summary: "document edges found",
                                         metrics: [VisionMetric(label: "confidence", value: Self.pct(r.confidence), fraction: Double(r.confidence), tint: Self.tone(Double(r.confidence)))])
                   }, boxes: { r in r.map { [box(.document, $0, "document")] } ?? [] })
        // 人脸
        await step("DetectFaceRectanglesRequest", { try await DetectFaceRectanglesRequest().perform(on: url, orientation: orientation) },
                   card: { r in count(r.count, "faces") })
        await step("DetectFaceLandmarksRequest", { try await DetectFaceLandmarksRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       var c = count(r.count, "faces with landmarks")
                       c.metrics = r.enumerated().map { i, f in
                           VisionMetric(label: "face \(i + 1) roll / yaw / pitch",
                                        value: "\(Self.degrees(f.roll)) / \(Self.degrees(f.yaw)) / \(Self.degrees(f.pitch))")
                       }
                       return c
                   })
        await step("DetectFaceCaptureQualityRequest", { try await DetectFaceCaptureQualityRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       var c = count(r.count, "faces")
                       c.metrics = r.enumerated().compactMap { i, f in
                           f.captureQuality.map { q in
                               VisionMetric(label: "face \(i + 1) quality", value: String(format: "%.2f", q.score),
                                            fraction: Double(q.score), tint: Self.tone(Double(q.score)))
                           }
                       }
                       if let best = c.metrics.max(by: { ($0.fraction ?? 0) < ($1.fraction ?? 0) }) {
                           hl.append(VisionMetric(label: "Faces", value: "\(r.count) · best \(best.value)", fraction: best.fraction, tint: best.tint))
                       }
                       return c
                   }, boxes: { r in r.map { box(.face, $0, $0.captureQuality.map { String(format: "%.2f", $0.score) } ?? "face") } })
        // 人体 / 动物
        await step("DetectHumanRectanglesRequest", { try await DetectHumanRectanglesRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       if !r.isEmpty { hl.append(VisionMetric(label: "People", value: "\(r.count)", tint: .green)) }
                       return count(r.count, "people")
                   }, boxes: { r in r.map { box(.human, $0, "person") } })
        await step("DetectHumanBodyPoseRequest", { try await DetectHumanBodyPoseRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       var c = count(r.count, "body poses")
                       c.metrics = r.enumerated().map { i, p in VisionMetric(label: "pose \(i + 1)", value: Self.pct(p.confidence), fraction: Double(p.confidence), tint: .green) }
                       return c
                   })
        await step("DetectHumanHandPoseRequest", { try await DetectHumanHandPoseRequest().perform(on: url, orientation: orientation) },
                   card: { r in count(r.count, "hands") })
        await step("RecognizeAnimalsRequest", { try await RecognizeAnimalsRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       var c = count(r.count, "animals")
                       c.metrics = r.flatMap { Self.bars($0.labels, min: 0, max: 3, tint: .orange) }
                       if let a = c.metrics.first { hl.append(VisionMetric(label: "Animal", value: "\(a.label) \(a.value)", fraction: a.fraction, tint: .orange)) }
                       return c
                   }, boxes: { r in r.map { box(.animal, $0, $0.labels.first?.identifier ?? "animal") } })
        await step("DetectAnimalBodyPoseRequest", { try await DetectAnimalBodyPoseRequest().perform(on: url, orientation: orientation) },
                   card: { r in count(r.count, "animal poses") })
        // 条码
        await step("DetectBarcodesRequest", { try await DetectBarcodesRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       var c = count(r.count, "codes")
                       c.decoded = r.map { "[\($0.symbology)] \($0.payloadString ?? "(binary)")" }
                       if !r.isEmpty { hl.append(VisionMetric(label: "Codes", value: r.compactMap(\.payloadString).first ?? "\(r.count)", tint: .purple)) }
                       return c
                   }, boxes: { r in r.map { box(.barcode, $0, $0.payloadString ?? "code") } })
        // 显著区域
        await step("GenerateAttentionBasedSaliencyImageRequest", { try await GenerateAttentionBasedSaliencyImageRequest().perform(on: url, orientation: orientation) },
                   card: { r in count(r.salientObjects.count, "salient regions") },
                   boxes: { r in r.salientObjects.map { box(.attention, $0, "attention") } })
        await step("GenerateObjectnessBasedSaliencyImageRequest", { try await GenerateObjectnessBasedSaliencyImageRequest().perform(on: url, orientation: orientation) },
                   card: { r in count(r.salientObjects.count, "objects") },
                   boxes: { r in r.salientObjects.map { box(.objectness, $0, "object") } })
        // 几何
        await step("DetectHorizonRequest", { try await DetectHorizonRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       guard let r else { return VisionCard(summary: "no horizon", hit: false) }
                       let m = VisionMetric(label: "Horizon tilt", value: Self.degrees(r.angle))
                       hl.append(m)
                       return VisionCard(summary: "horizon tilted \(Self.degrees(r.angle))", metrics: [m])
                   })
        await step("DetectRectanglesRequest", {
            var q = DetectRectanglesRequest()
            q.maximumObservations = 8
            return try await q.perform(on: url, orientation: orientation)
        }, card: { r in count(r.count, "rectangles") }, boxes: { r in r.map { box(.rectangle, $0, "rect") } })
        await step("DetectContoursRequest", { try await DetectContoursRequest().perform(on: url, orientation: orientation) },
                   card: { r in count(r.contourCount, "contours") })
        // 抠图
        await step("GenerateForegroundInstanceMaskRequest", { try await GenerateForegroundInstanceMaskRequest().perform(on: url, orientation: orientation) },
                   card: { r in count(r?.allInstances.count ?? 0, "foreground subjects") })
        await step("GeneratePersonInstanceMaskRequest", { try await GeneratePersonInstanceMaskRequest().perform(on: url, orientation: orientation) },
                   card: { r in count(r?.allInstances.count ?? 0, "people masks") })
        // 相似度
        await step("GenerateImageFeaturePrintRequest", { try await GenerateImageFeaturePrintRequest().perform(on: url, orientation: orientation) },
                   card: { r in
                       var c = VisionCard(summary: "\(r.elementCount) × \(r.elementType)")
                       if let last = lastPrint, let d = try? r.distance(to: last.print) {
                           // 距离越小越像；大约 0.5 以下通常是同一场景
                           let similarity = max(0, 1 - d)
                           let m = VisionMetric(label: "distance to \(last.name)", value: String(format: "%.3f", d),
                                                fraction: similarity, tint: Self.tone(similarity))
                           c.metrics = [m]
                           hl.append(VisionMetric(label: "Similarity to previous", value: String(format: "%.3f", d), fraction: similarity, tint: Self.tone(similarity)))
                       }
                       lastPrint = (currentName, r)
                       return c
                   })

        // VisionKit
        guard !Task.isCancelled, only == nil || only!.contains("visionkit") else { highlights = hl; return }
        let t = Date()
        do {
            let a = try await ImageAnalyzer().analyze(imageAt: url, orientation: orientation,
                                                      configuration: .init([.text, .machineReadableCode, .visualLookUp]))
            analysis = a
            let flags: [(String, Bool)] = [("text", a.hasResults(for: .text)), ("codes", a.hasResults(for: .machineReadableCode)),
                                           ("Visual Look Up", a.hasResults(for: .visualLookUp))]
            let card = VisionCard(summary: flags.filter(\.1).map(\.0).joined(separator: ", ").isEmpty ? "nothing found" : "found: " + flags.filter(\.1).map(\.0).joined(separator: ", "),
                                  metrics: flags.map { VisionMetric(label: $0.0, value: $0.1 ? "yes" : "no", tint: $0.1 ? .green : .secondary) },
                                  decoded: a.transcript.isEmpty ? [] : a.transcript.components(separatedBy: "\n"),
                                  hit: flags.contains { $0.1 })
            if a.hasResults(for: .visualLookUp) { hl.append(VisionMetric(label: "Visual Look Up", value: "available", tint: .green)) }
            results.append(VisionResult(key: "visionkit", name: "VisionKit ImageAnalyzer", ms: -t.timeIntervalSinceNow * 1000,
                                        card: card, detail: "transcript:\n" + a.transcript, failed: false))
        } catch {
            results.append(VisionResult(key: "visionkit", name: "VisionKit ImageAnalyzer", ms: -t.timeIntervalSinceNow * 1000,
                                        card: VisionCard(summary: error.localizedDescription, hit: false),
                                        detail: String(describing: error), failed: true))
        }
        highlights = hl
        onUpdate()
    }

    static func orientation(of url: URL) -> CGImagePropertyOrientation {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let raw = p[kCGImagePropertyOrientation] as? UInt32,
              let o = CGImagePropertyOrientation(rawValue: raw) else { return .up }
        return o
    }

    /// Every field of a result, via reflection, so nothing is hidden.
    static func dumped(_ value: Any) -> String {
        var s = ""
        dump(value, to: &s, maxDepth: 6, maxItems: 400)
        return s.count > 12_000 ? String(s.prefix(12_000)) + "\n… (truncated)" : s
    }
}
