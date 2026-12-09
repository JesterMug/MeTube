#if os(macOS)
import SwiftData
import SwiftUI

/// The Mac window: the system Liquid Glass sidebar (exactly as macOS draws it) with avatars, counts
/// and new-upload dots, and a detail column that runs under the transparent title bar.
struct MacSplitView: View {
    @Binding var selection: AppTab
    @Binding var feedPath: [Route]
    var onOpenNowPlaying: () -> Void = {}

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
    @State private var channelsExpanded = Self.channelsExpandedSetting
    private static let channelsExpandedSetting = WatchedSetting("sidebar.channelsExpanded", default: true)
    @State private var recountQueued = false
    /// Where you've been in this window, for Back and Forward in the toolbar (`WindowHistory`).
    @State private var history = WindowHistory()
    @State private var wasFullScreen = false
    /// The sidebar floating over theatre (see `floatingSidebar`).
    @State private var showsFloatingSidebar = false

    var body: some View {
        @Bindable var appState = appState
        NavigationSplitView(columnVisibility: $appState.sidebar) {
            sidebarList
                .navigationSplitViewColumnWidth(min: 240, ideal: 288, max: 360)
        } detail: {
            detail
                // One continuous page under the title bar; toolbar items float on their own glass.
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        .overlay(alignment: .topLeading) { floatingSidebar }
        // The sidebar's button (or ⌃⌘S) in theatre: it floats over the video instead, and the window's
        // own sidebar stays away, so the video doesn't move.
        .onChange(of: appState.sidebar) { _, shown in
            guard shown != .detailOnly, appState.hidesSidebar, !appState.playerFullScreen else { return }
            var instant = Transaction(animation: nil)
            instant.disablesAnimations = true
            withTransaction(instant) { appState.sidebar = .detailOnly }
            withAnimation(.smooth(duration: 0.25)) { showsFloatingSidebar.toggle() }
        }
        .onChange(of: selection) { closeFloatingSidebar() }
        .onChange(of: feedPath) { closeFloatingSidebar() }
        .onChange(of: appState.hidesSidebar) { _, hide in if !hide { closeFloatingSidebar() } }
        // Full screen and theatre give the player the whole window; the sidebar returns after.
        .task { refreshCounts(); refreshFresh() }
        .task { await SharedPlaylists.shared.refresh() }
        .onChange(of: feed.videos.count) { refreshFresh() }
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
        .onChange(of: appState.hidesSidebar) { _, hide in
            let isFullScreen = appState.playerFullScreen
            defer { wasFullScreen = isFullScreen }
            if isFullScreen != wasFullScreen {
                withAnimation(.smooth(duration: 0.3)) { appState.sidebar = hide ? .detailOnly : .all }
            } else {
                var instant = Transaction(animation: nil)
                instant.disablesAnimations = true
                withTransaction(instant) { appState.sidebar = hide ? .detailOnly : .all }
            }
        }
    }

    // MARK: Sidebar

    /// The sidebar's list: in the window's sidebar, and floating over the page in theatre.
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
            if !SharedPlaylists.shared.lists.isEmpty {
                Section("Shared Playlists") {
                    ForEach(SharedPlaylists.shared.lists) { list in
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

    /// Theatre keeps the window for the video: the sidebar, asked for there, floats over it on glass
    /// and goes again once something is picked, or with a click beside it or Escape.
    @ViewBuilder private var floatingSidebar: some View {
        if showsFloatingSidebar {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { closeFloatingSidebar() }
                    .accessibilityHidden(true)
                sidebarList
                    .scrollContentBackground(.hidden)
                    .frame(width: 270)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
                    .padding(10)
                    .onExitCommand { closeFloatingSidebar() }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
    }

    private func closeFloatingSidebar() {
        guard showsFloatingSidebar else { return }
        withAnimation(.smooth(duration: 0.25)) { showsFloatingSidebar = false }
    }

    // MARK: Rows

    private var userPlaylists: [Playlist] { playlists.filter { !$0.isBuiltIn } }

    private func row(_ tab: AppTab, _ title: String, _ symbol: String, count: Int? = nil) -> some View {
        Label {
            HStack {
                Text(title).lineLimit(1)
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
                Text(list.name).lineLimit(1)
                Spacer(minLength: 6)
                if let count = itemCounts[list.playlistId], count > 0 {
                    Text(count.formatted()).font(.caption).foregroundStyle(.muted).monospacedDigit()
                }
            }
        } icon: {
            if let videoId = covers[list.playlistId] {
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
                Text(sub.name).lineLimit(1)
                Spacer(minLength: 6)
                if freshChannels.contains(sub.channelId) {
                    Circle().fill(Color.accentBlue).frame(width: 7, height: 7)
                        .accessibilityLabel("New videos")
                }
            }
        } icon: {
            AvatarView(url: sub.avatarURL, name: sub.name, size: 22)
        }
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
        guard counts != itemCounts || covers.isEmpty else { return }
        itemCounts = counts
        // The newest video of each playlist, only when the counts moved (not on every save).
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
        let cutoff = Date.now.addingTimeInterval(-86_400)
        let recent = feed.videos.filter { ($0.publishedDate ?? .distantPast) > cutoff }
        let ids = recent.map(\.id)
        let profile = Profiles.currentId
        let watched = Set(((try? context.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { ids.contains($0.videoId) && $0.profileId == profile }))) ?? []).map(\.videoId))
        let fresh = Set(recent.filter { !watched.contains($0.id) }.compactMap(\.channelId))
        if fresh != freshChannels { freshChannels = fresh }
    }

    /// The page already showing picked again: back to its first page, as a tab bar does.
    private func backToTop(of tab: AppTab) {
        guard selection == tab, !feedPath.isEmpty else { return }
        withAnimation(.smooth(duration: 0.3)) { feedPath = [] }
    }

    // MARK: Detail

    /// One navigation stack for the whole detail column; the sidebar swaps its root. (Swapping whole
    /// stacks while one has pages pushed trips SwiftUI's path bookkeeping.)
    private var detail: some View {
        NavigationStack(path: $feedPath) {
            root.modifier(MacMiniPlayer(route: nil)).withRoutes()
        }
        .environment(history)
        .onChange(of: selection) { if !history.isRevisiting { feedPath = [] } }
        .onChange(of: WindowHistory.Place(selection: selection, path: feedPath), initial: true) {
            history.note { WindowHistory.Place(selection: selection, path: feedPath) }
        }
        .onChange(of: feedPath, initial: true) { history.showing(feedPath) }
        .onAppear {
            WindowHistory.current = history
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
        rootChoice.returnsOnCollapse().windowHistoryButtons()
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

    private(set) var places: [Place] = []
    private(set) var index = -1
    /// Going Back or Forward: what that changes isn't a new place (and keeps its pages).
    @ObservationIgnored private(set) var isRevisiting = false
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

    private var isShown: Bool { NowPlaying.shared.showsMiniPlayer && WindowHistory.current?.front == route }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isShown { MacMiniPlayerBar(onOpen: { WindowHistory.current?.openNowPlaying() }) }
            }
            .animation(.smooth(duration: 0.3), value: NowPlaying.shared.showsMiniPlayer)
    }
}

private struct WindowHistoryButtons: ViewModifier {
    @Environment(WindowHistory.self) private var given: WindowHistory?

    func body(content: Content) -> some View {
        content.toolbar {
            if let history = given ?? WindowHistory.current {
                ToolbarItemGroup(placement: .navigation) {
                    Button { history.go(-1) } label: { Label("Back", systemImage: "chevron.backward") }
                        .disabled(!history.canGoBack)
                        .keyboardShortcut("[", modifiers: .command)
                        .help("Back")
                    Button { history.go(1) } label: { Label("Forward", systemImage: "chevron.forward") }
                        .disabled(!history.canGoForward)
                        .keyboardShortcut("]", modifiers: .command)
                        .help("Forward")
                }
            }
        }
    }
}

extension View {
    /// The window's Back and Forward, on every page (a page's own toolbar would otherwise hide them).
    func windowHistoryButtons() -> some View { modifier(WindowHistoryButtons()) }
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
    }
}

extension Color {
    /// The sidebar's "new videos" dot.
    static let accentBlue = Color(red: 0.04, green: 0.52, blue: 1.0)
}
#endif
