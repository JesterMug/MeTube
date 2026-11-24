import SwiftData
import SwiftUI

/// Subscriptions: new uploads from every followed channel, grouped Today / Yesterday / This Week / Earlier,
/// with group chips, Continue Watching, and (iPhone) a strip of channel avatars on top.
struct FeedView: View {
    @Environment(FeedModel.self) private var feed
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query private var groupList: [ChannelGroup]
    @Query(sort: \WatchRecord.lastWatched, order: .reverse) private var records: [WatchRecord]
    @AppStorage(FeedFilter.groupKey) private var groupId = ""
    @AppStorage(FeedFilter.hideWatchedKey) private var hideWatched = false
    @State private var editingGroups = false

    private var channels: [(id: String, name: String)] { subscriptions.map { ($0.channelId, $0.name) } }
    private var activeGroup: ChannelGroup? { groupList.first { $0.groupId == groupId } }
    private var watchedIds: Set<String> { Set(records.filter { ($0.progress ?? 0) >= 0.9 }.map(\.videoId)) }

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
        .navigationTitle(activeGroup?.name ?? "Subscriptions")
        .sheet(isPresented: $editingGroups) { GroupsEditor() }
        #if os(macOS)
        .navigationSubtitle(feed.lastRefresh.map { "\(subscriptions.count) channels · updated \(relativeDate($0))" } ?? "")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await feed.refresh(channels: channels) } } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(feed.isLoading || subscriptions.isEmpty)
            }
        }
        #endif
        .task(id: subscriptions.count) { await feed.refreshIfStale(channels: channels) }
        .onChange(of: appState.feedRefreshRequests) { Task { await feed.refresh(channels: channels) } }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                #if os(tvOS)
                if let record = inProgress.first { TVHomeHero(record: record) }
                ChannelStrip(subscriptions: subscriptions, videos: feed.videos, watched: watchedIds)
                #elseif os(iOS)
                ChannelStrip(subscriptions: subscriptions, videos: feed.videos, watched: watchedIds)
                #endif
                FeedFilterBar(groupId: $groupId, hideWatched: $hideWatched) { editingGroups = true }
                #if !os(tvOS)
                if !inProgress.isEmpty && activeGroup == nil {
                    ContinueWatchingRow(records: inProgress)
                }
                #endif
                if visibleVideos.isEmpty {
                    ContentUnavailableView(hideWatched ? "All Caught Up" : "No Videos",
                                           systemImage: hideWatched ? "checkmark.circle" : "folder",
                                           description: Text(activeGroup.map { "Nothing new from \($0.name)." } ?? "Nothing to show with these filters."))
                }
                ForEach(sections, id: \.title) { VideoSection(title: $0.title, videos: $0.videos) }
                if !feed.failedChannels.isEmpty {
                    Label("Couldn't load \(feed.failedChannels.count) channel(s): \(feed.failedChannels.prefix(3).joined(separator: ", "))",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Layout.pagePadding)
            .padding(.vertical, Layout.pagePadding / 2)
        }
        .scrollClipDisabled()
        .refreshable { await feed.refresh(channels: channels) }
    }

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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Continue Watching").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(spacing: Layout.gridSpacing) {
                    ForEach(records) { record in
                        NavigationLink(value: Route.video(record.summary)) { card(record) }
                            .buttonStyle(.plain)
                            .contextMenu { VideoContextMenu(video: record.summary) }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

    private func card(_ record: WatchRecord) -> some View {
        HStack(spacing: 14) {
            VideoThumbnail(video: record.summary, progress: record.progress, cornerRadius: 12)
                .frame(width: 168)
            VStack(alignment: .leading, spacing: 5) {
                Text(record.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text([record.author, remaining(record)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 150, alignment: .leading)
        }
        .padding(10)
        .background(.white.opacity(0.05), in: .rect(cornerRadius: 20, style: .continuous))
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
    #else
    private let size: CGFloat = 62
    #endif

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: size * 0.28) {
                ForEach(ordered) { sub in
                    NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
                        VStack(spacing: 8) {
                            AvatarView(url: sub.avatarURL, name: sub.name, size: size - 8)
                                .padding(3)
                                .overlay {
                                    Circle().strokeBorder(fresh.contains(sub.channelId)
                                                          ? AnyShapeStyle(LinearGradient(colors: [.red, .orange], startPoint: .top, endPoint: .bottom))
                                                          : AnyShapeStyle(.white.opacity(0.15)), lineWidth: 2.5)
                                }
                            Text(sub.name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(width: size + 6)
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
            AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(record.videoId)/maxresdefault.jpg")) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Color.black
            }
            .frame(height: 620)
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
                Text(record.title).font(.system(size: 64, weight: .heavy)).lineLimit(2).frame(maxWidth: 1100, alignment: .leading)
                HStack(spacing: 24) {
                    NavigationLink(value: Route.video(record.summary)) {
                        Label("Resume", systemImage: "play.fill")
                    }
                    .buttonStyle(.glassProminent)
                    WatchLaterButton(video: record.summary).buttonStyle(.glass)
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 50)
        }
        .clipShape(.rect(cornerRadius: 40, style: .continuous))
        .focusSection()
    }
}
#endif
