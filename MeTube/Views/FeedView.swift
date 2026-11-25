import SwiftData
import SwiftUI

/// Subscriptions: new uploads from every followed channel, grouped Today / Yesterday / This Week / Earlier,
/// with group chips, Continue Watching, and (iPhone) a strip of channel avatars on top.
struct FeedView: View {
    @Environment(FeedModel.self) private var feed
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query(filter: ChannelGroup.inProfile) private var groupList: [ChannelGroup]
    /// Only the most recent history (for Continue Watching); progress for everything else comes from
    /// the shared `watchProgress`, so the home page never loads the whole history.
    @Query(Self.recentHistory) private var records: [WatchRecord]
    @Environment(\.watchProgress) private var progress

    private static var recentHistory: FetchDescriptor<WatchRecord> {
        var descriptor = FetchDescriptor<WatchRecord>(predicate: WatchRecord.inProfile,
                                                      sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        descriptor.fetchLimit = 60
        return descriptor
    }
    @AppStorage(FeedFilter.groupKey) private var groupId = ""
    @AppStorage(FeedFilter.hideWatchedKey) private var hideWatched = false
    @State private var editingGroups = false
    /// For You: worked out when the feed changes (see `ForYou`).
    @State private var forYou: [ForYou.Pick] = []

    private var channels: [(id: String, name: String)] { subscriptions.map { ($0.channelId, $0.name) } }
    private var activeGroup: ChannelGroup? { groupList.first { $0.groupId == groupId } }
    private var watchedIds: Set<String> { Set(progress.filter { $0.value >= 0.9 }.keys) }

    /// Started but not finished, most recent first.
    private var inProgress: [WatchRecord] {
        Array(records.lazy.filter { ($0.progress ?? 0) > 0.03 && ($0.progress ?? 0) < 0.92 }.prefix(8))
    }

    /// The feed after the group and Hide Watched filters.
    private var visibleVideos: [VideoSummary] {
        var videos = feed.videos
        if let group = activeGroup {
            let ids = Set(group.channelIds)
            videos = videos.filter { $0.channelId.map(ids.contains) ?? false }
        }
        if hideWatched {
            let watched = watchedIds
            videos = videos.filter { !watched.contains($0.id) }
        }
        return videos
    }

    var body: some View {
        Group {
            if subscriptions.isEmpty {
                emptyState
            } else if feed.videos.isEmpty && feed.isLoading {
                ProgressView("Loading \(subscriptions.count) channels…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        #if os(tvOS)
        // The hero is the page header on Apple TV.
        .toolbar(.hidden, for: .navigationBar)
        #else
        .navigationTitle(activeGroup?.name ?? "Home")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        // The saved feed shows at once; this says it's being brought up to date.
        .navigationSubtitle(subscriptions.isEmpty ? "" : (feed.statusText ?? ""))
        #endif
        #endif
        .sheet(isPresented: $editingGroups) { GroupsEditor(startsNewGroup: groupList.isEmpty) }
        #if os(macOS)
        // The page draws its own large header (title, chips, search); keep the window toolbar clear.
        // Once the big header has scrolled away, the window title ("Home", or the group) takes over.
        .toolbar(removing: headerScrolledAway ? nil : .title)
        #endif
        // iPhone: Groups, Unwatched and Edit Groups are the chips under the title; the toolbar only has
        // the profile switcher, once there's more than one profile.
        #if os(iOS)
        .toolbar {
            // Just the avatar, not a glass button around it.
            ToolbarItem(placement: .topBarTrailing) { ProfileMenu(size: 34) }
                .sharedBackgroundVisibility(.hidden)
        }
        #endif
        .task(id: subscriptions.count) { await feed.refreshIfStale(channels: channels) }
        .task(id: feed.videos.count) {
            let picks = await ForYou.picks(for: feed.videos, progress: progress)
            guard !Task.isCancelled, picks != forYou else { return }
            withAnimation(.smooth(duration: 0.35)) { forYou = picks }
        }
        .onChange(of: appState.feedRefreshRequests) { Task { await feed.refresh(channels: channels) } }
    }

    #if os(macOS)
    /// The page's own title has scrolled out of view.
    @State private var headerScrolledAway = false
    #endif

    private var content: some View {
        ScrollView {
            #if os(tvOS)
            // Full-bleed artwork under the tab bar, as on the Apple TV home screen.
            if let record = inProgress.first { TVHomeHero(record: record) }
            #endif
            LazyVStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                #if os(macOS)
                macHeader
                #elseif os(tvOS)
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 16) {
                        Text("New from your channels").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                        if feed.isLoading { ProgressView() }
                    }
                    ChannelStrip(subscriptions: subscriptions, videos: feed.videos, watched: watchedIds)
                }
                // With no hero artwork above, start below the tab bar instead of under it.
                .padding(.top, inProgress.isEmpty ? 150 : 0)
                FeedFilterBar(groupId: $groupId, hideWatched: $hideWatched) { editingGroups = true }
                #else
                ChannelStrip(subscriptions: subscriptions, videos: feed.videos, watched: watchedIds)
                FeedFilterBar(groupId: $groupId, hideWatched: $hideWatched) { editingGroups = true }
                #endif
                #if !os(tvOS)
                if !inProgress.isEmpty && activeGroup == nil {
                    ContinueWatchingRow(records: inProgress)
                }
                #endif
                if activeGroup == nil, forYou.count >= 3 {
                    ForYouShelf(picks: forYou)
                        .transition(.opacity)
                }
                if visibleVideos.isEmpty {
                    ContentUnavailableView(hideWatched ? "All Caught Up" : "No Videos",
                                           systemImage: hideWatched ? "checkmark.circle" : "folder",
                                           description: Text(activeGroup.map { "Nothing new from \($0.name)." } ?? "Nothing to show with these filters."))
                }
                ForEach(sections, id: \.title) { VideoSection(title: $0.title, videos: $0.videos) }
                if !feed.failedChannels.isEmpty {
                    Label("Couldn't load \(feed.failedChannels.count) channel(s): \(feed.failedChannels.prefix(3).joined(separator: ", "))",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.muted)
                }
            }
            .padding(.horizontal, Layout.pagePadding)
            .padding(.vertical, Layout.pagePadding / 2)
        }
        .scrollClipDisabled()
        #if os(macOS)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 56 } action: { _, away in
            withAnimation(.easeOut(duration: 0.2)) { headerScrolledAway = away }
        }
        #endif
        #if os(tvOS)
        .ignoresSafeArea(edges: [.top, .horizontal])
        #endif
        .refreshable { await feed.refresh(channels: channels) }
    }

    #if os(macOS)
    /// Large title and subtitle, then group chips, filter/refresh, and the Go To field (⌘K).
    private var macHeader: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(activeGroup?.name ?? "Home")
                    .font(.system(size: 34, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    Text([String(subscriptions.count) + " channels", feed.statusText?.lowercased()].compactMap { $0 }.joined(separator: " · "))
                        .contentTransition(.opacity)
                    if feed.isLoading { ProgressView().controlSize(.mini) }
                }
                .animation(.easeOut(duration: 0.2), value: feed.isLoading)
                    .font(.callout).foregroundStyle(.muted)
            }
            Spacer(minLength: 16)
            FeedFilterBar(groupId: $groupId, hideWatched: $hideWatched, compact: true) { editingGroups = true }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520, alignment: .trailing)
            GlassEffectContainer {
                HStack(spacing: 0) {
                    headerButton(hideWatched ? "eye.slash.fill" : "eye", hideWatched ? "Show Watched Videos" : "Hide Watched Videos") {
                        hideWatched.toggle()
                    }
                    headerButton("folder.badge.gearshape", "Edit Groups") { editingGroups = true }
                    headerButton("arrow.clockwise", "Refresh") { Task { await feed.refresh(channels: channels) } }
                        .disabled(feed.isLoading)
                }
                .padding(.horizontal, 4)
                .glassEffect(.regular, in: .capsule)
            }
            Button { appState.showPalette = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text("Search or jump to…")
                    Spacer(minLength: 8)
                    Text("⌘K").font(.caption.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.primary.opacity(0.08), in: .rect(cornerRadius: 5))
                }
                .foregroundStyle(.muted)
                .padding(.horizontal, 14)
                .frame(width: 240, height: 40)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel("Search or jump to")
            ProfileMenu(size: 34)
        }
    }

    private func headerButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.medium)).frame(width: 38, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
    #endif

    @ViewBuilder private var emptyState: some View {
        ContentUnavailableView {
            Label("No Subscriptions Yet", systemImage: "play.square.stack")
        } description: {
            #if os(macOS)
            Text("Subscribe from any channel page, or bring yours over from FreeTube.")
            #else
            Text("Subscribe from any channel page and new uploads show up here.")
            #endif
        } actions: {
            #if os(macOS)
            Button("Import from FreeTube") { appState.importFromFreeTube(into: context) }
                .buttonStyle(.glassProminent)
            #endif
        }
    }

    /// Today / Yesterday / This Week / Earlier, so the feed reads like a timeline.
    private var sections: [(title: String, videos: [VideoSummary])] {
        let calendar = Calendar.current
        let now = Date.now
        func bucket(_ date: Date?) -> Int {
            guard let date else { return 3 }
            if calendar.isDateInToday(date) { return 0 }
            if calendar.isDateInYesterday(date) { return 1 }
            if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 { return 2 }
            return 3
        }
        let titles = ["Today", "Yesterday", "This Week", "Earlier"]
        let grouped = Dictionary(grouping: visibleVideos) { bucket($0.publishedDate) }
        return (0..<4).compactMap { i in grouped[i].map { (titles[i], $0) } }
    }
}

// MARK: - Continue Watching

#if !os(tvOS)
/// Videos you started, with how much is left; a horizontal row above the feed.
struct ContinueWatchingRow: View {
    let records: [WatchRecord]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Continue Watching").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            #if os(macOS)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Layout.gridSpacing), count: 3), spacing: Layout.gridSpacing) {
                ForEach(records.prefix(3)) { link(for: $0) }
            }
            #else
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(records) { link(for: $0) }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            #endif
        }
    }

    private func link(for record: WatchRecord) -> some View {
        NavigationLink(value: Route.video(record.summary)) { card(record) }
            .buttonStyle(.plain)
            .contextMenu { VideoContextMenu(video: record.summary) }
    }

    private func card(_ record: WatchRecord) -> some View {
        let row = ThumbnailRowLayout(typeSize)
        return row.layout {
            VideoThumbnail(video: record.summary, progress: record.progress, cornerRadius: 12)
                .frame(width: row.isStacked ? 300 : 168)
            VStack(alignment: .leading, spacing: 6) {
                Text(record.summary.displayTitle).font(.headline).lineLimit(3)
                Text([record.author, remaining(record)].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.muted).lineLimit(2)
            }
            #if os(macOS)
            .frame(maxWidth: .infinity, alignment: .leading)
            #else
            .frame(width: row.isStacked ? 300 : 150, alignment: .leading)
            #endif
        }
        .padding(12)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 22, style: .continuous))
        .contentShape(Rectangle())
        .hoverLift()
    }

    private func remaining(_ record: WatchRecord) -> String? {
        guard let length = record.lengthSeconds else { return nil }
        let minutes = max(1, Int((Double(length) - record.position) / 60))
        return "\(minutes) min left"
    }
}
#endif

// MARK: - Channel strip

#if !os(macOS)
/// iPhone and Apple TV: followed channels as avatars, freshest uploads first; a red ring marks
/// channels with an unwatched video from the last day. (The Mac lists channels in the sidebar.)
struct ChannelStrip: View {
    let subscriptions: [Subscription]
    let videos: [VideoSummary]
    let watched: Set<String>

    #if os(tvOS)
    private let size: CGFloat = 120
    private var strideSpacing: CGFloat { 56 }
    #else
    private let size: CGFloat = 62
    private var strideSpacing: CGFloat { size * 0.28 }
    #endif

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: strideSpacing) {
                ForEach(ordered) { sub in
                    NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
                        VStack(spacing: 8) {
                            AvatarView(url: sub.avatarURL, name: sub.name, size: size - 14)
                                .padding(4)
                                .overlay {
                                    Circle().strokeBorder(fresh.contains(sub.channelId)
                                                          ? AnyShapeStyle(LinearGradient(colors: [.red, .orange], startPoint: .topTrailing, endPoint: .bottomLeading))
                                                          : AnyShapeStyle(.primary.opacity(0.12)), lineWidth: 3)
                                }
                            Text(sub.name)
                                #if os(tvOS)
                                .font(.system(size: 26, weight: .medium))
                                .lineLimit(1)
                                .multilineTextAlignment(.center)
                                .frame(width: size + 70)
                                #else
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                                .frame(width: size + 6)
                                #endif
                                .foregroundStyle(.muted)
                        }
                    }
                    #if os(tvOS)
                    .buttonStyle(.borderless)
                    #else
                    .buttonStyle(.plain)
                    #endif
                    .accessibilityLabel(fresh.contains(sub.channelId) ? "\(sub.name), new videos" : sub.name)
                }
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    /// Channels with an unwatched upload in the last 24 hours.
    private var fresh: Set<String> {
        let cutoff = Date.now.addingTimeInterval(-86_400)
        return Set(videos.filter { ($0.publishedDate ?? .distantPast) > cutoff && !watched.contains($0.id) }.compactMap(\.channelId))
    }

    /// Most recent uploader first; channels without recent uploads keep alphabetical order after them.
    private var ordered: [Subscription] {
        var rank: [String: Int] = [:]
        for (index, video) in videos.enumerated() {
            if let id = video.channelId, rank[id] == nil { rank[id] = index }
        }
        return subscriptions.sorted { (rank[$0.channelId] ?? .max, $0.name) < (rank[$1.channelId] ?? .max, $1.name) }
    }
}
#endif

// MARK: - Apple TV hero

#if os(tvOS)
/// The top of the Apple TV home: the video you were watching, big, with Resume.
struct TVHomeHero: View {
    let record: WatchRecord
    @Environment(\.channelAvatars) private var avatars

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(record.videoId)/maxresdefault.jpg"), maxPixels: 1920) {
                Color.black
            }
            // Softened, so lettering in the artwork never competes with the title over it.
            .blur(radius: 8)
            .frame(height: 700)
            .frame(maxWidth: .infinity)
            .clipped()
            .overlay {
                LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
            }
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .center, endPoint: .bottom)
            }
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    AvatarView(url: record.channelId.flatMap { avatars[$0] }, name: record.author ?? "", size: 44)
                    Text([record.author, "Continue Watching"].compactMap { $0 }.joined(separator: " · "))
                        .font(.headline).foregroundStyle(.white.opacity(0.85))
                }
                Text(record.summary.displayTitle).font(.system(size: 76, weight: .heavy)).lineLimit(2).frame(maxWidth: 1100, alignment: .leading)
                HStack(spacing: 24) {
                    NavigationLink(value: Route.video(record.summary)) {
                        Label("Resume", systemImage: "play.fill").foregroundStyle(.black)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.white)
                    WatchLaterButton(video: record.summary)
                        .buttonStyle(.glass)
                        .tint(.white)
                }
            }
            .padding(.horizontal, Layout.pagePadding)
            .padding(.bottom, 60)
        }
        .focusSection()
    }
}
#endif
