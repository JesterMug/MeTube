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
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @Query private var playlistItems: [PlaylistItem]
    @Query private var watchRecords: [WatchRecord]

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: Binding<AppTab?>(get: { selection }, set: { if let new = $0 { selection = new } })) {
                Section {
                    row(.feed, "Subscriptions", "play.rectangle")
                    row(.watchLater, "Watch Later", "clock", count: itemCounts[Playlist.watchLaterId])
                    row(.history, "History", "clock.arrow.circlepath")
                    row(.downloads, "Downloads", "arrow.down.circle",
                        count: DownloadManager.shared.items.filter { $0.state == .finished }.count)
                }
                if !userPlaylists.isEmpty {
                    Section("Playlists") {
                        ForEach(userPlaylists) { list in
                            row(.playlist(list.playlistId), list.name, "text.line.first.and.arrowtriangle.forward",
                                count: itemCounts[list.playlistId])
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
        .onChange(of: appState.hidesSidebar) { _, hide in
            withAnimation(.smooth(duration: 0.3)) { columns = hide ? .detailOnly : .all }
        }
    }

    // MARK: Rows

    private var userPlaylists: [Playlist] { playlists.filter { !$0.isWatchLater } }

    private func row(_ tab: AppTab, _ title: String, _ symbol: String, count: Int? = nil) -> some View {
        Label {
            HStack {
                Text(title).lineLimit(1)
                Spacer(minLength: 6)
                if let count, count > 0 {
                    Text(count.formatted()).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(tab == .feed ? Color.metubeRed : Color.primary)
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

    /// Videos per playlist.
    private var itemCounts: [String: Int] {
        Dictionary(playlistItems.map { ($0.playlistId, 1) }, uniquingKeysWith: +)
    }

    /// Channels with an unwatched upload in the last day (the blue dot).
    private var freshChannels: Set<String> {
        let cutoff = Date.now.addingTimeInterval(-86_400)
        let watched = Set(watchRecords.map(\.videoId))
        return Set(feed.videos.filter { ($0.publishedDate ?? .distantPast) > cutoff && !watched.contains($0.id) }.compactMap(\.channelId))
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
        switch selection {
        case .watchLater:
            PlaylistView(playlistId: Playlist.watchLaterId).id(selection)
        case .history:
            HistoryView().id(selection)
        case .downloads:
            DownloadsView().id(selection)
        case .playlist(let id):
            PlaylistView(playlistId: id).id(selection)
        case .channel(let id):
            ChannelView(channelId: id, fallbackName: subscriptions.first { $0.channelId == id }?.name).id(selection)
        default:
            FeedView()
        }
    }
}

extension Color {
    /// The sidebar's "new videos" dot.
    static let accentBlue = Color(red: 0.04, green: 0.52, blue: 1.0)
}
#endif
