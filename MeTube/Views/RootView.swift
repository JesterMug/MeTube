import SwiftData
import SwiftUI

enum AppTab: Hashable {
    case feed, channels, history, search, settings, library, watchLater
    case channel(String)
    case playlist(String)
    case downloads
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
    case downloads

    /// A watch page (a video, or a playlist playing from the top).
    var isVideoPage: Bool {
        switch self {
        case .video, .playAll: true
        default: false
        }
    }
}

/// One adaptive TabView for every platform (HIG: "Consider adapting your tab bar into a sidebar"):
/// a Liquid Glass sidebar on macOS and iPad, a floating tab bar on iPhone, top tabs on Apple TV.
struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Environment(\.openURL) private var openURL
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]
    /// How far through each watched video you are, for progress bars everywhere. Kept in state and
    /// refreshed when the library saves, so switching tabs never re-reads the whole history.
    @State private var progressByVideo: [String: Double] = [:]
    @State private var progressRefresh: Task<Void, Never>?
    @State private var selection: AppTab = .feed
    @Namespace private var videoTransition
    @State private var newPlaylistName = ""
    @State private var feedPath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var channelsPath: [Route] = []
    @State private var searchPath: [Route] = []
    #if os(iOS)
    @State private var minimizeAction: MinimizeVideoAction?
    #endif

    var body: some View {
        @Bindable var appState = appState
        navigationRoot
        .firstLaunchWelcome()
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in scheduleProgressRefresh() }
        .onAppear {
            refreshProgress()
            NowPlaying.shared.context = context
            #if !os(tvOS)
            // Reattach to downloads still running, and tidy any watched while the app was closed.
            DownloadManager.shared.tidyWatched(progress: progressByVideo)
            #endif
            #if os(iOS)
            if minimizeAction == nil { minimizeAction = MinimizeVideoAction(run: minimizeVideo) }
            #endif
        }
        .environment(\.channelAvatars, avatarsByChannel)
        .environment(\.watchProgress, progressByVideo)
        #if os(iOS)
        .environment(\.minimizeVideo, minimizeAction)
        #endif
        .environment(\.videoTransition, videoTransition)
        #if os(tvOS)
        .tint(.white)  // Apple TV controls are white; focus does the highlighting
        #else
        .tint(.metubeRed)
        #endif
        .onChange(of: SharePlayModel.shared.openRequests) {
            // Someone in the SharePlay session picked a video: open it here too.
            guard let video = SharePlayModel.shared.sharedVideo else { return }
            if case .video(let current) = feedPath.last, current.id == video.id { return }
            // Already on screen (a video played in place keeps the page's old route): don't stack a copy.
            if NowPlaying.shared.visiblePages > 0, NowPlaying.shared.model?.summary.id == video.id { return }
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
        MacSplitView(selection: $selection, feedPath: $feedPath, onOpenNowPlaying: openNowPlaying)
        #else
        tabView
        #endif
    }

    #if !os(macOS)
    /// The search tab stands apart from the others, as in Apple Music: iOS 27 does that with `.prominent`.
    private static var searchRole: TabRole {
        #if os(iOS)
        .prominent
        #else
        .search
        #endif
    }

    private var tabView: some View {
        TabView(selection: Binding(get: { selection }, set: { new in
            // Picking Search, or tapping it again while on it, opens the field with the keyboard.
            if new == .search { appState.focusSearch() }
            NowPlaying.shared.tabBarCollapsed = false
            selection = new
        })) {
            Tab("Home", systemImage: "play.rectangle", value: AppTab.feed) {
                NavigationStack(path: $feedPath) { FeedView().withRoutes().modifier(TabBarCollapseTracker()) }.miniPlayerInset(open: openNowPlaying)
            }
            Tab("Library", systemImage: "books.vertical", value: AppTab.library) {
                NavigationStack(path: $libraryPath) { LibraryView().withRoutes().modifier(TabBarCollapseTracker()) }.miniPlayerInset(open: openNowPlaying)
            }
            Tab("Channels", systemImage: "person.2", value: AppTab.channels) {
                NavigationStack(path: $channelsPath) { ChannelListView().withRoutes().modifier(TabBarCollapseTracker()) }.miniPlayerInset(open: openNowPlaying)
            }
            #if os(tvOS)
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack { SettingsView() }
            }
            #endif
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: Self.searchRole) {
                NavigationStack(path: $searchPath) { SearchView(initialQuery: demoSearch).withRoutes().modifier(TabBarCollapseTracker()) }.miniPlayerInset(open: openNowPlaying)
            }
        }
        #if os(iOS)
        .modifier(AdaptiveTabStyle())
        // Picking Search (or tapping it again) opens the field with the keyboard.
        .tabViewSearchActivation(.searchTabSelection)
        // Tapping Search again while on it: the system doesn't say, so watch the bar. The detached
        // search button sits at the bar's right end.
        .background(TabBarTapWatcher { fraction in
            if selection == .search, fraction > 0.78 { appState.focusSearch() }
        })
        .overlay { MinimizeFlight() }
        .fullScreenCover(isPresented: Binding(get: { NowPlaying.shared.playerCoverOpen },
                                              set: { NowPlaying.shared.playerCoverOpen = $0 }),
                         onDismiss: { NowPlaying.shared.playerCoverShown = false }) {
            if let model = NowPlaying.shared.model {
                NavigationStack {
                    WatchView(summary: model.shareSummary)
                        .withRoutes()
                        .environment(\.videoTransition, nil)
                }
                // Apple's zoom: grows out of the mini player, and a drag down shrinks it back in.
                .navigationTransition(.zoom(sourceID: model.summary.id, in: videoTransition))
            }
        }
        // The mini player is drawn by each tab (see `miniPlayerInset`), not the system accessory slot,
        // which is fixed at about 47 pt and too small to show the video properly.
        // While a video minimises (or opens) the bar is held open: it comes back full size instead of
        // staying collapsed from the list's earlier scrolling. Scrolling collapses it again afterwards.
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: NowPlaying.shared.showsMiniPlayer && NowPlaying.shared.tabBarCollapsed) {
            MiniPlayerAccessory(onOpen: openNowPlaying)
        }
        #endif
    }
    #endif



    private func refreshProgress() {
        let records = (try? context.fetch(FetchDescriptor<WatchRecord>())) ?? []
        let progress = Dictionary(records.compactMap { record in record.progress.map { (record.videoId, $0) } }, uniquingKeysWith: max)
        if progress != progressByVideo { progressByVideo = progress }
    }

    /// Saves come in bursts (and every few seconds while playing): coalesce them.
    private func scheduleProgressRefresh() {
        progressRefresh?.cancel()
        progressRefresh = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            refreshProgress()
        }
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

    #if os(iOS)
    /// Pops the video pages off the end of the current tab's stack, leaving the video in the mini player.
    private func minimizeVideo() {
        // Prototype: closing the zoomed page zooms it back into the mini player.
        if NowPlaying.shared.playerCoverOpen { NowPlaying.shared.playerCoverOpen = false; return }
        func trimmed(_ path: [Route]) -> [Route] {
            var path = path
            while let last = path.last, last.isVideoPage { path.removeLast() }
            return path
        }
        // The page is removed at once (no fade to black: the screen underneath is just there), and its
        // video shrinks into the mini player, which fades in where it settles.
        NowPlaying.shared.minimizing = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            var instant = Transaction(animation: nil)
            instant.disablesAnimations = true
            withTransaction(instant) {
                switch selection {
                case .library: libraryPath = trimmed(libraryPath)
                case .channels: channelsPath = trimmed(channelsPath)
                case .search: searchPath = trimmed(searchPath)
                default: feedPath = trimmed(feedPath)
                }
            }
            // Let the screen underneath settle (the tab bar comes back), so the mini player's place is final.
            try? await Task.sleep(for: .milliseconds(80))
            withAnimation(.smooth(duration: 0.45)) { NowPlaying.shared.collapsed = true }
            try? await Task.sleep(for: .milliseconds(470))
            // The real mini player takes over exactly where the flight ended.
            withTransaction(instant) {
                NowPlaying.shared.minimizing = false
                NowPlaying.shared.collapsed = false
            }
        }
    }
    #endif

    /// The mini player's Open: the playing video's page, pushed where you are.
    private func openNowPlaying() {
        guard let model = NowPlaying.shared.model else { return }
        let route = Route.video(model.shareSummary)
        #if os(macOS)
        feedPath.append(route)
        #else
        if NowPlaying.zoomPrototype {
            NowPlaying.shared.playerCoverShown = true
            NowPlaying.shared.playerCoverOpen = true
            return
        }
        // From the full-size mini player, the video grows into the page as it opens.
        if NowPlaying.shared.showsMiniPlayer, !NowPlaying.shared.tabBarCollapsed, NowPlaying.shared.miniVideoFrame != .zero {
            NowPlaying.shared.expanding = true
            Task { @MainActor in
                var instant = Transaction(animation: nil)
                instant.disablesAnimations = true
                withTransaction(instant) { push(route) }
                try? await Task.sleep(for: .milliseconds(40))  // its player's place is known from the last page
                withAnimation(.smooth(duration: 0.45)) { NowPlaying.shared.collapsed = true }
                try? await Task.sleep(for: .milliseconds(470))
                withTransaction(instant) {
                    NowPlaying.shared.expanding = false
                    NowPlaying.shared.collapsed = false
                }
            }
            return
        }
        push(route)
        #endif
    }

    #if !os(macOS)
    private func push(_ route: Route) {
        switch selection {
        case .library: libraryPath.append(route)
        case .channels: channelsPath.append(route)
        case .search: searchPath.append(route)
        default:
            selection = .feed
            feedPath.append(route)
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
    #if os(tvOS)
    static let avatarSize: CGFloat = 60
    #else
    static let avatarSize: CGFloat = 32
    #endif

    var body: some View {
        Group {
            if subscriptions.isEmpty {
                ContentUnavailableView("No Channels Yet", systemImage: "person.2",
                                       description: Text("Subscribe from any channel page."))
            } else {
                List(subscriptions) { sub in
                    NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
                        HStack(spacing: Self.avatarSize * 0.4) {
                            AvatarView(url: sub.avatarURL, name: sub.name, size: Self.avatarSize)
                            Text(sub.name)
                        }
                    }
                }
            }
        }
        .navigationTitle("Channels")
    }
}
#endif

#if os(iOS)
/// iPad gets a sidebar; iPhone gets the system Liquid Glass tab bar, with Search in its own circle
/// at the trailing edge (the `.search` role). Apple TV keeps its default top tab bar.
private struct AdaptiveTabStyle: ViewModifier {
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content.tabViewStyle(.sidebarAdaptable)
        } else {
            content.tabViewStyle(.tabBarOnly)
        }
    }
}
#endif

#if os(iOS)
import UIKit

/// SwiftUI's tab view says nothing when the tab that's already selected is tapped again. This listens
/// to taps on the system tab bar (without getting in their way), and reports where across it, 0...1.
private struct TabBarTapWatcher: UIViewRepresentable {
    let onTap: (_ fraction: CGFloat) -> Void

    func makeUIView(context: Context) -> Probe { Probe(onTap: onTap) }
    func updateUIView(_ view: Probe, context: Context) { view.onTap = onTap }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var onTap: (CGFloat) -> Void
        private weak var installedOn: UITabBar?

        init(onTap: @escaping (CGFloat) -> Void) {
            self.onTap = onTap
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            // The tab controller is built a moment after this view is in the window.
            for delay in [0.0, 0.3, 1.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.install() }
            }
        }

        private func install() {
            guard installedOn == nil, let root = window?.rootViewController, let bar = Self.tabBarController(in: root)?.tabBar else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            bar.addGestureRecognizer(tap)
            installedOn = bar
        }

        private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
            if let tab = controller as? UITabBarController { return tab }
            for child in controller.children { if let found = tabBarController(in: child) { return found } }
            if let presented = controller.presentedViewController { return tabBarController(in: presented) }
            return nil
        }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            guard let bar = tap.view, bar.bounds.width > 0 else { return }
            onTap(tap.location(in: bar).x / bar.bounds.width)
        }

        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }
    }
}
#endif
