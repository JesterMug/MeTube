#if os(macOS)
import SwiftData
import SwiftUI

/// The Mac window: the system Liquid Glass sidebar (exactly as macOS draws it) with avatars, counts
/// and new-upload dots, and a detail column that runs under the transparent title bar.
struct MacSplitView: View {
    @Binding var selection: AppTab
    @Binding var feedPath: [Route]
    var onOpenNowPlaying: () -> Void = {}
    /// Goes to what's chosen in the window's search.
    var onChoose: (PaletteAction) -> Void = { _ in }

    @Environment(FeedModel.self) private var feed
    @Environment(AppState.self) private var appState
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query(filter: Playlist.inProfile, sort: \Playlist.name) private var playlists: [Playlist]
    @Environment(\.modelContext) private var context
    /// Videos per playlist and the channels with a new unwatched upload, worked out once per change
    /// (not on every redraw, and not by loading every playlist item and every history entry).
    @State private var itemCounts: [String: Int] = [:]
    @State private var freshChannels: Set<String> = []
    /// Each playlist's newest video, for the little cover beside its name.
    @State private var covers: [String: String] = [:]
    /// When each playlist had last changed as its cover was looked up.
    @State private var coversOf: [String: Date] = [:]
    @State private var channelsExpanded = Self.channelsExpandedSetting
    private static let channelsExpandedSetting = WatchedSetting("sidebar.channelsExpanded", default: true)
    @State private var recountQueued = false
    /// Where you've been in this window, for Back and Forward in the toolbar (`WindowHistory`).
    @State private var history = WindowHistory()
    /// The floating sidebar's state (each window its own).
    @State private var panel = FloatingSidebar()
    /// The search field in its toolbar, on every page.
    @State private var search = WindowSearch()
    @State private var flight = VideoFlight()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        @Bindable var appState = appState
        // The split view's own sidebar column is never shown, so it holds nothing: the sidebar floats
        // on glass over the window (`morphingSidebar`), and its button is the toolbar's own.
        NavigationSplitView(columnVisibility: floatingColumns) {
            Color.clear
                .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                // One continuous page under the title bar; toolbar items float on their own glass.
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        .modifier(WindowNavigationButtons(history: history, panel: panel))
        .environment(panel)
        // A narrow window keeps more of itself for the page.
        .onGeometryChange(for: Bool.self) { $0.size.width < MacSidebarStyle.narrowWindow } action: { panel.isNarrow = $0 }
        .onAppear {
            panel.toggle = toggleFloatingSidebar
            #if DEBUG
            if CommandLine.arguments.contains("--demo-travel") { TravelCheck.run(appState: appState, sidebar: toggleFloatingSidebar) }
            BesideCheck.run(appState: appState, panel: panel)
            #endif
        }
        .background { WithoutWindowPicture().accessibilityHidden(true) }
        .overlay(alignment: .topLeading) { morphingSidebar }
        .overlay { WindowSearchPanel(search: search) }
        .overlay { VideoFlightView(flight: flight) }
        .onChange(of: panel.isBeside(appState) ? panel.pageRoom : 0, initial: true) { _, room in appState.sidebarRoom = room }
        .onChange(of: selection) { closeFloatingSidebar() }
        .onChange(of: feedPath) { closeFloatingSidebar() }
        .onChange(of: appState.hidesSidebar) { _, hide in if !hide { closeFloatingSidebar() } }
        .task { refreshCounts(); refreshFresh() }
        .background { StartedWatcher(onChange: refreshFresh) }
        .task { await SharedPlaylists.shared.refresh() }
        .onChange(of: feed.contents) { refreshFresh() }
        .onChange(of: playlists.count) { refreshCounts() }
        // Saves (adding to a playlist, watching something, iCloud merges) can change both.
        // Several saves in the same instant (an iCloud merge) share one recount, on the next turn of the
        // main loop: no waiting, just no repeats.
        .onReceive(NotificationCenter.libraryShapeChanged) {
            guard !recountQueued else { return }
            recountQueued = true
            Task { @MainActor in
                recountQueued = false
                refreshCounts()
                refreshFresh()
            }
        }
    }

    // MARK: Sidebar

    /// The sidebar's list, on the floating glass.
    private var sidebarList: some View {
        List(selection: Binding<AppTab?>(get: { selection }, set: { if let new = $0 { selection = new } })) {
            Section {
                row(.feed, "Home", "house")
                row(.browse, "Browse", "square.grid.2x2")
            }
            Section("Library") {
                row(.watchLater, "Watch Later", "clock", count: itemCounts[Playlist.watchLaterId])
                row(.liked, "Liked Videos", "hand.thumbsup", count: itemCounts[Playlist.likedId])
                row(.history, "History", "clock.arrow.circlepath")
                row(.downloads, "Downloads", "arrow.down.circle",
                    count: DownloadManager.shared.finishedCount)
                row(.recap, "Recap", "sparkles")
            }
            if !userPlaylists.isEmpty {
                Section("Playlists") {
                    ForEach(userPlaylists) { list in
                        playlistRow(list)
                    }
                }
            }
            if !SharedPlaylists.shared.shown.isEmpty {
                Section("Shared Playlists") {
                    ForEach(SharedPlaylists.shared.shown) { list in
                        row(.sharedPlaylist(list.id), list.name, "person.2", count: list.items.count)
                    }
                }
            }
            Section("Channels", isExpanded: $channelsExpanded.value) {
                row(.channels, "All Channels", "person.2", count: subscriptions.count)
                ForEach(subscriptions) { sub in
                    channelRow(sub)
                }
            }
        }
        .listStyle(.sidebar)
    }

    /// The sidebar is one glass shape. Closed, it's a pill behind the window's buttons and the
    /// sidebar button. Open, it grows from that pill into the sidebar (the buttons stay on it).
    /// The list keeps its size throughout and only fades, so nothing in it is laid out again per frame.
    /// Theatre keeps the window for the video: the sidebar, asked for there, floats over it and goes
    /// again once something is picked, or with a click beside it or Escape.
    private var morphingSidebar: some View {
        let open = panel.isDrawnOpen(appState)
        // The space the window offers (under the toolbar too), which doesn't depend on what's drawn in it.
        return GeometryReader { space in
            let fullHeight = space.size.height
            ZStack(alignment: .topLeading) {
                if panel.overTheatre {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { closeFloatingSidebar() }
                        .accessibilityHidden(true)
                }
                // The list keeps its full size and is cut to the glass as the glass grows from the pill,
                // so it's never laid out again per frame and never shows outside the glass.
                sidebarList
                    .scrollContentBackground(.hidden)
                    // (Its rows start below the window's buttons, which sit on it.)
                    .padding(.top, 40)
                    .frame(width: panel.width, height: max(0, fullHeight - 2 * MacSidebarStyle.pillInset))
                    .opacity(open ? 1 : 0)
                    .frame(width: open ? panel.width : MacSidebarStyle.pillWidth,
                           height: open ? max(0, fullHeight - 2 * MacSidebarStyle.pillInset) : MacSidebarStyle.pillHeight,
                           alignment: .topLeading)
                    .clipShape(Self.glassShape)
                    .glassEffect(.regular, in: Self.glassShape)
                    .shadow(color: .black.opacity(open ? 0.3 : 0.15), radius: open ? 24 : 8, y: open ? 8 : 2)
                    // One inset open or closed: the corner by the window's buttons stays put and the glass
                // only grows right and down, so the buttons never shift on it. (At this inset a 20-point
                // corner is concentric with the window's.)
                .padding(MacSidebarStyle.pillInset)
                    .allowsHitTesting(open)
                    .accessibilityHidden(!open)
                    .onExitCommand { closeFloatingSidebar() }
            }
        }
        // Up behind the window's buttons, as a sidebar reaches.
        .ignoresSafeArea(.container, edges: .top)
        .opacity(appState.playerFullScreen ? 0 : 1)
    }

    /// Corners follow the window's own (concentric), never tighter than half the pill's height, so
    /// the closed pill is round at its ends.
    private static let glassShape = ConcentricRectangle(
        corners: .concentric(minimum: .fixed(MacSidebarStyle.pillHeight / 2)), isUniform: false)

    /// The split view's own sidebar stays hidden: asking it to show (a system command) opens or
    /// closes the floating one instead, beside the page, or over the video in theatre.
    private var floatingColumns: Binding<NavigationSplitViewVisibility> {
        Binding(get: { .detailOnly }, set: { shown in
            guard shown != .detailOnly else { return }
            toggleFloatingSidebar()
        })
    }

    private func toggleFloatingSidebar() {
        guard !appState.playerFullScreen else { return }
        guard !appState.hidesSidebar else {
            withAnimation(motion) { panel.overTheatre.toggle() }
            return
        }
        // The page slides with the glass (only an offset animates, see `BesideFloatingSidebar`) and is
        // laid out at its new width once: at the end when opening, so it's pushed aside whole and
        // nothing opens up on its right, and at the start when closing, for the same reason.
        // Up Next waits out of sight until the page has its width (it may move between beside and
        // below the video), then fades in where it lands.
        let opening = !panel.open
        var instant = Transaction(animation: nil)
        instant.disablesAnimations = true
        withTransaction(instant) {
            panel.open = opening
            panel.settling = true
            panel.isSliding = true
            if !opening { panel.laidOutOpen = false }
        }
        withAnimation(motion, completionCriteria: .logicallyComplete) {
            panel.drawnOpen = opening
        } completion: {
            // (A later click may have turned it back: that one finishes the job.)
            guard panel.open == opening else { return }
            withTransaction(instant) {
                panel.laidOutOpen = opening
                panel.isSliding = false
            }
            withAnimation(.easeOut(duration: 0.2)) { panel.settling = false }
        }
    }

    /// Watching a video, the sidebar folds into its pill and the video has the room. Back on a page, it's as it was
    /// left. (The page under it is another one by then, so it's laid out at its width from the start.)
    private func foldSidebar(_ watching: Bool) {
        if watching {
            guard !panel.isFolded else { return }
            panel.isFolded = true
            panel.wasOpen = panel.open
        } else {
            guard panel.isFolded else { return }
            panel.isFolded = false
        }
        let open = watching ? false : panel.wasOpen || panel.open
        var instant = Transaction(animation: nil)
        instant.disablesAnimations = true
        withTransaction(instant) {
            // (Opening or closing when the page changed: that one's finish no longer comes.)
            panel.settling = false
            panel.isSliding = false
            panel.open = open
            panel.laidOutOpen = open
        }
        withAnimation(motion) { panel.drawnOpen = open }
    }

    /// A soft spring, the sidebar growing from the pill. With Reduce Motion, a short plain ease.
    private var motion: Animation { reduceMotion ? .easeInOut(duration: 0.15) : MacSidebarStyle.motion }

    private func closeFloatingSidebar() {
        guard panel.overTheatre else { return }
        withAnimation(motion) { panel.overTheatre = false }
    }

    // MARK: Rows

    private var userPlaylists: [Playlist] { playlists.filter { !$0.isBuiltIn } }

    /// Said outright: the system makes the row picked bolder, and left one that was redrawn meanwhile (its picture came) so
    /// after another was picked.
    private func weight(_ tab: AppTab) -> Font.Weight { selection == tab ? .semibold : .regular }

    private func row(_ tab: AppTab, _ title: String, _ symbol: String, count: Int? = nil) -> some View {
        Label {
            HStack {
                Text(title).lineLimit(1).fontWeight(weight(tab))
                Spacer(minLength: 6)
                if let count, count > 0 {
                    Text(count.formatted()).font(.caption).foregroundStyle(.muted).monospacedDigit()
                }
            }
        } icon: {
            SidebarSymbol(name: symbol)
                .bounceWhenSelected(selection == tab)
        }
        .modifier(Reselect { backToTop(of: tab) })
        .tag(tab)
    }

    /// A playlist with its newest video's picture for an icon (a symbol while it's empty).
    private func playlistRow(_ list: Playlist) -> some View {
        Label {
            HStack {
                Text(list.name).lineLimit(1).fontWeight(weight(.playlist(list.playlistId)))
                Spacer(minLength: 6)
                if let count = itemCounts[list.playlistId], count > 0 {
                    Text(count.formatted()).font(.caption).foregroundStyle(.muted).monospacedDigit()
                }
            }
        } icon: {
            if let chosen = list.cover.flatMap(ProfileAvatar.image(from:)) {
                chosen.resizable().scaledToFill()
                    .frame(width: 22, height: 22)
                    .clipShape(.rect(cornerRadius: 5, style: .continuous))
                    .accessibilityHidden(true)
            } else if let videoId = covers[list.playlistId] {
                Color.clear
                    .frame(width: 22, height: 22)
                    .overlay {
                        RemoteImage(url: URL(string: thumbnailURL(for: videoId)), maxPixels: 96, trimsBars: true) { Rectangle().fill(.quaternary) }
                            .scaledToFill()
                    }
                    .clipShape(.rect(cornerRadius: 5, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                SidebarSymbol(name: list.isMusicLibrary ? "music.note.list" : "text.line.first.and.arrowtriangle.forward")
            }
        }
        .modifier(Reselect { backToTop(of: AppTab.playlist(list.playlistId)) })
        .tag(AppTab.playlist(list.playlistId))
    }

    private func channelRow(_ sub: Subscription) -> some View {
        Label {
            HStack {
                Text(sub.name).lineLimit(1).fontWeight(weight(.channel(sub.channelId)))
                Spacer(minLength: 6)
                if freshChannels.contains(sub.channelId) {
                    Circle().fill(Color.accentBlue).frame(width: 7, height: 7)
                        .accessibilityLabel("New videos")
                }
            }
        } icon: {
            AvatarView(url: sub.avatarURL, name: sub.name, size: 22)
        }
        .contextMenu { UnsubscribeButton(sub) }
        .modifier(Reselect { backToTop(of: AppTab.channel(sub.channelId)) })
        .tag(AppTab.channel(sub.channelId))
    }

    /// Recounts with the database's own COUNT, one per playlist.
    private func refreshCounts() {
        var counts: [String: Int] = [:]
        let profile = Profiles.currentId
        for id in [Playlist.watchLaterId, Playlist.likedId] + playlists.map(\.playlistId) {
            let descriptor = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == id && $0.profileId == profile })
            counts[id] = (try? context.fetchCount(descriptor)) ?? 0
        }
        // The newest video of each playlist, only when one has changed (not on every save). One swapped for another
        // changes when it was, and not its count.
        let changed = Dictionary(userPlaylists.map { ($0.playlistId, $0.updatedAt) }, uniquingKeysWith: max)
        guard counts != itemCounts || changed != coversOf else { return }
        coversOf = changed
        if counts != itemCounts { itemCounts = counts }
        var newest: [String: String] = [:]
        for list in userPlaylists {
            let id = list.playlistId
            var descriptor = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == id && $0.profileId == profile },
                                                           sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
            descriptor.fetchLimit = 1
            if let item = try? context.fetch(descriptor).first { newest[id] = item.videoId }
        }
        if newest != covers { covers = newest }
    }

    /// Channels with an unwatched upload in the last day (the blue dot): checks only those few videos.
    private func refreshFresh() {
        let fresh = ChannelNews.fresh(in: feed.videos, progress: WatchProgress.shared.byVideo)
        if fresh != freshChannels { freshChannels = fresh }
    }

    /// The page already showing picked again: back to its first page, as a tab bar does.
    private func backToTop(of tab: AppTab) {
        guard selection == tab, !feedPath.isEmpty else { return }
        withAnimation(.soft) { feedPath = [] }
    }

    // MARK: Detail

    /// One navigation stack for the whole detail column; the sidebar swaps its root. (Swapping whole
    /// stacks while one has pages pushed trips SwiftUI's path bookkeeping.)
    private var detail: some View {
        NavigationStack(path: $feedPath) {
            // (The mini player, too, starts beside the floating sidebar.)
            root.modifier(MacMiniPlayer(route: nil)).besideFloatingSidebar().environment(\.windowHistory, history).withRoutes()
        }
        .environment(history)
        .environment(\.windowHistory, history)
        .environment(\.windowSearch, search)
        .onChange(of: selection) { if !history.isRevisiting { feedPath = [] } }
        .onChange(of: selection) { search.showing(feedPath.last) }
        .onChange(of: WindowHistory.Place(selection: selection, path: feedPath), initial: true) {
            history.note { WindowHistory.Place(selection: selection, path: feedPath) }
        }
        .onChange(of: feedPath, initial: true) { history.showing(feedPath); search.showing(feedPath.last) }
        .onChange(of: feedPath.last?.isVideoPage == true, initial: true) { _, watching in foldSidebar(watching) }
        .onChange(of: feedPath.last) { old, new in
            if case .video(let video)? = new { flight.opens(video.id) } else if case .video(let video)? = old { flight.closes(NowPlaying.shared.model?.summary.id ?? video.id) }
        }
        // The window in front is the one the pages without a history of their own go by.
        .onChange(of: appearsActive) { _, active in if active { WindowHistory.current = history; VideoFlight.current = flight; search.isFront() } }
        // Full screen has no toolbar: nothing is left typing into a field out of sight.
        .onChange(of: appState.playerFullScreen) { _, full in if full, search.isEditing { search.leave() } }
        .onAppear {
            WindowHistory.current = history
            VideoFlight.current = flight
            search.isFront()
            search.choose = onChoose
            history.openNowPlaying = onOpenNowPlaying
            history.apply = { place in
                selection = place.selection
                feedPath = place.path
            }
        }
    }

    @ViewBuilder private var root: some View {
        rootPage
    }

    @ViewBuilder private var rootPage: some View {
        rootChoice.returnsOnCollapse().windowSearchButtons()
    }

    @ViewBuilder private var rootChoice: some View {
        switch selection {
        case .watchLater:
            PlaylistView(playlistId: Playlist.watchLaterId).id(selection)
        case .liked:
            PlaylistView(playlistId: Playlist.likedId).id(selection)
        case .history:
            HistoryView().id(selection)
        case .downloads:
            DownloadsView().id(selection)
        case .channels:
            ChannelListView().id(selection)
        case .recap:
            RecapHubView().id(selection)
        case .browse:
            BrowseHome().id(selection)
        case .playlist(let id):
            PlaylistView(playlistId: id).id(selection)
        case .sharedPlaylist(let id):
            SharedPlaylistView(id: id).id(selection)
        case .channel(let id):
            ChannelView(channelId: id, fallbackName: subscriptions.first { $0.channelId == id }?.name).id(selection)
        default:
            FeedView()
        }
    }
}

/// Where you've been in a Mac window (each sidebar choice and the pages opened in it), for Back and
/// Forward in the toolbar, as in Finder or Safari. Going somewhere new drops what was ahead.
@MainActor @Observable
final class WindowHistory {
    struct Place: Equatable {
        let selection: AppTab
        let path: [Route]
    }

    /// Where choosing a sidebar page, or opening a page, leads from here.
    static func choosing(_ tab: AppTab, from here: Place) -> Place {
        Place(selection: tab, path: [])
    }
    /// (A page that's the sidebar's own choice already is gone back to, not opened over itself.)
    static func opening(_ route: Route, from here: Place) -> Place {
        if here.selection == sidebarPage(of: route) { return Place(selection: here.selection, path: []) }
        return Place(selection: here.selection, path: here.path + [route])
    }
    private static func sidebarPage(of route: Route) -> AppTab? {
        switch route {
        case .playlist(Playlist.watchLaterId): .watchLater
        case .playlist(Playlist.likedId): .liked
        case .playlist(let id): .playlist(id)
        case .sharedPlaylist(let id): .sharedPlaylist(id)
        case .channel(let id, _): .channel(id)
        case .history: .history
        case .downloads: .downloads
        case .recap: .recap
        default: nil
        }
    }

    private(set) var places: [Place] = []
    private(set) var index = -1
    /// Going Back or Forward: what that changes isn't a new place (and keeps its pages).
    @ObservationIgnored private(set) var isRevisiting = false
    /// The page just gone Back or Forward to, until the next one opened: a playlist's player there carries on.
    @ObservationIgnored private(set) var returningTo: Route?
    /// Shows a place (set by the window).
    @ObservationIgnored var apply: (Place) -> Void = { _ in }
    @ObservationIgnored private var noting: Task<Void, Never>?

    /// The window shown most recently (pages pushed inside the window's stack don't always get the
    /// environment it sets, and fall back on this).
    static weak var current: WindowHistory?

    /// The video page's own steps (the videos played on it, as Up Next changes the video in place):
    /// Back and Forward take those first, then the window's places.
    var pageBack: (() -> Void)?
    var pageForward: (() -> Void)?
    /// The page they're for (the video it was opened with).
    @ObservationIgnored var stepsFor: String?

    func clearSteps() {
        pageBack = nil
        pageForward = nil
        stepsFor = nil
    }

    /// Opens the playing video's page (set by the window).
    @ObservationIgnored var openNowPlaying: () -> Void = {}

    /// The pages opened in the window, the last on top.
    private(set) var front: Route?
    private(set) var depth = 0

    func showing(_ path: [Route]) {
        if front != path.last { front = path.last }
        if depth != path.count { depth = path.count }
    }

    var canGoBack: Bool { pageBack != nil || index > 0 }
    var canGoForward: Bool { pageForward != nil || index < places.count - 1 }

    /// The window moved: noted once the change has settled (choosing in the sidebar changes the
    /// selection and then empties the pages, which is one place, not two).
    func note(_ current: @escaping () -> Place) {
        guard !isRevisiting else { return }
        noting?.cancel()
        noting = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, !self.isRevisiting else { return }
            let place = current()
            if self.places.indices.contains(self.index), self.places[self.index] == place { return }
            self.returningTo = nil
            // (Opened straight onto a video, from a link: Back goes to the page it's over.)
            if self.places.isEmpty, !place.path.isEmpty { self.places = [Place(selection: place.selection, path: [])]; self.index = 0 }
            self.places = Array(self.places.prefix(self.index + 1).suffix(99)) + [place]
            self.index = self.places.count - 1
        }
    }

    /// Back (-1) or Forward (+1).
    func go(_ step: Int) {
        if step < 0, let pageBack { return pageBack() }
        if step > 0, let pageForward { return pageForward() }
        let target = index + step
        guard places.indices.contains(target) else { return }
        noting?.cancel()
        isRevisiting = true
        returningTo = places[target].path.last
        index = target
        apply(places[target])
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            self.isRevisiting = false
        }
    }
}

/// The mini player along the bottom of a page, while a video plays and you're elsewhere. On each page,
/// as one on the whole stack was under the pages opened in it.
struct MacMiniPlayer: ViewModifier {
    /// The page's place in the window's stack (nil for a sidebar choice's own page).
    let route: Route?

    @Environment(\.windowHistory) private var windowHistory
    private var history: WindowHistory? { windowHistory ?? WindowHistory.current }

    private var isShown: Bool { NowPlaying.shared.showsMiniPlayer && history?.front == route }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isShown { MacMiniPlayerBar(onOpen: { history?.openNowPlaying() }) }
            }
            // (No taller than the window, whatever's in it: a page with no list on it asked for the bar's height
            // again each time, and the whole window's contents grew past its edges.)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .animation(.soft, value: NowPlaying.shared.showsMiniPlayer)
            #if DEBUG
            .modifier(BesideCheck.Placed(route: route))
            #endif
    }
}

private struct WindowSearchButtons: ViewModifier {
    @Environment(WindowHistory.self) private var given: WindowHistory?
    @Environment(FloatingSidebar.self) private var panel: FloatingSidebar?
    @Environment(\.windowSearch) private var givenSearch
    @Environment(\.pageRoute) private var route

    func body(content: Content) -> some View {
        // The window's search and the profile, the last in the toolbar on every page: after whatever the page
        // has of its own.
        // (From a view over the page, not the page itself: a toolbar puts an outer view's items before an inner one's.)
        content.overlay(alignment: .topTrailing) {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .toolbar {
                    if let search = givenSearch ?? WindowSearch.current {
                        ToolbarSpacer(.fixed)
                        ToolbarItem(placement: .primaryAction) {
                            WindowSearchField(search: search, isInFront: (given ?? WindowHistory.current)?.front == route, width: panel?.isNarrow == true ? 190 : 270)
                        }
                        // (Short of room, a page's own buttons go into the » menu first.)
                        .visibilityPriority(.high)
                        ToolbarItem(placement: .primaryAction) { ProfileMenu(size: 26) }
                            .visibilityPriority(.high)
                            .sharedBackgroundVisibility(.hidden)
                    }
                }
        }
    }
}

/// The sidebar's button, Back and Forward. They're the window's, on the stack itself: as part of each page they were all made
/// again whenever another was opened.
private struct WindowNavigationButtons: ViewModifier {
    let history: WindowHistory
    let panel: FloatingSidebar
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content.toolbar {
            // The sidebar's own button, drawn on its glass like the window's buttons (the split view's
            // button brings a glass bubble of its own, out of place there).
            ToolbarItem(placement: .navigation) {
                let title = panel.isOpen(appState) ? "Hide Sidebar" : "Show Sidebar"
                Button { panel.toggle() } label: { Label(title, systemImage: "sidebar.left") }
                    // (The split view's own sidebar item leaves the View menu along with its button.)
                    .keyboardShortcut("s", modifiers: [.control, .command])
                    .help(title)
            }
            .sharedBackgroundVisibility(.hidden)
            // The page's buttons and title start past the sidebar, or past the pill.
            ToolbarItem(placement: .navigation) {
                Color.clear
                    .frame(width: panel.isBeside(appState) ? panel.toolbarRoom : 6, height: 1)
                    // (Measured afresh as the sidebar changes width with the window: the toolbar kept the
                    // old one, and Back sat across the sidebar's edge.)
                    .id(panel.isNarrow)
                    .accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
            // (Its own item, so the room before it isn't drawn into its capsule.)
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 0) {
                    Button { history.go(-1) } label: { Label("Back", systemImage: "chevron.backward") }
                        .disabled(!history.canGoBack)
                        .keyboardShortcut("[", modifiers: .command)
                        .help("Back")
                    Button { history.go(1) } label: { Label("Forward", systemImage: "chevron.forward") }
                        .disabled(!history.canGoForward)
                        .keyboardShortcut("]", modifiers: .command)
                        .help("Forward")
                }
                // Two buttons in one capsule, each named for itself (not one element named "Back").
                .accessibilityElement(children: .contain)
            }
        }
    }
}

extension View {
    /// The window's search and the profile, on every page.
    func windowSearchButtons() -> some View { modifier(WindowSearchButtons()) }
}

/// The Mac's sidebar floats on glass: beside the page, over the video in theatre, and closed to a
/// pill behind the window's buttons.
enum MacSidebarStyle {
    /// Below this the sidebar takes its narrower width.
    static let narrowWindow: CGFloat = 1040
    /// The closed sidebar: a pill behind the window's buttons and the sidebar button.
    /// Round ends centred on the close button and on the sidebar button.
    static let pillWidth: CGFloat = 126
    static let pillHeight: CGFloat = 40
    static let pillInset: CGFloat = 6
    /// Opening and closing: a soft spring, the panel growing from the pill.
    static var motion: Animation { .soft }
}

/// One window's floating sidebar: open or not, and over theatre or not. Each window has its own.
@MainActor @Observable
final class FloatingSidebar {
    /// open (beside the page, and again after theatre).
    var open = true
    /// Over theatre (either style), until something is picked, or a click beside it or Escape.
    var overTheatre = false
    /// what's drawn, which follows `open` with the animation.
    var drawnOpen = true
    /// the width the page is laid out for (see `toggleFloatingSidebar`).
    var laidOutOpen = true
    /// Folded away for a video, and whether it was open before.
    @ObservationIgnored var isFolded = false
    @ObservationIgnored var wasOpen = true
    /// The page is being pushed along by the glass. At rest it never is: it's where it's laid out.
    var isSliding = false
    /// opening or closing (Up Next waits out of sight meanwhile).
    var settling = false
    /// Opens or closes it (set by its window).
    @ObservationIgnored var toggle: () -> Void = {}

    /// The window is narrow.
    var isNarrow = false
    var width: CGFloat { isNarrow ? 208 : 260 }
    /// What a page leaves for it when open: its width and the gap around it.
    var pageRoom: CGFloat { width + 10 }
    /// What the toolbar leaves for it when open, after the window's own buttons.
    var toolbarRoom: CGFloat { width - 115 }

    /// open beside the page (not in theatre or full screen).
    func isBeside(_ appState: AppState) -> Bool { open && !appState.hidesSidebar }
    /// Showing at all: beside the page or over theatre.
    func isOpen(_ appState: AppState) -> Bool { isBeside(appState) || overTheatre }
    /// As drawn: beside the page or over theatre.
    func isDrawnOpen(_ appState: AppState) -> Bool {
        (drawnOpen && !appState.hidesSidebar) || overTheatre
    }
}

/// each page (the first, and each opened from it) starts beside the open sidebar.
/// In theatre the sidebar goes over the video instead. (Pages opened in a navigation stack don't take
/// space given to the stack itself, so each page takes it.)
private struct BesideFloatingSidebar: ViewModifier {
    @Environment(AppState.self) private var appState
    @Environment(FloatingSidebar.self) private var panel: FloatingSidebar?

    func body(content: Content) -> some View {
        let room = panel?.pageRoom ?? 0
        let shown = !appState.hidesSidebar
        let given = shown && panel?.laidOutOpen == true ? room : 0
        // While the sidebar opens or closes, the page is drawn where the glass is: only the offset animates, so
        // nothing is laid out again per frame. At rest there's none, whatever became of the animation: a page
        // covered by another, or only just opened, isn't animated, and stayed wherever its offset was.
        let slide = panel?.isSliding == true ? (shown && panel?.drawnOpen == true ? room : 0) - given : 0
        content
            .safeAreaPadding(.leading, given)
            .offset(x: slide)
    }
}

extension View {
    func besideFloatingSidebar() -> some View { modifier(BesideFloatingSidebar()) }
}

/// Hears of a video being started. (On its own, so that the window isn't drawn again for every half minute watched.)
private struct StartedWatcher: View {
    let onChange: () -> Void

    var body: some View {
        Color.clear.onChange(of: WatchProgress.shared.byVideo.count) { onChange() }.accessibilityHidden(true)
    }
}

/// A click on a sidebar row, alongside the list's own selection (which says nothing when the row
/// clicked is already the selected one). The whole row's width answers, not only its words.
private struct Reselect: ViewModifier {
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded(action))
    }
}

/// A sidebar row's symbol: the text colour rather than the accent, and white with the title on the
/// selected row's highlight. (A red symbol disappeared into the red highlight.)
private struct SidebarSymbol: View {
    let name: String
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Image(systemName: name)
            .foregroundStyle(prominence == .increased ? Color.white : Color.primary)
            // (The width of the pictures beside it in other rows: every title starts at the same place.)
            .frame(width: 22, height: 22)
    }
}

extension Color {
    /// The sidebar's "new videos" dot.
    static let accentBlue = Color(red: 0.04, green: 0.52, blue: 1.0)
}
/// macOS takes a picture of a window every so often, to show for a moment while the app opens again. It costs the window's size in
/// memory, some 17 MB, kept after. The window itself comes back as it was without it.
private struct WithoutWindowPicture: NSViewRepresentable {
    final class Mark: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.disableSnapshotRestoration()
        }
    }

    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_ view: Mark, context: Context) {}
}
#endif
