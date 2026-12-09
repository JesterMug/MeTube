import SwiftData
import SwiftUI

enum AppTab: Hashable {
    case feed, channels, history, search, settings, library, watchLater, liked
    case channel(String)
    case playlist(String)
    case sharedPlaylist(String)
    case downloads
    case recap
    /// The Mac's Browse page (elsewhere the tiles are on the Search page).
    case browse
}

enum Route: Hashable {
    case video(VideoSummary)
    case channel(id: String, name: String?)
    case playlist(String)
    /// A playlist kept together with other people (see `SharedPlaylists`).
    case sharedPlaylist(String)
    case history
    case settings
    case search(String)
    /// A playlist from the top: the first video plays and the rest wait in the queue.
    case playAll(playlistId: String, shuffled: Bool)
    case downloads
    case recap
    /// A browse tile on the Search page.
    case browse(BrowseDestination)
    /// A playlist on YouTube (found by searching), not yet in the library.
    case youtubePlaylist(id: String, title: String)

    /// A watch page (a video, or a playlist playing from the top).
    var isVideoPage: Bool {
        switch self {
        case .video, .playAll: true
        default: false
        }
    }
}

/// One adaptive TabView for every platform (HIG: "Consider adapting your tab bar into a sidebar"):
/// a Liquid Glass sidebar on macOS and iPad, a floating tab bar on iPhone, the tvOS sidebar on Apple TV.
struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Environment(\.openURL) private var openURL
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query private var profiles: [Profile]
    /// How far through each watched video you are, for progress bars everywhere. Kept in state and
    /// refreshed when the library saves, so switching tabs never re-reads the whole history.
    @State private var progressByVideo: [String: Double] = [:]
    @State private var progressRefresh: Task<Void, Never>?
    @State private var selection: AppTab = .feed
    /// Each tab's symbol bounces when the tab is picked.
    @State private var tabBounces: [AppTab: Int] = [:]
    @Namespace private var videoTransition
    @State private var newPlaylistName = ""
    @State private var feedPath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var channelsPath: [Route] = []
    @State private var searchPath: [Route] = []
    #if os(tvOS)
    @State private var askingWhoIsWatching = false
    @State private var tvPaths: [AppTab: [Route]] = [:]
    #endif
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    #if os(iOS)
    @State private var minimizeAction: MinimizeVideoAction?
    /// iPhone: the watch page is a layer that zooms out of its thumbnail or the mini player (Apple's
    /// zoom transition) and back into the mini player when closed, instead of a page in a tab's stack.
    @State private var coverOpen = false
    @State private var coverVideo: VideoSummary?
    @State private var coverSwap: Task<Void, Never>?
    @State private var coverPath: [Route] = []
    /// Where the page zooms from (the tapped thumbnail), then back to (the mini player, once its
    /// video is the one playing).
    @State private var coverSourceID = ""
    /// The video layer's page is loading: it isn't pulled closed until it's playing (or can't).
    @State private var coverLoading = false
    private static let zoomsWatchPage = UIDevice.current.userInterfaceIdiom == .phone
    #endif

    var body: some View {
        @Bindable var appState = appState
        navigationRoot
        #if !os(tvOS)
        .overlay(alignment: .bottom) { LibraryWorkPill() }
        .overlay(alignment: .bottom) { TVHandoverPill(clearance: pillClearance, onContinue: continueFromTV) }
        .overlay(alignment: .bottom) { OfflinePill(clearance: pillClearance) }
        #else
        .overlay(alignment: .bottom) { DoneNotice() }
        .overlay(alignment: .bottom) { OfflinePill(clearance: 60) }
        #endif
        .firstLaunchWelcome()
        .onReceive(NotificationCenter.libraryChanged) { scheduleProgressRefresh() }
        .onReceive(NotificationCenter.libraryShapeChanged) {
            shapeChanged = true
            KoTubeShortcuts.namesMayHaveChanged()
            // The playlist being played follows its own changes (a video added or removed, a rename,
            // the playlist deleted), whether or not its page is open.
            if let playing = PlayQueue.shared.list, !playing.playlistId.hasPrefix(SharedPlaylist.idPrefix) {
                let playlist = context.playable(playing.playlistId)
                PlayQueue.shared.follow(playlistId: playing.playlistId, name: playlist.name, videos: playlist.videos)
            }
        }
        .task { await refreshProgress() }
        // What the profile likes, once a day, when the launch has settled.
        .task(id: ProfileState.shared.currentId) {
            try? await Task.sleep(for: .seconds(25))
            await GetToKnow.shared.refreshIfStale()
            GetToKnow.shared.resumeIfUnfinished()
            await GetToKnow.shared.syncedChanged()
        }
        // Another device's taste changes: the record follows (see `GetToKnow.syncedChanged`).
        .onReceive(NotificationCenter.default.publisher(for: CloudSync.didImport).debounce(for: .seconds(5), scheduler: RunLoop.main)) { _ in
            Task { await GetToKnow.shared.syncedChanged() }
        }
        #if !os(tvOS)
        .task { await DeviceCaptions.findLanguages() }
        // Once the launch has settled: Watch Later's newest videos read for Pick for Me's moods.
        .task {
            try? await Task.sleep(for: .seconds(30))
            let profile = Profiles.currentId, later = Playlist.watchLaterId
            var newest = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == later && $0.profileId == profile },
                                                       sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
            newest.fetchLimit = 40
            ThumbnailWords.want(((try? context.fetch(newest)) ?? []).map(\.summary))
        }
        #endif
        #if !os(tvOS)
        .task { LibraryIndex.refreshIfStale() }
        .task {
            try? await Task.sleep(for: .seconds(20))
            DownloadShrinker.shared.start()
        }
        // Download All has finished: said once, with how many.
        .onChange(of: DownloadManager.shared.finishedGroup?.serial) {
            guard let done = DownloadManager.shared.finishedGroup, done.count > 0 else { return }
            appState.announce("\(videoCount(done.count)) Downloaded")
        }
        #endif
        #if !os(tvOS)
        .task { await WidgetShelfWriter.updateRecap() }
        #endif
        .onAppear {
            #if os(tvOS)
            TVHandover.shared.start()
            #elseif DEBUG
            if let id = DemoLaunch.value("--demo-tv-playing") { TVHandover.shared.pretend(id) }
            #endif
            // The widgets' lists, and on Apple TV the Top Shelf's.
            Task { await WidgetShelfWriter.update() }
            NowPlaying.shared.context = context
            Connection.shared.start()
            // Off the main thread: nothing at launch should wait on the library being read.
            Task { await LibraryMaintenance.background().foldImportedLikes() }
            #if !os(tvOS)
            // Reattach to downloads still running, and tidy any watched while the app was closed.
            DownloadManager.shared.tidyWatched(progress: progressByVideo)
            #endif
            #if os(iOS)
            if minimizeAction == nil { minimizeAction = MinimizeVideoAction(run: minimizeVideo) }
            NowPlaying.shared.restoreFromPictureInPicture = { openNowPlaying() }
            #elseif os(tvOS)
            // Full screen from Picture in Picture: the video's page again, on Home.
            NowPlaying.shared.restoreFromPictureInPicture = {
                if let model = NowPlaying.shared.pictureInPictureModel { show(.video(model.summary)) }
            }
            #endif
        }
        .environment(\.channelAvatars, avatarsByChannel)
        .environment(\.watchProgress, progressByVideo)
        #if os(iOS)
        .environment(\.minimizeVideo, minimizeAction)
        #endif
        .environment(\.videoTransition, videoTransition)
        #if os(tvOS)
        .tint(.white)  // Apple TV controls are white; focus does the highlighting
        #else
        // Neutral controls (white in dark mode, black in light): red is kept for
        // the moments that are KoTube's own (the selected tab, Play All, Subscribe, progress, switches).
        .tint(.primary)
        #if os(iOS)
        .toggleStyle(AccentSwitch())
        #endif
        #endif
        .onChange(of: SharePlayModel.shared.openRequests) {
            // Someone in the SharePlay session picked a video: open it here too.
            guard let video = SharePlayModel.shared.sharedVideo else { return }
            if case .video(let current) = feedPath.last, current.id == video.id { return }
            #if os(iOS)
            if coverOpen, coverVideo?.id == video.id { return }
            #endif
            // Already on screen (a video played in place keeps the page's old route): don't stack a copy.
            if NowPlaying.shared.visiblePages > 0, NowPlaying.shared.model?.summary.id == video.id { return }
            show(.video(video))
        }
        #if !os(tvOS)
        .sheet(isPresented: $appState.showPalette) { CommandPalette(perform: perform) }
        #endif
        #if os(iOS)
        // iPad hardware keyboards: ⌘K opens the palette too.
        .background { Button("Go To…") { appState.showPalette = true }.keyboardShortcut("k").hidden() }
        #endif
        .alert("New Playlist", isPresented: $appState.newPlaylistPrompt) {
            TextField("Name or YouTube playlist link", text: $newPlaylistName)
                #if os(iOS)
                .textInputAutocapitalization(.words)
                #endif
            Button("Cancel", role: .cancel) { newPlaylistName = "" }
            Button("Create") { createPlaylist() }
        } message: {
            if let video = appState.newPlaylistVideo {
                Text("“\(video.title)” will be added to it.")
            } else {
                Text("Paste a YouTube playlist link to add it with all its videos.")
            }
        }
        .alert(item: $appState.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
        .sheet(item: $appState.whyThis) { WhyThisSheet(why: $0) }
        #if DEBUG
        // `--demo-why`: the sheet, for the first of Top Picks.
        .task {
            guard CommandLine.arguments.contains("--demo-why") else { return }
            try? await Task.sleep(for: .seconds(4))
            if let pick = TopPicksModel.shared.picks.first {
                appState.whyThis = WhyThis(video: pick.video, note: pick.reason, others: ["You watch \(pick.video.author ?? "")", "You've been watching more about chess", "You often watch this kind of video"])
            }
        }
        #endif
        // Widgets, kotube:// links and YouTube links handed to the app; Siri and Shortcuts come through the router.
        .onOpenURL { url in
            if let link = DeepLink(url: url) { DeepLinkRouter.shared.open(link) }
        }
        .onChange(of: DeepLinkRouter.shared.serial, initial: true) { handleDeepLink() }
        #if !os(tvOS)
        // Handoff: the video another of your devices was playing, from the moment it was at.
        .onContinueUserActivity(SiriContext.watchingActivity) { activity in continueWatching(activity) }
        #endif
        .onChange(of: appState.routeRequest?.serial) {
            if let route = appState.routeRequest?.route { show(route) }
        }
        // A profile deleted on another device while showing here: back to the main profile.
        .onChange(of: profiles.map(\.profileId)) { ProfileState.shared.checkStillExists(in: profiles) }
        // The app wears the colour of the profile showing (chosen when it was made, or since).
        .onChange(of: profiles.map { "\($0.profileId)#\($0.colorIndex)" }, initial: true) { ProfileState.shared.noteAccent(in: profiles) }
        #if os(tvOS)
        .fullScreenCover(isPresented: $askingWhoIsWatching) { WhoIsWatching() }
        .task {
            guard !ProfileState.shared.askedWhoIsWatching else { return }
            ProfileState.shared.askedWhoIsWatching = true
            if context.profiles().count > 1 { askingWhoIsWatching = true }
        }
        #endif
        #if DEBUG
        .task { applyDemoLaunch() }
        #endif
    }

    /// Acts on a request from a widget, a link, Siri or Shortcuts.
    #if !os(tvOS)
    /// A video handed over from another device: its moment is written into history (as if watched
    /// here, which in a sense it was), so the page resumes there; then it's opened.
    private func continueWatching(_ activity: NSUserActivity) {
        guard let info = activity.userInfo, let id = info["videoId"] as? String else { return }
        let position = (info["position"] as? Double).map { $0.isFinite ? max(0, $0) : 0 } ?? 0
        carryOn(id: id, title: info["title"] as? String, author: info["author"] as? String, channelId: info["channelId"] as? String,
                length: info["length"] as? Int, position: position)
    }

    private func carryOn(id: String, title: String?, author: String?, channelId: String?, length: Int?, position: Double) {
        guard DeepLink.isVideoId(id) else { return }
        let title = title.map { String($0.prefix(200)) }
        #if os(iOS)
        // Already playing here: it just moves to that moment.
        if let playing = NowPlaying.shared.model, playing.summary.id == id, let session = playing.playback {
            if position >= 5 { session.seek(to: position, byHand: false) }
            DeepLinkRouter.shared.open(.video(id: id, title: title))
            return
        }
        #endif
        if position >= 5 {
            let record = context.watchRecord(for: id) ?? {
                let new = WatchRecord(videoId: id, title: title ?? "", author: author, channelId: channelId, lengthSeconds: length)
                context.insert(new)
                return new
            }()
            record.position = position
            record.lastWatched = .now
            context.saveOrLog()
        }
        DeepLinkRouter.shared.open(.video(id: id, title: title))
    }
    #endif

    #if !os(tvOS)
    /// Clear of the tab bar on iPhone, and of the mini player when one is up.
    private var pillClearance: CGFloat {
        let playing: CGFloat = NowPlaying.shared.model == nil ? 0 : 64
        #if os(iOS)
        return (UIDevice.current.userInterfaceIdiom == .phone ? 62 : 14) + playing
        #else
        return 14 + playing
        #endif
    }

    private func continueFromTV(_ playing: TVHandover.Playing) {
        carryOn(id: playing.videoId, title: playing.title, author: playing.author, channelId: playing.channelId,
                length: playing.length, position: playing.positionNow)
    }
    #endif

    private func handleDeepLink() {
        guard let link = DeepLinkRouter.shared.take() else { return }
        switch link {
        case .video(let id, let title):
            let summary = context.knownSummary(for: id)
                ?? VideoSummary(id: id, title: title ?? "", author: nil, channelId: nil, duration: nil,
                                thumbnail: thumbnailURL(for: id), views: nil, published: nil)
            show(.video(summary))
        case .continueWatching:
            if let record = context.inProgressRecords(limit: 1).first {
                show(.video(record.summary))
            } else {
                revealPages()
                selection = .feed
            }
        case .watchLater(let shuffled):
            playFromTop(Playlist.watchLaterId, shuffled: shuffled)
        case .liked(let shuffled):
            playFromTop(Playlist.likedId, shuffled: shuffled)
        case .playlist(let id, let shuffled):
            playFromTop(id, shuffled: shuffled)
        case .channel(let id, let name):
            revealPages()
            show(.channel(id: id, name: name))
        case .playlistPage(let id):
            revealPages()
            show(.playlist(id))
        case .pickForMe:
            revealPages()
            DeepLinkRouter.shared.requestPickForMe()
            // Watch Later already in front: Pick for Me opens over it, rather than a second copy.
            if feedPath.last == .playlist(Playlist.watchLaterId) {
                #if !os(macOS)
                selection = .feed
                #endif
            } else {
                show(.playlist(Playlist.watchLaterId))
            }
        case .sharedPlaylist(let id):
            revealPages()
            #if os(macOS)
            // On the Mac a playlist is a sidebar selection, not a pushed page.
            selection = .sharedPlaylist(id)
            #elseif os(iOS)
            // On whichever tab is showing (Library, after sharing a playlist from it).
            push(.sharedPlaylist(id))
            #else
            show(.sharedPlaylist(id))
            #endif
        case .recap:
            revealPages()
            show(.recap)
        case .home:
            revealPages()
            selection = .feed
        case .downloads:
            revealPages()
            #if os(macOS)
            selection = .downloads
            #elseif os(iOS)
            // In the Library tab, where Downloads lives; straight to it if it's already open there.
            selection = .library
            if libraryPath.last != .downloads { libraryPath = [.downloads] }
            #else
            selection = .feed
            #endif
        case .search(let query):
            revealPages()
            if query.isEmpty {
                selection = .search
                appState.focusSearch()
            } else {
                #if os(macOS)
                show(.search(query))
                #else
                selection = .search
                appState.requestSearch(query)
                #endif
            }
        }
    }

    /// Going somewhere other than a video: an open video tucks into the mini player so the page shows.
    private func revealPages() {
        #if os(iOS)
        if coverOpen { minimizeVideo() }
        #endif
    }

    /// A playlist playing from the top, or its (empty) page when there's nothing in it.
    private func playFromTop(_ playlistId: String, shuffled: Bool) {
        if context.items(in: playlistId).isEmpty {
            revealPages()
            show(.playlist(playlistId))
        } else {
            show(.playAll(playlistId: playlistId, shuffled: shuffled))
        }
    }

    /// Mac: a split view with a floating glass sidebar. iPhone, iPad and Apple TV: a tab view.
    @ViewBuilder private var navigationRoot: some View {
        #if os(macOS)
        MacSplitView(selection: $selection, feedPath: $feedPath, onOpenNowPlaying: openNowPlaying)
            // The Recap story fills the window, toolbar and all, as it fills the screen elsewhere.
            // What it covers is out of reach of VoiceOver and other assistive apps while it's up.
            .accessibilityHidden(appState.presentedRecap != nil)
            .overlay { macRecap }
            // Nor does a full-screen video keep the toolbar: set here, on the window's root, because
            // the watch page's own request for a hidden toolbar lost to this one.
            .toolbar(appState.presentedRecap == nil && !appState.playerFullScreen ? .automatic : .hidden, for: .windowToolbar)
        #elseif os(tvOS)
        tvTabView
        #else
        tabView
        #endif
    }

    #if os(macOS)
    @ViewBuilder private var macRecap: some View {
        if let period = appState.presentedRecap {
            let id = Profiles.currentId
            RecapStoryView(period: period, owner: RecapOwner(profiles.profile(id)),
                           onClose: closeRecap)
                // A different recap asked for while one is up (a shortcut, a link) starts afresh.
                .id(period)
                .ignoresSafeArea()
                .accessibilityAddTraits(.isModal)
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
        }
    }

    private func closeRecap() {
        withAnimation(.smooth(duration: 0.3)) { appState.presentedRecap = nil }
    }
    #endif

    #if !os(macOS)
    /// The search tab stands apart from the others: iOS 27 does that with `.prominent`.
    private static var searchRole: TabRole {
        #if os(iOS)
        .prominent
        #else
        .search
        #endif
    }

    private func tabLabel(_ title: String, _ symbol: String, _ tab: AppTab) -> some View {
        Label(title, systemImage: symbol)
            .symbolEffect(.bounce, value: tabBounces[tab, default: 0])
    }

    /// Home: a plain house (`home.simple`, our own symbol; SF Symbols' houses have a chimney).
    private var homeTabLabel: some View {
        Label("Home", image: "home.simple")
            .symbolEffect(.bounce, value: tabBounces[.feed, default: 0])
    }

    #if os(iOS)
    private var tabView: some View {
        TabView(selection: Binding(get: { selection }, set: { new in
            // Picking Search shows the page (recent searches and the browse tiles); the keyboard waits
            // for a tap in the field, or a second tap on the tab (see `TabBarTapWatcher` below).
            if new != selection { tabBounces[new, default: 0] += 1 }
            selection = new
        })) {
            Tab(value: AppTab.feed) {
                NavigationStack(path: stack($feedPath)) { FeedView().withRoutes() }.floatingVideo(open: openNowPlaying).tint(.primary)
            } label: { homeTabLabel }
            Tab(value: AppTab.library) {
                NavigationStack(path: stack($libraryPath)) { LibraryView().withRoutes() }.floatingVideo(open: openNowPlaying).tint(.primary)
            } label: { tabLabel("Library", "books.vertical", .library) }
            Tab(value: AppTab.channels) {
                NavigationStack(path: stack($channelsPath)) { ChannelListView().withRoutes() }.floatingVideo(open: openNowPlaying).tint(.primary)
            } label: { tabLabel("Channels", "person.2", .channels) }
            Tab(value: AppTab.search, role: Self.searchRole) {
                NavigationStack(path: stack($searchPath)) { SearchView(initialQuery: demoSearch).withRoutes() }.floatingVideo(open: openNowPlaying).tint(.primary)
            } label: { tabLabel("Search", "magnifyingglass", .search) }
        }
        #if os(iOS)
        .tint(.metubeRed)  // the selected tab; each tab's own page is neutral (see above)
        .modifier(AdaptiveTabStyle())
        // Tapping Search again while on it: the system doesn't say, so watch the bar. The detached
        // search button sits at the bar's right end.
        .background(TabBarTapWatcher { fraction in
            if selection == .search, fraction > 0.78 {
                // Tapped again: back to an empty search page, keyboard up.
                searchPath = []
                appState.resetSearch()
            }
        })
        .fullScreenCover(isPresented: $coverOpen, onDismiss: {
            NowPlaying.shared.playerCoverShown = false
            coverPath = []
        }) {
            if let coverVideo {
                NavigationStack(path: coverStack) {
                    WatchView(summary: coverVideo)
                        .id(coverVideo.id)
                        .withRoutes()
                }
                .environment(\.videoTransition, nil)
                // Apple's zoom: out of the thumbnail or mini player, and a drag down zooms it back.
                .navigationTransition(.zoom(sourceID: coverSourceID, in: videoTransition))
                // While the video loads, the page closes with its minimise button rather than a pull:
                // when it starts playing, the zoom's target moves to the mini player, and a pull
                // under way at that moment lost hold of the page, which flew off across the screen.
                .interactiveDismissDisabled(coverLoading)
            }
        }
        // Held a moment after it starts too, so the zoom's move to the mini player has settled before
        // a pull can begin.
        .task(id: NowPlaying.shared.pageLoading) {
            let loading = NowPlaying.shared.pageLoading
            if !loading, coverLoading { try? await Task.sleep(for: .milliseconds(400)) }
            if !Task.isCancelled { coverLoading = loading }
        }
        // A soft tap as a video opens or tucks into the mini player.
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: coverOpen)
        // Once the video is playing, closing the page zooms it into the mini player. (Zooming back into
        // a card of the same video drawn before it started playing left the title bar stuck up in the
        // status bar.)
        .onChange(of: NowPlaying.shared.model?.summary.id) { _, id in
            if coverOpen, id != nil { coverSourceID = MiniPlayer.zoomID }
        }
        // The player bar is the tab bar's own accessory, and goes into the bar as it collapses. The
        // video floats over each tab's pages (see `floatingVideo`).
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: NowPlaying.shared.showsMiniPlayer) {
            MiniPlayerAccessory(onOpen: openNowPlaying)
        }
        #endif
    }
    #endif
    #endif

    #if os(tvOS)
    /// Apple TV: the tvOS sidebar. It opens with Menu or a press left, and folds into a small pill
    /// naming the section once one is chosen. Who's watching sits at its top; the library's pages each
    /// have their own place in it. Filled symbols, and a plain house for Home (`home.simple`, a symbol
    /// of our own: SF Symbols' houses have a chimney).
    private var tvTabView: some View {
        TabView(selection: Binding(get: { selection }, set: { selection = $0 })) {
            Tab(value: AppTab.search, role: .search) {
                NavigationStack(path: $searchPath) { SearchView(initialQuery: demoSearch).withRoutes() }
            } label: { Label("Search", systemImage: "magnifyingglass") }
            Tab(value: AppTab.feed) {
                NavigationStack(path: $feedPath) { FeedView().withRoutes() }
            } label: { Label("Home", image: "home.simple") }
            Tab(value: AppTab.channels) {
                NavigationStack(path: $channelsPath) { ChannelListView().withRoutes() }
            } label: { Label("Channels", systemImage: "person.2.fill") }
            TabSection("Library") {
                Tab(value: AppTab.watchLater) {
                    NavigationStack(path: tvPath(.watchLater)) { PlaylistView(playlistId: Playlist.watchLaterId).withRoutes() }
                } label: { Label("Watch Later", systemImage: "clock.fill") }
                Tab(value: AppTab.liked) {
                    NavigationStack(path: tvPath(.liked)) { PlaylistView(playlistId: Playlist.likedId).withRoutes() }
                } label: { Label("Liked", systemImage: "hand.thumbsup.fill") }
                Tab(value: AppTab.history) {
                    NavigationStack(path: tvPath(.history)) { HistoryView().withRoutes() }
                } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                Tab(value: AppTab.recap) {
                    NavigationStack(path: tvPath(.recap)) { RecapHubView().withRoutes() }
                } label: { Label("Recap", systemImage: "sparkles") }
                Tab(value: AppTab.library) {
                    NavigationStack(path: $libraryPath) { LibraryView().withRoutes() }
                } label: { Label("Playlists", systemImage: "music.note.list") }
            }
            // In a section of its own so it's last (loose tabs are listed above sections). tvOS has no
            // way to pin a tab to the sidebar's foot: hidden tabs and a bottom bar aren't available there.
            TabSection {
                Tab(value: AppTab.settings) {
                    NavigationStack(path: tvPath(.settings)) { SettingsView().withRoutes() }
                } label: { Label("Settings", systemImage: "gearshape.fill") }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewSidebarHeader { TVSidebarProfile { askingWhoIsWatching = true } }
        .background(TVSidebarBackHook(showing: sidebarPlace, isHome: selection == .feed && feedPath.isEmpty))
    }

    /// Where the section showing is in the sidebar, as `tvTabView` lists them.
    private var sidebarPlace: (group: Int, row: Int, count: Int) {
        let groups: [[AppTab]] = [[.search, .feed, .channels], [.watchLater, .liked, .history, .recap, .library], [.settings]]
        for (group, tabs) in groups.enumerated() {
            if let row = tabs.firstIndex(of: selection) { return (group, row, tabs.count) }
        }
        return (0, 1, 3)
    }

    /// The stacks of the sidebar's library pages and Settings.
    private func tvPath(_ tab: AppTab) -> Binding<[Route]> {
        Binding(get: { tvPaths[tab, default: []] }, set: { tvPaths[tab] = $0 })
    }
    #endif



    /// Read on the background worker: history can be thousands of videos, and this runs after saves
    /// (every 15 s while playing).
    @discardableResult
    private func refreshProgress() async -> Bool {
        let progress = await LibraryMaintenance.background().progressByVideo(profile: Profiles.currentId)
        guard progress != progressByVideo else { return false }
        progressByVideo = progress
        return true
    }

    /// Saves come in bursts (and every few seconds while playing): coalesce them.
    @State private var shapeChanged = true

    private func scheduleProgressRefresh() {
        progressRefresh?.cancel()
        progressRefresh = Task {
            // Long enough to take a burst of saves as one, short enough that bars move at once.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            // The widgets' lists: only when a bar moved, or something was added or removed.
            let moved = await refreshProgress()
            if moved || shapeChanged {
                shapeChanged = false
                await WidgetShelfWriter.update()
            }
        }
    }

    private var avatarsByChannel: [String: String] {
        ChannelAvatars.shared.known.merging(subscriptions.compactMap { sub in sub.avatarURL.map { (sub.channelId, $0) } }, uniquingKeysWith: { _, followed in followed })
    }

    #if !os(tvOS)
    private func perform(_ action: PaletteAction) {
        switch action {
        case .tab(let tab):
            selection = tab
        case .feedGroup(let id):
            UserDefaults.standard.set(id, forKey: FeedFilter.groupKey)
            feedPath = []
            selection = .feed
        case .route(let route):
            show(route)
        case .search(let query):
            #if os(macOS)
            show(.search(query))
            #else
            selection = .search
            appState.requestSearch(query)
            #endif
        }
    }
    #endif

    /// Opens a page. The Mac's detail column is one stack, so it pushes onto whatever is showing;
    /// elsewhere it goes on the Home tab.
    private func show(_ route: Route) {
        #if os(iOS)
        if Self.zoomsWatchPage, present(route) { return }
        #endif
        #if !os(macOS)
        selection = .feed
        #endif
        feedPath.append(route)
    }

    #if os(iOS)
    /// Closes the watch page, leaving the video in the mini player: the zoom layer zooms back into it
    /// (iPhone); on iPad the video pages are popped off the current tab's stack.
    private func minimizeVideo() {
        if coverOpen {
            if NowPlaying.shared.model != nil { coverSourceID = MiniPlayer.zoomID }
            coverOpen = false
            return
        }
        func trimmed(_ path: [Route]) -> [Route] {
            var path = path
            while let last = path.last, last.isVideoPage { path.removeLast() }
            return path
        }
        switch selection {
        case .library: libraryPath = trimmed(libraryPath)
        case .channels: channelsPath = trimmed(channelsPath)
        case .search: searchPath = trimmed(searchPath)
        default: feedPath = trimmed(feedPath)
        }
    }

    /// A tab's (or the zoom layer's) stack, with video pages opened as the zoom layer on iPhone.
    private func stack(_ path: Binding<[Route]>) -> Binding<[Route]> {
        Binding(get: { path.wrappedValue }, set: { new in
            if Self.zoomsWatchPage, new.count > path.wrappedValue.count, let last = new.last, last.isVideoPage {
                path.wrappedValue = Array(new.dropLast())
                present(last)  // after: opening from inside the layer also clears the layer's own stack
            } else {
                path.wrappedValue = new
            }
        })
    }

    /// The zoom layer's stack. It holds only the video: another video swaps in, and anything else (a
    /// channel, a playlist) opens on the tab underneath, as a page of the app, while the video tucks
    /// into the mini player and plays on. (Pushed inside the layer, a channel page sat above the tabs
    /// and the mini player, with no way back to either but closing it.)
    private var coverStack: Binding<[Route]> {
        Binding(get: { coverPath }, set: { new in
            guard new.count > coverPath.count, let last = new.last else { coverPath = new; return }
            if last.isVideoPage {
                present(last)
            } else {
                minimizeVideo()
                push(last)
            }
        })
    }

    /// Opens a video (or a playlist from the top) as the zoom layer. Already open: it switches video.
    @discardableResult
    private func present(_ route: Route) -> Bool {
        let video: VideoSummary
        switch route {
        case .video(let summary):
            video = summary
        case .playAll(let playlistId, let shuffled):
            let playlist = context.playable(playlistId)
            guard let first = PlayQueue.shared.play(list: playlistId, name: playlist.name, videos: playlist.videos, shuffled: shuffled) else { return true }
            video = first
        default:
            return false
        }
        if coverOpen {
            // Already watching: the layer's page becomes the new video. From a page opened inside it
            // (a channel), go back first and swap once that has settled: swapping mid-pop makes the
            // old page briefly reappear and take playback back.
            if coverPath.isEmpty {
                coverSwap?.cancel()
                coverVideo = video
            } else {
                coverPath = []
                // (Only the last one chosen: an earlier wait mustn't land after a later choice.)
                coverSwap?.cancel()
                coverSwap = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled else { return }
                    coverVideo = video
                }
            }
            return true
        }
        coverPath = []
        coverVideo = video
        coverSourceID = video.id
        NowPlaying.shared.playerCoverShown = true
        coverOpen = true
        return true
    }
    #endif

    /// The mini player's Open: the playing video's page (zooming out of the mini player on iPhone).
    private func openNowPlaying() {
        guard let model = NowPlaying.shared.model else { return }
        let route = Route.video(model.shareSummary)
        #if os(macOS)
        feedPath.append(route)
        #else
        #if os(iOS)
        if Self.zoomsWatchPage {
            present(route)
            coverSourceID = MiniPlayer.zoomID  // out of the mini player
            return
        }
        #endif
        push(route)
        #endif
    }

    #if os(tvOS)
    private func stack(_ path: Binding<[Route]>) -> Binding<[Route]> { path }
    #endif

    #if !os(macOS)
    private func push(_ route: Route) {
        switch selection {
        case .library: libraryPath.append(route)
        case .channels: channelsPath.append(route)
        case .search: searchPath.append(route)
        #if os(tvOS)
        case .watchLater, .liked, .history, .recap, .settings: tvPaths[selection, default: []].append(route)
        #endif
        default:
            selection = .feed
            feedPath.append(route)
        }
    }
    #endif

    private func createPlaylist() {
        let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
        newPlaylistName = ""
        guard !name.isEmpty else { return }
        if let id = YouTubePlaylist.id(from: name) {
            importYouTubePlaylist(id, adding: appState.newPlaylistVideo)
            return
        }
        let list = Playlist(name: name)
        context.insert(list)
        if let video = appState.newPlaylistVideo { context.add(video, to: list) }
        context.saveOrLog()
    }

    /// A pasted YouTube playlist link: fetch it, add it to the library, and open it.
    private func importYouTubePlaylist(_ id: String, adding video: VideoSummary?) {
        appState.importingPlaylist = true
        Task {
            defer { appState.importingPlaylist = false }
            do {
                let source = try await YouTubeEngine.shared.playlist(id)
                guard !source.videos.isEmpty else {
                    appState.alert = .init(title: "Empty Playlist", message: "“\(source.title)” has no videos that can be added. Private playlists can't be imported.")
                    return
                }
                let (list, _) = context.importYouTubePlaylist(id, source)
                if let video { context.add(video, to: list) }
                // Opened where you are (Library on iPhone), not on Home.
                #if os(macOS)
                feedPath.append(.playlist(list.playlistId))
                #else
                push(.playlist(list.playlistId))
                #endif
            } catch {
                appState.alert = .init(title: "Couldn't Add Playlist",
                                       message: "Check the link, and that the playlist is public or unlisted. (\(error.localizedDescription))")
            }
        }
    }

    private var demoSearch: String? {
        #if DEBUG
        DemoLaunch.value("--demo-search")
        #else
        nil
        #endif
    }

    #if DEBUG
    private func applyDemoLaunch() {
        DemoLaunch.seedIfNeeded(context)
        #if os(tvOS)
        if let count = DemoLaunch.value("--demo-history").flatMap(Int.init) { DemoLaunch.fillHistory(count, in: context) }
        #endif
        #if !os(tvOS)
        if CommandLine.arguments.contains("--hang-log") { DemoLaunch.logHangs() }
        #if os(macOS)
        if let path = DemoLaunch.value("--window-shot") { DemoLaunch.shootWindow(to: path) }
        #endif
        if let count = DemoLaunch.value("--demo-history").flatMap(Int.init) { DemoLaunch.fillHistory(count, in: context) }
        if let folder = DemoLaunch.value("--demo-takeout") { appState.importFromTakeout(at: URL(fileURLWithPath: folder), into: context) }
        #endif
        if DemoLaunch.value("--demo-palette") != nil { appState.showPalette = true }
        #if !os(tvOS)
        if CommandLine.arguments.contains("--demo-downloads") {
            DownloadManager.shared.showDemo()
            #if os(macOS)
            selection = .downloads
            #else
            selection = .library
            libraryPath = [.downloads]
            #endif
        }
        #endif
        switch DemoLaunch.value("--demo-tab") {
        #if os(macOS)
        case "browse": selection = .browse
        case "history": selection = .history
        case "watchlater": selection = .watchLater
        #elseif os(tvOS)
        case "history": selection = .history
        case "watchlater": selection = .watchLater
        case "library": selection = .library
        #else
        case "library": selection = .library
        case "history": selection = .library; libraryPath = [.history]
        case "watchlater": selection = .library; libraryPath = [.playlist(Playlist.watchLaterId)]
        #endif
        case "channels": selection = .channels
        case "search": selection = .search
        case "recap":
            #if os(macOS) || os(tvOS)
            selection = .recap
            #else
            selection = .library
            libraryPath = [.recap]
            #endif
        case "settings":
            #if os(iOS)
            selection = .library
            libraryPath = [.settings]
            #elseif os(macOS)
            // The Settings window, on its last tab (or the one named with --demo-settings-tab).
            if let tab = DemoLaunch.value("--demo-settings-tab") { UserDefaults.standard.set(tab, forKey: "settings.tab") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { openSettings() }
            #else
            selection = .settings
            #endif
        default: break
        }
        if let query = demoSearch {
            #if os(macOS)
            feedPath = [.search(query)]
            #else
            selection = .search
            #endif
        }
        if let id = DemoLaunch.value("--demo-channel") { show(.channel(id: id, name: nil)) }
        if let id = DemoLaunch.value("--demo-playlist") { show(.playlist(id)) }
        // `--demo-sleep <minutes>`: the sleep timer already set (its ring in the player's controls).
        if let minutes = DemoLaunch.value("--demo-sleep").flatMap(Int.init) { SleepTimer.shared.set(.minutes(minutes)) }
        if let id = DemoLaunch.value("--demo-video") {
            show(.video(VideoSummary(id: id, title: "", author: nil, channelId: nil, duration: nil,
                                     thumbnail: nil, views: nil, published: nil)))
        }
    }
    #endif
}

/// Your channels: A to Z with an index on iPhone and iPad, a grid of pictures on the Mac (whose sidebar
/// lists them too), a list on Apple TV.
struct ChannelListView: View {
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    #if os(tvOS)
    static let avatarSize: CGFloat = 60
    #else
    static let avatarSize: CGFloat = 32
    #endif

    var body: some View {
        Group {
            if subscriptions.isEmpty {
                ContentUnavailableView("No Channels Yet", systemImage: "person.2",
                                       description: Text("Subscribe from any channel page."))
            } else {
                #if os(iOS)
                // By first letter, with the letters down the side to jump through a long list.
                List {
                    ForEach(sections, id: \.letter) { section in
                        Section(section.letter) {
                            ForEach(section.channels) { row($0) }
                        }
                        .sectionIndexLabel(section.letter)
                    }
                }
                .listSectionIndexVisibility(.visible)
                // One list under letter headings, not a card for every channel; no arrows, which ran
                // into the letters down the side.
                .listStyle(.plain)
                .navigationLinkIndicatorVisibility(.hidden)
                .overlay {
                    if sections.isEmpty { ContentUnavailableView.search(text: query) }
                }
                #elseif os(macOS)
                macGrid
                #else
                List(subscriptions) { row($0) }
                #endif
            }
        }
        .navigationTitle(tvUntitled("Channels"))
        #if os(iOS)
        .tabPageTitle()
        .searchable(text: $query, prompt: "Find a Channel")
        #elseif os(macOS)
        .navigationSubtitle(subscriptions.count == 1 ? "1 channel" : "\(subscriptions.count) channels")
        .searchable(text: $query, placement: .toolbar, prompt: "Find a Channel")
        #endif
    }

    #if os(macOS)
    @Environment(FeedModel.self) private var feed

    private var macGrid: some View {
        let shown = query.isEmpty ? subscriptions : subscriptions.filter { $0.name.localizedStandardContains(query) }
        let fresh = freshChannels
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 170), spacing: 18, alignment: .top)], spacing: 22) {
                ForEach(shown) { sub in
                    NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
                        VStack(spacing: 10) {
                            AvatarView(url: sub.avatarURL, name: sub.name, size: 88)
                                .overlay(alignment: .topTrailing) {
                                    if fresh.contains(sub.channelId) {
                                        Circle().fill(Color.accentBlue)
                                            .frame(width: 14, height: 14)
                                            .overlay { Circle().strokeBorder(.background, lineWidth: 2.5) }
                                            .offset(x: -4, y: 4)
                                    }
                                }
                            Text(sub.name)
                                .font(.callout.weight(.medium))
                                .lineLimit(2, reservesSpace: true)  // every row the same height
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .hoverLift()
                    .accessibilityLabel(fresh.contains(sub.channelId) ? "\(sub.name), new videos" : sub.name)
                }
            }
            .padding(Layout.pagePadding)
        }
        .overlay {
            if shown.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }

    /// Channels with an upload from the last day (the blue dot, as in the sidebar).
    private var freshChannels: Set<String> {
        let cutoff = Date.now.addingTimeInterval(-86_400)
        return Set(feed.videos.filter { ($0.publishedDate ?? .distantPast) > cutoff }.compactMap(\.channelId))
    }
    #endif

    private func row(_ sub: Subscription) -> some View {
        NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
            HStack(spacing: Self.avatarSize * 0.4) {
                AvatarView(url: sub.avatarURL, name: sub.name, size: Self.avatarSize)
                Text(sub.name)
            }
        }
    }

    #if !os(tvOS)
    @State private var query = ""
    #endif

    #if os(iOS)

    /// The channels (those matching the search) under their first letter; "#" for the rest.
    private var sections: [(letter: String, channels: [Subscription])] {
        let shown = query.isEmpty ? subscriptions : subscriptions.filter { $0.name.localizedStandardContains(query) }
        let grouped = Dictionary(grouping: shown) { sub -> String in
            guard let first = sub.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).first,
                  first.isLetter, first.isASCII else { return "#" }
            return String(first).uppercased()
        }
        return grouped.keys.sorted { a, b in a == "#" ? false : b == "#" ? true : a < b }
            .map { ($0, grouped[$0] ?? []) }
    }
    #endif
}

#if os(iOS)
/// iPad gets a sidebar; iPhone gets the system Liquid Glass tab bar, with Search in its own circle
/// at the trailing edge (the `.search` role). Apple TV has its own sidebar (`tvTabView`).
private struct AdaptiveTabStyle: ViewModifier {
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content.tabViewStyle(.sidebarAdaptable)
        } else {
            content.tabViewStyle(.tabBarOnly)
        }
    }
}
#endif

#if os(iOS)
import UIKit

/// SwiftUI's tab view says nothing when the tab that's already selected is tapped again. This listens
/// to taps on the system tab bar (without getting in their way), and reports where across it, 0...1.
private struct TabBarTapWatcher: UIViewRepresentable {
    let onTap: (_ fraction: CGFloat) -> Void

    func makeUIView(context: Context) -> Probe { Probe(onTap: onTap) }
    func updateUIView(_ view: Probe, context: Context) { view.onTap = onTap }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var onTap: (CGFloat) -> Void
        private weak var installedOn: UITabBar?

        init(onTap: @escaping (CGFloat) -> Void) {
            self.onTap = onTap
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            // The tab controller is built a moment after this view is in the window.
            for delay in [0.0, 0.3, 1.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.install() }
            }
        }

        private func install() {
            guard installedOn == nil, let root = window?.rootViewController, let bar = Self.tabBarController(in: root)?.tabBar else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            bar.addGestureRecognizer(tap)
            installedOn = bar
        }

        private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
            if let tab = controller as? UITabBarController { return tab }
            for child in controller.children { if let found = tabBarController(in: child) { return found } }
            if let presented = controller.presentedViewController { return tabBarController(in: presented) }
            return nil
        }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            guard let bar = tap.view, bar.bounds.width > 0 else { return }
            onTap(tap.location(in: bar).x / bar.bounds.width)
        }

        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }
    }
}
#endif

#if !os(tvOS)
/// What the library is busy with, wherever you are in the app: an import under way (with how far
/// along it is), then the titles being fetched for what came in. Small, and never in the way of a tap.
private struct LibraryWorkPill: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ZStack {
            if let notice = appState.notice {
                done(notice)
            } else if let work = appState.libraryWork {
                pill(work, fraction: appState.libraryProgress)
            } else if let titles = appState.titlesWork {
                pill("Fetching titles: \(titles.done.formatted()) of \(titles.total.formatted())",
                     fraction: Double(titles.done) / Double(max(titles.total, 1)))
            }
        }
        .animation(.smooth(duration: 0.3), value: appState.libraryWork == nil && appState.titlesWork == nil)
        .animation(.smooth(duration: 0.3), value: appState.notice)
        .sensoryFeedback(.success, trigger: appState.notice) { _, now in now != nil }
        .allowsHitTesting(false)
    }

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    /// Clear of what lives at the bottom: the tab bar on iPhone, and the mini player when one is up.
    /// (At the bottom because the top is where every page's title and buttons are.)
    private var clearance: CGFloat {
        let playing: CGFloat = NowPlaying.shared.model == nil ? 0 : 64
        #if os(iOS)
        return (sizeClass == .compact ? 62 : 14) + playing
        #else
        return 14 + playing + (NowPlaying.shared.model == nil ? 0 : 24)
        #endif
    }

    /// Something finished: a tick and what it was.
    private func done(_ label: String) -> some View {
        Label(label, systemImage: "checkmark.circle.fill")
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .glassCapsule(interactive: false)
            .padding(.bottom, clearance)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func pill(_ label: String, fraction: Double?) -> some View {
        HStack(spacing: 10) {
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1)).progressViewStyle(.circular).controlSize(.small)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(label).font(.footnote.weight(.semibold)).monospacedDigit().lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .glassCapsule(interactive: false)
        .padding(.bottom, clearance)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "")
    }
}
#endif

/// "No Connection", at the foot of the main tabs while there's none (not over a video's page).
private struct OfflinePill: View {
    let clearance: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shows: Bool {
        let playing = NowPlaying.shared
        return !Connection.shared.isConnected && playing.visiblePages == 0 && !playing.playerCoverShown
    }

    var body: some View {
        GlassEffectContainer {
            if shows {
                Label("No Connection", systemImage: "wifi.slash")
                    #if os(tvOS)
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .frame(height: 64)
                    #else
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    #endif
                    .glassEffect(.regular, in: .capsule)
                    .glassEffectTransition(.materialize)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .padding(.bottom, clearance)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: shows)
        .allowsHitTesting(false)
    }
}

#if os(tvOS)
/// Something just finished ("Profile Reset"), said at the bottom of the screen for a few seconds.
private struct DoneNotice: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ZStack {
            if let notice = appState.notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .frame(height: 72)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 60)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: appState.notice)
        .allowsHitTesting(false)
    }
}
#endif
