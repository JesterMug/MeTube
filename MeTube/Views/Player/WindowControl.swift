#if os(macOS)
import AppKit

/// Full screen on the Mac uses the app's own window, so the system transition is used.
@MainActor
enum WindowControl {
    /// The app's window: the key or main one, or (when another app is in front, so there is neither)
    /// its ordinary window. Without that last case, leaving full screen while KoTube was in the
    /// background (a video ending on a second display) left the window full screen showing the page.
    static var keyWindow: NSWindow? {
        // (A popover can have the keys, and is no window to type in or to put in full screen.)
        NSApp.keyWindow.flatMap { $0.canBecomeMain ? $0 : nil } ?? NSApp.mainWindow
            ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
    }

    #if DEBUG
    /// The video whose player last took the keys (`--demo-timeline gone`).
    static var keysTakenFor: String?
    #endif

    /// Something is being typed in the window: the player leaves the keys where they are. (Not in a sheet
    /// over it: Go To is on its way out as the video it chose opens.)
    static var isTyping: Bool {
        guard let window = keyWindow, window.sheetParent == nil else { return false }
        return (window.firstResponder as? NSTextView)?.isEditable == true
    }

    static var isFullScreen: Bool { keyWindow?.styleMask.contains(.fullScreen) ?? false }

    static func setFullScreen(_ on: Bool) {
        guard let window = keyWindow, on != window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
    }
}
#endif
