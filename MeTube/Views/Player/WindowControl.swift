#if os(macOS)
import AppKit

/// Full screen on the Mac uses the app's own window, so the system transition is used.
@MainActor
enum WindowControl {
    /// The app's window: the key or main one, or (when another app is in front, so there is neither)
    /// its ordinary window. Without that last case, leaving full screen while KoTube was in the
    /// background (a video ending on a second display) left the window full screen showing the page.
    static var keyWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
    }

    static var isFullScreen: Bool { keyWindow?.styleMask.contains(.fullScreen) ?? false }

    private static var sidebarWidth: CGFloat?

    /// Closes or opens the sidebar at once (the split view otherwise answers a layout later, with its slide).
    @discardableResult
    static func setSidebar(hidden: Bool) -> Bool {
        func splitView(in view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView, split.delegate is NSSplitViewController { return split }
            for subview in view.subviews { if let found = splitView(in: subview) { return found } }
            return nil
        }
        guard let window = keyWindow, let content = window.contentView, let split = splitView(in: content),
              let item = (split.delegate as? NSSplitViewController)?.splitViewItems.first, item.behavior == .sidebar else { return false }
        guard item.isCollapsed != hidden else { return true }
        if hidden { sidebarWidth = item.viewController.view.frame.width }
        let frame = window.frame
        item.isCollapsed = hidden
        // As wide as it was (it comes back at its narrowest otherwise).
        if !hidden, let sidebarWidth { split.setPosition(sidebarWidth, ofDividerAt: 0) }
        // The page gives up the room: the window never grows for it.
        if window.frame != frame { window.setFrame(frame, display: false) }
        return true
    }

    static func setFullScreen(_ on: Bool) {
        guard let window = keyWindow, on != window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
    }
}
#endif
