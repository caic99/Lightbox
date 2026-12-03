// 信息面板的内容，以及拿到主窗口（用来在显示信息时加宽窗口）的小工具。

import SwiftUI
import AppKit

/// Reports the hosting NSWindow of a SwiftUI view.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = Reporter()
        v.onWindow = onWindow
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Reporter: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}

/// What the info panel shows: the open photo, the single selected one, or else the last one shown.
struct InfoWindowContent: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var lib: Library

    var body: some View {
        Group {
            if let item = state.infoItem {
                InfoPanel(item: item, live: lib.liveVideo(for: item), original: lib.original(of: item))
                    .id(item.id)
            } else {
                ContentUnavailableView("No Selection", systemImage: "info.circle")
            }
        }
        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
        // 不用检查器默认的灰色背景，和照片区域一样用内容背景色（深色模式自动变深）
        .background(Color(nsColor: .controlBackgroundColor).ignoresSafeArea())
    }
}
