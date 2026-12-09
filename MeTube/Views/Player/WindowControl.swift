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

    static func setFullScreen(_ on: Bool) {
        guard let window = keyWindow, on != window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
    }
}
#endif
