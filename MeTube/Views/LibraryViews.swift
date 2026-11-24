import SwiftData
import SwiftUI

/// A titled group of videos within a scrolling page.
struct VideoSection: View {
    let title: String
    let videos: [VideoSummary]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            VideoGrid(videos: videos)
        }
    }
}

struct FeedView: View {
    @Environment(FeedModel.self) private var feed
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query private var groupList: [ChannelGroup]
    @Query private var records: [WatchRecord]
    @AppStorage(FeedFilter.groupKey) private var groupId = ""
    @AppStorage(FeedFilter.hideWatchedKey) private var hideWatched = false
    @State private var editingGroups = false

    private var channels: [(id: String, name: String)] { subscriptions.map { ($0.channelId, $0.name) } }
    private var activeGroup: ChannelGroup? { groupList.first { $0.groupId == groupId } }

    /// The feed after the group and Hide Watched filters.
    private var visibleVideos: [VideoSummary] {
        var videos = feed.videos
        if let group = activeGroup {
            let ids = Set(group.channelIds)
            videos = videos.filter { $0.channelId.map(ids.contains) ?? false }
        }
        if hideWatched {
            let watched = Set(records.filter { ($0.progress ?? 0) >= 0.9 }.map(\.videoId))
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
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 44) {
                        #if os(tvOS)
                        FeedFilterBar(groupId: $groupId, hideWatched: $hideWatched) { editingGroups = true }
                        #endif
                        if visibleVideos.isEmpty {
                            ContentUnavailableView(hideWatched ? "All Caught Up" : "No Videos",
                                                   systemImage: hideWatched ? "checkmark.circle" : "folder",
                                                   description: Text(activeGroup.map { "Nothing new from \($0.name)." } ?? "Nothing to show with these filters."))
                        }
                        ForEach(groups, id: \.title) { VideoSection(title: $0.title, videos: $0.videos) }
                        if !feed.failedChannels.isEmpty {
                            Label("Couldn't load \(feed.failedChannels.count) channel(s): \(feed.failedChannels.prefix(3).joined(separator: ", "))",
                                  systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(Layout.pagePadding)
                }
                .refreshable { await feed.refresh(channels: channels) }
            }
        }
        .navigationTitle(activeGroup?.name ?? "Subscriptions")
        .sheet(isPresented: $editingGroups) { GroupsEditor() }
        #if !os(tvOS)
        .navigationSubtitle(feed.lastRefresh.map { "Updated \(relativeDate($0))" } ?? "")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    FeedFilterMenuItems(groupId: $groupId, hideWatched: $hideWatched) { editingGroups = true }
                } label: {
                    Label("Filter", systemImage: activeGroup != nil || hideWatched
                          ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
            }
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
    private var groups: [(title: String, videos: [VideoSummary])] {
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

struct HistoryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \WatchRecord.lastWatched, order: .reverse) private var records: [WatchRecord]
    @State private var confirmClear = false

    var body: some View {
        Group {
            if records.isEmpty {
                ContentUnavailableView("No History Yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Videos you watch show up here, and pick up where you left off."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 44) {
                        ForEach(groupedByDay, id: \.day) { group in
                            VideoSection(title: dayTitle(group.day), videos: group.records.map(\.summary))
                        }
                    }
                    .padding(Layout.pagePadding)
                }
            }
        }
        .navigationTitle("History")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(role: .destructive) { confirmClear = true } label: { Label("Clear History", systemImage: "trash") }
                    .disabled(records.isEmpty)
            }
        }
        .confirmationDialog("Clear all watch history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) {
                try? context.delete(model: WatchRecord.self)
                try? context.save()
            }
        } message: {
            Text("Resume positions are cleared too. This can't be undone.")
        }
    }

    private var groupedByDay: [(day: Date, records: [WatchRecord])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: records) { calendar.startOfDay(for: $0.lastWatched) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!) }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

struct ChannelView: View {
    let channelId: String
    let fallbackName: String?

    @State private var page: ChannelPage?
    @State private var videos: [VideoSummary] = []
    @State private var next: String?
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let page {
                ScrollView {
                    VStack(alignment: .leading, spacing: 32) {
                        hero(page)
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Videos").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            VideoGrid(videos: videos) { Task { await loadMore() } }
                            if isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
                        }
                        .padding(.horizontal, Layout.pagePadding)
                    }
                    .padding(.bottom, Layout.pagePadding)
                }
                .ignoresSafeArea(edges: .top)
            } else if let errorMessage {
                ContentUnavailableView("Couldn't Load Channel", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(page?.name ?? fallbackName ?? "Channel")
        .task(id: channelId) { await load() }
    }

    /// Banner runs edge to edge and extends under the sidebar (backgroundExtensionEffect);
    /// identity and the one prominent action sit below it in the content layer.
    private func hero(_ page: ChannelPage) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            // A fixed-size frame with the image as an overlay, so a fill-mode image can't widen the page.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: bannerHeight)
                .overlay {
                    if let banner = page.banner, let url = URL(string: banner) {
                        AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Rectangle().fill(.quaternary) }
                    } else {
                        LinearGradient(colors: [.red.opacity(0.35), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .clipped()
                .backgroundExtensionEffect()

            HStack(alignment: .center, spacing: 18) {
                AvatarView(url: page.avatar, size: avatarSize)
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.name).font(.largeTitle.weight(.bold)).lineLimit(1)
                    Text([page.handle, page.subscriberCount, page.videoCount].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                #if !os(tvOS)
                ChannelGroupsMenu(channelId: page.id)
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .fixedSize()
                #endif
                SubscribeButton(channelId: page.id, name: page.name, avatarURL: page.avatar)
            }
            .padding(.horizontal, Layout.pagePadding)

            if let description = page.description, !description.isEmpty {
                Text(description)
                    .lineLimit(2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: Layout.readableWidth, alignment: .leading)
                    .padding(.horizontal, Layout.pagePadding)
                    .selectableText()
            }
        }
    }

    #if os(tvOS)
    private let bannerHeight: CGFloat = 320
    private let avatarSize: CGFloat = 120
    #else
    private let bannerHeight: CGFloat = 220
    private let avatarSize: CGFloat = 76
    #endif

    private func load() async {
        do {
            let page = try await YouTubeEngine.shared.channel(channelId)
            self.page = page
            videos = page.videos
            next = page.next
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard let token = next, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        next = nil
        if let more = try? await YouTubeEngine.shared.channelVideos(continuation: token) {
            let known = Set(videos.map(\.id))
            videos += more.videos.filter { !known.contains($0.id) }
            next = more.next
        }
    }
}
