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
    @State private var columns: NavigationSplitViewVisibility = .all
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query(filter: Playlist.inProfile, sort: \Playlist.name) private var playlists: [Playlist]
    @Environment(\.modelContext) private var context
    /// Videos per playlist and the channels with a new unwatched upload, worked out once per change
    /// (not on every redraw, and not by loading every playlist item and every history entry).
    @State private var itemCounts: [String: Int] = [:]
    @State private var freshChannels: Set<String> = []

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: Binding<AppTab?>(get: { selection }, set: { if let new = $0 { selection = new } })) {
                Section {
                    row(.feed, "Home", "play.rectangle")
                    row(.browse, "Browse", "square.grid.2x2")
                    row(.watchLater, "Watch Later", "clock", count: itemCounts[Playlist.watchLaterId])
                    row(.liked, "Liked Videos", "hand.thumbsup", count: itemCounts[Playlist.likedId])
                    row(.history, "History", "clock.arrow.circlepath")
                    row(.recap, "Recap", "sparkles")
                    row(.downloads, "Downloads", "arrow.down.circle",
                        count: DownloadManager.shared.finishedCount)
                }
                if !userPlaylists.isEmpty {
                    Section("Playlists") {
                        ForEach(userPlaylists) { list in
                            row(.playlist(list.playlistId), list.name,
                                list.isMusicLibrary ? "music.note.list" : "text.line.first.and.arrowtriangle.forward",
                                count: itemCounts[list.playlistId])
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
                Section("Channels") {
                    ForEach(subscriptions) { sub in
                        channelRow(sub)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 240, ideal: 288, max: 360)
        } detail: {
            detail
                // One continuous page under the title bar; toolbar items float on their own glass.
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        // Full screen and theatre give the player the whole window; the sidebar returns after.
        .task { refreshCounts(); refreshFresh() }
        .task { await SharedPlaylists.shared.refresh() }
        .onChange(of: feed.videos.count) { refreshFresh() }
        .onChange(of: playlists.count) { refreshCounts() }
        // Saves (adding to a playlist, watching something, iCloud merges) can change both.
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
            refreshCounts()
            refreshFresh()
        }
        .onChange(of: appState.hidesSidebar) { _, hide in
            withAnimation(.smooth(duration: 0.3)) { columns = hide ? .detailOnly : .all }
        }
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
        .tag(tab)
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
        if counts != itemCounts { itemCounts = counts }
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

    // MARK: Detail

    /// One navigation stack for the whole detail column; the sidebar swaps its root. (Swapping whole
    /// stacks while one has pages pushed trips SwiftUI's path bookkeeping.)
    private var detail: some View {
        NavigationStack(path: $feedPath) {
            root.withRoutes()
        }
        .onChange(of: selection) { feedPath = [] }
        // The mini player floats along the bottom while a video plays and you're elsewhere.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if NowPlaying.shared.showsMiniPlayer {
                MacMiniPlayerBar(onOpen: onOpenNowPlaying)
            }
        }
        .animation(.smooth(duration: 0.3), value: NowPlaying.shared.showsMiniPlayer)
    }

    @ViewBuilder private var root: some View {
        rootPage
    }

    @ViewBuilder private var rootPage: some View {
        switch selection {
        case .watchLater:
            PlaylistView(playlistId: Playlist.watchLaterId).id(selection)
        case .liked:
            PlaylistView(playlistId: Playlist.likedId).id(selection)
        case .history:
            HistoryView().id(selection)
        case .downloads:
            DownloadsView().id(selection)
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
