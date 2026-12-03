// Lightbox 的界面：边栏（图库 / 媒体类型 / 文件夹）、照片网格、单张查看器。
// 交互：单击直接打开大图，⌘ / Shift-点击多选，右键菜单，可以把照片拖出去。
// 界面文字用英文写，中文翻译见 Resources/zh-Hans.lproj/Localizable.strings。

import SwiftUI
import AppKit
import AVKit
import UniformTypeIdentifiers

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var lib: Library
    /// How much fits in the grid toolbar. Narrower photo area: the Years / Months / Days picker shrinks
    /// to a menu (compact), then thumbnail size and aspect move into it too (tight), so Select / Info /
    /// Export / Share stay in the toolbar instead of the » overflow.
    enum ToolbarWidth { case regular, compact, tight }
    @State private var toolbarWidth = ToolbarWidth.regular
    /// Same for the photo viewer's toolbar: compact drops the zoom slider, tight also shortens the date.
    @State private var viewerToolbarWidth = ToolbarWidth.regular
    @State private var lastDetailSize = CGSize.zero

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } detail: {
            detail
        }
        .frame(minWidth: 860, minHeight: 520)
        .sheet(isPresented: Binding(get: { state.exportRequest != nil }, set: { if !$0 { state.exportRequest = nil } })) {
            if let items = state.exportRequest {
                ExportSheet(count: items.count) { options in
                    state.runExport(items, options: options)
                } onCancel: {
                    state.exportRequest = nil
                }
            }
        }
    }

    var detail: some View {
        let opened = state.closing ? nil : state.opened   // 返回动画一开始就切回网格的标题和工具栏
        return ZStack {
            if state.visible.isEmpty {
                emptyState
            } else {
                PhotoGrid()
            }
            if state.opened != nil {
                Viewer()
            }
            if let p = state.exporting {
                ExportHUD(progress: p) { lib.cancelExport() }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(20)
            }
        }
        // 内容总是铺满照片区域（空白页的提示等才会居中）；信息面板开关的那一瞬间照片区域固定宽度、靠左，
        // 不跟着中间那一帧的宽度缩放（见 AppState.setShowInfo）
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(width: state.frozenDetailWidth)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(name: "detail")
        .background(GeometryReader { g in
            Color.clear
                .onAppear { sizeChanged(g.size) }
                .onChange(of: g.size) { sizeChanged(g.size) }
                .onChange(of: state.frozenDetailWidth) { if state.frozenDetailWidth == nil { sizeChanged(lastDetailSize) } }
        })
        .background(WindowAccessor { state.attach(window: $0) })
        // 工具栏挂在照片区域上（.inspector 之前）：打开信息面板时，右侧按钮停在照片区域的右上角，
        // 不跑到面板上方
        .toolbar {
            // 空白页（没连接设备 / 没有照片）不显示筛选和右侧按钮
            if let opened { viewerToolbar(opened) } else if !state.visible.isEmpty { gridToolbar }
        }
        .inspector(isPresented: Binding(get: { state.infoVisible }, set: { state.setShowInfo($0) })) {
            InfoWindowContent()
                // 最小宽度就是默认宽度：面板打开时不会比给它留出的位置窄，多出来的宽度不会让照片变大一下（闪）
                .inspectorColumnWidth(min: AppState.inspectorWidth, ideal: AppState.inspectorWidth, max: 420)
        }
        // 打开大图时标题是拍摄时间和"第几张，共几张"，放在窗口标题的位置（靠左，空间不够时自己缩短），
        // 不占居中的位置，右边的按钮优先显示
        .navigationTitle(opened.map(viewerTitle) ?? (state.source == .all ? (lib.deviceName ?? L("Lightbox")) : state.source.title))
        .navigationSubtitle(opened.map(viewerSubtitle) ?? subtitle)
    }

    func sizeChanged(_ size: CGSize) {
        lastDetailSize = size
        guard state.frozenDetailWidth == nil else { return }   // 面板开关中间那一帧的宽度不算，结束后再补上
        state.detailBounds = CGRect(origin: .zero, size: size)
        // 网格工具栏（标题 + 年月日分段控件 + 7 个按钮）要的位置多；单张查看的工具栏（返回、缩放滑块、日期、
        // 3 个按钮）少得多，分开算，有位置就尽量都显示
        let w: ToolbarWidth = size.width >= 820 ? .regular : size.width >= 620 ? .compact : .tight
        if w != toolbarWidth { toolbarWidth = w }
        let v: ToolbarWidth = size.width >= 640 ? .regular : size.width >= 440 ? .compact : .tight
        if v != viewerToolbarWidth { viewerToolbarWidth = v }
    }

    @ViewBuilder var emptyState: some View {
        if lib.ready {
            ContentUnavailableView("No Items", systemImage: "photo.on.rectangle.angled")
        } else if let name = lib.deviceName {
            // 已经找到设备：显示设备名，只在需要用户操作时给一句简短提示
            ContentUnavailableView {
                Label(name, systemImage: "iphone")
            } description: {
                if lib.locked {
                    Text("Unlock it to continue.")
                } else if lib.statusIsWarning {
                    Text("Unlock it and tap Trust.")
                }
            } actions: {
                if !lib.statusIsWarning && !lib.locked { ProgressView().controlSize(.small) }
            }
        } else {
            // 还没有设备：iPhone 和相机图标，一句话提示
            ContentUnavailableView {
                Label {
                    Text("Connect an iPhone or Camera")
                } icon: {
                    HStack(spacing: 14) {
                        Image(systemName: "iphone")
                        Image(systemName: "camera")
                    }
                }
            }
        }
    }

    var subtitle: String {
        guard lib.ready else { return "" }   // 连接状态只显示在窗口中间，左上角不重复
        if !state.selection.isEmpty { return L("\(state.selection.count) of \(state.visible.count) selected") }
        return L("\(state.visible.count - state.videoCount) photos, \(state.videoCount) videos")
    }

    // MARK: Toolbars

    @ToolbarContentBuilder
    var gridToolbar: some ToolbarContent {
        // 照片区域窄的时候，先把年 / 月 / 日分段控件收成一个菜单；再窄，缩略图大小和方形切换也收进这个菜单。
        // 右边的选择、信息、导出、共享按钮始终留在工具栏里，不进 » 溢出菜单。
        if toolbarWidth == .regular {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $state.grouping) {
                    ForEach(Grouping.allCases, id: \.self) { g in Text(verbatim: g.title).tag(g) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help(L("Group by year, month or day (⌘1–⌘4)"))
            }
        } else {
            // 收成菜单后靠右，和右边的按钮排在一起
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Show", selection: $state.grouping) {
                        ForEach(Grouping.allCases, id: \.self) { g in Text(verbatim: g.title).tag(g) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if toolbarWidth == .tight {
                        Divider()
                        Button { state.gridZoomIn() } label: { Label("Zoom In", systemImage: "plus") }
                            .disabled(!state.canGridZoomIn)
                        Button { state.gridZoomOut() } label: { Label("Zoom Out", systemImage: "minus") }
                            .disabled(!state.canGridZoomOut)
                        Divider()
                        Toggle(isOn: Binding(get: { !state.aspectGrid },
                                             set: { v in withAnimation(AppState.aspectAnimation) { state.aspectGrid = !v } })) {
                            Text("Show Thumbnails as Squares")
                        }
                    }
                } label: {
                    Label(state.grouping.title, systemImage: "calendar")
                }
                .help(L("Group by year, month or day (⌘1–⌘4)"))
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
        }
        if toolbarWidth != .tight {
            // 缩略图大小：− / + 两个按钮，共用一个胶囊（和「照片」一样）
            ToolbarItemGroup(placement: .primaryAction) {
                Button { state.gridZoomOut() } label: { Label("Zoom Out", systemImage: "minus") }
                    .help(L("Smaller thumbnails (⌘−)"))
                    .disabled(!state.canGridZoomOut)
                Button { state.gridZoomIn() } label: { Label("Zoom In", systemImage: "plus") }
                    .help(L("Larger thumbnails (⌘+)"))
                    .disabled(!state.canGridZoomIn)
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if toolbarWidth != .tight {
                // 和「照片」一样的方形 / 原始比例切换按钮
                // 普通按钮（不是高亮开关），图标表示当前状态：方形时箭头向外，原始比例时箭头向内
                Button { withAnimation(AppState.aspectAnimation) { state.aspectGrid.toggle() } } label: {
                    Label("Toggle Aspect Ratio",
                          systemImage: state.aspectGrid ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward")
                }
                .help(L("Show thumbnails as square or in full aspect ratio"))
            }
            // 多选模式开关，放在「信息」左边。勾形：空心 = 进入多选模式，实心 = 完成（退出，保留选中）
            Button { withAnimation(.easeOut(duration: 0.15)) { state.selectMode.toggle() } } label: {
                Label(state.selectMode ? "Done" : "Select",
                      systemImage: state.selectMode ? "checkmark.circle.fill" : "checkmark.circle")
                    .contentTransition(.symbolEffect(.replace))
            }
            .help(state.selectMode ? L("Done") : L("Select multiple items"))
            // 信息 / 导出 / 共享放在最右边，顺序和单张预览的工具栏一致，打开大图再返回时这三个按钮不动
            Button { state.toggleInfo() } label: { Label("Info", systemImage: "info.circle") }
                .help(L("Show or hide info (⌘I)"))
            Button { state.export(state.selectedItems) } label: { Label("Export…", systemImage: "square.and.arrow.down.on.square") }
                .help(L("Export the selected items to a folder"))
                .disabled(state.selection.isEmpty || state.exporting != nil)
            Button { state.share(state.selectedItems) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                .help(L("Share the selected items"))
                .disabled(state.selection.isEmpty || state.busy)
        }
    }

    func viewerTitle(_ item: PhotoItem) -> String {
        // 窄的时候用短一点的日期时间
        let style = viewerToolbarWidth != .tight ? Date.FormatStyle(date: .long, time: .standard)
                                             : Date.FormatStyle(date: .abbreviated, time: .shortened)
        return item.date.formatted(style.locale(appLocale))
    }

    func viewerSubtitle(_ item: PhotoItem) -> String {
        let pos = (state.visible.firstIndex { $0.id == item.id } ?? 0) + 1
        return L("\(pos) of \(state.visible.count)")
    }

    @ToolbarContentBuilder
    func viewerToolbar(_ item: PhotoItem) -> some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { state.closeViewer() } label: { Label("Back", systemImage: "chevron.left") }
                .help(L("Back to all photos (Esc)"))
        }
        // 照片区域窄的时候不放缩放滑块（⌘+ / ⌘−、双指捏合照样能缩放），给标题和右边的按钮留位置
        if viewerToolbarWidth == .regular {
            if #available(macOS 26, *) {
                // 返回按钮和缩放滑块是两个独立的玻璃控件（和「照片」一样）：滑块不用系统的共享胶囊，自己画一个
                ToolbarItem(placement: .navigation) {
                    ZoomSlider().disabled(item.isVideo)
                        .padding(.horizontal, 8)
                        .frame(height: 36)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.leading, 8)
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) {
                    ZoomSlider().disabled(item.isVideo)
                }
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { state.toggleInfo() } label: { Label("Info", systemImage: "info.circle") }
                .help(L("Show or hide info (⌘I)"))
            Button { state.export([item]) } label: { Label("Export…", systemImage: "square.and.arrow.down.on.square") }
                .help(L("Export…"))
                .disabled(state.exporting != nil)
            Button { state.share([item]) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                .help(L("Share"))
                .disabled(state.busy)
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @EnvironmentObject var state: AppState
    @State private var foldersExpanded = false

    var body: some View {
        List(selection: Binding(get: { state.source }, set: { if let s = $0 { state.source = s } })) {
            Section("Library") {
                row(.all)
            }
            // 没有内容时不显示空的分组标题
            if Source.mediaTypes.contains(where: { (state.counts[$0] ?? 0) > 0 }) {
                Section("Media Types") {
                    ForEach(Source.mediaTypes, id: \.self) { s in
                        if (state.counts[s] ?? 0) > 0 { row(s) }
                    }
                }
            }
            if !state.folders.isEmpty {
                Section("Folders", isExpanded: $foldersExpanded) {
                    ForEach(state.folders, id: \.name) { f in
                        Label(f.name, systemImage: "folder")
                            .badge(f.count)
                            .tag(Source.folder(f.name))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    func row(_ s: Source) -> some View {
        Label(s.title, systemImage: s.icon)
            .badge(state.counts[s] ?? 0)
            .tag(s)
    }
}

// MARK: - Grid

struct DaySection: Identifiable {
    let id: Date          // start of the year / month / day
    let items: [PhotoItem]
}

struct PhotoGrid: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var lib: Library

    var body: some View {
        let size = state.thumbSize
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size * 1.3), spacing: state.aspectGrid ? 10 : 2)],
                          alignment: .leading, spacing: state.aspectGrid ? 10 : 2, pinnedViews: [.sectionHeaders]) {
                    ForEach(state.sections) { section in
                        Section {
                            ForEach(section.items) { item in
                                ThumbCell(item: item,
                                          isLive: lib.liveVideo(for: item) != nil,
                                          selected: state.selection.contains(item.id),
                                          selecting: state.selectMode,
                                          square: !state.aspectGrid)
                                    .aspectRatio(1, contentMode: .fit)
                                    .id(item.id)
                            }
                        } header: {
                            if state.grouping != .none { SectionHeader(date: section.id, grouping: state.grouping) { state.toggleSection(section.items) } }
                        }
                    }
                }
                .modifier(PhotoDragContainer())
                .padding(.horizontal, 20)
                .padding(.top, state.grouping == .none ? 12 : 0)
                .padding(.bottom, 20)

                Text("\(state.visible.count - state.videoCount) photos, \(state.videoCount) videos")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 24)
            }
            .modifier(TopEdgeEffect(hidden: state.openedID != nil))
            // 点空白处取消选择
            .background(Color(nsColor: .controlBackgroundColor).onTapGesture { state.deselectAll() })
            .onChange(of: state.reveal) {
                // 在大图下面瞬间滚动（被大图挡住，看不到跳动），让要缩回去的缩略图完整露出
                guard let r = state.reveal else { return }
                var tr = Transaction()
                tr.disablesAnimations = true
                withTransaction(tr) { proxy.scrollTo(r.id, anchor: r.anchor) }
            }
            .onChange(of: state.scrollTarget) {
                guard let t = state.scrollTarget else { return }
                withAnimation { proxy.scrollTo(t, anchor: .center) }
                state.scrollTarget = nil
            }
        }
    }
}

struct SectionHeader: View {
    let date: Date
    let grouping: Grouping
    var onTap: () -> Void = {}

    var title: String {
        switch grouping {
        case .year: return date.formatted(Date.FormatStyle().year().locale(appLocale))
        case .month: return date.formatted(Date.FormatStyle().year().month(.wide).locale(appLocale))
        default: return date.formatted(Date.FormatStyle(date: .long).locale(appLocale))
        }
    }

    var body: some View {
        HStack {
            // 日期标题放在原生 Liquid Glass 胶囊里，照片在下面滚过时能透出来
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: title)
                    .font(.headline)
                if grouping == .day {
                    Text(verbatim: date.formatted(Date.FormatStyle().weekday(.wide).locale(appLocale)))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .modifier(GlassCapsule())
            // 点日期胶囊：选中这一天（月 / 年）下的所有照片，再点一次全部取消
            .contentShape(Capsule())
            .onTapGesture { onTap() }
            .help(L("Select or deselect all photos from this date"))
            Spacer()
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
    }
}

/// Native Liquid Glass on macOS 26+, a material capsule before that.
struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}

struct ExportHUD: View {
    let progress: ExportProgress
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProgressView(value: Double(progress.index), total: Double(max(progress.total, 1)))
                .frame(width: 160)
            Text("Exporting \(progress.index) of \(progress.total)")
                .font(.callout.monospacedDigit())
            Text(verbatim: progress.current)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button("Cancel", action: cancel)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
    }
}

struct ThumbCell: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var state: AppState
    @ObservedObject var item: PhotoItem
    let isLive: Bool
    let selected: Bool
    var selecting = false
    let square: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let t = item.thumbnail {
                    // 两种模式是同一张图：始终"填满并裁切"，只改变外框——
                    // 原始比例时外框正好是照片比例（不裁切），方形时外框长满整个格子。
                    // 外框尺寸和圆角随切换一起做弹簧动画，看起来是照片自然地放大 / 收回。
                    let box = CGRect(origin: .zero, size: geo.size)
                    let r = square ? box : fit(t.size, in: box)
                    Image(nsImage: t).resizable().scaledToFill()
                        .frame(width: r.width, height: r.height)
                        .overlay { decorations }
                        .clipShape(RoundedRectangle(cornerRadius: square ? 0 : 6))
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                } else {
                    Color.clear   // 未加载时不画占位块，直接是背景色
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            // 缩略图到达时淡入（已经加载过的缩略图滚动回来时不会再播放动画）
            .animation(.easeOut(duration: 0.25), value: item.thumbnail != nil)
            // 记下缩略图在屏幕上的位置，打开 / 返回大图时从这里放大、缩回这里
            .onAppear {
                let box = geo.frame(in: .named("detail"))
                state.cellBoxes[item.id] = box
                state.cellFrames[item.id] = imageFrame(box)
            }
            .onChange(of: geo.frame(in: .named("detail"))) {
                state.cellBoxes[item.id] = $1
                state.cellFrames[item.id] = imageFrame($1)
            }
        }
        // 打开时由大图接替，避免同时出现两张；返回时提前显示在原位，让大图在它上面淡出（交叉过渡）
        .opacity(state.openedID == item.id && !state.closing ? 0 : 1)
        .contentShape(Rectangle())
        .onTapGesture { state.click(item) }
        .contextMenu { ItemMenu(item: item) }
        .modifier(PhotoDragSource(item: item))
        .onAppear { lib.loadThumbnail(item) }
        .onDisappear { lib.cancelThumbnail(item); state.cellFrames[item.id] = nil; state.cellBoxes[item.id] = nil }
    }

    /// The part of the cell the photo occupies (aspect-fit in the original-ratio grid).
    func imageFrame(_ cell: CGRect) -> CGRect {
        guard !square, let t = item.thumbnail, t.size.width > 0, t.size.height > 0 else { return cell }
        return fit(t.size, in: cell)
    }

    @ViewBuilder var decorations: some View {
        ZStack {
            if isLive {
                Image(systemName: "livephoto")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if item.isRAW {
                // Same symbol as the sidebar's RAW filter
                Image(systemName: Source.raw.icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            Group {
                if let d = item.durationText {
                    Text(verbatim: d).font(.caption2.weight(.semibold).monospacedDigit())
                } else if item.isVideo {
                    Image(systemName: "video.fill").font(.caption2)
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 2)
            .padding(5)
            // 多选模式下右下角给小圆圈让位，视频时长移到左下角
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: selecting ? .bottomLeading : .bottomTrailing)
            if selecting {
                // 多选模式：右下角的小圆圈；选中时变成蓝底白勾，带一下弹跳
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .symbolRenderingMode(selected ? .palette : .monochrome)
                    .foregroundStyle(.white, Color.accentColor)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: selected)
                    .font(.system(size: 18, weight: .regular))
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.opacity)
            }
            if selected {
                // 和「照片」一样：外圈蓝色描边，里面一圈白色间隔
                let r: CGFloat = square ? 0 : 6
                Group {
                    RoundedRectangle(cornerRadius: r).strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 6)
                    RoundedRectangle(cornerRadius: r).strokeBorder(Color.accentColor, lineWidth: 3)
                }
                .transition(.opacity)   // 选中 / 取消时描边淡入淡出
            }
        }
    }
}

/// Right-click menu for a photo (grid and viewer).
struct ItemMenu: View {
    @EnvironmentObject var state: AppState
    let item: PhotoItem

    var body: some View {
        if state.opened == nil {
            Button("Open") { state.open(item) }
            if !state.selectMode {
                Button("Select", systemImage: "checkmark.circle") { state.beginSelecting(with: item) }
            }
        }
        Button("Show Info", systemImage: "info.circle") { _ = state.contextTargets(for: item); state.setShowInfo(true) }
        Divider()
        Button("Copy", systemImage: "doc.on.doc") { state.copy(state.contextTargets(for: item)) }
        Button("Share…", systemImage: "square.and.arrow.up") { state.share(state.contextTargets(for: item)) }
        Divider()
        Button("Save to Downloads", systemImage: "arrow.down.circle") { state.saveToDownloads(state.contextTargets(for: item)) }
        Button("Export…", systemImage: "square.and.arrow.down.on.square") { state.export(state.contextTargets(for: item)) }
    }
}

/// Dragging a selected photo carries the whole selection; each becomes its own original file (macOS 26+).
struct PhotoDragContainer: ViewModifier {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var lib: Library

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
                .dragContainer(for: PhoneFile.self) { ids in
                    let wanted = Set(ids)
                    let byID = Dictionary(state.visible.filter { wanted.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    return ids.compactMap { byID[$0].map { PhoneFile(item: $0, lib: lib) } }
                }
                .dragContainerSelection(state.selectedItems.map(\.id))
        } else {
            content
        }
    }
}

/// One grid cell as a drag source: part of the grid's drag container on macOS 26, a single file before that.
struct PhotoDragSource: ViewModifier {
    @EnvironmentObject var lib: Library
    let item: PhotoItem

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.draggable(containerItemID: item.id)
        } else {
            content.draggable(PhoneFile(item: item, lib: lib)) {
                if let t = item.thumbnail { Image(nsImage: t).resizable().scaledToFit().frame(width: 120, height: 120) }
            }
        }
    }
}

/// Drag a photo out of the window (to Finder, Mail, text fields, …). The original is fetched from the iPhone on drop.
struct PhoneFile: Transferable, Identifiable {
    let item: PhotoItem
    let lib: Library
    var id: ObjectIdentifier { item.id }
    /// The drop side appends the exported type's preferred extension (IMG_1.HEIC → IMG_1.HEIC.heic), so strip the
    /// extension only when it's one the type knows (IMG_1.HEIC → IMG_1.heic, IMG_2.JPG → IMG_2.jpeg). Types with no
    /// extension of their own (camera RAW, plain data) append nothing and keep the full name (IMG_3.DNG).
    func dropName(_ type: UTType) -> String {
        let n = item.name as NSString
        let known = type.tags[.filenameExtension] ?? []
        return known.contains(n.pathExtension.lowercased()) ? n.deletingPathExtension : item.name
    }

    func file() async throws -> SentTransferredFile {
        let url: URL? = await withCheckedContinuation { c in
            DispatchQueue.main.async { lib.download(item) { c.resume(returning: item.localURL) } }
        }
        guard let url else { throw CocoaError(.fileReadUnknown) }
        return SentTransferredFile(url, allowAccessingOriginalFile: true)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .heic) { try await $0.file() }
            .suggestedFileName { $0.dropName(.heic) }
            .exportingCondition { $0.item.ext == "HEIC" }
        FileRepresentation(exportedContentType: .jpeg) { try await $0.file() }
            .suggestedFileName { $0.dropName(.jpeg) }
            .exportingCondition { ["JPG", "JPEG"].contains($0.item.ext) }
        FileRepresentation(exportedContentType: .png) { try await $0.file() }
            .suggestedFileName { $0.dropName(.png) }
            .exportingCondition { $0.item.ext == "PNG" }
        FileRepresentation(exportedContentType: .quickTimeMovie) { try await $0.file() }
            .suggestedFileName { $0.dropName(.quickTimeMovie) }
            .exportingCondition { $0.item.ext == "MOV" }
        FileRepresentation(exportedContentType: .mpeg4Movie) { try await $0.file() }
            .suggestedFileName { $0.dropName(.mpeg4Movie) }
            .exportingCondition { $0.item.ext == "MP4" }
        FileRepresentation(exportedContentType: .rawImage) { try await $0.file() }
            .suggestedFileName { $0.dropName(.rawImage) }
            .exportingCondition { $0.item.ext == "DNG" }
        FileRepresentation(exportedContentType: .data) { try await $0.file() }
            .suggestedFileName { $0.dropName(.data) }
    }
}

// MARK: - Single-photo viewer

struct Viewer: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var lib: Library
    @EnvironmentObject var zoomModel: ZoomModel
    @State private var offset: CGSize = .zero
    @State private var scrollMonitor: Any?
    @State private var livePlaying = false
    // 打开 / 返回的过渡：t = 0 在缩略图位置（或淡出），t = 1 完全展开
    @State private var t: CGFloat = 0
    @State private var heroRect: CGRect?
    @State private var bounds: CGRect = .zero
    /// Which edge the pointer is near (-1 left, 1 right, 0 neither): shows the ‹ › buttons like Photos.
    @State private var hoverSide = 0

    static let heroAnimation = Animation.spring(response: 0.2, dampingFraction: 0.86)
    static let closeAnimation = Animation.smooth(duration: 0.2)

    var body: some View {
        if let item = state.opened {
            let h = hero(for: item)
            ZStack {
                // 背景一直铺到工具栏下面，打开大图时工具栏后面不再透出模糊的网格
                Color(nsColor: .windowBackgroundColor)
                    .opacity(t)
                    .ignoresSafeArea()
                FullView(item: item, image: lib.cachedFull(item), live: lib.liveVideo(for: item),
                         livePlaying: $livePlaying, zoom: $zoomModel.zoom, offset: $offset,
                         hdr: lib.hdrEnabled, closing: state.closing, close: { state.closeViewer() })
                    .id(item.id)
                    // 向上伸进工具栏按钮下方的留白：照片从工具栏按钮下沿一直铺到窗口底边
                    .padding(.top, -Self.toolbarPad)
                    .contextMenu { ItemMenu(item: item) }
                    .scaleEffect(h.scale)
                    .offset(h.offset)
                    // 返回时最后一段（t < 0.35）大图逐渐透明，和下面的缩略图交叉淡化：
                    // HDR 亮度、实况角标都平滑过渡，不会在最后一帧突然换图
                    .opacity(h.opacity)
                    .modifier(HeroFade(t: t, active: state.closing && h.mask != nil))
                    .mask {
                        if let m = h.mask {
                            RoundedRectangle(cornerRadius: h.radius)
                                .frame(width: m.width, height: m.height)
                                .position(x: m.midX, y: m.midY)
                        } else {
                            Rectangle()
                        }
                    }
                if t > 0.99 {
                    HStack {
                        pageButton(-1)
                        Spacer()
                        pageButton(1)
                    }
                    .padding(.horizontal, 12)
                }
            }
            // 鼠标靠近左右两侧（各四分之一宽度）时显示翻页箭头
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let w = bounds.width
                    hoverSide = p.x < w * 0.25 ? -1 : (p.x > w * 0.75 ? 1 : 0)
                case .ended:
                    hoverSide = 0
                }
            }
            .background(GeometryReader { g in
                Color.clear
                    .onAppear {
                        bounds = g.frame(in: .named("detail"))
                        if Library.debug {
                            NSLog("viewer bounds(detail)=%@ global=%@ safe=%@", NSStringFromRect(bounds),
                                  NSStringFromRect(g.frame(in: .global)), String(describing: g.safeAreaInsets))
                        }
                    }
                    .onChange(of: g.frame(in: .named("detail"))) { bounds = $1 }
            })
            // 点空白处回到网格（照片上的点击由 FullView 处理：单击返回、双击缩放）
            .contentShape(Rectangle())
            .onTapGesture { state.closeViewer() }
            .allowsHitTesting(t > 0.99)
            .onAppear {
                lib.paused = true
                prefetch()
                installScroll()
                heroRect = state.heroSource
                state.viewerCloser = { animateClose() }
                withAnimation(Self.heroAnimation, completionCriteria: .logicallyComplete) { t = 1 } completion: {
                    if Library.debug { NSLog("open animation done after %.0f ms", -AppState.openStarted.timeIntervalSinceNow * 1000) }
                    autoPlayLive()   // 放大完成后自动播放一遍实况（和「照片」一样）
                }
            }
            .onDisappear {
                lib.paused = false
                if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            }
            .onChange(of: state.openedID) {
                livePlaying = false
                offset = .zero
                prefetch()
                // 翻到实况照片时也自动播放一遍
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { autoPlayLive() }
            }
            .onChange(of: zoomModel.zoom) { if zoomModel.zoom <= 1 { offset = .zero } }
        }
    }

    /// Margin around the photo: none. The photo fills the photo area edge to edge in whichever
    /// direction limits it (it runs from just below the toolbar buttons to the bottom of the window).
    static let hInset: CGFloat = 0
    static let vInset: CGFloat = 0
    /// Empty band of the toolbar below its buttons (measured: buttons end at 44 pt of a 52 pt toolbar).
    static let toolbarPad: CGFloat = 8

    /// The photo area: the viewer plus the toolbar's empty band above it (in "detail" coordinates).
    var contentArea: CGRect {
        CGRect(x: bounds.minX, y: bounds.minY - Self.toolbarPad, width: bounds.width, height: bounds.height + Self.toolbarPad)
    }

    /// Play the open photo's Live Photo once, as soon as its video is on the Mac.
    func autoPlayLive() {
        guard let item = state.opened, let live = lib.liveVideo(for: item),
              !state.closing, zoomModel.zoom <= 1, t > 0.99 else { return }
        let id = item.id
        lib.download(live) {
            // 下载期间如果已经翻走、返回或放大，就不播了
            guard state.openedID == id, !state.closing, zoomModel.zoom <= 1, live.localURL != nil else { return }
            livePlaying = true
        }
    }

    /// ‹ / › button at the window edge; visible while the pointer is on that side and there is a photo there.
    func pageButton(_ d: Int) -> some View {
        let index = state.openedID.flatMap { o in state.visible.firstIndex { $0.id == o } } ?? 0
        let available = (0..<state.visible.count).contains(index + d)
        let shown = hoverSide == d && available
        return Button { state.step(d) } label: {
            Image(systemName: d < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 96)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(d < 0 ? L("Previous") : L("Next"))
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .animation(.easeOut(duration: 0.15), value: shown)
    }

    /// Transform that puts the fitted photo onto the thumbnail's frame at t = 0.
    func hero(for item: PhotoItem) -> (scale: CGFloat, offset: CGSize, opacity: CGFloat, mask: CGRect?, radius: CGFloat) {
        let size = item.thumbnail?.size ?? lib.cachedFull(item)?.size
        guard let src = heroRect, let size, bounds.width > 0 else {
            // 没有缩略图位置（键盘打开、缩略图在屏幕外）：轻微缩放 + 淡入淡出
            return (0.94 + 0.06 * t, .zero, t, nil, 0)
        }
        let area = contentArea
        let full = fit(size, in: area.insetBy(dx: Self.hInset, dy: Self.vInset))
        guard full.width > 0 else { return (1, .zero, t, nil, 0) }
        // 方形缩略图是裁切填满的：照片要放大到填满格子，再用裁剪框裁成格子的形状
        let square = !state.aspectGrid
        let s0 = square ? max(src.width / full.width, src.height / full.height) : src.width / full.width
        let dx = src.midX - full.midX, dy = src.midY - full.midY
        // 裁剪框从缩略图格子（带同样的圆角）逐渐展开到整个查看区域；坐标是查看器自身的坐标
        let local = CGRect(origin: .zero, size: area.size)
        let cell = src.offsetBy(dx: -area.minX, dy: -area.minY)
        let mask = CGRect(x: cell.minX + (local.minX - cell.minX) * t,
                          y: cell.minY + (local.minY - cell.minY) * t,
                          width: cell.width + (local.width - cell.width) * t,
                          height: cell.height + (local.height - cell.height) * t)
        let r0: CGFloat = square ? 0 : 6
        return (s0 + (1 - s0) * t, CGSize(width: dx * (1 - t), height: dy * (1 - t)), 1, mask, r0 * (1 - t))
    }

    /// Shrink back into the thumbnail (or fade), then really close.
    func animateClose() {
        guard let o = state.openedID else { return }
        livePlaying = false
        zoomModel.zoom = 1
        offset = .zero
        // 缩回去的那张缩略图不完整可见时，先把网格滚到刚好完整露出，等布局更新后再缩回
        if state.revealCellIfNeeded(o) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { shrink(into: o) }
        } else {
            shrink(into: o)
        }
    }

    private func shrink(into o: ObjectIdentifier) {
        heroRect = state.cellFrame(o)
        // 平滑曲线、完全停下后才收尾：最后一帧照片正好和缩略图重合，再把缩略图换回来
        withAnimation(Self.closeAnimation, completionCriteria: .removed) {
            t = 0
        } completion: {
            state.finishClose()
        }
    }

    /// Two-finger scroll / mouse wheel pans the zoomed photo.
    func installScroll() {
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            // 返回动画进行中（包括之前的惯性滚动）不让网格滚动，否则缩回去的位置会对不上
            if state.closing { return nil }
            guard zoomModel.zoom > 1, state.openedID != nil else { return e }
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 10
            offset.width += e.scrollingDeltaX * k
            offset.height += e.scrollingDeltaY * k
            return nil
        }
    }

    /// Current photo first, then its neighbours (original resolution is large, so only ±1).
    func prefetch() {
        guard let o = state.openedID, let cur = state.visible.firstIndex(where: { $0.id == o }) else { return }
        let items = state.visible
        lib.prepareFull(items[cur], urgent: true)
        if let v = lib.liveVideo(for: items[cur]) { lib.download(v) }
        for d in [1, -1] {
            let n = cur + d
            if n >= 0 && n < items.count && !items[n].isVideo { lib.prepareFull(items[n], urgent: false) }
        }
    }
}

/// Toolbar zoom slider, like the one in Photos.
struct ZoomSlider: View {
    @EnvironmentObject var model: ZoomModel

    var body: some View {
        ToolbarSlider(value: Binding(get: { Double(log2(model.zoom)) },
                                     set: { model.zoom = Zoom.clamp(pow(2, CGFloat($0))) }),
                      range: 0...Double(log2(Zoom.max)),
                      minus: { withAnimation(.easeOut(duration: 0.15)) { model.zoom = Zoom.clamp(model.zoom / 1.5) } },
                      plus: { withAnimation(.easeOut(duration: 0.15)) { model.zoom = Zoom.clamp(model.zoom * 1.5) } })
            .help(L("Zoom (⌘+ / ⌘− / ⌘0, pinch, or double-click)"))
    }
}

/// "−  ——o——  +" slider sized like the ones in Photos' toolbar: mini slider, small light glyphs.
struct ToolbarSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let minus: () -> Void
    let plus: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            glyph("minus", action: minus)
            Slider(value: $value, in: range)
                .controlSize(.mini)
                .tint(Color(nsColor: .quaternaryLabelColor))   // 轨道统一浅灰，不用蓝色填充
                .frame(width: 120)
            glyph("plus", action: plus)
        }
        .padding(.horizontal, 6)
    }

    func glyph(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: 14, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "LIVE" badge on the photo's corner: hover to play the motion part, like Photos.
struct LiveBadge: View {
    @ObservedObject var video: PhotoItem
    @Binding var playing: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "livephoto")
            Text("LIVE")
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.ultraThinMaterial, in: Capsule())
        .opacity(video.localURL == nil ? 0.5 : 1)
        .onHover { if $0 && video.localURL != nil { playing = true } }
        .onTapGesture { if video.localURL != nil { playing = true } }
        .padding(10)
    }
}

struct FullView: View {
    @EnvironmentObject var lib: Library
    @ObservedObject var item: PhotoItem
    let live: PhotoItem?
    @Binding var livePlaying: Bool
    @Binding var zoom: CGFloat
    @Binding var offset: CGSize
    let hdr: Bool
    let closing: Bool
    let close: () -> Void
    @State private var image: NSImage?
    @State private var player: AVPlayer?
    @State private var showSpinner = false
    // 手势状态
    @State private var pressStart: Date?
    @State private var holding = false
    @State private var moved = false
    @State private var dragBase: CGSize = .zero
    // 捏合时只改这里（局部状态），松手才写回共享的缩放值，避免每一帧刷新整个窗口
    @State private var pinch: CGFloat = 1
    @State private var pinchStartOffset: CGSize?
    @State private var pinchAnchor: CGSize = .zero
    /// Zoom actually shown right now (committed zoom × live pinch).
    var z: CGFloat { Zoom.clamp(zoom * pinch) }
    @State private var container: CGSize = .zero

    init(item: PhotoItem, image: NSImage?, live: PhotoItem?, livePlaying: Binding<Bool>,
         zoom: Binding<CGFloat>, offset: Binding<CGSize>, hdr: Bool, closing: Bool = false, close: @escaping () -> Void) {
        self.item = item
        self.live = live
        self.hdr = hdr
        self.closing = closing
        self.close = close
        _livePlaying = livePlaying
        _zoom = zoom
        _offset = offset
        _image = State(initialValue: image)
    }

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)   // AVKit 会自动按 HDR（杜比视界 / HLG）播放
                    .padding(.horizontal, Viewer.hInset).padding(.vertical, Viewer.vInset)
            } else {
                GeometryReader { geo in
                    still
                        .frame(width: geo.size.width, height: geo.size.height)
                        .onAppear {
                            container = geo.size
                            if Library.debug {
                                // 照片在窗口里的实际位置（全局坐标，y 从窗口内容顶部算起）
                                let g = geo.frame(in: .global)
                                let f = fitted
                                let img = CGRect(x: g.midX - f.width / 2, y: g.midY - f.height / 2, width: f.width, height: f.height)
                                NSLog("photo container=%@ image=%@", NSStringFromRect(g), NSStringFromRect(img))
                            }
                        }
                        .onChange(of: geo.size) { container = geo.size; offset = clamped(offset) }
                }
                .clipped()
            }
            if showSpinner && image == nil && player == nil && item.error == nil {
                ProgressView().controlSize(.large)
            }
            if let err = item.error {
                Text(verbatim: err).foregroundStyle(.red).padding().background(.regularMaterial)
            }
        }
        .onAppear {
            if image == nil { lib.prepareFull(item, urgent: true) }
        }
        .task {
            // 只有真的慢（>300ms）才显示转圈，避免一闪而过
            try? await Task.sleep(for: .milliseconds(300))
            showSpinner = true
        }
        .onChange(of: item.fullReady) {
            // 原图解码完成，或者切换了「显示 HDR」（缓存已清空，会重新解码）
            if let c = lib.cachedFull(item) { image = c } else if !item.isVideo { lib.prepareFull(item, urgent: true) }
        }
        .onChange(of: zoom) { offset = clamped(offset) }
        .onChange(of: offset) {
            let c = clamped(offset)
            if c != offset { offset = c }
        }
        .task(id: item.localURL) {
            guard item.isVideo, let url = item.localURL else { return }
            let p = AVPlayer(url: url)
            player = p
            p.play()
        }
        .onDisappear { player?.pause() }
    }

    /// Size of the image when fitted into the container (zoom = 1), leaving the margin around it.
    var fitted: CGSize {
        let w = container.width - 2 * Viewer.hInset, h = container.height - 2 * Viewer.vInset
        guard let img = image ?? item.thumbnail, img.size.width > 0, img.size.height > 0,
              w > 0, h > 0 else { return container }
        let s = min(w / img.size.width, h / img.size.height)
        return CGSize(width: img.size.width * s, height: img.size.height * s)
    }

    /// How much of the fitted photo's top edge is under the toolbar. The viewer reaches up into the
    /// toolbar's empty band (Viewer.toolbarPad), which is opaque while the info panel is open; a tall
    /// photo starts inside it, so corner badges are moved down by this much to stay clear of it.
    var hiddenTop: CGFloat {
        max(0, Viewer.toolbarPad - (container.height - fitted.height) / 2)
    }

    /// Keep the zoomed image covering the view: no panning past its edges.
    func clamped(_ o: CGSize) -> CGSize {
        let f = fitted
        let mx = max(0, (f.width * z - container.width) / 2)
        let my = max(0, (f.height * z - container.height) / 2)
        return CGSize(width: min(max(o.width, -mx), mx), height: min(max(o.height, -my), my))
    }

    @ViewBuilder var still: some View {
        if let shown = image ?? item.thumbnail {   // 原图到之前先用缩略图顶上
            Image(nsImage: shown)
                .resizable()
                .interpolation(.high)
                .allowedDynamicRange(hdr ? .high : .standard)   // HDR 照片在支持 HDR 的屏幕上显示真正的高光
                .scaledToFit()
                .overlay {
                    if livePlaying, let live {
                        LivePlayer(video: live) { if !holding { livePlaying = false } }
                            .allowsHitTesting(false)
                            // 和 iPhone 相册一样：开始时很快淡入，播完后柔和地淡回静态原图
                            .transition(.asymmetric(
                                insertion: .identity,   // 淡入由播放层自己在第一帧就绪后完成
                                removal: .opacity.animation(.easeInOut(duration: 0.35))))
                    }
                }
                .overlay(alignment: .topLeading) {
                    // 返回时先淡出「实况」角标，缩略图上的小图标会随交叉淡化出现
                    if let live, z <= 1, !closing {
                        LiveBadge(video: live, playing: $livePlaying)
                            .padding(.top, hiddenTop)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: closing)
                // 照片四周留白放在照片自身上：放大时留白跟着一起放大、移出画面，布局始终不变
                .padding(.horizontal, Viewer.hInset).padding(.vertical, Viewer.vInset)
                .scaleEffect(z)
                .offset(offset)
                .contentShape(Rectangle())
                .gesture(pointerGesture)
                .simultaneousGesture(pinchGesture)
        }
    }

    // 单击：返回（稍等一下，看是不是双击）；双击：放大到点击位置 / 恢复；
    // 放大时拖动：平移；实况照片按住：播放。
    var pointerGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if pressStart == nil {
                    let t = Date()
                    pressStart = t
                    moved = false
                    dragBase = offset
                    if live != nil {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            if pressStart == t && !moved { holding = true; livePlaying = true }
                        }
                    }
                }
                if hypot(v.translation.width, v.translation.height) > 4 { moved = true }
                if moved && z > 1 && !holding {
                    offset = clamped(CGSize(width: dragBase.width + v.translation.width,
                                            height: dragBase.height + v.translation.height))
                }
            }
            .onEnded { v in
                defer { pressStart = nil; holding = false; moved = false }
                if holding { livePlaying = false; return }
                if moved { return }
                if NSEvent.modifierFlags.contains(.control) { return }   // ⌃-点击 = 右键菜单
                // 单击直接返回，不等双击（大图不用双击缩放：⌘+ / ⌘−、双指捏合、缩放滑块都能缩放）
                close()
            }
    }

    var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if pinchStartOffset == nil {
                    pinchStartOffset = offset
                    // 手指所在的点（相对照片中心、未缩放的坐标），缩放时让它保持在手指下面
                    pinchAnchor = CGSize(width: (v.startAnchor.x - 0.5) * container.width,
                                         height: (v.startAnchor.y - 0.5) * container.height)
                }
                let z0 = zoom
                pinch = Zoom.clamp(z0 * v.magnification) / z0
                let o = pinchStartOffset ?? .zero
                offset = clamped(CGSize(width: o.width + pinchAnchor.width * (z0 - z),
                                        height: o.height + pinchAnchor.height * (z0 - z)))
            }
            .onEnded { _ in
                let final = z
                pinch = 1
                pinchStartOffset = nil
                zoom = final          // 松手时才提交
                offset = clamped(offset)
            }
    }
}

/// Plays a Live Photo's video once, without controls, letterboxed like the still.
/// Stays fully transparent until the first video frame can be shown, so there's never a black flash:
/// the still photo stays visible underneath until then.
struct LivePlayer: NSViewRepresentable {
    @ObservedObject var video: PhotoItem
    let finished: () -> Void

    func makeNSView(context: Context) -> LivePlayerView {
        let v = LivePlayerView()
        v.onFinish = finished
        if let url = video.localURL { v.load(url) }
        return v
    }

    func updateNSView(_ v: LivePlayerView, context: Context) {
        v.onFinish = finished
        if v.player == nil, let url = video.localURL { v.load(url) }
    }

    static func dismantleNSView(_ v: LivePlayerView, coordinator: ()) { v.stop() }
}

final class LivePlayerView: NSView {
    let playerLayer = AVPlayerLayer()
    private(set) var player: AVPlayer?
    var onFinish: (() -> Void)?
    private var readyObservation: NSKeyValueObservation?
    private var endObserver: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = .clear
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = .clear
        playerLayer.opacity = 0                     // 第一帧出来之前完全透明（下面是静态原图）
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func load(_ url: URL) {
        let p = AVPlayer(url: url)
        player = p
        playerLayer.player = p
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main) { [weak self] _ in
            self?.onFinish?()
        }
        // 第一帧可以显示了：淡入，然后开始播放
        readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { self?.reveal() }
        }
    }

    private func reveal() {
        guard playerLayer.opacity == 0, let player else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.12
        playerLayer.add(fade, forKey: "fadeIn")
        playerLayer.opacity = 1
        player.play()
    }

    func stop() {
        player?.pause()
        readyObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var library: Library?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { library?.stop() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard #available(macOS 27, *) else { return }
        // macOS 27 hides menu item images by default; ours are picked to be useful, so keep them visible.
        // SwiftUI builds the menus (and context menus) itself, so mark items as they're added and when a menu opens.
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { n in
            guard let menu = n.object as? NSMenu, let i = n.userInfo?["NSMenuItemIndex"] as? Int, i < menu.items.count else { return }
            Self.showImages(menu.items[i])
        }
        nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { n in
            (n.object as? NSMenu)?.items.forEach(Self.showImages)
        }
        NSApp.mainMenu?.items.forEach(Self.showImages)
    }

    /// Sets NSMenuItem.preferredImageVisibility (macOS 27) to .visible (1) if it's still .automatic (0).
    /// Through KVC so it also compiles with the macOS 26 SDK the release builds use.
    private static func showImages(_ item: NSMenuItem) {
        let key = "preferredImageVisibility"
        if item.image != nil, item.responds(to: NSSelectorFromString("setPreferredImageVisibility:")),
           (item.value(forKey: key) as? Int) == 0 {
            item.setValue(1, forKey: key)
        }
        item.submenu?.items.forEach(showImages)
    }
}

struct LightboxApp: App {   // entry point lives in CLI.swift (Main)
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var lib: Library
    @StateObject private var state: AppState

    init() {
        let l = Library()
        _lib = StateObject(wrappedValue: l)
        _state = StateObject(wrappedValue: AppState(lib: l))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(lib)
                .environmentObject(state)
                .environmentObject(state.zoomModel)
                .onAppear {
                    delegate.library = lib
                    lib.start()
                }
                .modifier(VisionDebugAutoOpen())
        }
        .defaultSize(width: 1200, height: 780)
        .commands { AppCommands(state: state, zoom: state.zoomModel) }
        Window("Vision Debugger", id: "vision-debug") {
            VisionDebuggerWindow()
                .environmentObject(lib)
                .environmentObject(state)
        }
        .defaultSize(width: 1200, height: 760)
    }
}

/// Aspect-fit a size into a rect (centered).
func fit(_ size: CGSize, in r: CGRect) -> CGRect {
    guard size.width > 0, size.height > 0 else { return r }
    let s = min(r.width / size.width, r.height / size.height)
    let w = size.width * s, h = size.height * s
    return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
}

/// Turn off the toolbar's scroll-edge blur over the grid while a photo is open (macOS 26+).
struct TopEdgeEffect: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.scrollEdgeEffectHidden(hidden, for: .top)
        } else {
            content
        }
    }
}

/// Fades the shrinking photo out only in the last part of the close animation (t < 0.35),
/// driven frame by frame by the animated progress t (a plain opacity would fade linearly all the way).
struct HeroFade: ViewModifier, Animatable {
    var t: CGFloat
    let active: Bool
    var animatableData: CGFloat {
        get { t }
        set { t = newValue }
    }
    func body(content: Content) -> some View {
        content.opacity(active ? min(1, max(0, t / 0.35)) : 1)
    }
}
