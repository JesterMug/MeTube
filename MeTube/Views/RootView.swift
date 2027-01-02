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
    /// Every playlist, from Library's few.
    case playlists
    case history
    case settings
    case search(String)
    /// A playlist from the top: the first video plays and the rest wait in the queue.
    case playAll(playlistId: String, shuffled: Bool)
    case downloads
    /// Downloads' Music page, or its Videos page.
    case downloadsOf(music: Bool)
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
    #if os(iOS)
    @Query(filter: Playlist.inProfile, sort: \Playlist.name) private var playlists: [Playlist]
    @State private var sidebarPictures = PadSidebarPictures()
    #endif
    @State private var selection: AppTab = .feed
    /// Each tab's symbol bounces when the tab is picked.
    @State private var tabBounces: [AppTab: Int] = [:]
    @Namespace private var videoTransition
    @State private var feedPath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var channelsPath: [Route] = []
    @State private var searchPath: [Route] = []
    #if !os(macOS)
    /// The stacks of the sidebar's other pages (Apple TV and iPad).
    @State private var sidebarPaths: [AppTab: [Route]] = [:]
    #endif
    #if os(tvOS)
    @State private var askingWhoIsWatching = false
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
        .overlay(alignment: .bottom) { BottomNotices(onContinue: continueFromTV) }
        #else
        .overlay(alignment: .bottom) { BottomNotices() }
        #endif
        .firstLaunchWelcome()
        .onReceive(NotificationCenter.libraryShapeChanged) {
            KoTubeShortcuts.namesMayHaveChanged()
            // The playlist being played follows its own changes (a video added or removed, a rename,
            // the playlist deleted), whether or not its page is open.
            PlayQueue.shared.followLibrary { context.playable($0) }
        }
        // What each video was last played in follows too, once the changes have settled.
        .onReceive(NotificationCenter.libraryShapeChanged.debounce(for: .milliseconds(400), scheduler: RunLoop.main)) { PlayedLists.shared.follow(context) }
        .task(id: ProfileState.shared.currentId) {
            PlayedLists.shared.follow(context)
            // (The shared ones say so only when they change.)
            PlayedLists.shared.followShared(SharedPlaylists.shared.lists)
        }
        // (And the widgets' lists, and on Apple TV the Top Shelf's.)
        .task { await WatchProgress.shared.open() }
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
        .modifier(UploadAlertTidying())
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
            NowPlaying.shared.context = context
            Connection.shared.start()
            // Off the main thread: nothing at launch should wait on the library being read.
            Task { await LibraryMaintenance.background().foldImportedLikes() }
            #if !os(tvOS)
            // Reattach to downloads still running.
            _ = DownloadManager.shared
            #endif
            #if os(iOS)
            if minimizeAction == nil { minimizeAction = MinimizeVideoAction(run: minimizeVideo) }
            NowPlaying.shared.restoreFromPictureInPicture = { openNowPlaying() }
            #elseif os(tvOS)
            // Full screen from Picture in Picture: the video's page again, over whatever is showing.
            NowPlaying.shared.restoreFromPictureInPicture = {
                if let model = NowPlaying.shared.pictureInPictureModel { show(.video(model.summary)) }
            }
            #endif
        }
        .environment(\.channelAvatars, avatarsByChannel)
        .environment(\.watchProgress, WatchProgress.shared.byVideo)
        #if os(iOS)
        .environment(\.minimizeVideo, minimizeAction)
        #endif
        .environment(\.videoTransition, videoTransition)
        // Apple TV sets no tint: its accent colour is white already, and with any tint set, a question's
        // highlighted Cancel or OK keeps white words on its white button.
        #if !os(tvOS)
        // Neutral controls (white in dark mode, black in light): red is kept for
        // the moments that are KoTube's own (the selected tab, Play All, Subscribe, progress, switches).
        .tint(.primary)
        #if os(iOS)
        .toggleStyle(AccentSwitch())
        #endif
        #endif
        .onChange(of: SharePlayModel.shared.openRequests) {
            // Someone in the SharePlay session picked a video: open it here too.
            guard !isBehind, let video = SharePlayModel.shared.sharedVideo else { return }
            #if os(tvOS)
            // (The video on screen gives way to it there.)
            if NowPlaying.shared.isPlayerUp { return }
            #endif
            if case .video(let current) = frontRoute, current.id == video.id { return }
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
        // A tab chosen from the iPad's menu bar.
        .onChange(of: appState.tabRequest?.serial) {
            if let tab = appState.tabRequest?.tab { goTo(tab) }
        }
        #endif
        #if os(iOS)
        // (Until the video page is all the way gone: see `clearOfVideo`.)
        .modifier(AppQuestions(isInFront: !NowPlaying.shared.playerCoverShown, onCreate: createPlaylist))
        #else
        .modifier(AppQuestions(onCreate: createPlaylist))
        #endif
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
            // (Not a second copy of the page already showing.)
            if let route = appState.routeRequest?.route, route.isVideoPage || route != frontRoute { show(route) }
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

    #if !os(tvOS)
    /// A video handed over from another device: its moment is written into history (as if watched
    /// here, which in a sense it was), and it's opened there (a song too).
    private func continueWatching(_ activity: NSUserActivity) {
        guard let info = activity.userInfo, let id = info["videoId"] as? String else { return }
        let position = (info["position"] as? Double).map { $0.isFinite ? max(0, $0) : 0 } ?? 0
        carryOn(id: id, title: info["title"] as? String, author: info["author"] as? String, channelId: info["channelId"] as? String,
                length: info["length"] as? Int, position: position)
    }

    private func carryOn(id: String, title: String?, author: String?, channelId: String?, length: Int?, position: Double) {
        guard DeepLink.isVideoId(id) else { return }
        let title = title.map { String($0.prefix(200)) }
        // Already playing here: it just moves to that moment.
        if NowPlaying.shared.playing?.videoId == id {
            DeepLinkRouter.shared.open(.video(id: id, title: title, at: position >= 5 ? position : nil))
            return
        }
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
        let isOver = length.map { Watched.isFinished(position: position, length: Double($0)) } ?? false
        DeepLinkRouter.shared.open(.video(id: id, title: title, at: position >= 5 && !isOver ? position : nil))
    }
    #endif

    #if !os(tvOS)
    private func continueFromTV(_ playing: TVHandover.Playing) {
        carryOn(id: playing.videoId, title: playing.title, author: playing.author, channelId: playing.channelId,
                length: playing.length, position: playing.positionNow)
    }
    #endif

    /// Another window is in front: it answers instead.
    private var isBehind: Bool { AppState.front.map { $0 !== appState } ?? false }

    /// Acts on a request from a widget, a link, Siri or Shortcuts.
    private func handleDeepLink() {
        guard !isBehind else { return }
        #if os(tvOS)
        // A video fills the screen: it's closed first, or what was asked for would open behind it. (Not for that same video.)
        if NowPlaying.shared.isPlayerUp, let link = DeepLinkRouter.shared.pending {
            if case .video(let id, _, _) = link, NowPlaying.shared.playing?.videoId == id {} else {
                NowPlaying.shared.closePlayer()
                Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    handleDeepLink()
                }
                return
            }
        }
        #endif
        guard let link = DeepLinkRouter.shared.take() else { return }
        switch link {
        case .video(let id, let title, let start):
            // Playing already: it moves to that moment, and a page that's showing it isn't opened again.
            if let playing = NowPlaying.shared.playing, playing.videoId == id {
                if let start {
                    playing.move(to: start)
                    playing.resume()
                }
                #if os(tvOS)
                if PlaybackSession.current?.isInPictureInPicture == false { return }
                #else
                if NowPlaying.shared.visiblePages > 0, NowPlaying.shared.model?.summary.id == id { return }
                #endif
            } else if let start {
                PlaybackSession.nextStart = (id, start, .now)
            }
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
            if frontRoute == .playlist(Playlist.watchLaterId) || (selection == .watchLater && frontRoute == nil) {
                // (Its page answers the request.)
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
            #if os(tvOS)
            // (Its first page, whatever was open in it.)
            feedPath = []
            selection = .feed
            #else
            goTo(.feed)
            #endif
        case .downloads:
            revealPages()
            #if os(macOS)
            goTo(.downloads)
            #elseif os(iOS)
            // In the Library tab, where Downloads lives; straight to it if it's already open there.
            selection = .library
            if libraryPath.last != .downloads { libraryPath = [.downloads] }
            #else
            selection = .feed
            #endif
        case .library:
            revealPages()
            #if os(macOS)
            // The Mac's sidebar lists the library's pages one by one: History is the first of them.
            goTo(.history)
            #elseif os(iOS)
            // The Library page itself, not a page left open inside it.
            selection = .library
            libraryPath = []
            #else
            libraryPath = []
            selection = .library
            #endif
        case .search(let query):
            revealPages()
            if query.isEmpty {
                #if os(macOS)
                // (The Mac has no Search page: its field is on every page.)
                WindowSearch.focusFront()
                #else
                selection = .search
                appState.focusSearch()
                #endif
            } else {
                #if os(macOS)
                perform(.search(query))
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
        // (A shared playlist's videos aren't in the library: asked for as it plays.)
        if context.playable(playlistId).videos.isEmpty {
            revealPages()
            show(playlistId.hasPrefix(SharedPlaylist.idPrefix) ? .sharedPlaylist(playlistId) : .playlist(playlistId))
        } else {
            show(.playAll(playlistId: playlistId, shuffled: shuffled))
        }
    }

    /// Mac: a split view with a floating glass sidebar. iPhone, iPad and Apple TV: a tab view.
    @ViewBuilder private var navigationRoot: some View {
        #if os(macOS)
        MacSplitView(selection: $selection, feedPath: $feedPath, onOpenNowPlaying: openNowPlaying, onChoose: perform)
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
        withAnimation(.soft) { appState.presentedRecap = nil }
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
    private var userPlaylists: [Playlist] { playlists.filter { !$0.isBuiltIn } }

    private func leaveMissingPage() {
        switch selection {
        case .playlist(let id) where !playlists.contains { $0.playlistId == id }: selection = .feed
        case .channel(let id) where !subscriptions.contains { $0.channelId == id }: selection = .feed
        default: break
        }
    }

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
            if UIDevice.current.userInterfaceIdiom == .pad {
                PadSidebarTabs(playlists: userPlaylists, shared: SharedPlaylists.shared.shown, channels: subscriptions,
                               pictures: sidebarPictures, path: { stack(sidebarPath($0)) }, openNowPlaying: openNowPlaying)
            }
        }
        .task(id: subscriptions.count) {
            guard UIDevice.current.userInterfaceIdiom == .pad else { return }
            // (After the launch: the sidebar's names are there meanwhile.)
            try? await Task.sleep(for: .seconds(2))
            await sidebarPictures.load(subscriptions.map { ($0.channelId, $0.avatarURL) })
        }
        // The page in the sidebar is gone (deleted, or unsubscribed): on to Home.
        .onChange(of: userPlaylists.map(\.playlistId)) { leaveMissingPage() }
        .onChange(of: subscriptions.map(\.channelId)) { leaveMissingPage() }
        // (Only one that was there and went: a playlist just joined is opened before its list arrives.)
        .onChange(of: SharedPlaylists.shared.shown.map(\.id)) { before, now in
            if case .sharedPlaylist(let id) = selection, before.contains(id), !now.contains(id) { selection = .feed }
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
            TitleBarFix.layOutAgain()
            NowPlaying.shared.playerCoverShown = false
        }) {
            if let coverVideo {
                NavigationStack(path: coverStack) {
                    WatchView(summary: coverVideo)
                        .id(coverVideo.id)
                        .withRoutes()
                }
                .environment(\.videoTransition, nil)
                // (What's asked and said at the app's root would be under this.)
                .modifier(AppQuestions(onCreate: createPlaylist))
                .overlay(alignment: .bottom) { LibraryWorkPill(isOverVideo: true).padding(.bottom, 14) }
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
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: HistoryStress.closeVideo)) { _ in minimizeVideo() }
        #endif
        // A soft tap as a video opens or tucks into the mini player.
        .feels(.land, trigger: coverOpen)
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
                    NavigationStack(path: sidebarPath(.watchLater)) { PlaylistView(playlistId: Playlist.watchLaterId).withRoutes() }
                } label: { Label("Watch Later", systemImage: "clock.fill") }
                Tab(value: AppTab.liked) {
                    NavigationStack(path: sidebarPath(.liked)) { PlaylistView(playlistId: Playlist.likedId).withRoutes() }
                } label: { Label("Liked", systemImage: "hand.thumbsup.fill") }
                Tab(value: AppTab.history) {
                    NavigationStack(path: sidebarPath(.history)) { HistoryView().withRoutes() }
                } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                Tab(value: AppTab.recap) {
                    NavigationStack(path: sidebarPath(.recap)) { RecapHubView().withRoutes() }
                } label: { Label("Recap", systemImage: "sparkles") }
                Tab(value: AppTab.library) {
                    NavigationStack(path: $libraryPath) { LibraryView().withRoutes() }
                } label: { Label("Playlists", systemImage: "music.note.list") }
            }
            // In a section of its own so it's last (loose tabs are listed above sections). tvOS has no
            // way to pin a tab to the sidebar's foot: hidden tabs and a bottom bar aren't available there.
            TabSection {
                Tab(value: AppTab.settings) {
                    NavigationStack(path: sidebarPath(.settings)) { SettingsView().withRoutes() }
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

    #endif

    #if !os(macOS)
    private func sidebarPath(_ tab: AppTab) -> Binding<[Route]> {
        Binding(get: { sidebarPaths[tab, default: []] }, set: { sidebarPaths[tab] = $0 })
    }
    #endif



    private var avatarsByChannel: [String: String] {
        ChannelAvatars.shared.known.merging(subscriptions.compactMap { sub in sub.avatarURL.map { (sub.channelId, $0) } }, uniquingKeysWith: { _, followed in followed })
    }

    #if !os(tvOS)
    private func perform(_ action: PaletteAction) {
        switch action {
        case .tab(let tab):
            goTo(tab)
        case .feedGroup(let id):
            UserDefaults.standard.set(id, forKey: FeedFilter.groupKey)
            feedPath = []
            selection = .feed
        case .route(let route):
            show(route)
        case .settings:
            #if os(macOS)
            openSettings()
            #else
            show(.settings)
            #endif
        case .search(let query):
            #if os(macOS)
            // (Another search takes the place of the one showing: Back goes through them, one page each.)
            if case .search? = feedPath.last { feedPath[feedPath.count - 1] = .search(query) } else { show(.search(query)) }
            #else
            selection = .search
            appState.requestSearch(query)
            #endif
        }
    }
    #endif

    /// Opens a page over whatever is showing, so Back returns there: on the Mac's one stack, or the
    /// stack of the tab that's open.
    private func show(_ route: Route) {
        #if os(iOS)
        if Self.zoomsWatchPage, present(route) { return }
        #endif
        #if os(macOS)
        feedPath = WindowHistory.opening(route, from: .init(selection: selection, path: feedPath)).path
        #else
        push(route)
        #endif
    }

    #if os(macOS)
    /// Goes to one of the sidebar's pages, back to its first page if it's the one you're in already.
    private func goTo(_ tab: AppTab) {
        if selection == tab { feedPath = WindowHistory.choosing(tab, from: .init(selection: selection, path: feedPath)).path } else { selection = tab }
    }
    #endif

    /// The page on top of the stack that's showing.
    private var frontRoute: Route? {
        #if os(macOS)
        feedPath.last
        #else
        switch selection {
        case .feed: feedPath.last
        case .library: libraryPath.last
        case .channels: channelsPath.last
        case .search: searchPath.last
        default: sidebarPaths[selection]?.last
        }
        #endif
    }

    #if os(iOS)
    /// Goes to a tab, as a tap on it does: the one already showing goes back to its first page.
    private func goTo(_ tab: AppTab) {
        if coverOpen { minimizeVideo() }
        guard selection == tab else { selection = tab; return }
        switch tab {
        case .feed: feedPath = []
        case .library: libraryPath = []
        case .channels: channelsPath = []
        case .search: searchPath = []
        default: sidebarPaths[tab] = []
        }
    }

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
        case .feed: feedPath = trimmed(feedPath)
        default: sidebarPaths[selection] = trimmed(sidebarPaths[selection, default: []])
        }
    }

    /// A tab's (or the zoom layer's) stack, with video pages opened as the zoom layer on iPhone.
    private func stack(_ path: Binding<[Route]>) -> Binding<[Route]> {
        Binding(get: { path.wrappedValue }, set: { new in
            if Self.zoomsWatchPage, new.count > path.wrappedValue.count, let last = new.last, last.isVideoPage {
                path.wrappedValue = Array(new.dropLast())
                present(last)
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
        Binding(get: { [] }, set: { new in
            guard let last = new.last else { return }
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
            // Already watching: the layer's page becomes the new video.
            coverVideo = video
            return true
        }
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

    #if !os(macOS)
    private func push(_ route: Route) {
        switch selection {
        case .library: libraryPath.append(route)
        case .channels: channelsPath.append(route)
        case .search: searchPath.append(route)
        case .feed: feedPath.append(route)
        default: sidebarPaths[selection, default: []].append(route)
        }
    }
    #endif

    private func createPlaylist(_ name: String) {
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
        // (It can take a while, and only the Library page shows that it's under way.)
        appState.announce("Adding Playlist…", symbol: "plus.circle.fill")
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
        DemoLaunch.scrollPage()
        #endif
        #if os(macOS)
        if let path = DemoLaunch.value("--window-shot") { DemoLaunch.shootWindow(to: path) }
        #endif
        if let count = DemoLaunch.value("--demo-history").flatMap(Int.init) { DemoLaunch.fillHistory(count, in: context) }
        if let folder = DemoLaunch.value("--demo-takeout") { appState.importFromTakeout(at: URL(fileURLWithPath: folder), into: context) }
        #endif
        if DemoLaunch.value("--demo-palette") != nil { appState.showPalette = true }
        #if os(macOS)
        // `--demo-find <text>`: the search field, with that typed ("-" for nothing). `--demo-find-page`: in the page.
        if let text = DemoLaunch.value("--demo-find") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                WindowSearch.current?.focus(everywhere: !CommandLine.arguments.contains("--demo-find-page"))
                try? await Task.sleep(for: .seconds(0.5))
                if text != "-" { WindowSearch.current?.typed(text) }
                print("find: editing \(WindowSearch.current?.isEditing == true), open \(WindowSearch.current?.isOpen == true), narrowed \(WindowSearch.current?.isNarrowed == true)")
            }
        }
        #endif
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
        if let id = DemoLaunch.value("--demo-playlist") {
            show(CommandLine.arguments.contains("--demo-play") ? .playAll(playlistId: id, shuffled: false) : id.hasPrefix(SharedPlaylist.idPrefix) ? .sharedPlaylist(id) : .playlist(id))
        }
        // `--demo-sleep <minutes>`: the sleep timer already set (its ring in the player's controls).
        if let minutes = DemoLaunch.value("--demo-sleep").flatMap(Int.init) { SleepTimer.shared.set(.minutes(minutes)) }
        if let moves = DemoLaunch.value("--demo-shareplay-moves") {
            Task { @MainActor in
                for id in moves.split(separator: ",") {
                    try? await Task.sleep(for: .seconds(6))
                    if id == "back" {
                        #if os(macOS)
                        feedPath.removeLast()
                        #endif
                    } else if id.hasPrefix("+") {
                        show(.video(VideoSummary(id: String(id.dropFirst()), title: "", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)))
                    } else {
                        SharePlayModel.shared.pretendMove(to: String(id))
                    }
                    try? await Task.sleep(for: .seconds(1.5))
                    NSLog("[shareplay-demo] %@: playing %@, group at %@, pages %d", String(id), NowPlaying.shared.playing?.videoId ?? "-", SharePlayModel.shared.sharedVideo?.id ?? "-", NowPlaying.shared.visiblePages)
                }
            }
        }
        if let id = DemoLaunch.value("--demo-video") {
            show(.video(VideoSummary(id: id, title: "", author: nil, channelId: nil, duration: nil,
                                     thumbnail: nil, views: nil, published: nil)))
            #if os(macOS)
            // `--demo-pages <count>`: the page closed and another video's opened, that many times (what's
            // left in memory of the ones before).
            if let pages = DemoLaunch.value("--demo-pages").flatMap(Int.init) {
                Task { @MainActor in
                    for page in 1...max(1, pages) {
                        try? await Task.sleep(for: .seconds(3))
                        feedPath.removeAll()
                        try? await Task.sleep(for: .seconds(1))
                        show(.video(VideoSummary(id: "page\(page)", title: "", author: nil, channelId: nil, duration: nil,
                                                 thumbnail: nil, views: nil, published: nil)))
                    }
                }
            }
            #endif
        }
    }
    #endif
}

#if os(iOS)
/// The bar over Channels: the tab's title and a field on iPhone. On iPad the page names itself.
private struct ChannelsBar: ViewModifier {
    let isCompact: Bool
    @Binding var query: String
    let placement: SearchFieldPlacement

    func body(content: Content) -> some View {
        if isCompact {
            content.tabPageTitle(hasSearch: true).searchable(text: $query, placement: placement, prompt: "Find a Channel")
        } else {
            content.namesItself().searchable(text: $query, placement: .toolbar, prompt: "Find a Channel")
        }
    }
}
#endif

/// Your channels: A to Z with an index on iPhone and iPad, a grid of pictures on the Mac (whose sidebar
/// lists them too), a list on Apple TV.
struct ChannelListView: View {
    #if os(iOS)
    @Environment(\.watchProgress) private var progress
    @Environment(FeedModel.self) private var feed
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query(filter: ChannelGroup.inProfile, sort: \ChannelGroup.name) private var groups: [ChannelGroup]
    @State private var groupId = ""
    @State private var editingGroups = false
    #endif
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    /// (Under the taller title of the accessibility text sizes, it would otherwise wait for a pull.)
    private var searchPlacement: SearchFieldPlacement {
        typeSize.isAccessibilitySize ? .navigationBarDrawer(displayMode: .always) : .automatic
    }
    #endif
    #if os(tvOS)
    static let avatarSize: CGFloat = 60
    #else
    static let avatarSize: CGFloat = 42
    #endif

    var body: some View {
        Group {
            if subscriptions.isEmpty {
                LibraryEmptyState {
                    EmptyPage("No Channels Yet", symbol: "person.2", "Subscribe from any channel page.") { FindSomethingButton(title: "Find Channels") }
                }
                .houseLights()
            } else {
                #if os(iOS)
                if sizeClass == .compact { phoneList } else { ChannelWall(subscriptions: subscriptions, query: query) }
                #elseif os(macOS)
                ChannelWall(subscriptions: subscriptions, query: query)
                #else
                TVChannelWall(subscriptions: subscriptions)
                #endif
            }
        }
        .navigationTitle(tvUntitled("Channels"))
        #if os(iOS)
        .modifier(ChannelsBar(isCompact: sizeClass == .compact, query: $query, placement: searchPlacement))
        #elseif os(macOS)
        .namesItself(!subscriptions.isEmpty)
        .pageSearch("Channels", text: $query)
        #endif
    }

    #if os(iOS)
    /// iPhone: the ones with something new, then everyone by first letter, with the letters down the side to slide along.
    private var phoneList: some View {
        let fresh = ChannelNews.fresh(in: feed.videos, progress: progress), sections = sections
        // (A group deleted since counts as none, as in the chips.)
        let new = !groups.contains(where: { $0.groupId == groupId }) && query.isEmpty ? subscriptions.filter { fresh.contains($0.channelId) } : []
        return ScrollViewReader { proxy in
            List {
                if query.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        GroupChips(groups: groups, groupId: $groupId) { editingGroups = true }
                        if !new.isEmpty {
                            ScrollView(.horizontal) {
                                LazyHStack(alignment: .top, spacing: 8) {
                                    ForEach(new) { sub in
                                        // (A button's own menu: held, a list shows the context menu of the first thing in a row for all of them.)
                                        Menu { Section(sub.name) { UnsubscribeButton(sub) } } label: {
                                            VStack(spacing: 8) {
                                                ChannelBubble(sub: sub, size: 82, isNew: true)
                                                Text(sub.name).font(.footnote.weight(.semibold)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
                                            }
                                            .frame(width: 88)
                                        } primaryAction: {
                                            DeepLinkRouter.shared.open(.channel(id: sub.channelId, name: sub.name))
                                        }
                                        .menuStyle(.button)
                                        .buttonStyle(BubbleStyle())
                                        .accessibilityLabel("\(sub.name), new videos")
                                    }
                                }
                            }
                            .scrollIndicators(.hidden)
                            .shelfScrolling()
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: Layout.pagePadding, bottom: 4, trailing: Layout.pagePadding))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                ForEach(sections, id: \.letter) { section in
                    Section(section.letter) {
                        // (Clear, for the page's light.)
                        ForEach(section.channels) { sub in
                            row(sub, isNew: fresh.contains(sub.channelId))
                                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) { UnsubscribeButton(sub).tint(.red) }
                                .contextMenu { UnsubscribeButton(sub) }
                        }
                    }
                    .id(section.letter)
                }
            }
            .listStyle(.plain)
            .navigationLinkIndicatorVisibility(.hidden)
            .overlay {
                if sections.isEmpty {
                    if query.isEmpty { EmptyPage("No Channels in This Group", symbol: "folder", "Add some with Edit Groups.") } else { ContentUnavailableView.search(text: query) }
                }
            }
            .overlay(alignment: .trailing) {
                if sections.count > 4 {
                    LetterSlider(letters: sections.map(\.letter)) { proxy.scrollTo($0, anchor: .top) }.padding(.trailing, 2).padding(.top, 60)
                }
            }
        }
        .houseLights(.picture(new.first?.avatarURL ?? subscriptions.first?.avatarURL))
        .sheet(isPresented: $editingGroups) { GroupsEditor(startsNewGroup: groups.isEmpty) }
    }
    #endif

    private func row(_ sub: Subscription, isNew: Bool = false) -> some View {
        NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
            HStack(spacing: Self.avatarSize * 0.32) {
                AvatarView(url: sub.avatarURL, name: sub.name, size: Self.avatarSize).onScreenItem(channel: sub.channelId)
                Text(sub.name)
                if isNew { Circle().fill(Color.metubeRed).frame(width: 9, height: 9).accessibilityLabel("New videos") }
            }
        }
    }

    #if !os(tvOS)
    @State private var query = ""
    #endif

    #if os(iOS)

    /// The channels (those matching the search) under their first letter; "#" for the rest.
    private var sections: [(letter: String, channels: [Subscription])] {
        var shown = query.isEmpty ? subscriptions : subscriptions.filter { $0.name.localizedStandardContains(query) }
        #if os(iOS)
        // (A search is through all of them: the groups aren't on screen to say otherwise.)
        if query.isEmpty, let group = groups.first(where: { $0.groupId == groupId }) {
            let ids = Set(group.channelIds)
            shown = shown.filter { ids.contains($0.channelId) }
        }
        #endif
        return Letters.sections(shown, by: \.name).map { ($0.letter, $0.items) }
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


#if os(iOS)
/// The page under a video page can measure the space at its top part-way through the zoom back to it, and
/// keep that: its title was left under the clock until something moved it. Measured again once it's back.
@MainActor private enum TitleBarFix {
    /// On the main thread's next turn, never at once: this is asked for while SwiftUI is still putting the video page
    /// away, and laying a page out then goes back into SwiftUI before it's done. When that page had something new to
    /// show (History, with the video just watched moving up to Today), the app stopped there and then.
    static func layOutAgain() {
        Task { @MainActor in
            // (Another video opened meanwhile: done as that one closes.)
            guard !NowPlaying.shared.playerCoverShown else { return }
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            for window in windows {
                if let root = window.rootViewController { look(at: root, in: window) }
            }
        }
    }

    private static func look(at controller: UIViewController, in window: UIWindow) {
        guard let view = controller.viewIfLoaded, view.window === window else { return }
        var isLow = view.safeAreaInsets.top < window.safeAreaInsets.top
        #if DEBUG
        // (`--demo-title-fix`: every time, to see what it does to a page in the middle of something.)
        if CommandLine.arguments.contains("--demo-title-fix") { isLow = true }
        #endif
        if isLow, view.convert(view.bounds, to: nil).minY == 0 {
            let frame = view.frame
            UIView.performWithoutAnimation {
                view.frame = frame.offsetBy(dx: 0, dy: 1)
                view.layoutIfNeeded()
                view.frame = frame
                view.layoutIfNeeded()
            }
        }
        controller.children.forEach { look(at: $0, in: window) }
    }
}
#endif

/// What the app asks and tells from anywhere in it: a new playlist's name, what went wrong, and why a video was picked. At its root, and over
/// the video page on iPhone, which covers the root and what it would show.
private struct AppQuestions: ViewModifier {
    /// Nothing covers this place: it's the one to ask.
    var isInFront = true
    let onCreate: (String) -> Void
    @Environment(AppState.self) private var appState
    @State private var name = ""

    private var written: String { name.trimmingCharacters(in: .whitespaces) }

    func body(content: Content) -> some View {
        content
            .alert("New Playlist", isPresented: Binding(get: { isInFront && appState.newPlaylistPrompt }, set: { if isInFront { appState.newPlaylistPrompt = $0 } })) {
                TextField(prompt, text: $name)
                    #if !os(macOS)
                    .textInputAutocapitalization(.words)
                    #endif
                Button("Cancel", role: .cancel) { name = "" }
                Button("Create") {
                    onCreate(written)
                    name = ""
                }
                .disabled(written.isEmpty)
            } message: {
                if let video = appState.newPlaylistVideo {
                    Text("“\(video.title)” will be added to it.")
                } else {
                    Text("Paste a YouTube playlist link to add it with all its videos.")
                }
            }
            .alert(item: Binding(get: { isInFront ? appState.alert : nil }, set: { if isInFront { appState.alert = $0 } })) { alert in
                Alert(title: Text(alert.title), message: Text(alert.message))
            }
            .sheet(item: Binding(get: { isInFront ? appState.whyThis : nil }, set: { if isInFront { appState.whyThis = $0 } })) { WhyThisSheet(why: $0) }
    }

    private var prompt: String {
        #if os(tvOS)
        "Name or playlist link"  // (All that fits its field there.)
        #else
        "Name or YouTube playlist link"
        #endif
    }
}
