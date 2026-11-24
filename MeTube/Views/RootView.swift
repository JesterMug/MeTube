import SwiftData
import SwiftUI

enum AppTab: Hashable {
    case feed, channels, history, search, settings, library, watchLater
    case channel(String)
    case playlist(String)
}

enum Route: Hashable {
    case video(VideoSummary)
    case channel(id: String, name: String?)
    case playlist(String)
    case history
    case settings
}

/// One adaptive TabView for every platform (HIG: "Consider adapting your tab bar into a sidebar"):
/// a Liquid Glass sidebar on macOS and iPad, a floating tab bar on iPhone, top tabs on Apple TV.
struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var selection: AppTab = .feed
    @State private var newPlaylistName = ""
    @State private var feedPath: [Route] = []

    var body: some View {
        @Bindable var appState = appState
        TabView(selection: $selection) {
            Tab(homeTitle, systemImage: "play.square.stack", value: AppTab.feed) {
                NavigationStack(path: $feedPath) { FeedView().withRoutes() }
            }
            #if os(macOS)
            Tab("Watch Later", systemImage: "clock", value: AppTab.watchLater) {
                NavigationStack { PlaylistView(playlistId: Playlist.watchLaterId).withRoutes() }
            }
            Tab("History", systemImage: "clock.arrow.circlepath", value: AppTab.history) {
                NavigationStack { HistoryView().withRoutes() }
            }
            TabSection("Playlists") {
                ForEach(playlists.filter { !$0.isWatchLater }) { list in
                    Tab(list.name, systemImage: "list.and.film", value: AppTab.playlist(list.playlistId)) {
                        NavigationStack { PlaylistView(playlistId: list.playlistId).withRoutes() }
                    }
                }
            }
            #else
            Tab("Library", systemImage: "books.vertical", value: AppTab.library) {
                NavigationStack { LibraryView().withRoutes() }
            }
            #endif
            #if os(macOS)
            // On the Mac every subscribed channel gets its own sidebar row.
            TabSection("Channels") {
                ForEach(subscriptions) { sub in
                    Tab(value: AppTab.channel(sub.channelId)) {
                        NavigationStack { ChannelView(channelId: sub.channelId, fallbackName: sub.name).withRoutes() }
                    } label: {
                        Label {
                            Text(sub.name)
                        } icon: {
                            if let avatar = SidebarAvatars.shared.image(for: sub.avatarURL) {
                                Image(nsImage: avatar)
                            } else {
                                Image(systemName: "person.crop.circle.fill")
                            }
                        }
                    }
                }
            }
            #else
            Tab("Channels", systemImage: "person.2", value: AppTab.channels) {
                NavigationStack { ChannelListView().withRoutes() }
            }
            #endif
            #if os(tvOS)
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack { SettingsView() }
            }
            #endif
            Tab(value: AppTab.search, role: .search) {
                NavigationStack { SearchView(initialQuery: demoSearch).withRoutes() }
            }
        }
        #if os(macOS)
        .tabViewStyle(.sidebarAdaptable)
        #elseif os(iOS)
        .modifier(AdaptiveTabStyle())
        .tabBarMinimizeBehavior(.onScrollDown)
        .overlay(alignment: .bottom) {
            if isPhone && !appState.hidesTabBar {
                PhoneTabBar(selection: $selection)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: appState.hidesTabBar)
        #endif
        .environment(\.channelAvatars, avatarsByChannel)
        .onChange(of: SharePlayModel.shared.openRequests) {
            // Someone in the SharePlay session picked a video: open it here too.
            guard let video = SharePlayModel.shared.sharedVideo else { return }
            if case .video(let current) = feedPath.last, current.id == video.id, selection == .feed { return }
            selection = .feed
            feedPath.append(.video(video))
        }
        #if !os(tvOS)
        .sheet(isPresented: $appState.showPalette) { CommandPalette(perform: perform) }
        #endif
        #if os(iOS)
        // iPad hardware keyboards: ⌘K opens the palette too.
        .background { Button("Go To…") { appState.showPalette = true }.keyboardShortcut("k").hidden() }
        #endif
        .alert("New Playlist", isPresented: $appState.newPlaylistPrompt) {
            TextField("Name", text: $newPlaylistName)
            Button("Cancel", role: .cancel) { newPlaylistName = "" }
            Button("Create") { createPlaylist() }
        } message: {
            if let video = appState.newPlaylistVideo { Text("“\(video.title)” will be added to it.") }
        }
        .alert(item: $appState.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
        #if DEBUG
        .task { applyDemoLaunch() }
        #endif
    }

    #if os(iOS)
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    #endif

    private var homeTitle: String {
        #if os(macOS)
        "Subscriptions"
        #else
        "Home"
        #endif
    }

    private var avatarsByChannel: [String: String] {
        Dictionary(subscriptions.compactMap { sub in sub.avatarURL.map { (sub.channelId, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    #if !os(tvOS)
    private func perform(_ action: PaletteAction) {
        switch action {
        case .tab(let tab):
            selection = tab
        case .feedGroup(let id):
            UserDefaults.standard.set(id, forKey: FeedFilter.groupKey)
            feedPath = []
            selection = .feed
        case .route(let route):
            selection = .feed
            feedPath.append(route)
        case .search(let query):
            selection = .search
            appState.requestSearch(query)
        }
    }
    #endif

    private func createPlaylist() {
        let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
        newPlaylistName = ""
        guard !name.isEmpty else { return }
        let list = Playlist(name: name)
        context.insert(list)
        if let video = appState.newPlaylistVideo { context.add(video, to: list) }
        try? context.save()
    }

    private var demoSearch: String? {
        #if DEBUG
        DemoLaunch.value("--demo-search")
        #else
        nil
        #endif
    }

    #if DEBUG
    private func applyDemoLaunch() {
        DemoLaunch.seedIfNeeded(context)
        if DemoLaunch.value("--demo-palette") != nil { appState.showPalette = true }
        switch DemoLaunch.value("--demo-tab") {
        #if os(macOS)
        case "history": selection = .history
        case "watchlater": selection = .watchLater
        #else
        case "history", "library", "watchlater": selection = .library
        #endif
        case "channels": selection = .channels
        case "search": selection = .search
        case "settings":
            #if os(iOS)
            selection = .library
            #else
            selection = .settings
            #endif
        default: break
        }
        if demoSearch != nil { selection = .search }
        if let id = DemoLaunch.value("--demo-video") {
            feedPath = [.video(VideoSummary(id: id, title: "", author: nil, channelId: nil, duration: nil,
                                            thumbnail: nil, views: nil, published: nil))]
        }
    }
    #endif
}

struct SearchView: View {
    var initialQuery: String? = nil
    @Environment(AppState.self) private var appState
    @State private var handledSearch = 0
    @State private var query = ""
    @State private var submitted = ""
    @State private var results: [VideoSummary] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ContentUnavailableView("Search Failed", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else if submitted.isEmpty {
                ContentUnavailableView("Search YouTube", systemImage: "magnifyingglass",
                                       description: Text("Find videos without ads, Shorts or tracking."))
            } else if results.isEmpty {
                ContentUnavailableView.search(text: submitted)
            } else {
                ScrollView {
                    VideoGrid(videos: results).padding(Layout.pagePadding)
                }
            }
        }
        .navigationTitle(submitted.isEmpty ? "Search" : submitted)
        .searchable(text: $query, prompt: "Search YouTube")
        .onSubmit(of: .search) { Task { await run() } }
        .task {
            if let initialQuery, submitted.isEmpty {
                query = initialQuery
                await run()
            }
            runPendingSearch()  // the palette may have asked before this tab first appeared
        }
        .onChange(of: appState.searchRequest?.serial) { runPendingSearch() }
    }

    private func runPendingSearch() {
        guard let request = appState.searchRequest, request.serial != handledSearch else { return }
        handledSearch = request.serial
        query = request.query
        Task { await run() }
    }

    private func run() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        submitted = trimmed
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do { results = try await YouTubeEngine.shared.search(trimmed) }
        catch { errorMessage = error.localizedDescription; results = [] }
    }
}

#if !os(macOS)
/// iPhone, iPad and Apple TV: subscriptions as a list (the Mac shows them in the sidebar).
struct ChannelListView: View {
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]

    var body: some View {
        Group {
            if subscriptions.isEmpty {
                ContentUnavailableView("No Channels Yet", systemImage: "person.2",
                                       description: Text("Subscribe from any channel page."))
            } else {
                List(subscriptions) { sub in
                    NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
                        Label { Text(sub.name) } icon: { AvatarView(url: sub.avatarURL, size: 32) }
                    }
                }
            }
        }
        .navigationTitle("Channels")
    }
}
#endif

#if os(iOS)
/// iPhone: MeTube's own floating glass tab bar — Home, Library and Channels in one capsule, Search in
/// its own circle beside it (the system bar keeps Search inside the capsule with these tabs).
struct PhoneTabBar: View {
    @Binding var selection: AppTab
    @Namespace private var glass

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 2) {
                    item(.feed, "Home", "play.square.stack")
                    item(.library, "Library", "books.vertical")
                    item(.channels, "Channels", "person.2")
                }
                .padding(4)
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("tabs", in: glass)

                Button { selection = .search } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(selection == .search ? Color.accentColor : .primary)
                        .frame(width: 62, height: 62)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("search", in: glass)
                .accessibilityLabel("Search")
                .accessibilityAddTraits(selection == .search ? .isSelected : [])
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private func item(_ tab: AppTab, _ title: String, _ symbol: String) -> some View {
        let selected = selection == tab
        return Button { selection = tab } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.title3.weight(.semibold))
                Text(title).font(.caption2.weight(.semibold))
            }
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(selected ? AnyShapeStyle(.white.opacity(0.14)) : AnyShapeStyle(.clear), in: .capsule)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension View {
    /// Hides the system tab bar on iPhone, where `PhoneTabBar` replaces it.
    @ViewBuilder func hidesSystemTabBarOnPhone() -> some View {
        if UIDevice.current.userInterfaceIdiom == .phone { toolbar(.hidden, for: .tabBar) } else { self }
    }
}

/// iPad gets a sidebar; iPhone uses the standard style with its bar hidden. (Apple TV keeps its
/// default top tab bar.)
private struct AdaptiveTabStyle: ViewModifier {
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content.tabViewStyle(.sidebarAdaptable)
        } else {
            content.tabViewStyle(.automatic)
        }
    }
}
#endif
