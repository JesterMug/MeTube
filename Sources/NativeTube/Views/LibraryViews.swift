import SwiftData
import SwiftUI

struct FeedView: View {
    @Environment(FeedModel.self) private var feed
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]

    private var channels: [(id: String, name: String)] { subscriptions.map { ($0.channelId, $0.name) } }

    var body: some View {
        Group {
            if subscriptions.isEmpty {
                ContentUnavailableView {
                    Label("No subscriptions yet", systemImage: "play.square.stack")
                } description: {
                    Text("Subscribe from any channel page, or bring yours over from FreeTube.")
                } actions: {
                    Button("Import from FreeTube") { appState.importFromFreeTube(into: context) }
                        .buttonStyle(.borderedProminent)
                }
            } else if feed.videos.isEmpty && feed.isLoading {
                ProgressView("Loading \(subscriptions.count) channels…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !feed.failedChannels.isEmpty {
                            Label("Couldn't load \(feed.failedChannels.count) channel(s): \(feed.failedChannels.prefix(3).joined(separator: ", "))",
                                  systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        VideoGrid(videos: feed.videos)
                    }
                    .padding(24)
                }
            }
        }
        .navigationTitle("Subscriptions")
        .navigationSubtitle(feed.lastRefresh.map { "Updated \(relativeDate($0))" } ?? "")
        .toolbar {
            ToolbarItem {
                Button { Task { await feed.refresh(channels: channels) } } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(feed.isLoading || subscriptions.isEmpty)
                .keyboardShortcut("r")
            }
        }
        .task(id: subscriptions.count) { await feed.refreshIfStale(channels: channels) }
    }
}

struct HistoryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \WatchRecord.lastWatched, order: .reverse) private var records: [WatchRecord]
    @State private var confirmClear = false

    var body: some View {
        Group {
            if records.isEmpty {
                ContentUnavailableView("No history yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Videos you watch show up here."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28, pinnedViews: .sectionHeaders) {
                        ForEach(groupedByDay, id: \.day) { group in
                            Section {
                                VideoGrid(videos: group.records.map(\.summary))
                            } header: {
                                Text(group.day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                                    .font(.title3.weight(.semibold))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6)
                                    .background(.background)
                            }
                        }
                    }
                    .padding(24)
                }
            }
        }
        .navigationTitle("History")
        .toolbar {
            ToolbarItem {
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
                    VStack(alignment: .leading, spacing: 24) {
                        header(page)
                        VideoGrid(videos: videos) { Task { await loadMore() } }
                        if isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
                    }
                    .padding(24)
                }
            } else if let errorMessage {
                ContentUnavailableView("Couldn't load channel", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(page?.name ?? fallbackName ?? "Channel")
        .task(id: channelId) { await load() }
    }

    private func header(_ page: ChannelPage) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let banner = page.banner, let url = URL(string: banner) {
                AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Rectangle().fill(.quaternary) }
                    .frame(height: 140)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            HStack(alignment: .center, spacing: 16) {
                AvatarView(url: page.avatar, size: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.name).font(.largeTitle.weight(.bold))
                    Text([page.handle, page.subscriberCount, page.videoCount].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                SubscribeButton(channelId: page.id, name: page.name, avatarURL: page.avatar)
            }
            if let description = page.description, !description.isEmpty {
                Text(description).lineLimit(2).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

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
