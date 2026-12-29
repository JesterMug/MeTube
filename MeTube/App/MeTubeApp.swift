import AVFoundation
import UniformTypeIdentifiers
import CoreData
import SwiftData
import SwiftUI

@main
struct MeTubeApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(OrientationDelegate.self) private var orientationDelegate
    #elseif os(macOS)
    /// Hears about invitations to shared playlists.
    @NSApplicationDelegateAdaptor(InvitationAppDelegate.self) private var invitationDelegate
    #elseif os(tvOS)
    /// Hears iCloud say where a video was left on another device.
    @UIApplicationDelegateAdaptor(TVAppDelegate.self) private var tvDelegate
    #endif
    private let container = LibraryStore.shared
    @State private var feed = FeedModel()

    init() {
        SpeedLog.start()
        Motion.follow()
        #if os(macOS)
        SavedWindows.openOneIfNoneCameBack()
        #endif
        #if DEBUG
        setvbuf(stdout, nil, _IOLBF, 0)  // line-buffer logs even when redirected to a file
        // Developer checks (`--engine-check` and friends), not part of release builds.
        if EngineCheck.isRequested { EngineCheck.runAndExit() }
        let uncovered = LibraryBackup.coverageProblems()
        assert(uncovered.isEmpty, "Backups would miss: \(uncovered.joined(separator: ", "))")
        #endif
        // iCloud's events, from the first: what Settings › iCloud and the sync report show, and what
        // anything waiting for iCloud's first import goes by. (`container` above has opened the library.)
        CloudSync.shared.start()
        PrivateNetwork.refuseCookies()
        EncryptedDNS.shared.start()
        #if os(iOS) || os(macOS)
        // Control Center's controls open KoTube and act here (set before the first one can arrive).
        ControlActions.perform = { DeepLinkRouter.shared.open($0) }
        // A Focus may have begun or ended while KoTube wasn't running.
        KoTubeFocus.catchUp()
        #endif
        #if os(iOS)
        // The sleep timer's Live Activity has two buttons, and they act here.
        SleepTimerActions.extend = { SleepTimer.shared.extend(by: 15 * 60) }
        SleepTimerActions.cancel = { SleepTimer.shared.set(.off) }
        SleepTimerActivity.shared.sync()
        #if DEBUG
        // `--demo-sleep-timer 20`: a timer set as the app starts, to look at its Live Activity.
        if let minutes = DemoLaunch.value("--demo-sleep-timer").flatMap(Int.init) { SleepTimer.shared.set(minutes > 0 ? .minutes(minutes) : .endOfVideo) }
        #endif
        #endif
        #if os(iOS) || os(tvOS)
        // Plays with the silent switch on and keeps audio going in Picture in Picture.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        Interruptions.shared.listen()
        #endif
        YouTubeEngine.shared.start()
        #if os(iOS)
        OvernightWork.register()
        ContinuedWork.register()
        GetToKnow.shared.noteClosed()
        #endif
        #if !os(tvOS)
        UploadNotifier.shared.start()
        #if DEBUG
        UploadNotifier.shared.demoCheck()
        #endif
        #endif
    }

    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some Scene {
        #if os(macOS)
        let _ = SavedWindows.open = { openWindow(id: "main") }
        #endif
        // Named, or the system knows its saved windows by the exact type of what's inside: an update that
        // changed that type left it restoring a window that no longer existed, and the Mac opened none.
        WindowGroup(id: "main") {
            RootView()
                // Another profile: every page is rebuilt with that profile's library.
                // (And the same profile emptied: see `ProfileState.resets`.)
                .id("\(ProfileState.shared.currentId)#\(ProfileState.shared.resets)")
                .transition(.opacity)
                .onChange(of: ProfileState.shared.resets) { feed.libraryErased() }
                .onChange(of: ProfileState.shared.currentId) { _, profile in
                    feed.profileChanged()
                    Task { await LibraryMaintenance.background().backfillWatchLog(profile: profile) }
                }
                .modifier(AppearanceModifier())
                #if os(macOS)
                .frame(minWidth: 860, minHeight: 560)
                #endif
                .environment(feed)
                .modifier(OwnWindowState())
                // Up Next adds new uploads from your channels on what's playing.
                .onChange(of: feed.videos, initial: true) { _, videos in AutoplayMemory.shared.feed = videos }
                .task { startOnce() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await NowWatching.shared.refresh() } } else { WidgetShelfWriter.catchUp() }
                }
        }
        .modelContainer(container)
        #if os(iOS)
        // New uploads from belled channels, checked while KoTube is in the background.
        .backgroundTask(.appRefresh(UploadNotifier.refreshTaskId)) {
            await UploadNotifier.shared.check()
            await UploadNotifier.shared.scheduleBackgroundCheck()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                UploadNotifier.shared.scheduleBackgroundCheck()
                OvernightWork.schedule()
            }
        }
        #endif
        #if os(macOS)
        .defaultSize(width: 1380, height: 880)
        #endif
        #if !os(tvOS)
        .commands {
            // Every toolbar action is also reachable from the menu bar (HIG: toolbars).
            LibraryCommands()
            PlaybackCommands()
        }
        #endif
        #if os(macOS)
        Settings {
            // A separate window: it needs the state the other windows have, or views asking for it crash.
            SettingsWindow()
                .modelContainer(container)
                .environment(feed)
                .modifier(AppearanceModifier())
        }
        #endif
    }

    private static var isStarted = false

    /// What the app does whatever its windows show, begun with the first of them. (Each window began it all
    /// again, the look through the whole library included, and closing the first one ended its share.)
    @MainActor
    private func startOnce() {
        guard !Self.isStarted else { return }
        Self.isStarted = true
        Task { await watchForSyncedChanges() }
        Task { await SharePlayModel.shared.observeSessions() }
        EngineUpdater.shared.start()
        EnginePack.refreshInBackground()
        HLSSource.prepare()
        VideoNotes.prepare()
        #if !os(tvOS)
        // Others' changes to shared playlists arrive as they're made.
        SharedPlaylists.shared.listenForChanges()
        #endif
        // The settings that are about you, the same on all your devices.
        SyncedSettings.start()
        DeviceVersions.announce()
        // Where videos were left on the other devices, in seconds (see `NowWatching`).
        NowWatching.shared.listenForChanges()
        Task { await NowWatching.shared.refresh() }
    }

    /// Merge duplicate channels/videos now and whenever iCloud brings in changes from another device.
    /// Only when iCloud has actually brought something in: duplicates can't arrive any other way, and
    /// the scan reads the whole library. (It used to follow every change to the store, which includes
    /// each of the app's own saves, so it ran over and over for as long as a video played.)
    @MainActor
    private func watchForSyncedChanges() async {
        let maintenance = await LibraryMaintenance.background()
        await maintenance.mergeDuplicates()
        await VideoKinds.learnSyncedShorts()
        // (Without iCloud now; with it, once its imports have gone quiet, so History is all here.)
        if !LibraryStore.isSyncing { await maintenance.backfillWatchLog(profile: Profiles.currentId) }
        // Once the app has settled: what YouTube says the most recently watched videos are, for Recap.
        Task {
            try? await Task.sleep(for: .seconds(20))
            await VideoKinds.catchUp()
        }
        #if !os(tvOS)
        Task {
            try? await Task.sleep(for: .seconds(90))
            await TakeoutBackfill.resumeIfNeeded(in: LibraryStore.shared.mainContext)
        }
        #endif
        // The day's backup on this device, with iCloud or without, once launch is well out of the way.
        Task {
            try? await Task.sleep(for: .seconds(45))
            await LibraryGuard.backUpIfDue()
            // And when the app is come back to: left open for weeks, as on a Mac, its launch is long ago. (Each asks
            // itself whether a day has passed.)
            #if os(macOS)
            let returned = NSApplication.didBecomeActiveNotification
            #else
            let returned = UIApplication.didBecomeActiveNotification
            #endif
            for await _ in NotificationCenter.default.notifications(named: returned).map({ _ in true }) {
                try? await Task.sleep(for: .seconds(10))
                #if !os(tvOS)
                await WidgetShelfWriter.updateRecap()
                #endif
                await LibraryGuard.backUpIfDue()
                if LibraryStore.isSyncing { await LibraryGuard.checkIfDue() }
            }
        }
        guard LibraryStore.isSyncing else { return }
        // Once more when iCloud's first imports have gone quiet: a new device's big first import can
        // end while the merge above is still running, before anything below is listening for it.
        Task {
            await CloudSync.shared.waitUntilQuiet()
            await maintenance.mergeDuplicates()
            // Only from History iCloud has delivered: estimates made from part of it would be marked done
            // and never made for the rest. (With no import yet, it's tried again next launch.)
            if CloudSync.importedOnce { await maintenance.backfillWatchLog(profile: Profiles.currentId) }
            await maintenance.dropDoubledEstimates(profile: Profiles.currentId)
            await VideoKinds.learnSyncedShorts()
            // iCloud's copy checked against this device's, once things have settled (see `LibraryGuard`).
            await LibraryGuard.checkIfDue()
        }
        var pending: Task<Void, Never>?
        let imports = NotificationCenter.default.notifications(named: NSPersistentCloudKitContainer.eventChangedNotification)
            .compactMap { note -> Bool? in
                guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event,
                      event.type == .import, event.endDate != nil, event.succeeded else { return nil }
                return true
            }
        // One run covers a burst of imports; one that ends while a run is under way (which may already
        // have read the library) gets a run of its own after it.
        var again = false
        for await _ in imports {
            guard pending == nil else { again = true; continue }
            pending = Task {
                repeat {
                    again = false
                    try? await Task.sleep(for: .seconds(8))
                    await maintenance.mergeDuplicates()
                    // Shorts another device marked, now here too.
                    await VideoKinds.learnSyncedShorts()
                    // Records seen missing from iCloud before this import: sent again now (see `LibraryGuard`).
                    await LibraryGuard.followUpIfWaiting()
                } while again
                pending = nil
            }
        }
    }
}

/// A window's UI state that isn't tied to one screen (see `OwnWindowState`).
@MainActor @Observable
final class AppState {
    /// The window in front: where menus act and links open.
    static weak var front: AppState?

    var alert: AlertMessage?
    /// Why a video was picked, being asked.
    var whyThis: WhyThis?
    /// Mac: the Recap story playing over the whole window (elsewhere it's a full-screen cover).
    var presentedRecap: RecapPeriod?
    /// Something just finished ("Profile Reset"): said at the bottom of the window for a few seconds,
    /// wherever you are, so it's seen even when the page that did it has closed.
    private(set) var notice: String?
    @ObservationIgnored private(set) var noticeSymbol = "checkmark.circle.fill"
    /// Puts back what the notice says was done, while it's showing.
    @ObservationIgnored private(set) var noticeUndo: (@MainActor () -> Void)?
    @ObservationIgnored private var noticeEnds: Task<Void, Never>?

    /// `symbol`: a tick for something done, or what suits something begun or that couldn't be done.
    func announce(_ text: String, symbol: String = "checkmark.circle.fill", undo: (@MainActor () -> Void)? = nil) {
        noticeEnds?.cancel()
        noticeUndo = undo
        noticeSymbol = symbol
        notice = text
        AccessibilityNotification.Announcement(text).post()
        noticeEnds = Task {
            try? await Task.sleep(for: .seconds(undo == nil ? 3.5 : 6))
            if !Task.isCancelled { notice = nil; noticeUndo = nil }
        }
    }

    func undoNotice() {
        noticeUndo?()
        noticeEnds?.cancel()
        noticeUndo = nil
        notice = nil
    }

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
    /// Watch pages on screen; while any is, the iPhone tab bar steps aside for the video.
    /// (A count, because opening a related video shows the next page before the previous one leaves.)
    var immersiveScreens = 0
    /// Mac: the player fills the window (sidebar collapsed, related videos below).
    var theatreMode = false
    #if os(macOS)
    #endif
    /// Mac: the window is full screen showing only the player.
    var playerFullScreen = false
    /// Mac: the window went full screen for the player (it wasn't already), so leaving the player's
    /// full screen leaves the window's too. A window made full screen with its green button stays so.
    var windowFullScreenForPlayer = false
    #if os(macOS)
    /// Mac: the window the player fills. (Another window leaving full screen isn't this one's business.)
    @ObservationIgnored weak var playerWindow: NSWindow?
    #endif
    /// What the open sidebar takes of the page's width, for what's centred over the page.
    var sidebarRoom: CGFloat = 0
    /// Mac: the player has the window to itself (full screen, or theatre while a video is showing).
    var hidesSidebar: Bool { playerFullScreen || (theatreMode && immersiveScreens > 0) }
    /// A page to open (from a menu, where links don't work): pushed on Home, or the Mac's stack.
    private(set) var routeRequest: (route: Route, serial: Int)?
    func open(_ route: Route) { routeRequest = (route, (routeRequest?.serial ?? 0) + 1) }
    #if os(iOS)
    /// A tab to go to (from the iPad's menu bar).
    private(set) var tabRequest: (tab: AppTab, serial: Int)?
    func goTo(_ tab: AppTab) { tabRequest = (tab, (tabRequest?.serial ?? 0) + 1) }
    #endif
    /// A query for the Search tab to run (set by the palette).
    private(set) var searchRequest: (query: String, serial: Int)?
    func requestSearch(_ query: String) { searchRequest = (query, (searchRequest?.serial ?? 0) + 1) }
    /// Bumped when the Search tab is picked (or tapped again): the field takes the keyboard.
    private(set) var searchFocusSerial = 0
    func focusSearch() { searchFocusSerial += 1 }
    /// Bumped when the Search tab is tapped again while showing: back to an empty search.
    private(set) var searchResetSerial = 0
    func resetSearch() { searchResetSerial += 1; searchFocusSerial += 1 }

    /// A YouTube playlist link is being imported (shown as progress where playlists are listed).
    var importingPlaylist = false

    /// Shows the "New Playlist" prompt; the video, if any, goes into the new playlist.
    var newPlaylistPrompt = false
    private(set) var newPlaylistVideo: VideoSummary?
    func requestNewPlaylist(adding video: VideoSummary?) {
        newPlaylistVideo = video
        newPlaylistPrompt = true
    }

    #if !os(tvOS)
    /// What the library is busy with ("Importing…"), shown in Settings; one thing at a time.
    private(set) var libraryWork: String? {
        get { LibraryActivity.shared.work }
        set { LibraryActivity.shared.work = newValue }
    }
    /// How far along it is (0...1), when that's known.
    private(set) var libraryProgress: Double? {
        get { LibraryActivity.shared.progress }
        set { LibraryActivity.shared.progress = newValue }
    }
    /// After an import: titles still being fetched for playlist videos ("Fetching titles: 120 of 1,369").
    /// The app is fully usable meanwhile; shown so the blank titles are explained.
    private(set) var titlesWork: (done: Int, total: Int)? {
        get { LibraryActivity.shared.titles }
        set { LibraryActivity.shared.titles = newValue }
    }

    /// Imports a Google Takeout export (folder, or a .zip on the Mac) on the background worker, then
    /// fills in missing titles and channel pictures.
    func importFromTakeout(at url: URL, into context: ModelContext) {
        guard libraryWork == nil else { return }
        libraryWork = "Importing from YouTube…"
        libraryProgress = 0
        Task {
            defer { libraryWork = nil; libraryProgress = nil }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                #if os(macOS)
                let unzipped = try await Task.detached { try await TakeoutImporter.unzipIfNeeded(url) }.value
                defer { if let unzipped { try? FileManager.default.removeItem(at: unzipped) } }
                let folder = unzipped ?? url
                #else
                let folder = url
                #endif
                let profile = Profiles.currentId
                let (result, snapshot) = try await LibraryMaintenance.background()
                    .importTakeout(from: folder, profile: profile, previous: .load(profile: profile)) { label, fraction in
                        Task { @MainActor in
                            guard self.libraryWork != nil, fraction >= (self.libraryProgress ?? 0) else { return }
                            self.libraryWork = label
                            self.libraryProgress = fraction
                        }
                    }
                snapshot.save(profile: profile)
                alert = AlertMessage(title: "YouTube Import Complete", message: result.summary)
                Task { await GetToKnow.shared.libraryRestored() }
                TakeoutBackfill.run(in: context) { done, total in
                    self.titlesWork = done < total ? (done, total) : nil
                }
            } catch {
                alert = AlertMessage(title: "Import Failed", message: error.localizedDescription)
            }
        }
    }

    /// A backup of the whole library and KoTube's settings, made on the background worker. Nil (with
    /// an alert) if it couldn't be made.
    func makeBackup() async -> LibraryBackupDocument? {
        guard libraryWork == nil else { return nil }
        libraryWork = "Backing up…"
        defer { libraryWork = nil }
        do {
            return LibraryBackupDocument(data: try await LibraryMaintenance.background().makeBackup())
        } catch {
            alert = AlertMessage(title: "Backup Failed", message: error.localizedDescription)
            return nil
        }
    }

    /// Merges a backup file into the library and restores its settings.
    /// `applyingSettings`: false for an automatic backup, whose settings are only this device's own
    /// from that day (the library is what's being put back).
    func restoreBackup(from url: URL, applyingSettings: Bool = true, deletingAfter: Bool = false) {
        guard libraryWork == nil else { return }
        libraryWork = "Restoring…"
        Task {
            defer { libraryWork = nil }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= LibraryBackup.maximumSize else { throw LibraryBackup.BackupError.tooLarge }
                let data = try await Task.detached { try Data(contentsOf: url) }.value
                // (A copy made for this restore: gone once read.)
                if deletingAfter { try? FileManager.default.removeItem(at: url) }
                // What's still shared is asked of iCloud first: on a new device nothing is known of it yet,
                // and each playlist would have come back a second time, as a copy.
                await SharedPlaylists.shared.changesSent()
                await SharedPlaylists.shared.refresh(fresh: true)
                let (result, preferences) = try await LibraryMaintenance.background().restore(data, copiesShared: !SharedPlaylists.shared.isUnsure)
                if applyingSettings { LibraryBackup.apply(preferences) }
                await GetToKnow.shared.libraryRestored()
                alert = AlertMessage(title: "Backup Restored", message: result.summary)
            } catch {
                alert = AlertMessage(title: "Couldn't Restore", message: error.localizedDescription)
            }
        }
    }

    func reportExportFailure(_ error: Error) {
        alert = AlertMessage(title: "Backup Failed", message: error.localizedDescription)
    }
    #endif

    #if os(macOS)
    /// Library › Import from YouTube (Google Takeout)…
    /// Whether one was chosen.
    @discardableResult
    func chooseTakeout(into context: ModelContext) -> Bool {
        let panel = NSOpenPanel()
        panel.title = "Choose your Google Takeout export"
        panel.message = "Choose the Takeout .zip or the unzipped Takeout folder."
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.zip, .folder]
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        importFromTakeout(at: url, into: context)
        return true
    }

    /// Library › Back Up Library…
    func chooseBackupDestination() {
        let panel = NSSavePanel()
        panel.title = "Back Up Library"
        panel.message = "Your subscriptions, history, playlists, profiles and settings, in one file."
        panel.nameFieldStringValue = LibraryBackup.fileName
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            guard let document = await makeBackup() else { return }
            do {
                try await Task.detached { try document.data.write(to: url, options: .atomic) }.value
            } catch {
                reportExportFailure(error)
            }
        }
    }

    /// Library › Restore from Backup…
    func chooseBackupToRestore() {
        let panel = NSOpenPanel()
        panel.title = "Restore from Backup"
        panel.message = "Choose a KoTube backup. It's added to your library, and nothing there is removed."
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        restoreBackup(from: url)
    }

    /// Library › Import from FreeTube…  The app is sandboxed, so FreeTube's folder can't simply be
    /// read: the panel opens on it, and choosing it is what gives KoTube the right to.
    /// Whether one was chosen.
    @discardableResult
    func importFromFreeTube(into context: ModelContext) -> Bool {
        let panel = NSOpenPanel()
        panel.title = "Import from FreeTube"
        panel.message = "Choose FreeTube's folder (the one with history.db in it)."
        panel.prompt = "Import"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        // The real home folder (inside the sandbox, the usual one is KoTube's own container).
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { URL(fileURLWithPath: String(cString: $0), isDirectory: true) }
        panel.directoryURL = home?.appending(path: "Library/Application Support/FreeTube", directoryHint: .isDirectory)
        guard panel.runModal() == .OK, let folder = panel.url else { return false }
        // History alone, or the lot: someone who already brought their subscriptions and playlists
        // in from YouTube wants only what they watched.
        let question = NSAlert()
        question.messageText = "What should be imported from FreeTube?"
        question.informativeText = "Everything adds its subscriptions and playlists as well as its watch history. Nothing already in KoTube is replaced."
        question.addButton(withTitle: "Watch History Only")
        question.addButton(withTitle: "Everything")
        question.addButton(withTitle: "Cancel")
        let answer = question.runModal()
        guard answer != .alertThirdButtonReturn else { return false }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        do {
            let result = try FreeTubeImporter.run(into: context, from: folder, historyOnly: answer == .alertFirstButtonReturn)
            alert = AlertMessage(title: "Import Complete", message: result.summary)
            Task { await GetToKnow.shared.libraryRestored() }
        } catch {
            alert = AlertMessage(title: "Import Failed", message: error.localizedDescription)
        }
        return true
    }
    #endif
}

/// Settings › Appearance. Apple TV stays dark (its artwork-led screens are designed for it).
struct AppearanceModifier: ViewModifier {
    private static let appearanceSetting = WatchedSetting(PlaybackPreferences.appearanceKey, default: AppAppearance.system.rawValue)
    private var appearance: String { Self.appearanceSetting.value }

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.preferredColorScheme(.dark)
        #else
        content.preferredColorScheme(AppAppearance(rawValue: appearance)?.colorScheme)
        #endif
    }
}
