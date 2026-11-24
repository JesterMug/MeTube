#if os(macOS)
import AppKit

/// Full screen on the Mac uses the app's own window, so the system transition is used.
@MainActor
enum WindowControl {
    static var keyWindow: NSWindow? { NSApp.keyWindow ?? NSApp.mainWindow }

    static var isFullScreen: Bool { keyWindow?.styleMask.contains(.fullScreen) ?? false }

    static func setFullScreen(_ on: Bool) {
        guard let window = keyWindow, on != window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
    }
}
#endif
