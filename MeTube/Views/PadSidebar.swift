#if os(iOS)
import SwiftData
import SwiftUI

/// What the iPad's sidebar lists under the four tabs, as the Mac's does: the library's pages, your
/// playlists, those kept with other people, and your channels. Only in the sidebar: the tab bar keeps
/// its four.
struct PadSidebarTabs: TabContent {
    let playlists: [Playlist]
    let shared: [SharedPlaylist]
    let channels: [Subscription]
    let pictures: PadSidebarPictures
    let path: (AppTab) -> Binding<[Route]>
    let openNowPlaying: () -> Void

    var body: some TabContent<AppTab> {
        TabSection("Library") {
            Tab(value: AppTab.watchLater) { page(.watchLater) { PlaylistView(playlistId: Playlist.watchLaterId) } } label: { Label("Watch Later", systemImage: "clock") }
            Tab(value: AppTab.liked) { page(.liked) { PlaylistView(playlistId: Playlist.likedId) } } label: { Label("Liked Videos", systemImage: "hand.thumbsup") }
            Tab(value: AppTab.history) { page(.history) { HistoryView() } } label: { Label("History", systemImage: "clock.arrow.circlepath") }
            Tab(value: AppTab.downloads) { page(.downloads) { DownloadsView() } } label: { Label("Downloads", systemImage: "arrow.down.circle") }
            Tab(value: AppTab.recap) { page(.recap) { RecapHubView() } } label: { Label("Recap", systemImage: "sparkles") }
        }
        .tabPlacement(.sidebarOnly)
        TabSection("Playlists") {
            ForEach(playlists) { list in
                Tab(value: AppTab.playlist(list.playlistId)) {
                    page(.playlist(list.playlistId)) { PlaylistView(playlistId: list.playlistId) }
                } label: {
                    Label(list.name, systemImage: list.isMusicLibrary ? "music.note.list" : "text.line.first.and.arrowtriangle.forward")
                }
            }
            ForEach(shared) { list in
                Tab(value: AppTab.sharedPlaylist(list.id)) {
                    page(.sharedPlaylist(list.id)) { SharedPlaylistView(id: list.id) }
                } label: { Label(list.name, systemImage: "person.2") }
            }
        }
        .tabPlacement(.sidebarOnly)
        .hidden(playlists.isEmpty && shared.isEmpty)
        TabSection("Channels") {
            ForEach(channels) { channel in
                Tab(value: AppTab.channel(channel.channelId)) {
                    page(.channel(channel.channelId)) { ChannelView(channelId: channel.channelId, fallbackName: channel.name) }
                } label: {
                    if let picture = pictures.known[channel.channelId] {
                        Label { Text(channel.name) } icon: { Image(uiImage: picture) }
                    } else {
                        Label(channel.name, systemImage: "person.crop.circle")
                    }
                }
            }
        }
        .tabPlacement(.sidebarOnly)
        .hidden(channels.isEmpty)
    }

    private func page(_ tab: AppTab, @ViewBuilder _ root: () -> some View) -> some View {
        NavigationStack(path: path(tab)) { root().withRoutes() }
            .floatingVideo(open: openNowPlaying)
            .tint(.primary)
    }
}

/// The channels' pictures, round and small, for the iPad's sidebar (which takes images, not views).
@MainActor @Observable
final class PadSidebarPictures {
    private(set) var known: [String: UIImage] = [:]
    private static let side: CGFloat = 28

    /// Reads those it doesn't have yet, a few at a time, and shows them together.
    func load(_ channels: [(id: String, url: String?)]) async {
        var found: [String: UIImage] = [:]
        for channel in channels where known[channel.id] == nil {
            guard !Task.isCancelled else { break }
            guard let url = AvatarView.normalized(channel.url),
                  let image = await ImageCache.shared.image(for: url, maxPixels: 160) else { continue }
            found[channel.id] = Self.round(image)
            if found.count == 24 {
                known.merge(found) { _, new in new }
                found = [:]
            }
        }
        if !found.isEmpty { known.merge(found) { _, new in new } }
    }

    private static func round(_ image: CGImage) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).addClip()
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
        .withRenderingMode(.alwaysOriginal)
    }
}
#endif
