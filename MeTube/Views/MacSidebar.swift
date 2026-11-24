#if os(macOS)
import SwiftData
import SwiftUI

/// The Mac window: the system Liquid Glass sidebar (exactly as macOS draws it) with avatars, counts
/// and new-upload dots, and a detail column that runs under the transparent title bar.
struct MacSplitView: View {
    @Binding var selection: AppTab
    @Binding var feedPath: [Route]

    @Environment(FeedModel.self) private var feed
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @Query private var playlistItems: [PlaylistItem]
    @Query private var watchRecords: [WatchRecord]

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<AppTab?>(get: { selection }, set: { if let new = $0 { selection = new } })) {
                Section {
                    row(.feed, "Subscriptions", "play.rectangle")
                    row(.watchLater, "Watch Later", "clock", count: itemCounts[Playlist.watchLaterId])
                    row(.history, "History", "clock.arrow.circlepath")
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

    @ViewBuilder private var detail: some View {
        switch selection {
        case .feed:
            NavigationStack(path: $feedPath) { FeedView().withRoutes() }
        case .watchLater:
            NavigationStack { PlaylistView(playlistId: Playlist.watchLaterId).withRoutes() }.id(selection)
        case .history:
            NavigationStack { HistoryView().withRoutes() }.id(selection)
        case .playlist(let id):
            NavigationStack { PlaylistView(playlistId: id).withRoutes() }.id(selection)
        case .channel(let id):
            NavigationStack {
                ChannelView(channelId: id, fallbackName: subscriptions.first { $0.channelId == id }?.name).withRoutes()
            }
            .id(selection)
        default:
            NavigationStack(path: $feedPath) { FeedView().withRoutes() }
        }
    }
}

extension Color {
    /// The sidebar's "new videos" dot.
    static let accentBlue = Color(red: 0.04, green: 0.52, blue: 1.0)
}
#endif
