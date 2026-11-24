import AppKit
import SwiftData
import SwiftUI

@main
struct NativeTubeApp: App {
    private let container = LibraryStore.makeContainer()
    @State private var feed = FeedModel()
    @State private var appState = AppState()

    init() {
        if EngineCheck.isRequested { EngineCheck.runAndExit() }
        // Needed when launched as a bare executable (`swift run`) rather than from the .app bundle.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate() }
        YouTubeEngine.shared.start()
    }

    var body: some Scene {
        WindowGroup("NativeTube") {
            RootView()
                .frame(minWidth: 820, minHeight: 520)
                .environment(feed)
                .environment(appState)
        }
        .modelContainer(container)
        .defaultSize(width: 1360, height: 860)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .importExport) {
                Button("Import from FreeTube…") { appState.importFromFreeTube(into: container.mainContext) }
            }
        }
    }
}

/// App-wide UI state that isn't tied to one screen.
@MainActor @Observable
final class AppState {
    var alert: AlertMessage?

    struct AlertMessage: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    func importFromFreeTube(into context: ModelContext) {
        do {
            let result = try FreeTubeImporter.run(into: context)
            alert = AlertMessage(title: "Import complete", message: result.summary)
        } catch {
            alert = AlertMessage(title: "Import failed", message: error.localizedDescription)
        }
    }
}
