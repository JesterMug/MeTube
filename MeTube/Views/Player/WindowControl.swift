#if os(macOS)
import AppKit

/// Window-level pieces of theatre mode and full screen on the Mac: collapsing the sidebar with its
/// native animation, and full screen on the app's own window (so the system transition is used).
@MainActor
enum WindowControl {
    static var keyWindow: NSWindow? { NSApp.keyWindow ?? NSApp.mainWindow }

    static var isFullScreen: Bool { keyWindow?.styleMask.contains(.fullScreen) ?? false }

    static func setFullScreen(_ on: Bool) {
        guard let window = keyWindow, on != window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
    }

    /// Collapses or restores the sidebar. Returns whether it was collapsed before, so callers can put it back.
    @discardableResult
    static func setSidebarCollapsed(_ collapsed: Bool) -> Bool {
        guard let item = sidebarItem() else { return false }
        let wasCollapsed = item.isCollapsed
        if wasCollapsed != collapsed { item.animator().isCollapsed = collapsed }
        return wasCollapsed
    }

    private static func sidebarItem() -> NSSplitViewItem? {
        func search(_ controller: NSViewController?) -> NSSplitViewItem? {
            guard let controller else { return nil }
            if let split = controller as? NSSplitViewController,
               let item = split.splitViewItems.first(where: { $0.behavior == .sidebar }) {
                return item
            }
            for child in controller.children {
                if let found = search(child) { return found }
            }
            return nil
        }
        if let found = search(keyWindow?.contentViewController) { return found }
        // SwiftUI may host the split view without exposing its controller as a child; find it by view.
        func searchViews(_ view: NSView?) -> NSSplitViewItem? {
            guard let view else { return nil }
            if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController,
               let item = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) ?? controller.splitViewItems.first {
                return item
            }
            for subview in view.subviews {
                if let found = searchViews(subview) { return found }
            }
            return nil
        }
        return searchViews(keyWindow?.contentView)
    }
}
#endif
