// 菜单栏：不常用的选项放在这里（文件 / 编辑 / 显示），工具栏只留常用按钮。

import SwiftUI
import AppKit

struct AppCommands: Commands {
    @ObservedObject var state: AppState
    @ObservedObject var zoom: ZoomModel

    var body: some Commands {
        SidebarCommands()


        // 文件
        CommandGroup(replacing: .newItem) {}
        CommandGroup(after: .newItem) {
            Button("Export…", systemImage: "square.and.arrow.down.on.square") { state.export(state.targets) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(state.targets.isEmpty)
            Button("Save to Downloads", systemImage: "arrow.down.circle") { state.saveToDownloads(state.targets) }
                .keyboardShortcut("s")
                .disabled(state.targets.isEmpty)
            Button("Share…", systemImage: "square.and.arrow.up") { state.share(state.targets) }
                .disabled(state.targets.isEmpty)
        }

        // 编辑：拷贝 / 全选作用于照片；在文本框里时交给文本框
        CommandGroup(replacing: .pasteboard) {
            Button("Cut", systemImage: "scissors") { send(#selector(NSText.cut(_:))) }
                .keyboardShortcut("x")
                .disabled(!editingText)
            Button("Copy", systemImage: "doc.on.doc") {
                if editingText { send(#selector(NSText.copy(_:))) } else { state.copy(state.targets) }
            }
            .keyboardShortcut("c")
            Button("Paste", systemImage: "doc.on.clipboard") { send(#selector(NSText.paste(_:))) }
                .keyboardShortcut("v")
                .disabled(!editingText)
            Divider()
            Button("Select All") {
                if editingText { send(#selector(NSText.selectAll(_:))) } else { state.selectAll() }
            }
            .keyboardShortcut("a")
            Button("Deselect All") { state.deselectAll() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(state.selection.isEmpty)
        }

        // 显示
        CommandGroup(before: .sidebar) {
            ForEach(Grouping.allCases, id: \.self) { g in
                Toggle(g.title, isOn: Binding(get: { state.grouping == g }, set: { if $0 { state.grouping = g } }))
                    .keyboardShortcut(g.shortcut)
            }
            Divider()
            Toggle("Show Thumbnails as Squares", isOn: Binding(get: { !state.aspectGrid }, set: { v in withAnimation(AppState.aspectAnimation) { state.aspectGrid = !v } }))
            Toggle("Show Edited Versions Only", isOn: $state.hideEditedOriginals)
            Toggle("Show HDR", isOn: Binding(get: { state.hdrEnabled }, set: { state.hdrEnabled = $0 }))
                .disabled(!Library.screenSupportsHDR)
            Divider()
            Button("Zoom In", systemImage: "plus.magnifyingglass") { state.zoomIn() }
                .keyboardShortcut("+")
                .disabled(state.opened == nil ? !state.canGridZoomIn : state.opened?.isVideo == true)
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { state.zoomOut() }
                .keyboardShortcut("-")
                .disabled(state.opened == nil ? !state.canGridZoomOut : zoom.zoom <= 1)
            Button("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") { state.zoomToFit() }
                .keyboardShortcut("0")
                .disabled(state.opened == nil || zoom.zoom <= 1)
            Divider()
            Button(state.showInfo ? "Hide Info" : "Show Info") { state.toggleInfo() }
                .keyboardShortcut("i")
            Divider()
            OpenVisionDebuggerButton()
            Divider()
        }
    }

    private var editingText: Bool { NSApp.keyWindow?.firstResponder is NSText }
    private func send(_ action: Selector) { NSApp.sendAction(action, to: nil, from: nil) }
}
