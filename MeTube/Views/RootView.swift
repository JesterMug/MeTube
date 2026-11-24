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
    case search(String)
    /// A playlist from the top: the first video plays and the rest wait in the queue.
    case playAll(playlistId: String, shuffled: Bool)
}

/// One adaptive TabView for every platform (HIG: "Consider adapting your tab bar into a sidebar"):
/// a Liquid Glass sidebar on macOS and iPad, a floating tab bar on iPhone, top tabs on Apple TV.
struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query private var records: [WatchRecord]
    @State private var selection: AppTab = .feed
    @Namespace private var videoTransition
    @State private var newPlaylistName = ""
    @State private var feedPath: [Route] = []
    #if os(iOS)
    @State private var keyboardShown = false
    #endif

    var body: some View {
        @Bindable var appState = appState
        navigationRoot
        .environment(\.channelAvatars, avatarsByChannel)
        .environment(\.watchProgress, progressByVideo)
        .environment(\.videoTransition, videoTransition)
        .tint(.metubeRed)
        .onChange(of: SharePlayModel.shared.openRequests) {
            // Someone in the SharePlay session picked a video: open it here too.
            guard let video = SharePlayModel.shared.sharedVideo else { return }
            if case .video(let current) = feedPath.last, current.id == video.id { return }
            show(.video(video))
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

    /// Mac: a split view with a floating glass sidebar. iPhone, iPad and Apple TV: a tab view.
    @ViewBuilder private var navigationRoot: some View {
        #if os(macOS)
        MacSplitView(selection: $selection, feedPath: $feedPath)
        #else
        tabView
        #endif
    }

    #if !os(macOS)
    private var tabView: some View {
        TabView(selection: $selection) {
            Tab("Home", systemImage: "play.rectangle", value: AppTab.feed) {
                NavigationStack(path: $feedPath) { FeedView().withRoutes() }
            }
            Tab("Library", systemImage: "books.vertical", value: AppTab.library) {
                NavigationStack { LibraryView().withRoutes() }
            }
            Tab("Channels", systemImage: "person.2", value: AppTab.channels) {
                NavigationStack { ChannelListView().withRoutes() }
            }
            #if os(tvOS)
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack { SettingsView() }
            }
            #endif
            Tab(value: AppTab.search, role: .search) {
                NavigationStack { SearchView(initialQuery: demoSearch).withRoutes() }
            }
        }
        #if os(iOS)
        .modifier(AdaptiveTabStyle())
        .tabBarMinimizeBehavior(.onScrollDown)
        .overlay(alignment: .bottom) {
            if isPhone && !appState.hidesTabBar && !keyboardShown {
                PhoneTabBar(selection: $selection)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // Out of the way while typing (it would otherwise ride up on top of the keyboard).
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardShown = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardShown = false }
        .animation(.smooth(duration: 0.25), value: keyboardShown)
        .animation(.smooth, value: appState.hidesTabBar)
        #endif
    }
    #endif

    #if os(iOS)
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    #endif


    private var progressByVideo: [String: Double] {
        Dictionary(records.compactMap { record in record.progress.map { (record.videoId, $0) } }, uniquingKeysWith: max)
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
            show(route)
        case .search(let query):
            #if os(macOS)
            show(.search(query))
            #else
            selection = .search
            appState.requestSearch(query)
            #endif
        }
    }
    #endif

    /// Opens a page. The Mac's detail column is one stack, so it pushes onto whatever is showing;
    /// elsewhere it goes on the Home tab.
    private func show(_ route: Route) {
        #if !os(macOS)
        selection = .feed
        #endif
        feedPath.append(route)
    }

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
        if let query = demoSearch {
            #if os(macOS)
            feedPath = [.search(query)]
            #else
            selection = .search
            #endif
        }
        if let id = DemoLaunch.value("--demo-video") {
            feedPath = [.video(VideoSummary(id: id, title: "", author: nil, channelId: nil, duration: nil,
                                            thumbnail: nil, views: nil, published: nil))]
        }
    }
    #endif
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
                        .foregroundStyle(selection == .search ? Color.metubeRed : .primary)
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
        .sensoryFeedback(.selection, trigger: selection)
        .animation(.smooth(duration: 0.3), value: selection)
    }

    private func item(_ tab: AppTab, _ title: String, _ symbol: String) -> some View {
        let selected = selection == tab
        return Button { selection = tab } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.title3.weight(.semibold))
                    .frame(height: 26)
                    .symbolEffect(.bounce, value: selected)
                Text(title).font(.caption2.weight(.semibold))
            }
            // White on a solid red pill: readable over any thumbnail scrolling underneath.
            .foregroundStyle(selected ? Color.white : .primary)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(selected ? AnyShapeStyle(Color.metubeRed.gradient) : AnyShapeStyle(.clear), in: .capsule)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension View {
    /// Room at the bottom of every scrolling page for `PhoneTabBar`, which floats over the content, so
    /// the last row can scroll clear of it. Not on pages that hide the bar (the watch page).
    func clearsPhoneTabBar() -> some View { modifier(PhoneTabBarInset()) }

    /// Hides the system tab bar on iPhone, where `PhoneTabBar` replaces it.
    @ViewBuilder func hidesSystemTabBarOnPhone() -> some View {
        if UIDevice.current.userInterfaceIdiom == .phone { toolbar(.hidden, for: .tabBar) } else { self }
    }
}

private struct PhoneTabBarInset: ViewModifier {
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        content.safeAreaPadding(.bottom, isPhone && !appState.hidesTabBar ? 66 : 0)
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

#if os(tvOS)
extension View {
    /// Apple TV's tab bar sits at the top; nothing to clear.
    func clearsPhoneTabBar() -> some View { self }
}
#endif
