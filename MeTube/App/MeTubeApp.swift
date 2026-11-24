import AVFoundation
import CoreData
import SwiftData
import SwiftUI

@main
struct MeTubeApp: App {
    private let container = LibraryStore.makeContainer()
    @State private var feed = FeedModel()
    @State private var appState = AppState()

    init() {
        if EngineCheck.isRequested { EngineCheck.runAndExit() }
        #if os(iOS) || os(tvOS)
        // Plays with the silent switch on and keeps audio going in Picture in Picture.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
        YouTubeEngine.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                #if os(macOS)
                .frame(minWidth: 860, minHeight: 560)
                #endif
                .environment(feed)
                .environment(appState)
                .task { await watchForSyncedChanges() }
                .task { await SharePlayModel.shared.observeSessions() }
                .task { EngineUpdater.shared.start() }
        }
        .modelContainer(container)
        #if os(macOS)
        .defaultSize(width: 1380, height: 880)
        .commands {
            // Every toolbar action is also reachable from the menu bar (HIG: toolbars).
            CommandGroup(after: .newItem) {
                Button("New Playlist…") { appState.requestNewPlaylist(adding: nil) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandMenu("Library") {
                Button("Go To…") { appState.showPalette = true }
                    .keyboardShortcut("k")
                Divider()
                Button("Refresh Subscriptions") { appState.requestFeedRefresh() }
                    .keyboardShortcut("r")
                Divider()
                Button("Import from FreeTube…") { appState.importFromFreeTube(into: container.mainContext) }
            }
            // Single-key shortcuts (Space, J/K/L, arrows) work on the watch page itself; menu items use
            // modifiers so they never steal keys from the search field.
            CommandMenu("Playback") {
                Button("Play/Pause") { PlaybackSession.current?.togglePlayPause() }
                    .keyboardShortcut("k", modifiers: [.command, .option])
                Divider()
                Button("Back 10 Seconds") { PlaybackSession.current?.skip(by: -10) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("Forward 10 Seconds") { PlaybackSession.current?.skip(by: 10) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Previous Chapter") { PlaybackSession.current?.previousChapter() }
                    .keyboardShortcut("[", modifiers: [.command, .option])
                Button("Next Chapter") { PlaybackSession.current?.nextChapter() }
                    .keyboardShortcut("]", modifiers: [.command, .option])
                Divider()
                Button("Faster") { PlaybackSession.current?.changeSpeed(by: 1) }
                    .keyboardShortcut(".", modifiers: [.command, .option])
                Button("Slower") { PlaybackSession.current?.changeSpeed(by: -1) }
                    .keyboardShortcut(",", modifiers: [.command, .option])
            }
        }
        #endif
        #if os(macOS)
        Settings {
            SettingsView()
                .modelContainer(container)
        }
        #endif
    }

    /// Merge duplicate channels/videos now and whenever iCloud brings in changes from another device.
    @MainActor
    private func watchForSyncedChanges() async {
        LibraryStore.mergeDuplicates(in: container.mainContext)
        guard LibraryStore.isSyncing else { return }
        for await _ in NotificationCenter.default.notifications(named: .NSPersistentStoreRemoteChange) {
            try? await Task.sleep(for: .seconds(2))   // let a burst of imports settle
            LibraryStore.mergeDuplicates(in: container.mainContext)
        }
    }
}

/// App-wide UI state that isn't tied to one screen.
@MainActor @Observable
final class AppState {
    var alert: AlertMessage?
    /// Incremented by the menu command; FeedView refreshes when it changes.
    private(set) var feedRefreshRequests = 0

    struct AlertMessage: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    func requestFeedRefresh() { feedRefreshRequests += 1 }

    /// ⌘K command palette.
    var showPalette = false
    /// A query for the Search tab to run (set by the palette).
    private(set) var searchRequest: (query: String, serial: Int)?
    func requestSearch(_ query: String) { searchRequest = (query, (searchRequest?.serial ?? 0) + 1) }

    /// Shows the "New Playlist" prompt; the video, if any, goes into the new playlist.
    var newPlaylistPrompt = false
    private(set) var newPlaylistVideo: VideoSummary?
    func requestNewPlaylist(adding video: VideoSummary?) {
        newPlaylistVideo = video
        newPlaylistPrompt = true
    }

    #if os(macOS)
    func importFromFreeTube(into context: ModelContext) {
        do {
            let result = try FreeTubeImporter.run(into: context)
            alert = AlertMessage(title: "Import Complete", message: result.summary)
        } catch {
            alert = AlertMessage(title: "Import Failed", message: error.localizedDescription)
        }
    }
    #endif
}
