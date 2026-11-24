import AppKit
import SwiftUI

@main
struct NativeTubeApp: App {
    init() {
        // Needed when launched as a bare executable (`swift run`) rather than from the .app bundle.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate() }
        try? YouTubeEngine.shared.start()
    }

    var body: some Scene {
        WindowGroup("NativeTube") {
            RootView()
                .frame(minWidth: 720, minHeight: 480)
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified)
    }
}
