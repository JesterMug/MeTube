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
    private var window: AppState? { AppState.front }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Playlist…") { window?.requestNewPlaylist(adding: nil) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandMenu("Library") {
            Button("Go To…") { window?.showPalette = true }
                .keyboardShortcut("k")
            Divider()
            Button("Refresh") { window?.requestFeedRefresh() }
                .keyboardShortcut("r")
            Divider()
            Button("Import from FreeTube…") { window?.importFromFreeTube(into: LibraryStore.shared.mainContext) }
            Button("Import from YouTube (Google Takeout)…") { window?.chooseTakeout(into: LibraryStore.shared.mainContext) }
            Divider()
            Button("Back Up Library…") { window?.chooseBackupDestination() }
            Button("Restore from Backup…") { window?.chooseBackupToRestore() }
        }
    }
}
#endif
