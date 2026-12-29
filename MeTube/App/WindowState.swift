import SwiftUI

/// What the library is busy with: one for the app, whichever window asked for it (an import is under way
/// for all of them, and two can't run at once).
@MainActor @Observable
final class LibraryActivity {
    static let shared = LibraryActivity()
    var work: String?
    var progress: Double?
    var titles: (done: Int, total: Int)?
}

/// Gives a window an `AppState` of its own: its palette, alerts, theatre and full screen are that
/// window's, not every window's.
struct OwnWindowState: ViewModifier {
    @State private var appState = AppState()
    #if os(macOS)
    @Environment(\.appearsActive) private var isInFront
    #else
    @Environment(\.scenePhase) private var scenePhase
    private var isInFront: Bool { scenePhase == .active }
    #endif
    private static var reportedOpenProblem = false

    func body(content: Content) -> some View {
        content
            .environment(appState)
            .onChange(of: isInFront, initial: true) { _, front in if front { AppState.front = appState } }
            .onDisappear { if AppState.front === appState { AppState.front = nil } }
            .task {
                // The library couldn't be opened as it was: say so, once, now the window is up.
                if let problem = LibraryStore.openProblem, !Self.reportedOpenProblem {
                    Self.reportedOpenProblem = true
                    appState.alert = .init(title: problem.title, message: problem.message)
                }
            }
    }
}

#if os(macOS)
/// When the system can't bring back the window it saved (an update changed what's in it), it opens none
/// at all, on every launch. So the first time KoTube comes to the front with no window, one is opened.
/// (Not at launch itself: a shortcut can start KoTube in the background, where a window isn't wanted.)
@MainActor
enum SavedWindows {
    static var open: (() -> Void)?

    static func openOneIfNoneCameBack() {
        Task {
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification).map({ _ in () }) {
                // (A moment for a window on its way.)
                try? await Task.sleep(for: .milliseconds(400))
                if !NSApp.windows.contains(where: { $0.canBecomeMain || $0.isMiniaturized }) { open?() }
                break
            }
        }
    }
}

/// The Settings window, which speaks through the window it was opened from (alerts, notices).
struct SettingsWindow: View {
    @State private var appState = AppState.front ?? AppState()
    @Environment(\.appearsActive) private var isInFront

    var body: some View {
        SettingsView()
            // (Its lists are the profile's: made anew when another is chosen.)
            .id(ProfileState.shared.currentId)
            .environment(appState)
            // (With every other window closed, there's nowhere else to say it.)
            .alert(item: Binding(get: { AppState.front == nil ? appState.alert : nil }, set: { appState.alert = $0 })) { alert in
                Alert(title: Text(alert.title), message: Text(alert.message))
            }
            .onChange(of: isInFront, initial: true) { _, _ in
                if let front = AppState.front, front !== appState { appState = front }
            }
    }
}

/// The Library menu and New Playlist: they act on the window in front.
struct LibraryCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    private var window: AppState? { AppState.front }

    /// In the window in front, or a new one when there's none.
    private func inWindow(_ act: @escaping @MainActor (AppState) -> Void) {
        if let window { return act(window) }
        openWindow(id: "main")
        Task { @MainActor in
            for _ in 0..<20 where AppState.front == nil { try? await Task.sleep(for: .milliseconds(100)) }
            if let window = AppState.front { act(window) }
        }
    }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Playlist…") { inWindow { $0.requestNewPlaylist(adding: nil) } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            // On a page that can be searched, that page first.
            Button("Find…") { search(everywhere: false) }
                .keyboardShortcut("f")
        }
        CommandMenu("Library") {
            Button("Go To…") { search(everywhere: true) }
                .keyboardShortcut("k")
            Divider()
            Button("Refresh") { window?.requestFeedRefresh() }
                .keyboardShortcut("r")
            Divider()
            // (One at a time, as in Settings.)
            Group {
                Button("Import from FreeTube…") { inWindow { $0.importFromFreeTube(into: LibraryStore.shared.mainContext) } }
                Button("Import from YouTube (Google Takeout)…") { inWindow { $0.chooseTakeout(into: LibraryStore.shared.mainContext) } }
                Divider()
                Button("Back Up Library…") { inWindow { $0.chooseBackupDestination() } }
                Button("Restore from Backup…") { inWindow { $0.chooseBackupToRestore() } }
            }
            .disabled(LibraryActivity.shared.work != nil)
        }
    }

    /// The field in the window's toolbar. Full screen has none: Go To comes up over the video instead.
    private func search(everywhere: Bool) {
        guard let window, window.presentedRecap == nil else { return }
        guard !window.playerFullScreen, let search = WindowSearch.current else { window.showPalette = true; return }
        search.focus(everywhere: everywhere)
        // No field to type in (a window too small to show it): Go To instead, never nothing.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.4))
            // (One that took the cursor and has been left already isn't missing.)
            if search.isWanted { search.taken(); window.showPalette = true }
        }
    }
}
#endif

#if os(iOS)
/// The iPad's menu bar (and the keys of a keyboard on iPhone or iPad): they act on the window in front.
struct LibraryCommands: Commands {
    private var window: AppState? { AppState.front }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…", systemImage: "gearshape") { window?.open(.settings) }
                .keyboardShortcut(",")
        }
        CommandGroup(after: .newItem) {
            Button("New Playlist…", systemImage: "plus") { window?.requestNewPlaylist(adding: nil) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandMenu("Go") {
            Button("Home", systemImage: "play.square.stack") { window?.goTo(.feed) }
                .keyboardShortcut("1")
            Button("Library", systemImage: "books.vertical") { window?.goTo(.library) }
                .keyboardShortcut("2")
            Button("Channels", systemImage: "person.2") { window?.goTo(.channels) }
                .keyboardShortcut("3")
            // (Asked for from a keyboard: ready to type.)
            Button("Search", systemImage: "magnifyingglass") { window?.goTo(.search); window?.focusSearch() }
                .keyboardShortcut("4")
            Button("Find…", systemImage: "text.magnifyingglass") { window?.goTo(.search); window?.focusSearch() }
                .keyboardShortcut("f")
            Divider()
            Button("Watch Later", systemImage: "clock") { window?.open(.playlist(Playlist.watchLaterId)) }
            Button("History", systemImage: "clock.arrow.circlepath") { window?.open(.history) }
            Button("Downloads", systemImage: "arrow.down.circle") { window?.open(.downloads) }
            Divider()
            Button("Go To…", systemImage: "arrow.right.circle") { window?.showPalette = true }
                .keyboardShortcut("k")
            Button("Refresh", systemImage: "arrow.clockwise") { window?.requestFeedRefresh() }
                .keyboardShortcut("r")
        }
    }
}
#endif

#if !os(tvOS)
/// The Playback menu, on Mac and iPad. Single-key shortcuts (Space, J/K/L, arrows) work on the watch page
/// itself; menu items use modifiers so they never steal keys from the search field.
struct PlaybackCommands: Commands {
    var body: some Commands {
        CommandMenu("Playback") {
            PlaybackMenuItems()
        }
    }
}

/// (A view, so the items follow whether there's a video.)
private struct PlaybackMenuItems: View {
    /// The video, when it's in YouTube's player.
    private var embedded: EmbeddedPlayback? { NowPlaying.shared.playing as? EmbeddedPlayback }

    var body: some View {
        Group {
            Button("Play/Pause") { NowPlaying.shared.playing?.togglePlayPause() }
                .keyboardShortcut("k", modifiers: [.command, .option])
            Divider()
            Button("Back 10 Seconds") { NowPlaying.shared.playing?.skip(by: -10) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Forward 10 Seconds") { NowPlaying.shared.playing?.skip(by: 10) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Previous Chapter") { PlaybackSession.current?.previousChapter() }
                .keyboardShortcut("[", modifiers: [.command, .option])
            Button("Next Chapter") { PlaybackSession.current?.nextChapter() }
                .keyboardShortcut("]", modifiers: [.command, .option])
            Divider()
            #if os(macOS)
            Button("Theatre Mode") { if let embedded { embedded.commands.toggleTheatre() } else { PlaybackSession.current?.perform(.theatre) } }
                .keyboardShortcut("t", modifiers: [.command, .option])
            #endif
            Button("Full Screen") { if let embedded { embedded.commands.toggleFullScreen() } else { PlaybackSession.current?.perform(.fullScreen) } }
                .keyboardShortcut("f", modifiers: [.command, .control])
            Button("Picture in Picture") {
                if let embedded { embedded.togglePictureInPicture() } else { PlaybackSession.current?.perform(.pictureInPicture) }
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            Button("Captions") { if let embedded { embedded.toggleCaptions() } else { PlaybackSession.current?.toggleCaptions() } }
            Button("Mute") { NowPlaying.shared.playing?.toggleMute() }
                .keyboardShortcut("m", modifiers: [.command, .option])
            Divider()
            Button("Faster") { if let embedded { embedded.changeSpeed(by: 1) } else { PlaybackSession.current?.changeSpeed(by: 1) } }
                .keyboardShortcut(".", modifiers: [.command, .option])
            Button("Slower") { if let embedded { embedded.changeSpeed(by: -1) } else { PlaybackSession.current?.changeSpeed(by: -1) } }
                .keyboardShortcut(",", modifiers: [.command, .option])
            Divider()
            Button("Keyboard Shortcuts") { PlaybackSession.current?.perform(.help) }
                .keyboardShortcut("/", modifiers: [.command])
        }
        .disabled(NowPlaying.shared.model == nil)
    }
}
#endif
