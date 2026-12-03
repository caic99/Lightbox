// 信息面板的工具栏分隔：SwiftUI 只给边栏加了 NSTrackingSeparatorToolbarItem，信息面板没有，
// 所以右侧按钮总在整个窗口的最右边（信息面板上方）。这里给信息面板的分栏也加一个原生的跟踪分隔符，
// 分隔符之前的按钮停在照片区域的右边缘，打开 / 关闭信息面板、拖动面板宽度时都跟着走。

import AppKit

final class InspectorToolbarSeparator: NSObject, NSToolbarDelegate {
    static let id = NSToolbarItem.Identifier("lightbox.inspectorSeparator")

    private weak var window: NSWindow?
    private weak var base: NSToolbarDelegate?   // SwiftUI 自己的 delegate，其余一切都交给它
    private var observers: [NSObjectProtocol] = []
    private var pending = false

    init(window: NSWindow) {
        self.window = window
        super.init()
        let nc = NotificationCenter.default
        for name in [NSToolbar.willAddItemNotification, NSToolbar.didRemoveItemNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let self, (n.object as? NSToolbar) === self.window?.toolbar else { return }
                self.scheduleEnsure()
            })
        }
        ensure()
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// SwiftUI 改工具栏（网格 ↔ 大图）后再检查一次：分隔符要在最后，后面不能有别的按钮。
    func scheduleEnsure() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.ensure()
        }
    }

    func ensure() {
        guard let tb = window?.toolbar, inspectorSplit() != nil else { return }
        if tb.delegate !== self {
            base = tb.delegate
            tb.delegate = self
        }
        let ids = tb.items.map(\.itemIdentifier)
        if ids.last == Self.id { return }
        if let i = ids.firstIndex(of: Self.id) { tb.removeItem(at: i) }
        tb.insertItem(withItemIdentifier: Self.id, at: tb.items.count)
    }

    /// The inspector's split view item (SwiftUI's own NSSplitViewController owns it).
    var inspectorItem: NSSplitViewItem? {
        (inspectorSplit()?.delegate as? NSSplitViewController)?.splitViewItems.last
    }

    /// Width of the inspector pane, also while it is collapsed: the split view keeps it and gives it
    /// back when the pane opens again. Nil before the pane has ever been laid out.
    var paneWidth: CGFloat? {
        guard let w = inspectorSplit()?.arrangedSubviews.last?.frame.width, w > 0 else { return nil }
        return w
    }

    /// Current width of the inspector pane, if it is showing.
    var inspectorWidth: CGFloat? {
        guard let pane = inspectorSplit()?.arrangedSubviews.last, !pane.isHidden, pane.frame.width > 0 else { return nil }
        return pane.frame.width
    }

    /// The split view whose last pane is the inspector: the one nested inside the sidebar split view.
    func inspectorSplit() -> NSSplitView? {
        guard let root = window?.contentView else { return nil }
        var found: [NSSplitView] = []
        func walk(_ v: NSView) {
            if let s = v as? NSSplitView { found.append(s) }
            v.subviews.forEach(walk)
        }
        walk(root)
        return found.count >= 2 ? found[1] : nil
    }

    // MARK: NSToolbarDelegate — our item, everything else forwarded to SwiftUI

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == Self.id, let split = inspectorSplit() {
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split,
                                                  dividerIndex: max(0, split.arrangedSubviews.count - 2))
        }
        return base?.toolbar?(toolbar, itemForItemIdentifier: id, willBeInsertedIntoToolbar: flag)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        (base?.toolbarDefaultItemIdentifiers?(toolbar) ?? []) + [Self.id]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        (base?.toolbarAllowedItemIdentifiers?(toolbar) ?? []) + [Self.id]
    }

    override func responds(to sel: Selector!) -> Bool {
        super.responds(to: sel) || (base?.responds(to: sel) ?? false)
    }

    override func forwardingTarget(for sel: Selector!) -> Any? {
        base?.responds(to: sel) == true ? base : nil
    }
}

