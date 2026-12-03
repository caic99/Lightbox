// 界面状态和动作：边栏来源、选择、打开的照片、缩放、导出/共享/拷贝。
// 菜单栏命令、工具栏、右键菜单和键盘都调用这里，行为保持一致。

import SwiftUI
import AppKit
import Combine

/// Sidebar entries.
enum Source: Hashable {
    case all, videos, live, screenshots, raw, slomo, timelapse, bursts, panoramas, edited
    case folder(String)

    static let mediaTypes: [Source] = [.videos, .live, .screenshots, .raw, .slomo, .timelapse, .bursts, .panoramas, .edited]

    var title: String {
        switch self {
        case .all: return L("All Photos")
        case .videos: return L("Videos")
        case .live: return L("Live Photos")
        case .screenshots: return L("Screenshots")
        case .raw: return L("RAW")
        case .slomo: return L("Slo-mo")
        case .timelapse: return L("Time-lapse")
        case .bursts: return L("Bursts")
        case .panoramas: return L("Panoramas")
        case .edited: return L("Edited")
        case .folder(let f): return f
        }
    }

    var icon: String {
        switch self {
        case .all: return "photo.on.rectangle"
        case .videos: return "video"
        case .live: return "livephoto"
        case .screenshots: return "camera.viewfinder"
        case .raw: return "r.square.on.square"
        case .slomo: return "slowmo"
        case .timelapse: return "timelapse"
        case .bursts: return "square.stack.3d.down.right"
        case .panoramas: return "pano"
        case .edited: return "slider.horizontal.3"
        case .folder: return "folder"
        }
    }
}

/// How the grid is split into sections (toolbar: Years / Months / Days / All Photos).
enum Grouping: String, CaseIterable {
    case year, month, day, none

    var unit: Calendar.Component? {
        switch self {
        case .none: return nil
        case .day: return .day
        case .month: return .month
        case .year: return .year
        }
    }

    var title: String {
        switch self {
        case .year: return L("Years")
        case .month: return L("Months")
        case .day: return L("Days")
        case .none: return L("All Photos")
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .year: return "1"
        case .month: return "2"
        case .day: return "3"
        case .none: return "4"
        }
    }
}

struct ExportProgress {
    var index = 0
    var total = 0
    var current = ""
}

final class AppState: ObservableObject {
    let lib: Library
    private var cancellables = Set<AnyCancellable>()
    private let defaults = UserDefaults.standard

    // MARK: Preferences (persisted)

    @Published var grouping: Grouping { didSet { defaults.set(grouping.rawValue, forKey: "grouping"); rebuildSections() } }
    /// Square ↔ original-ratio grid switch: thumbnails grow / shrink in place with a soft spring.
    static let aspectAnimation = Animation.spring(response: 0.45, dampingFraction: 0.86)
    @Published var aspectGrid: Bool { didSet { defaults.set(aspectGrid, forKey: "aspectGrid") } }
    @Published var hideEditedOriginals: Bool { didSet { defaults.set(hideEditedOriginals, forKey: "hideEditedOriginals"); refresh() } }
    @Published var showInfo: Bool { didSet { defaults.set(showInfo, forKey: "showInfo") } }
    @Published var thumbSize: Double { didSet { defaults.set(thumbSize, forKey: "thumbSize") } }
    var hdrEnabled: Bool {
        get { lib.hdrEnabled }
        set { objectWillChange.send(); lib.hdrEnabled = newValue }
    }

    // MARK: Browsing state

    @Published var source: Source = .all { didSet { if source != oldValue { selection.removeAll(); refresh() } } }
    @Published private(set) var visible: [PhotoItem] = []
    @Published private(set) var counts: [Source: Int] = [:]
    @Published private(set) var folders: [(name: String, count: Int)] = []
    @Published var selection = Set<ObjectIdentifier>() {
        didSet {
            // 记下选中项的稳定标识（文件夹/文件名 + 拍摄时间）。设备断开时照片列表会清空、
            // 重新连接后照片对象会重建，靠这个把之前的选择恢复回来。
            if !lib.items.isEmpty { selectionKeys = Set(lib.items.filter { selection.contains($0.id) }.map(Self.key)) }
            // 信息面板记住最后选中的那张：多选时显示最新加进来的
            let added = selection.subtracting(oldValue)
            if added.count == 1 { lastInspectedID = added.first }
        }
    }
    /// Multi-select mode: clicks toggle selection, thumbnails show a circle in the corner.
    /// Leaving the mode (Done) keeps the selection, so it can still be exported / shared.
    @Published var selectMode = false
    private var selectionKeys = Set<String>()
    private static func key(_ i: PhotoItem) -> String { "\(i.path)|\(Int(i.date.timeIntervalSince1970))" }
    private var anchorID: ObjectIdentifier?
    @Published var openedID: ObjectIdentifier? {
        didSet {
            if openedID != oldValue { zoom = 1 }
            if let openedID { lastInspectedID = openedID }
        }
    }
    /// The photo the info panel showed last; it keeps showing it after returning to the grid,
    /// when nothing is selected, or with several photos selected.
    @Published private var lastInspectedID: ObjectIdentifier?
    /// Zoom lives in its own small object: changing it (slider, pinch) only redraws the viewer,
    /// the zoom slider and the menu — not the whole window and the 10,000-photo grid underneath.
    let zoomModel = ZoomModel()
    var zoom: CGFloat {
        get { zoomModel.zoom }
        set { zoomModel.zoom = newValue }
    }
    /// Grid sections and counts, recomputed only when the list or grouping changes.
    @Published private(set) var sections: [DaySection] = []
    @Published private(set) var videoCount = 0
    /// Set when the viewer closes, so the grid scrolls to the photo that was open.
    @Published var scrollTarget: ObjectIdentifier?
    @Published var exporting: ExportProgress?
    @Published var busy = false

    private var keyMonitor: Any?
    /// Debug only: `LB_OPEN_FIRST=1` opens the first photo after loading, so the viewer can be checked by screenshot.
    static var debugOpenFirst = ProcessInfo.processInfo.environment["LB_OPEN_FIRST"] != nil
    /// Debug only: `LB_SELECT_MODE=1` starts in multi-select mode with two items selected (screenshot checks).
    static var debugSelectMode = ProcessInfo.processInfo.environment["LB_SELECT_MODE"] != nil
    private weak var window: NSWindow?
    private var inspectorSeparator: InspectorToolbarSeparator?

    /// Called once the main window exists.
    func attach(window: NSWindow) {
        guard self.window == nil else { return }
        self.window = window
        // 让右侧按钮停在照片区域的右边缘，而不是信息面板上方（见 InspectorToolbar.swift）
        DispatchQueue.main.async { self.inspectorSeparator = InspectorToolbarSeparator(window: window) }
    }

    // MARK: Info inspector: widen the window instead of squeezing the photos

    static let inspectorWidth: CGFloat = 300
    /// The inspector follows only the Info setting, not what is open or selected: it stays put when a
    /// photo is closed (showing the last photo it showed), so the window keeps its layout.
    var infoVisible: Bool { showInfo }
    /// How much the window was widened / moved left for the inspector, to undo it when it closes.
    private var grewBy: CGFloat = 0
    private var shiftedBy: CGFloat = 0
    /// While the inspector opens / closes: the photo area's width, held fixed (see setShowInfo).
    @Published private(set) var frozenDetailWidth: CGFloat?

    /// Show / hide info. If the window can grow by the inspector's width on this screen, it does,
    /// so the photo area keeps its size; otherwise the inspector takes space from the photos.
    func setShowInfo(_ on: Bool) {
        guard on != showInfo else { return }
        if let resize = windowResize(forInfo: on), let item = inspectorSeparator?.inspectorItem {
            // 照片区域在开关前后一样宽，但 SwiftUI 会在中间看到一帧别的宽度（面板和窗口大小总有一个先生效），
            // 照片就会缩放一下再变回来（闪一下）。所以：
            // 1. 打开时先加宽窗口再展开面板，关闭时先收起面板再收窄窗口：中间那一帧总是更宽，不会更窄；
            // 2. 开关期间照片区域固定在原来的宽度、靠左（frozenDetailWidth），中间那一帧照片不动，
            //    右边多出来的一条就是马上要出现 / 刚收起的面板的位置。
            // 面板直接在 AppKit 分栏里收起 / 展开，SwiftUI 之后再设同样的值，什么也不会变。
            var tr = Transaction()
            tr.disablesAnimations = true
            withTransaction(tr) {
                if detailBounds.width > 0 { frozenDetailWidth = detailBounds.width }
                showInfo = on
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if on { resize(); item.isCollapsed = false } else { item.isCollapsed = true; resize() }
            CATransaction.commit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
                withTransaction(tr) { frozenDetailWidth = nil }
            }
        } else {
            withAnimation { showInfo = on }
        }
    }

    /// How to resize the window to make room for (or give back) the inspector, or nil if it shouldn't be.
    /// The returned closure is run together with collapsing / expanding the inspector pane (see setShowInfo).
    private func windowResize(forInfo visible: Bool) -> (() -> Void)? {
        guard let w = window, !w.styleMask.contains(.fullScreen) else { return nil }
        var f = w.frame
        if visible {
            guard let vf = w.screen?.visibleFrame else { return nil }
            // 按面板打开后的实际宽度加宽（分栏视图会还原它上次的宽度，不一定是 300），
            // 和关闭时减掉的宽度一致，反复开关窗口不会越来越宽
            let add = inspectorSeparator?.paneWidth ?? Self.inspectorWidth
            guard f.width + add <= vf.width else { return nil }   // 屏幕放不下：让面板挤占照片区域
            let old = f
            f.size.width += add
            if f.maxX > vf.maxX { f.origin.x = vf.maxX - f.width }  // 右边不够就整体往左挪
            return { [self] in
                w.setFrame(f, display: false, animate: false)
                grewBy = add
                shiftedBy = old.minX - f.minX
            }
        } else {
            // 关闭时总是收窄窗口，宽度按面板实际宽度（用户可能拖过），照片区域保持原样、不会变大。
            // 打开时没能加宽（屏幕放不下）或是带着面板启动的，也一样收窄。
            let remove = inspectorSeparator?.paneWidth ?? (grewBy > 0 ? grewBy : Self.inspectorWidth)
            let width = max(w.minSize.width, f.width - remove)
            guard width < f.width else { return nil }
            f.size.width = width
            f.origin.x += shiftedBy
            return { [self] in
                w.setFrame(f, display: false, animate: false)
                grewBy = 0
                shiftedBy = 0
            }
        }
    }

    // MARK: Open / close transition (thumbnail ↔ full view)

    /// Frames of grid cells currently on screen, in the "detail" coordinate space. Not published:
    /// it changes while scrolling and nothing needs to redraw for it.
    var cellFrames: [ObjectIdentifier: CGRect] = [:]
    /// Whole grid cells (squares) on screen, same space; used to scroll a cell fully into view.
    var cellBoxes: [ObjectIdentifier: CGRect] = [:]

    /// A one-off scroll the grid performs without animation (hidden under the viewer).
    struct Reveal: Equatable {
        let id: ObjectIdentifier
        let anchor: UnitPoint
        let token = UUID()
    }
    @Published var reveal: Reveal?

    /// Part of the grid where a cell counts as fully visible: below the pinned date header, small margin.
    var gridVisibleRect: CGRect {
        let top: CGFloat = grouping == .none ? 8 : 52
        return CGRect(x: detailBounds.minX, y: detailBounds.minY + top,
                      width: detailBounds.width, height: max(0, detailBounds.height - top - 8))
    }

    /// Before shrinking back into a thumbnail: if that cell isn't fully visible, scroll the grid by the
    /// smallest amount that shows it completely (like Photos). Returns true if a scroll was requested.
    func revealCellIfNeeded(_ id: ObjectIdentifier) -> Bool {
        let vis = gridVisibleRect
        guard vis.height > 0 else { return false }
        if let box = cellBoxes[id], vis.contains(box) { return false }
        // 目标在可见区域的上方还是下方
        let above: Bool
        if let box = cellBoxes[id] {
            above = box.midY < vis.midY
        } else {
            let index = visible.firstIndex { $0.id == id } ?? 0
            let onScreen = cellBoxes.filter { vis.intersects($0.value) }.keys
            let first = onScreen.compactMap { k in visible.firstIndex { $0.id == k } }.min() ?? 0
            above = index < first
        }
        // scrollTo 把格子里 y=a 的点对齐到视口里 y=a 的点：格子顶边 = a·(H − h)
        let h: CGFloat = cellBoxes[id]?.height ?? cellBoxes.values.first?.height ?? CGFloat(thumbSize)
        let H = detailBounds.height
        let span = max(H - h, 1)
        let a = above ? vis.minY - detailBounds.minY : vis.maxY - detailBounds.minY - h
        reveal = Reveal(id: id, anchor: UnitPoint(x: 0.5, y: min(max(a / span, 0), 1)))
        return true
    }
    var detailBounds: CGRect = .zero
    /// Where the open animation starts (the thumbnail's frame), nil = plain fade.
    private(set) var heroSource: CGRect?
    /// Set by the viewer: runs the closing animation, then calls `finishClose()`.
    var viewerCloser: (() -> Void)?

    /// The on-screen frame of an item's thumbnail, if it's visible.
    func cellFrame(_ id: ObjectIdentifier) -> CGRect? {
        guard let r = cellFrames[id], r.width > 0, detailBounds.intersects(r) else { return nil }
        return r
    }

    init(lib: Library) {
        self.lib = lib
        grouping = Grouping(rawValue: defaults.string(forKey: "grouping") ?? "") ?? .day
        aspectGrid = defaults.object(forKey: "aspectGrid") as? Bool ?? true
        hideEditedOriginals = defaults.object(forKey: "hideEditedOriginals") as? Bool ?? true
        showInfo = defaults.bool(forKey: "showInfo")
        thumbSize = defaults.object(forKey: "thumbSize") as? Double ?? 150
        lib.$items.receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        // 转发 Library 的变化（连接状态等），让界面跟着刷新
        lib.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        installKeys()
    }

    // MARK: Derived

    var opened: PhotoItem? { openedID.flatMap { id in visible.first { $0.id == id } } }
    var selectedItems: [PhotoItem] { visible.filter { selection.contains($0.id) } }
    /// What the inspector shows: the open photo, or the single selected one.
    var inspected: PhotoItem? { opened ?? (selection.count == 1 ? selectedItems.first : nil) }
    /// What the info panel shows: the inspected photo, or else the last one it showed (if still listed).
    var infoItem: PhotoItem? { inspected ?? lastInspectedID.flatMap { id in visible.first { $0.id == id } } }
    /// What menu commands act on.
    var targets: [PhotoItem] { opened.map { [$0] } ?? selectedItems }

    func refresh() {
        // 实况照片的视频不单独显示；编辑过的照片默认只显示编辑版
        let base = lib.items.filter {
            !lib.liveVideoIDs.contains($0.id) && !(hideEditedOriginals && lib.editedOriginalIDs.contains($0.id))
        }
        var c: [Source: Int] = [.all: base.count]
        for s in Source.mediaTypes { c[s] = base.lazy.filter { self.matches($0, s) }.count }
        counts = c
        var byFolder: [String: Int] = [:]
        for i in base { if let f = i.folder { byFolder[f, default: 0] += 1 } }
        folders = byFolder.map { (name: $0.key, count: $0.value) }.sorted { $0.name > $1.name }
        visible = source == .all ? base : base.filter { matches($0, source) }
        restoreSelectionIfNeeded()
        if Self.debugSelectMode, lib.ready, visible.count > 2 {
            Self.debugSelectMode = false
            selectMode = true
            selection = [visible[0].id]
            selection.insert(visible[2].id)   // 一张一张选，和点击一样（信息面板显示后选的那张）
        }
        // LB_OPEN_FIRST=1 打开第一张照片；LB_OPEN_FIRST=IMG_1234.PNG 打开指定文件
        let wanted = ProcessInfo.processInfo.environment["LB_OPEN_FIRST"]
        if Self.debugOpenFirst, openedID == nil, lib.ready,
           let first = visible.first(where: { wanted != nil && wanted != "1" ? $0.name.uppercased() == wanted!.uppercased() : !$0.isVideo }) {
            Self.debugOpenFirst = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.open(first) }
        }
        videoCount = visible.lazy.filter(\.isVideo).count
        rebuildSections()
        if let o = openedID, !visible.contains(where: { $0.id == o }) { openedID = nil }
    }

    private func rebuildSections() {
        guard let unit = grouping.unit else { sections = [DaySection(id: .distantPast, items: visible)]; return }
        let cal = Calendar.current
        var out: [DaySection] = []
        var cur: [PhotoItem] = []
        var key: Date?
        for i in visible {
            let d = cal.dateInterval(of: unit, for: i.date)?.start ?? cal.startOfDay(for: i.date)
            if d != key {
                if let key, !cur.isEmpty { out.append(DaySection(id: key, items: cur)) }
                key = d
                cur = []
            }
            cur.append(i)
        }
        if let key, !cur.isEmpty { out.append(DaySection(id: key, items: cur)) }
        sections = out
    }

    func matches(_ i: PhotoItem, _ s: Source) -> Bool {
        switch s {
        case .all: return true
        case .videos: return i.isVideo
        case .live: return lib.liveVideo(for: i) != nil
        case .screenshots: return i.isScreenshot
        case .raw: return i.isRAW
        case .slomo: return i.isSlomo
        case .timelapse: return i.isTimelapse
        case .bursts: return i.isBurst
        case .panoramas: return i.isPanorama
        case .edited: return lib.original(of: i) != nil
        case .folder(let f): return i.folder == f
        }
    }

    // MARK: Selection & opening (click opens; ⌘-click / Shift-click select)

    static let selectAnimation = Animation.spring(response: 0.28, dampingFraction: 0.68)

    /// Tapping a date bubble: select every photo under it (or deselect them all if they already are).
    func toggleSection(_ items: [PhotoItem]) {
        let ids = Set(items.map(\.id))
        if !selectMode { selectMode = true }
        withAnimation(Self.selectAnimation) {
            if ids.isSubset(of: selection) { selection.subtract(ids) } else { selection.formUnion(ids) }
        }
    }

    /// After a reconnect the photo objects are new: map the remembered keys back onto them.
    private func restoreSelectionIfNeeded() {
        // 等整个目录读完再恢复：分批加载时恢复一部分会把还没加载到的那部分选择覆盖掉
        guard lib.ready, !lib.items.isEmpty, !selectionKeys.isEmpty else { return }
        let ids = Set(lib.items.map(\.id))
        guard selection.isDisjoint(with: ids) || selection.isEmpty else { return }   // 还有效就不用恢复
        let wanted = selectionKeys
        let restored = Set(lib.items.filter { wanted.contains(Self.key($0)) }.map(\.id))
        guard !restored.isEmpty else { return }
        selection = restored
        anchorID = nil
    }

    /// Context menu "Select": enter multi-select mode with this item checked (like the toolbar's Select, then a click).
    func beginSelecting(with item: PhotoItem) {
        withAnimation(.easeOut(duration: 0.15)) { selectMode = true }
        withAnimation(Self.selectAnimation) { selection.insert(item.id) }
        anchorID = item.id
    }

    func click(_ item: PhotoItem) {
        let mods = NSEvent.modifierFlags
        if mods.contains(.shift), let a = anchorID,
           let i = visible.firstIndex(where: { $0.id == a }), let j = visible.firstIndex(where: { $0.id == item.id }) {
            let range = Set(visible[min(i, j)...max(i, j)].map(\.id))
            selection = mods.contains(.command) ? selection.union(range) : range
            return   // 锚点不变，可以继续 Shift-点击调整范围
        }
        if selectMode || mods.contains(.command) || mods.contains(.shift) {
            // 多选模式里单击就是勾选 / 取消；平时用 ⌘ / Shift-点击多选
            withAnimation(Self.selectAnimation) {
                if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
            }
            anchorID = item.id
        } else {
            open(item)   // 默认：单击直接打开大图
        }
    }

    /// Opening and closing a photo doesn't touch the selection (only ⌘ / Shift-click and keys do).
    static var openStarted = Date()
    func open(_ item: PhotoItem) {
        // 关闭动画还没播完时又点了一张：先记下来，等动画结束再打开。
        // 否则关闭动画结束时会把刚打开的这张也关掉（HDR 大图关闭得慢，最容易碰到）。
        if closing { pendingOpen = item; return }
        Self.openStarted = Date()
        if Library.debug { NSLog("open %@ (info visible will be %d)", item.name, showInfo ? 1 : 0) }
        heroSource = cellFrame(item.id)
        closing = false
        openedID = item.id
    }

    /// True while the viewer is animating back into the grid: the window already shows the grid's
    /// toolbar and title, so they change at the start of the animation instead of jumping at the end.
    @Published var closing = false

    /// Back to the grid: animate into the thumbnail first (the viewer calls finishClose when done).
    func closeViewer() {
        guard openedID != nil, !closing else { return }
        closing = true
        if let c = viewerCloser { c() } else { finishClose() }
    }

    func finishClose() {
        guard let o = openedID else { return }
        closing = false
        openedID = nil
        viewerCloser = nil
        if cellFrame(o) == nil { scrollTarget = o }   // 在屏幕外才需要滚动过去
        if let next = pendingOpen {
            pendingOpen = nil
            // 等网格把缩略图换回来（下一轮 runloop）再打开，放大动画能从正确的位置开始
            DispatchQueue.main.async { self.open(next) }
        }
    }

    /// A photo clicked while the close animation was still running; opened right after it ends.
    private var pendingOpen: PhotoItem?

    func selectAll() { selection = Set(visible.map(\.id)) }
    func deselectAll() { selection.removeAll() }

    /// Right-click on an item outside the selection selects just that item (like Finder / Photos).
    func contextTargets(for item: PhotoItem) -> [PhotoItem] {
        if !selection.contains(item.id) { selection = [item.id]; anchorID = item.id }
        return selectedItems
    }

    func step(_ d: Int) {
        guard !closing, let o = openedID, let cur = visible.firstIndex(where: { $0.id == o }) else { return }
        let n = cur + d
        if n >= 0 && n < visible.count { openedID = visible[n].id }
    }

    /// Arrow keys in the grid move the selection.
    func moveSelection(_ d: Int) {
        let cur = anchorID.flatMap { a in visible.firstIndex { $0.id == a } } ?? (d > 0 ? -1 : visible.count)
        let n = min(max(cur + d, 0), visible.count - 1)
        guard visible.indices.contains(n) else { return }
        selection = [visible[n].id]
        anchorID = visible[n].id
        scrollTarget = visible[n].id
    }

    // MARK: Zoom

    /// ⌘+ / ⌘−: the opened photo, or the grid's thumbnail size when nothing is open.
    func zoomIn() {
        if openedID == nil { gridZoomIn(); return }
        withAnimation(.easeOut(duration: 0.15)) { zoom = Zoom.clamp(zoom * 1.5) }
    }
    func zoomOut() {
        if openedID == nil { gridZoomOut(); return }
        withAnimation(.easeOut(duration: 0.15)) { zoom = Zoom.clamp(zoom / 1.5) }
    }

    // 主界面缩略图大小：−/+ 每次一档
    static let thumbSizes: ClosedRange<Double> = 80...320
    var canGridZoomIn: Bool { thumbSize < Self.thumbSizes.upperBound - 0.5 }
    var canGridZoomOut: Bool { thumbSize > Self.thumbSizes.lowerBound + 0.5 }
    func gridZoomIn() { withAnimation { thumbSize = min(Self.thumbSizes.upperBound, thumbSize * 1.25) } }
    func gridZoomOut() { withAnimation { thumbSize = max(Self.thumbSizes.lowerBound, thumbSize / 1.25) } }
    func zoomToFit() { withAnimation(.easeOut(duration: 0.15)) { zoom = 1 } }
    func toggleInfo() { setShowInfo(!showInfo) }

    // MARK: Files

    /// Downloads originals (or uses the cache) and returns their local URLs, in order.
    func localFiles(_ items: [PhotoItem], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        for i in items { group.enter(); lib.download(i) { group.leave() } }
        group.notify(queue: .main) { completion(items.compactMap(\.localURL)) }
    }

    func share(_ items: [PhotoItem]) {
        guard !items.isEmpty else { return }
        // 记下鼠标位置（按钮或右键菜单处），文件准备好后在那里弹出系统共享面板
        let window = NSApp.keyWindow
        let point = window?.mouseLocationOutsideOfEventStream
        busy = true
        localFiles(items) { [weak self] urls in
            self?.busy = false
            guard !urls.isEmpty, let window, let view = window.contentView, let point else { return }
            let p = view.convert(point, from: nil)
            NSSharingServicePicker(items: urls).show(relativeTo: NSRect(x: p.x, y: p.y, width: 1, height: 1),
                                                   of: view, preferredEdge: .minY)
        }
    }

    func copy(_ items: [PhotoItem]) {
        guard !items.isEmpty else { return }
        busy = true
        localFiles(items) { [weak self] urls in
            self?.busy = false
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(urls as [NSURL])
        }
    }

    func saveToDownloads(_ items: [PhotoItem]) {
        guard !items.isEmpty else { return }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let list = (defaults.object(forKey: "exportLive") as? Bool ?? true) ? lib.withLiveVideos(items) : items
        busy = true
        lib.export(list, to: downloads, conflict: .rename) { _, _, _, _ in } completion: { [weak self] r in
            self?.busy = false
            if !r.saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(r.saved) }
        }
    }

    /// Items waiting for the export options sheet.
    @Published var exportRequest: [PhotoItem]?

    func export(_ items: [PhotoItem]) {
        guard !items.isEmpty else { return }
        exportRequest = items
    }

    /// Called by the export sheet: ask for a folder, then run.
    func runExport(_ items: [PhotoItem], options: ExportOptions) {
        exportRequest = nil
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Export")
        panel.message = L("Choose where to export \(items.count) items. Files with the same name get a number added; nothing is overwritten.")
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        exporting = ExportProgress(index: 0, total: items.count, current: items.first?.name ?? "")
        lib.exportConverted(items, options: options, to: dir) { [weak self] i, total, item in
            self?.exporting = ExportProgress(index: i + 1, total: total, current: item.name)
        } completion: { [weak self] result in
            self?.exporting = nil
            if !result.saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(result.saved) }
            if !result.failed.isEmpty {
                let a = NSAlert()
                a.messageText = L("\(result.failed.count) items couldn’t be exported")
                a.informativeText = result.failed.prefix(10).joined(separator: "\n")
                a.runModal()
            }
        }
    }

    // MARK: Keyboard (one monitor for grid and viewer; not tied to SwiftUI focus)

    private func installKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.handlesKeys else { return e }
            let mods = e.modifierFlags.intersection([.command, .option, .control])
            if mods == .command {
                switch e.charactersIgnoringModifiers {
                case "=", "+": self.zoomIn(); return nil
                case "-": self.zoomOut(); return nil
                case "0" where self.openedID != nil: self.zoomToFit(); return nil
                default: return e
                }
            }
            guard mods.isEmpty else { return e }
            if self.openedID != nil {
                switch e.keyCode {
                case 123: self.step(-1); return nil                    // ←
                case 124: self.step(1); return nil                     // →
                case 53, 49: self.closeViewer(); return nil            // Esc, Space
                case 34: self.toggleInfo(); return nil                 // I
                default: return e
                }
            } else {
                switch e.keyCode {
                case 123: self.moveSelection(-1); return nil
                case 124: self.moveSelection(1); return nil
                case 49, 36:                                            // Space, Return: open
                    if let first = self.selectedItems.first { self.open(first) }
                    return nil
                case 53:                                                // Esc：先退出多选模式，再取消选择
                    if self.selectMode { self.selectMode = false } else { self.deselectAll() }
                    return nil
                case 34: self.toggleInfo(); return nil
                default: return e
                }
            }
        }
    }

    /// Don't steal keys from text fields, sheets or other windows.
    private var handlesKeys: Bool {
        guard let w = NSApp.keyWindow, w.isMainWindow, w.attachedSheet == nil else { return false }
        return !(w.firstResponder is NSText)
    }
}

final class ZoomModel: ObservableObject {
    @Published var zoom: CGFloat = 1
}

/// Zoom limits for the single-photo viewer (1 = fit to window).
enum Zoom {
    static let min: CGFloat = 1
    static let max: CGFloat = 8
    static func clamp(_ z: CGFloat) -> CGFloat { Swift.min(Swift.max(z, min), max) }
}
