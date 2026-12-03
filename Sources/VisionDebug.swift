// Vision / VisionKit 调试器窗口（菜单栏「显示 → Vision 调试器…」，需要 macOS 26）。
// 对当前打开或选中的照片跑一遍所有 Vision 请求，把原始结果全部展开，并把识别框叠加在照片上；
// 另一页用 VisionKit 的系统交互层（实况文本、视觉查询、拷贝主体）。用来探索能拿到哪些信息。

import SwiftUI
import AppKit
import ImageIO
import Vision
import VisionKit

@available(macOS 26.0, *)
@MainActor
final class VisionDebugModel: ObservableObject {
    @Published var itemName = ""
    @Published var image: NSImage?
    @Published var results: [VisionResult] = []
    @Published var highlights: [VisionMetric] = []
    @Published var boxes: [VisionBox] = []
    @Published var running = false
    @Published var analysis: ImageAnalysis?
    private let engine = VisionEngine()
    private var task: Task<Void, Never>?
    private var currentID: ObjectIdentifier?

    func load(_ item: PhotoItem?, lib: Library) {
        guard let item, item.id != currentID, !item.isVideo else { return }
        currentID = item.id
        task?.cancel()
        itemName = item.name
        results = []
        highlights = []
        boxes = []
        analysis = nil
        image = item.thumbnail
        running = true
        lib.download(item) { [weak self] in
            guard let self, self.currentID == item.id, let url = item.localURL else { self?.running = false; return }
            self.image = Library.decode(url: url, maxPixel: 2048)   // 转正后的图，和 Vision 的坐标一致
            self.task = Task {
                await self.engine.run(url, name: item.name) { self.publish() }
                self.publish()
                self.running = false
            }
        }
    }

    private func publish() {
        results = engine.results
        highlights = engine.highlights
        boxes = engine.boxes
        analysis = engine.analysis
    }
}

// MARK: - Window

@available(macOS 26.0, *)
struct VisionDebugView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var lib: Library
    @StateObject private var model = VisionDebugModel()
    // 0 Vision boxes, 1 VisionKit（LB_VISION_TAB=1 直接打开 VisionKit 页，方便截图检查）
    @State private var mode = ProcessInfo.processInfo.environment["LB_VISION_TAB"] != nil ? 1 : 0
    @State private var shown = Set(VisionBox.Kind.allCases)
    @State private var hideEmpty = false

    var body: some View {
        HSplitView {
            VStack(spacing: 8) {
                Picker("", selection: $mode) {
                    Text("Vision boxes").tag(0)
                    Text("VisionKit (Live Text / Look Up / Subject)").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if mode == 0 { boxToggles }
                ZStack {
                    if mode == 0 { boxedImage } else { VisionKitImage(image: model.image, analysis: model.analysis) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(10)
            .frame(minWidth: 420)

            resultList
                .frame(minWidth: 400, idealWidth: 480)
        }
        .frame(minWidth: 940, minHeight: 560)
        .navigationTitle(model.itemName.isEmpty ? "Vision Debugger" : "Vision Debugger — \(model.itemName)")
        .onAppear { model.load(state.inspected, lib: lib) }
        .onChange(of: state.inspected?.id) { model.load(state.inspected, lib: lib) }
    }

    var boxToggles: some View {
        ScrollView(.horizontal, showsIndicators: false) { boxToggleRow }
    }

    var boxToggleRow: some View {
        HStack(spacing: 6) {
            ForEach(VisionBox.Kind.allCases) { k in
                let n = model.boxes.filter { $0.kind == k }.count
                Toggle(isOn: Binding(get: { shown.contains(k) }, set: { if $0 { shown.insert(k) } else { shown.remove(k) } })) {
                    Text("\(k.rawValue) \(n)").font(.caption)
                }
                .toggleStyle(.button)
                .tint(k.color)
                .disabled(n == 0)
            }
        }
    }

    var boxedImage: some View {
        GeometryReader { geo in
            if let img = model.image {
                let r = fit(img.size, in: CGRect(origin: .zero, size: geo.size))
                ZStack(alignment: .topLeading) {
                    Image(nsImage: img).resizable().scaledToFit()
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                    ForEach(model.boxes.filter { shown.contains($0.kind) }) { b in
                        // Vision：归一化、左下角为原点 → 视图坐标（左上角为原点）
                        let x = r.minX + b.rect.minX * r.width
                        let y = r.minY + (1 - b.rect.maxY) * r.height
                        let w = b.rect.width * r.width, h = b.rect.height * r.height
                        Rectangle().stroke(b.kind.color, lineWidth: 2)
                            .frame(width: w, height: h)
                            .overlay(alignment: .topLeading) {
                                if !b.label.isEmpty {
                                    Text(verbatim: b.label).font(.system(size: 9)).lineLimit(1)
                                        .padding(.horizontal, 2).background(b.kind.color.opacity(0.8)).foregroundStyle(.white)
                                        .offset(y: -12)
                                }
                            }
                            .position(x: x + w / 2, y: y + h / 2)
                    }
                }
            } else {
                ContentUnavailableView("Open or select a photo", systemImage: "eye")
            }
        }
    }

    var resultList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                HStack {
                    if model.running { ProgressView().controlSize(.small); Text("Analyzing…").foregroundStyle(.secondary) }
                    Spacer()
                    Toggle("Hide empty results", isOn: $hideEmpty).toggleStyle(.checkbox).font(.caption)
                }
                if !model.highlights.isEmpty {
                    HighlightsCard(metrics: model.highlights)
                }
                ForEach(model.results.filter { !hideEmpty || $0.card.hit || $0.failed }) { r in
                    ResultCard(result: r)
                }
            }
            .padding(12)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

/// The most meaningful numbers of the whole analysis, at the top.
struct HighlightsCard: View {
    let metrics: [VisionMetric]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Highlights").font(.headline)
            ForEach(metrics) { MetricRow(metric: $0, prominent: true) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.25)))
    }
}

struct MetricRow: View {
    let metric: VisionMetric
    var prominent = false
    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: metric.label)
                .font(prominent ? .callout : .caption)
                .foregroundStyle(.secondary)
                .frame(width: prominent ? 150 : 140, alignment: .leading)
                .lineLimit(1)
            if let f = metric.fraction {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(metric.tint).frame(width: max(3, g.size.width * min(max(f, 0), 1)))
                    }
                }
                .frame(height: prominent ? 8 : 6)
            } else {
                Spacer(minLength: 0)
            }
            Text(verbatim: metric.value)
                .font((prominent ? Font.callout : Font.caption).monospacedDigit().weight(.semibold))
                .foregroundStyle(metric.fraction == nil ? metric.tint : .primary)
                .lineLimit(1)
                .frame(minWidth: 60, alignment: .trailing)
        }
    }
}

struct ResultCard: View {
    let result: VisionResult
    @State private var showRaw = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: result.name.replacingOccurrences(of: "Request", with: ""))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(result.failed ? .red : .primary)
                Spacer()
                Text(String(format: "%.0f ms", result.ms)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
            Text(verbatim: result.card.summary).font(.caption).foregroundStyle(.secondary)
            if !result.card.metrics.isEmpty {
                VStack(spacing: 4) { ForEach(result.card.metrics) { MetricRow(metric: $0) } }
            }
            if !result.card.decoded.isEmpty {
                // 解码出来的内容：可以直接选中拷贝
                Text(verbatim: result.card.decoded.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            }
            DisclosureGroup("Raw", isExpanded: $showRaw) {
                Text(verbatim: result.detail)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption)
        }
        .padding(10)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .opacity(result.card.hit || result.failed ? 1 : 0.55)   // 没结果的变淡
    }
}

/// VisionKit's own overlay on an NSImageView: Live Text selection, data detectors, Visual Look Up, subject lifting.
struct VisionKitImage: NSViewRepresentable {
    let image: NSImage?
    let analysis: ImageAnalysis?

    func makeNSView(context: Context) -> NSImageView {
        let iv = NSImageView()
        iv.imageScaling = .scaleProportionallyUpOrDown
        // 不按图片像素尺寸撑开布局：只占 SwiftUI 分给它的区域
        for o in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            iv.setContentCompressionResistancePriority(.defaultLow, for: o)
            iv.setContentHuggingPriority(.defaultLow, for: o)
        }
        let overlay = ImageAnalysisOverlayView()
        overlay.preferredInteractionTypes = .automatic
        overlay.trackingImageView = iv
        overlay.autoresizingMask = [.width, .height]
        overlay.frame = iv.bounds
        iv.addSubview(overlay)
        context.coordinator.overlay = overlay
        return iv
    }

    func updateNSView(_ iv: NSImageView, context: Context) {
        iv.image = image
        context.coordinator.overlay?.analysis = analysis
        context.coordinator.overlay?.selectableItemsHighlighted = true
    }

    /// Always take exactly the space offered (NSImageView would otherwise ask for the image's pixel size).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: proposal.height ?? 300)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var overlay: ImageAnalysisOverlayView? }
}

/// `LB_VISION_DEBUG=1`: open the debugger window at launch (for screenshot checks).
struct VisionDebugAutoOpen: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear {
            if ProcessInfo.processInfo.environment["LB_VISION_DEBUG"] != nil { openWindow(id: "vision-debug") }
        }
    }
}

/// View menu → Vision Debugger… (needs openWindow from a View). Greyed out before macOS 26.
struct OpenVisionDebuggerButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Vision Debugger…", systemImage: "eye") { openWindow(id: "vision-debug") }
            .keyboardShortcut("v", modifiers: [.command, .option])
            .disabled(!Self.supported)
    }
    static var supported: Bool { if #available(macOS 26, *) { return true } else { return false } }
}

/// Window content: the debugger on macOS 26+, a short notice before that.
struct VisionDebuggerWindow: View {
    var body: some View {
        if #available(macOS 26, *) {
            VisionDebugView()
        } else {
            ContentUnavailableView("The Vision debugger needs macOS 26 or later.", systemImage: "eye.slash")
                .frame(minWidth: 500, minHeight: 300)
        }
    }
}
