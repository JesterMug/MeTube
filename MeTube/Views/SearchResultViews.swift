import SwiftData
import SwiftUI

// MARK: - Channels

/// Channels found by searching (the Type filter on Channels): picture, name and size, each opening the
/// channel's page. The ones you follow say so.
struct ChannelResultGrid: View {
    let channels: [ChannelResult]
    /// Called when the last one appears, to load another page.
    var onReachEnd: (() -> Void)? = nil
    @Query(filter: Subscription.inProfile) private var subscriptions: [Subscription]

    var body: some View {
        let followed = Set(subscriptions.map(\.channelId))
        LazyVGrid(columns: [GridItem(.adaptive(minimum: narrowest), spacing: Layout.gridSpacing, alignment: .top)],
                  alignment: .leading, spacing: Self.rowSpacing) {
            ForEach(channels) { channel in
                NavigationLink(value: Route.channel(id: channel.id, name: channel.name)) {
                    card(channel, subscribed: followed.contains(channel.id))
                }
                #if os(tvOS)
                .buttonStyle(.tvAvatar)
                #else
                .buttonStyle(.plain)
                #endif
                .accessibilityLabel(channel.name)
                .accessibilityValue(detail(channel, subscribed: followed.contains(channel.id)))
                .onAppear { if channel.id == channels.last?.id { onReachEnd?() } }
            }
        }
    }

    @ViewBuilder private func card(_ channel: ChannelResult, subscribed: Bool) -> some View {
        #if os(tvOS)
        VStack(spacing: 12) {
            AvatarView(url: channel.avatar, name: channel.name, size: 160)
            Text(channel.name).tvFont(26, weight: .semibold, like: .caption).lineLimit(1)
            Text(detail(channel, subscribed: subscribed)).tvFont(22, like: .caption2).foregroundStyle(.muted).lineLimit(1)
        }
        .frame(width: narrowest - 10)
        #else
        HStack(spacing: 14) {
            AvatarView(url: channel.avatar, name: channel.name, size: Self.avatarSize)
            VStack(alignment: .leading, spacing: 3) {
                Text(channel.name).font(.headline).lineLimit(1)
                Text(detail(channel, subscribed: subscribed)).font(.subheadline).foregroundStyle(.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        #endif
    }

    /// "Subscribed · 90.1K subscribers", or the handle when YouTube gives no count.
    private func detail(_ channel: ChannelResult, subscribed: Bool) -> String {
        let parts = [subscribed ? "Subscribed" : nil, channel.subscribers ?? channel.handle].compactMap { $0 }
        return parts.isEmpty ? "Channel" : parts.joined(separator: " · ")
    }

    #if os(tvOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    private var narrowest: CGFloat { typeSize.isAccessibilitySize ? 400 : 260 }
    private static let rowSpacing: CGFloat = 56
    #elseif os(iOS)
    private let narrowest: CGFloat = 300
    private static let rowSpacing: CGFloat = 12
    private static let avatarSize: CGFloat = 56
    #else
    private let narrowest: CGFloat = 280
    private static let rowSpacing: CGFloat = 14
    private static let avatarSize: CGFloat = 52
    #endif
}

// MARK: - Playlists

/// YouTube playlists found by searching (the Type filter on Playlists): cover, title and who made it.
/// Each opens a page of its videos, where it can be added to the library.
struct PlaylistResultGrid: View {
    let playlists: [PlaylistResult]
    var onReachEnd: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.gridMinimum(for: typeSize)), spacing: Self.spacing, alignment: .top)],
                  alignment: .leading, spacing: Self.spacing * 1.4) {
            ForEach(playlists) { list in
                card(list)
                    .onAppear { if list.id == playlists.last?.id { onReachEnd?() } }
            }
        }
    }

    @ViewBuilder private func card(_ list: PlaylistResult) -> some View {
        let route = Route.youtubePlaylist(id: list.id, title: list.title)
        #if os(tvOS)
        // Only the cover is the focusable card; the words ride along under it (as with videos).
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: route) { cover(list) }
                .buttonStyle(.card)
                .accessibilityLabel(list.title)
                .accessibilityValue(caption(list))
            words(list)
        }
        #else
        NavigationLink(value: route) {
            VStack(alignment: .leading, spacing: 10) {
                cover(list)
                words(list)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(list.title)
        .accessibilityValue(caption(list))
        .accessibilityAddTraits(.isButton)
        #endif
    }

    private func cover(_ list: PlaylistResult) -> some View {
        // The frame is 16:9 whatever the picture's own shape (and before it loads), so every card in a
        // row is the same size.
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                RemoteImage(url: list.thumbnail.flatMap(URL.init(string:)), maxPixels: 720) {
                    Rectangle().fill(.quaternary)
                }
                .scaledToFill()
            }
            .clipShape(.rect(cornerRadius: Layout.thumbnailRadius, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if let count = list.videoCount {
                Label(count, systemImage: "list.and.film")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.72), in: .capsule)
                    .foregroundStyle(.white)
                    .padding(8)
            }
        }
    }

    private func words(_ list: PlaylistResult) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(list.title).font(.headline).lineLimit(2)
            Text(caption(list)).font(.subheadline).foregroundStyle(.muted).lineLimit(1)
        }
    }

    #if os(tvOS)
    /// A focused cover grows; it mustn't cover the next one.
    private static let spacing: CGFloat = 72
    #else
    private static let spacing = Layout.gridSpacing
    #endif

    private func caption(_ list: PlaylistResult) -> String {
        [list.author, "Playlist"].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - A YouTube playlist

/// A YouTube playlist found by searching: its first videos, and Add to Library, which brings all of
/// it in as a playlist of your own (then this page leads there).
struct YouTubePlaylistView: View {
    let playlistId: String
    let title: String
    @Environment(\.modelContext) private var context
    @Query(filter: Playlist.inProfile) private var lists: [Playlist]
    @State private var playlist: YouTubePlaylist?
    @State private var errorMessage: String?
    @State private var adding = false
    @State private var addFailed: String?
    /// Bumped when it's been added: a tap of feedback.
    @State private var added = 0

    /// The library's copy, once added (here or before).
    private var inLibrary: Playlist? { lists.first { $0.playlistId == "youtube:\(playlistId)" } }

    var body: some View {
        Group {
            if let playlist {
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing / 2) {
                        header(playlist)
                        if playlist.videos.isEmpty {
                            EmptyPage("No Videos", symbol: "play.square.stack", "This playlist is empty, or its videos are private.")
                                .frame(maxWidth: .infinity, minHeight: 240)
                        }
                        VideoGrid(videos: playlist.videos)
                        if playlist.videos.count >= Self.shownAtMost, inLibrary == nil {
                            Text("These are the first \(playlist.videos.count.formatted()). Add it to your library for the rest.")
                                .font(.footnote).foregroundStyle(.muted).frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, Layout.sidePadding).padding(.vertical, Layout.pagePadding)
                }
            } else if let errorMessage {
                EmptyPage("Couldn't Load Playlist", symbol: "exclamationmark.triangle", errorMessage) {
                    Button("Try Again") { Task { await load() } }.actionButtonStyle(prominent: .metubeRed)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(playlist?.title ?? title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #elseif os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .feels(.done, trigger: added)
        .alert("Couldn't Add Playlist", isPresented: Binding(get: { addFailed != nil }, set: { if !$0 { addFailed = nil } }).clearOfVideo()) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(addFailed ?? "")
        }
        .task { if playlist == nil { await load() } }
        .reloadsOnRequest { await load() }
    }

    private func header(_ playlist: YouTubePlaylist) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(tvOS)
            // Apple TV pages carry their own title (the bar is hidden); elsewhere it's the page's title.
            Text(playlist.title).font(.largeTitle.weight(.bold)).lineLimit(2)
            #endif
            Text(([playlist.author, playlist.videoCount ?? videoCount(playlist.videos.count)] as [String?]).compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.muted)
            if let saved = inLibrary {
                // Already yours: say so, and lead to it (Play All and the rest are there).
                NavigationLink(value: Route.playlist(saved.playlistId)) {
                    Label("In Your Library", systemImage: "checkmark")
                }
                .actionButtonStyle()
                .accessibilityHint("Opens your copy of this playlist")
            } else {
                Button { add() } label: {
                    if adding {
                        Label { Text("Adding…") } icon: { ProgressView() }
                    } else {
                        Label("Add to Library", systemImage: "plus")
                    }
                }
                .actionButtonStyle(prominent: .metubeRed)
                .disabled(adding)
                .accessibilityHint("Adds the whole playlist to your library")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .reachableRow()
    }

    private static let shownAtMost = 100

    private func load() async {
        errorMessage = nil
        do {
            playlist = try await YouTubeEngine.shared.playlist(playlistId, limit: Self.shownAtMost)
        } catch {
            guard !Task.isCancelled else { return }
            if playlist == nil { errorMessage = error.localizedDescription } else { AppState.front?.announce("Couldn't Update", symbol: "wifi.exclamationmark") }
        }
    }

    /// All of it (up to 2,000 videos), as a playlist of your own that stays in step when added again.
    private func add() {
        adding = true
        Task {
            defer { adding = false }
            do {
                let whole = try await YouTubeEngine.shared.playlist(playlistId)
                guard !whole.videos.isEmpty else {
                    addFailed = "It has no videos that can be added. Private playlists can't be added."
                    return
                }
                _ = context.importYouTubePlaylist(playlistId, whole)
                context.saveOrLog()
                added += 1
            } catch {
                addFailed = error.localizedDescription
            }
        }
    }
}
