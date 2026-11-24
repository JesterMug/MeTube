import SwiftData
import SwiftUI

enum SidebarItem: Hashable {
    case feed, history, search
    case channel(String)
}

enum Route: Hashable {
    case video(VideoSummary)
    case channel(id: String, name: String?)
}

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]

    @State private var selection: SidebarItem? = .feed
    @State private var path: [Route] = []
    @State private var query = ""
    @State private var searchToken = SearchToken(query: "")

    struct SearchToken: Equatable { var query: String; var id = UUID() }

    var body: some View {
        @Bindable var appState = appState
        NavigationSplitView {
            List(selection: $selection) {
                Section("Library") {
                    Label("Subscriptions", systemImage: "play.square.stack").tag(SidebarItem.feed)
                    Label("History", systemImage: "clock.arrow.circlepath").tag(SidebarItem.history)
                    if !searchToken.query.isEmpty {
                        Label(searchToken.query, systemImage: "magnifyingglass").tag(SidebarItem.search)
                    }
                }
                if !subscriptions.isEmpty {
                    Section("Channels") {
                        ForEach(subscriptions) { sub in
                            Label {
                                Text(sub.name).lineLimit(1)
                            } icon: {
                                AvatarView(url: sub.avatarURL, size: 20)
                            }
                            .tag(SidebarItem.channel(sub.channelId))
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            NavigationStack(path: $path) {
                detail
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .video(let video): WatchView(summary: video)
                        case .channel(let id, let name): ChannelView(channelId: id, fallbackName: name)
                        }
                    }
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search YouTube")
        .onSubmit(of: .search) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            searchToken = SearchToken(query: trimmed)
            selection = .search
            path = []
        }
        .onChange(of: selection) { path = [] }
        .alert(item: $appState.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
    }

    @ViewBuilder private var detail: some View {
        switch selection {
        case .feed, nil: FeedView()
        case .history: HistoryView()
        case .search: SearchResultsView(query: searchToken.query).id(searchToken.id)
        case .channel(let id): ChannelView(channelId: id, fallbackName: nil).id(id)
        }
    }
}

struct SearchResultsView: View {
    let query: String
    @State private var results: [VideoSummary] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ContentUnavailableView("Search failed", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else if results.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ScrollView { VideoGrid(videos: results).padding(24) }
            }
        }
        .navigationTitle(query)
        .task {
            do { results = try await YouTubeEngine.shared.search(query) }
            catch { errorMessage = error.localizedDescription }
            isLoading = false
        }
    }
}
