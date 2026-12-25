import SwiftData
import SwiftUI

/// Subscriptions: new uploads from every followed channel, grouped Today / Yesterday / This Week / Earlier,
/// with group chips, Continue Watching, and (iPhone) a strip of channel avatars on top.
struct FeedView: View {
    @Environment(FeedModel.self) private var feed
    @Environment(AppState.self) private var appState
    #if os(macOS)
    @Environment(FloatingSidebar.self) private var panel: FloatingSidebar?
    #endif
    @Environment(\.modelContext) private var context
    @Environment(\.channelAvatars) private var channelAvatars
    @State private var lamp = HomeLamp()
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query(filter: ChannelGroup.inProfile) private var groupList: [ChannelGroup]
    /// Only the most recent history (for Continue Watching); progress for everything else comes from
    /// the shared `watchProgress`, so the home page never loads the whole history.
    @Query(Self.recentHistory) private var records: [WatchRecord]
    @Environment(\.watchProgress) private var progress
    @Environment(\.scenePhase) private var scenePhase

    private static var recentHistory: FetchDescriptor<WatchRecord> {
        var descriptor = FetchDescriptor<WatchRecord>(predicate: WatchRecord.inProfile,
                                                      sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        descriptor.fetchLimit = Watched.recentForContinuing
        return descriptor
    }
    /// The group and Unwatched filters. Not `@AppStorage`: that redraws the whole page whenever any
    /// setting is saved (the Spotlight index, Siri, the window's own frame…), and on the Mac a redraw
    /// mid-scroll snapped the page back up.
    @State private var filters = FeedFilters.shared
    private var groupId: String { filters.groupId }
    private var hideWatched: Bool { filters.hideWatched }
    @State private var editingGroups = false

    private var channels: [(id: String, name: String)] { subscriptions.map { ($0.channelId, $0.name) } }
    private var activeGroup: ChannelGroup? { groupList.first { $0.groupId == groupId } }
    private var watchedIds: Set<String> {
        if memo.progress == progress { return memo.watched }
        memo.progress = progress
        memo.watched = Set(progress.filter { Watched.isFinished(progress: $0.value, length: nil) }.keys)
        memo.visibleStamp = ""
        return memo.watched
    }

    /// What's worked out from the feed and from what's been watched, kept between passes: asked for
    /// several times in each, and each pass follows any change at all to the page.
    private final class Memo {
        var progress: [String: Double] = [:]
        var watched: Set<String> = []
        var visibleStamp = ""
        var visible: [VideoSummary] = []
    }
    @State private var memo = Memo()

    /// Which of the recent history is music (see `musicVideos`), for Continue Listening. Kept
    /// between visits and launches of the page (`FeedView.knownMusic`), so the rows are right on the
    /// first frame instead of songs showing under Continue Watching and then moving.
    @State private var musicIds: Set<String> = FeedView.knownMusic ?? []
    /// Nil until known: kept on the device between launches (a few dozen IDs), so Continue Watching
    /// and Continue Listening are there in the first frame instead of arriving a moment later and
    /// pushing the page down under you.
    @MainActor private static var knownMusic: Set<String>? = savedMusic()
    /// The first answer has arrived (this launch or the last): until then neither row is shown,
    /// rather than shown wrongly and then rearranged.
    @State private var musicKnown = FeedView.knownMusic != nil
    /// Bumped when the watch page learns what a video is: a song just played moves to Continue
    /// Listening then, not at the next launch.
    @State private var kindsLearned = 0

    private static let musicKey = "home.music"

    @MainActor private static func savedMusic() -> Set<String>? {
        guard let saved = UserDefaults.standard.dictionary(forKey: musicKey), saved["profile"] as? String == Profiles.currentId,
              let ids = saved["ids"] as? [String] else { return nil }
        return Set(ids)
    }

    @MainActor private static func remember(music: Set<String>) {
        guard music != knownMusic else { return }
        knownMusic = music
        UserDefaults.standard.set(["profile": Profiles.currentId, "ids": Array(music)] as [String: Any], forKey: musicKey)
    }

    /// Started but not finished, most recent first. Songs have their own row, and Shorts none.
    private var inProgress: [WatchRecord] {
        guard musicKnown, HomeRows.shared.continueWatching else { return [] }
        _ = ShortVideos.Changes.shared.serial
        #if os(tvOS)
        return Array(records.lazy.filter { $0.isResumable && !musicIds.contains($0.videoId) }.prefix(8))
        #else
        // Not the one playing now, which the mini player has. With no connection, only what can play.
        let playing = NowPlaying.shared.model?.summary.id
        let offline = !Connection.shared.isConnected
        return Array(records.lazy.filter {
            $0.isResumable && !musicIds.contains($0.videoId) && $0.videoId != playing
                && (!offline || DownloadManager.shared.isDownloaded($0.videoId))
        }.prefix(8))
        #endif
    }

    /// The music played most recently, finished or not: a song is picked up again more often than
    /// it's resumed.
    private var listening: [WatchRecord] {
        _ = ShortVideos.Changes.shared.serial
        #if os(tvOS)
        return Array(records.lazy.filter { musicIds.contains($0.videoId) && !$0.isShort }.prefix(12))
        #else
        let offline = !Connection.shared.isConnected
        return Array(records.lazy.filter {
            musicIds.contains($0.videoId) && !$0.isShort && (!offline || DownloadManager.shared.isDownloaded($0.videoId))
        }.prefix(12))
        #endif
    }

    #if !os(tvOS)
    /// Whether the timeline's start has been scrolled past (read by the feed's updates, not by the page
    /// itself, so scrolling never redraws it).
    @State private var scrollPlace = HomeScrollPlace()
    /// The timeline as it was when new videos arrived while you were further down it: kept, rather than
    /// the page moving under you, until you're back at its start (they come in by themselves).
    @State private var heldVideos: [VideoSummary]?
    private static let timelineID = "home.timeline"
    #endif

    /// The feed after the group and Hide Watched filters.
    private var visibleVideos: [VideoSummary] {
        #if os(tvOS)
        let all = feed.videos
        #else
        let all = heldVideos ?? feed.videos
        #endif
        let watched = hideWatched ? watchedIds : []
        #if os(tvOS)
        let version = "\(feed.revision)"
        #else
        let version = heldVideos == nil ? "\(feed.revision)" : "held \(all.count) \(all.first?.id ?? "")"
        #endif
        let stamp = "\(version)|\(activeGroup?.groupId ?? "")|\(activeGroup?.channelIds.hashValue ?? 0)|\(hideWatched)|\(watched.hashValue)"
        if memo.visibleStamp == stamp { return memo.visible }
        let videos = filtered(all, watched: watched)
        memo.visibleStamp = stamp
        memo.visible = videos
        return videos
    }

    /// Of the group chosen, without what's been watched if that's hidden.
    private func filtered(_ all: [VideoSummary], watched: Set<String>) -> [VideoSummary] {
        var videos = all
        if let group = activeGroup {
            let ids = Set(group.channelIds)
            videos = videos.filter { $0.channelId.map(ids.contains) ?? false }
        }
        if hideWatched { videos = videos.filter { !watched.contains($0.id) } }
        return videos
    }

    var body: some View {
        #if DEBUG
        let _ = DemoLaunch.debugRedraws ? Self._printChanges() : ()
        #endif
        Group {
            if offlineWithDownloads {
                // No connection: what's downloaded, whether or not there are channels.
                content
            } else if subscriptions.isEmpty {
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
        .houseLights(.video(lamp.videoId ?? feed.videos.first?.id))
        #if os(iOS)
        // The title alone, large, beside the profile picture. When the feed was last brought up to
        // date is said at the head of the feed itself, where it's about something.
        .tabPageTitle()
        #endif
        #endif
        #if os(tvOS)
        .fullScreenCover(isPresented: $editingGroups) { GroupsEditor(startsNewGroup: groupList.isEmpty) }
        #else
        .sheet(isPresented: $editingGroups) { GroupsEditor(startsNewGroup: groupList.isEmpty) }
        #endif
        #if os(macOS)
        // The window's own title and subtitle, and the page's controls in its toolbar.
        .navigationSubtitle(macSubtitle)
        .toolbar { macToolbar }
        #endif
        // iPhone and iPad: the filter menu and the profile switcher.
        #if os(iOS)
        .toolbar {
            // Nothing to filter until there are channels.
            if !subscriptions.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { filterMenu }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            // The avatar filling a round glass button of its own (the bar's shared glass would draw a
            // capsule around it, a little wider than tall).
            ToolbarItem(placement: .topBarTrailing) {
                ProfileMenu(size: 36)
                    .frame(width: 44, height: 44)
                    // Behind the menu, not part of it: the menu closing would stretch it on the way back.
                    .background { Color.clear.glassEffect(.regular, in: .circle) }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        #endif
        #if os(iOS)
        // A group or Unwatched picked: a tick, as the timeline changes under it.
        .feels(.tick, trigger: groupId)
        .feels(.tick, trigger: hideWatched)
        #endif
        // As channels are followed or left, and on coming back to the app after a while.
        .task(id: [Set(subscriptions.map(\.channelId)).hashValue, scenePhase == .background ? 0 : 1]) {
            guard scenePhase != .background else { return }
            await feed.refreshIfStale(channels: channels)
        }
        .onChange(of: Connection.shared.isConnected) { _, isBack in
            if isBack { Task { await feed.connectionReturned(channels: channels) } }
        }
        .onReceive(NotificationCenter.default.publisher(for: VideoKinds.learnedKind)) { _ in kindsLearned += 1 }
        // Another device's log has arrived: it may say what a video already listed here is.
        .onReceive(NotificationCenter.default.publisher(for: CloudSync.didSettle)) { _ in kindsLearned += 1 }
        .task(id: records.map(\.videoId) + ["\(kindsLearned)"]) {
            let ids = records.map(\.videoId)
            // (What the watch page has just learned goes through the same rules: a cover YouTube files under
            // Entertainment is still a song.)
            let learned = Dictionary(ids.compactMap { id in VideoKinds.tag(for: id).map { (id, $0) } }, uniquingKeysWith: { first, _ in first })
            let found = await LibraryMaintenance.home().musicVideos(among: ids, learned: learned, profile: Profiles.currentId)
            guard !Task.isCancelled else { return }
            FeedView.remember(music: found)
            if !musicKnown {
                // The first answer: the rows simply appear, as they are.
                musicIds = found
                musicKnown = true
                SpeedLog.note("Home: songs told apart")
            } else if found != musicIds {
                withAnimation(.soft) { musicIds = found }
            }
        }
        .task(id: feed.contents) {
            #if !os(tvOS)
            WidgetShelfWriter.setLatest(feed.videos, progress: progress)
            #endif
            await TopPicksModel.shared.refresh(feed: feed.videos, subscribed: Set(subscriptions.map(\.channelId)))
        }
        // A pick was started: others are chosen in its place, with that watching taken into account.
        .task(id: startedPicks) {
            guard startedPicks > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await TopPicksModel.shared.refresh(feed: feed.videos, subscribed: Set(subscriptions.map(\.channelId)), anew: true)
        }
        // Once the launch has settled, and as the time of day changes. Only while the app is in
        // front: nothing wakes every ten minutes in the background.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                await MusicMixModel.shared.refresh()
                try? await Task.sleep(for: .seconds(600))
            }
        }
        .reloadsOnRequest { await feed.refresh(channels: channels) }
    }

    private var content: some View {
        #if os(tvOS)
        page
        #else
        ScrollViewReader { proxy in
            page
                // New videos waiting while you're down the timeline: a short way up to them.
                .overlay(alignment: .top) {
                    if let held = heldVideos {
                        // (Those that will be shown: not another group's, nor watched ones that are hidden.)
                        let count = Set(filtered(feed.videos, watched: hideWatched ? watchedIds : []).map(\.id)).subtracting(held.map(\.id)).count
                        if count > 0 {
                            Button {
                                withAnimation(.soft) { heldVideos = nil }
                                withAnimation(.soft) { proxy.scrollTo(Self.timelineID, anchor: .top) }
                            } label: {
                                Label(count == 1 ? "1 New Video" : "\(count) New Videos", systemImage: "arrow.up")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.glassProminent)
                            .tint(.accentFill)
                            .padding(.top, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                }
                .animation(.soft, value: heldVideos == nil)
        }
        // Past the timeline's start, what arrives waits (see `heldVideos`); anywhere above, it's shown at once.
        .onChange(of: feed.videos) { old, new in
            guard scrollPlace.isDown, !old.isEmpty else { heldVideos = nil; return }
            let known = Set((heldVideos ?? old).map(\.id))
            if heldVideos == nil, new.contains(where: { !known.contains($0.id) }) { heldVideos = old }
            #if DEBUG
            if DemoLaunch.debugRedraws { print("home: feed changed while down; holding \(heldVideos != nil), new \(new.filter { !known.contains($0.id) }.count)") }
            #endif
        }
        #endif
    }

    private var page: some View {
        pageContent
            // Whose each started video is, where that's missing.
            .task(id: inProgress.map(\.videoId)) { await ChannelAvatars.shared.fill(inProgress, followed: channelAvatars, in: context) }
    }

    private var pageContent: some View {
        ScrollView {
            #if os(tvOS)
            // Full-bleed artwork under the sidebar's pill.
            if !inProgress.isEmpty { TVHomeHero(records: inProgress) }
            #elseif os(iOS)
            // What you were watching, full width, its picture running up under the title and the
            // status bar.
            if showsHero { ContinueWatchingHero(records: inProgress, lamp: lamp) }
            #endif
            // Not a lazy stack: the rows above are few, and the videos are one grid (see `VideoSections`).
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                #if !os(tvOS)
                if showsDownloadsOnly { offlineSections } else { feedSections }
                #else
                feedSections
                #endif
            }
            .padding(.horizontal, Layout.pagePadding)
            .padding(.vertical, Layout.pagePadding / 2)
        }
        .scrollClipDisabled()
        #if os(tvOS)
        .ignoresSafeArea(edges: [.top, .horizontal])
        // Black, so the hero's artwork fades straight into the page with no edge where it ends.
        .background(Color.black.ignoresSafeArea())
        #elseif os(iOS)
        // The hero's picture runs up under the title and the status bar, clear of the bar's blur and
        // with a white title over it, until the page scrolls.
        .ignoresSafeArea(edges: showsHero ? .top : [])
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < 12 } action: { _, atTop in
            heroInView = atTop
        }
        .scrollEdgeEffectHidden(showsHero && heroInView, for: .top)
        .toolbarColorScheme(showsHero && heroInView ? .dark : nil, for: .navigationBar)
        #endif
        #if os(iOS)
        // Over the hero the system's spinner is hidden behind the picture: this one shows instead.
        .onScrollGeometryChange(for: CGFloat.self) { max(0, -($0.contentOffset.y + $0.contentInsets.top)) } action: { _, pulled in
            pull.amount = pulled
        }
        .overlay(alignment: .top) {
            if showsHero { HomeRefreshIndicator(pull: pull).padding(.top, 4) }
        }
        // Over the hero, a pull past the mark refreshes when it's let go, with its own spinner: the
        // system's pull to refresh holds the page down while it works, and letting go of that threw
        // the page (whose picture runs up under the status bar) up past the top for a moment.
        .onScrollPhaseChange { old, new in
            guard showsHero, old == .interacting, new != .interacting, pull.amount >= HomePull.trigger, !pull.refreshing else { return }
            pull.refreshing = true
            pull.triggers += 1
            Task {
                await feed.refresh(channels: channels)
                pull.refreshing = false
            }
        }
        .feels(.tap, trigger: pull.triggers)
        .modifier(SystemRefresh(enabled: !showsHero) { await feed.refresh(channels: channels) })
        #else
        .refreshable {
            // Where you were on your other devices too, at once rather than on iCloud's schedule.
            async let places: Bool = NowWatching.shared.refresh()
            await feed.refresh(channels: channels)
            _ = await places
        }
        #endif
    }

    /// Home's own rows: what you started, your channels, picks and the feed.
    @ViewBuilder private var feedSections: some View {
        #if os(macOS)
        // What you started, then what's picked for you, then your channels; the group chips
        // sit over the timeline, and Unwatched and the groups' editor are in the toolbar.
        if !inProgress.isEmpty && activeGroup == nil { MacContinueHero(records: inProgress, lamp: lamp) }
        if showsTopPicks { TopPicksRow(picks: topPicks) }
        if activeGroup == nil {
            VStack(alignment: .leading, spacing: 14) {
                Text("New from Your Channels").sectionTitle()
                ChannelStrip(subscriptions: subscriptions, videos: feed.videos, watched: watchedIds)
            }
        }
        FeedFilterBar(groupId: $filters.groupId, hideWatched: $filters.hideWatched, compact: true) { editingGroups = true }
        #elseif os(tvOS)
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Text("New from Your Channels").subsectionTitle()
                if feed.isLoading { ProgressView() }
            }
            ChannelStrip(subscriptions: subscriptions, videos: feed.videos, watched: watchedIds)
        }
        // With no hero artwork above, start below the tab bar instead of under it.
        .padding(.top, inProgress.isEmpty ? 150 : 0)
        if showsTopPicks { TopPicksRow(picks: topPicks).focusSection() }
        FeedFilterBar(groupId: $filters.groupId, hideWatched: $filters.hideWatched) { editingGroups = true }
        #else
        // Your channels first, then what's picked for you. Unwatched and the groups' editor are in
        // the toolbar's filter menu; the group chips stay here, one tap from the timeline.
        VStack(alignment: .leading, spacing: 14) {
            Text("New from Your Channels").sectionTitle()
            ChannelStrip(subscriptions: subscriptions, videos: feed.videos, watched: watchedIds)
        }
        if showsTopPicks { TopPicksRow(picks: topPicks) }
        FeedFilterBar(groupId: $filters.groupId, hideWatched: $filters.hideWatched, compact: true) { editingGroups = true }
        #endif
        // A new device: the rest of the library still on its way from iCloud.
        CloudFillingLine()
        #if !os(tvOS)
        if showsListening && activeGroup == nil {
            ContinueListeningRow(records: listening, mixes: [MusicMixModel.shared.mix, MusicMixModel.shared.other].compactMap(\.self))
        }
        #endif
        if visibleVideos.isEmpty, !hideWatched, activeGroup == nil, !Connection.shared.isConnected {
            ContentUnavailableView("No Connection", systemImage: "wifi.slash", description: Text("New videos show up here when you're back online."))
        } else if feed.videos.isEmpty, !feed.failedChannels.isEmpty {
            // Not one channel answered: said, with a way on, rather than an empty page.
            ContentUnavailableView {
                Label("Couldn't Load New Videos", systemImage: "exclamationmark.triangle")
            } description: {
                Text("None of your channels answered. Try again in a moment.")
            } actions: {
                Button("Try Again") { Task { await feed.refresh(channels: channels) } }
                    .actionButtonStyle()
                    .disabled(feed.isLoading)
            }
        } else if visibleVideos.isEmpty {
            ContentUnavailableView(hideWatched ? "All Caught Up" : "No Videos",
                                   systemImage: hideWatched ? "checkmark.circle" : "folder",
                                   description: Text(activeGroup.map { "Nothing new from \($0.name)." } ?? "Nothing to show with these filters."))
        }
        if !visibleVideos.isEmpty {
            VideoSections(sections: sections.map { ($0.title, $0.videos) }, note: feedNote) { video in
                VideoCard(video: video, progress: progress[video.id])
            }
            #if !os(tvOS)
            .id(Self.timelineID)
            // Its first title scrolled away: from there on, videos added above would move the page.
            .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView(axis: .vertical)).minY < -40 } action: { past in
                #if DEBUG
                if DemoLaunch.debugRedraws { print("home: past the timeline's start \(past)") }
                #endif
                scrollPlace.isDown = past
                if !past, heldVideos != nil { withAnimation(.soft) { heldVideos = nil } }
            }
            .onDisappear { scrollPlace.isDown = false }
            #endif
        }
        if !feed.failedChannels.isEmpty, !feed.videos.isEmpty {
            failedChannelsNote
        }
    }

    /// The channels that couldn't be reached, at the foot of the feed, with a way to ask them again.
    private var failedChannelsNote: some View {
        let names = feed.failedChannels
        let shown = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
        return HStack(spacing: 12) {
            Label("Couldn't load new videos from \(shown).", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.muted)
            Button("Try Again") { Task { await feed.retryFailed() } }
                .disabled(feed.isLoading)
                .actionButtonStyle()
        }
    }

    #if !os(tvOS)
    /// No connection: what's downloaded, which can play now, in place of the feed.
    @ViewBuilder private var offlineSections: some View {
        #if os(macOS)
        if !inProgress.isEmpty { MacContinueHero(records: inProgress, lamp: lamp) }
        #endif
        // (A mix is made of songs to stream.)
        if HomeRows.shared.continueListening && !listening.isEmpty {
            ContinueListeningRow(records: listening)
        }
        DownloadedShelf(music: false)
        DownloadedShelf(music: true)
    }
    #endif

    /// No connection, with downloads (never on Apple TV, which has none).
    private var offlineWithDownloads: Bool {
        #if os(tvOS)
        false
        #else
        showsDownloadsOnly
        #endif
    }

    #if !os(tvOS)
    /// No connection, with something downloaded: Home shows that instead of the feed.
    private var showsDownloadsOnly: Bool {
        !Connection.shared.isConnected && DownloadManager.shared.finishedCount > 0
    }
    #endif

    #if os(iOS)
    /// The page is at its top, the hero right under the bar.
    @State private var heroInView = true
    /// How far the page is pulled down, and whether it's refreshing (read only by the indicator, so
    /// the page itself doesn't redraw as it's pulled).
    @State private var pull = HomePull()

    /// The Continue Watching hero heads Home when something's started (not while a group is picked).
    private var showsHero: Bool { !inProgress.isEmpty && activeGroup == nil }
    #endif

    #if !os(tvOS)
    /// Unwatched, the group, and the groups' editor, in one menu; filled while a filter is on.
    private var filterMenu: some View {
        Menu {
            Toggle("Unwatched Only", systemImage: "eye.slash", isOn: $filters.hideWatched.animation(.soft))
                .toggleStyle(.automatic)  // a menu's checkmark, not the app's red switch
            if !groupList.isEmpty {
                #if os(macOS)
                Divider()
                groupChoices
                #else
                Picker("Group", selection: $filters.groupId.animation(.soft)) {
                    Text("All Channels").tag("")
                    ForEach(groupList.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { group in
                        Text(group.name).tag(group.groupId)
                    }
                }
                #endif
            }
            Divider()
            Button(groupList.isEmpty ? "New Group…" : "Edit Groups…", systemImage: "folder.badge.plus") { editingGroups = true }
        } label: {
            Label("Filter", systemImage: hideWatched || activeGroup != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .accessibilityValue([hideWatched ? "Unwatched only" : nil, activeGroup?.name].compactMap { $0 }.joined(separator: ", "))
    }
    #endif

    /// Top Picks belong to the whole feed, not to one group of channels.
    /// Only with some history to pick from, and while it's switched on in Settings.
    private var showsTopPicks: Bool { HomeRows.shared.topPicks && !records.isEmpty && activeGroup == nil && topPicks.count >= 3 }

    #if !os(tvOS)
    /// Songs played, or a mix made from them: none with no history, or when it's switched off.
    private var showsListening: Bool {
        HomeRows.shared.continueListening && !records.isEmpty && (!listening.isEmpty || MusicMixModel.shared.mix != nil)
    }
    #endif

    /// Without any that's been started since it was picked: that one's in Continue Watching now.
    private var topPicks: [TopPick] {
        let all = TopPicksModel.shared.picks
        return startedPicks == 0 ? all : all.filter { (progress[$0.id] ?? 0) <= Self.started }
    }
    private var startedPicks: Int { TopPicksModel.shared.picks.count { (progress[$0.id] ?? 0) > Self.started } }
    private static let started = 0.03

    /// "Updated 3 min ago", at the head of the feed (the Mac says it under the window's title).
    private var feedNote: String? {
        #if os(iOS)
        feed.statusText
        #else
        nil
        #endif
    }

    #if os(macOS)
    /// "62 channels · updated 3 min ago" under the window title.
    private var macSubtitle: String {
        subscriptions.isEmpty ? "" : [videoChannels, feed.statusText?.lowercased()].compactMap { $0 }.joined(separator: " · ")
    }

    /// The channels the page is showing: the picked group's (those still subscribed to), or all of them.
    private var videoChannels: String {
        let subscribed = Set(subscriptions.map(\.channelId))
        let count = activeGroup.map { $0.channelIds.count(where: subscribed.contains) } ?? subscriptions.count
        return count == 1 ? "1 channel" : "\(count) channels"
    }

    private var groupChoices: some View {
        MenuChoices("Group", [""] + groupList.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map(\.groupId),
                    selection: $filters.groupId.animation(.soft)) { id in
            Text(id.isEmpty ? "All Channels" : groupList.first { $0.groupId == id }?.name ?? "")
        }
    }

    @ToolbarContentBuilder private var macToolbar: some ToolbarContent {
        // A small window: one button for both, so they and the search all fit.
        let isNarrow = panel?.isNarrow == true
        if !isNarrow {
            ToolbarItem(placement: .primaryAction) {
                Picker("Show", selection: $filters.hideWatched.animation(.soft)) {
                    Text("All").tag(false)
                    Text("Unwatched").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Show every video, or only the ones you haven't watched")
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if isNarrow {
                filterMenu
                    .menuIndicator(.hidden)
                    .help("Show only unwatched videos, or one group of channels")
            } else {
                Menu {
                    groupChoices
                    Divider()
                    Button(groupList.isEmpty ? "New Group…" : "Edit Groups…", systemImage: "folder.badge.plus") { editingGroups = true }
                } label: {
                    Label(activeGroup?.name ?? "Groups", systemImage: activeGroup == nil ? "folder" : "folder.fill")
                        .labelStyle(.titleAndIcon)
                }
                .help("Show one group of channels, or edit the groups")
            }
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await feed.refresh(channels: channels) } }
                .symbolEffect(.rotate, isActive: feed.isLoading)
                .disabled(feed.isLoading)
                .help("Refresh")
        }
    }
    #endif

    @ViewBuilder private var emptyState: some View {
        LibraryEmptyState { noSubscriptions }
    }

    @ViewBuilder private var noSubscriptions: some View {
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
                .tint(.accentFill)
            #else
            // A way to the first channel: Search, with the field ready.
            Button("Find Channels", systemImage: "magnifyingglass") { DeepLinkRouter.shared.open(.search("")) }
                .actionButtonStyle(prominent: .metubeRed)
            #endif
        }
    }

    /// Today / Yesterday / This Week / Earlier, so the feed reads like a timeline.
    private var sections: [(title: String, videos: [VideoSummary])] {
        // Day boundaries worked out once, then plain date comparisons: this runs on every redraw (and
        // redraws follow each save while a video plays), over hundreds of videos.
        let calendar = Calendar.current
        let now = Date.now
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        func bucket(_ date: Date?) -> Int {
            guard let date else { return 3 }
            if date >= today { return 0 }
            if date >= yesterday { return 1 }
            return date > weekAgo ? 2 : 3
        }
        let titles = ["Today", "Yesterday", "This Week", "Earlier"]
        let grouped = Dictionary(grouping: visibleVideos) { bucket($0.publishedDate) }
        return (0..<4).compactMap { i in grouped[i].map { (titles[i], $0) } }
    }
}

// MARK: - Continue Watching

/// What can be done with a video that's been started, from where it's shown as one: finished with by
/// hand, or put back to its start.
struct ContinueMenuItems: View {
    let record: WatchRecord
    /// After either, for the row or pager it was in.
    var after: () -> Void = {}
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState

    var body: some View {
        // To its end: in History as watched, counted in what you watch and what you like.
        Button("Mark as Watched", systemImage: "checkmark.circle") {
            // (Gone since the menu opened, folded into another device's copy say: nothing to change.)
            guard isLive else { after(); return }
            let profile = record.profileId
            withAnimation(.soft) {
                WatchLog.markWatched(record, in: context)
                after()
            }
            appState.announce("Marked as Watched")
            if TasteProfile.isEnabled { Task { await GetToKnow.shared.rebuild(profile) } }
        }
        // Back to the start: it stays in History, and no longer counts as started.
        Button("Remove from Continue Watching", systemImage: "minus.circle") {
            guard isLive else { after(); return }
            withAnimation(.soft) {
                WatchLog.leave([record.videoId])
                record.position = 0
                context.saveOrLog()
                after()
            }
            appState.announce("Removed from Continue Watching")
        }
    }

    private var isLive: Bool { !record.isDeleted && record.modelContext != nil }
}

#if !os(tvOS)
/// The music played lately, as small square covers in a row (the way a music app shows albums):
/// tap one to play it again or pick it up where it stopped.
struct ContinueListeningRow: View {
    let records: [WatchRecord]
    /// Made for now: first, before what was played.
    var mixes: [MusicMix] = []

    #if os(macOS)
    private static let side: CGFloat = 132
    #else
    private static let side: CGFloat = 124
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Continue Listening").sectionTitle()
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(mixes, id: \.playlistId) { mix in MixTile(mix: mix, side: Self.side) }
                    ForEach(records) { record in
                        NavigationLink(value: Route.video(record.summary)) { cover(record) }
                            .buttonStyle(.plain)
                            .videoMenu(record.summary) {
                                ContinueMenuItems(record: record)
                                Divider()
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .shelfScrolling()
        }
    }

    private func cover(_ record: WatchRecord) -> some View {
        let artist = WatchKind.artistName(fromChannel: record.author ?? "")
        return VStack(alignment: .leading, spacing: 6) {
            // The middle square of the video's picture: where a song's artwork sits.
            // 720 on the long side leaves a middle square of about 400 px: sharp at three pixels a point.
            RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(record.videoId)/hq720.jpg"), maxPixels: 720,
                        fallback: URL(string: thumbnailURL(for: record.videoId))) {
                Rectangle().fill(.quaternary)
            }
            .frame(width: Self.side, height: Self.side)
            .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
            .overlay(alignment: .bottom) {
                if record.isInProgress, let progress = record.progress {
                    ProgressView(value: progress).tint(Color.metubeRed).padding(6)
                }
            }
            Text(WatchKind.songTitle(record.title, artist: artist)).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(artist.isEmpty ? (record.author ?? "") : artist).font(.footnote).foregroundStyle(.muted).lineLimit(1)
        }
        .frame(width: Self.side, alignment: .leading)
        .contentShape(.rect)
        .hoverLift()
        .accessibilityElement(children: .combine)
    }
}

#endif

// MARK: - Continue Watching hero (iPhone and iPad)

#if os(iOS)
/// The top of Home: the videos you started, one at a time across the full width, paged sideways, with
/// the picture running up under the title. Resume, and a button to keep it in Watch Later.
struct ContinueWatchingHero: View {
    let records: [WatchRecord]
    let lamp: HomeLamp
    @State private var shown: String?
    /// What the system keeps at the sides (iPhone Duo's controls, an iPad's sidebar).
    @State private var sides = EdgeInsets()
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var height: CGFloat { sizeClass == .regular ? 520 : 480 }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(records) { record in
                    HeroPage(record: record, sides: sides)
                        .containerRelativeFrame(.horizontal)
                        .id(record.videoId)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $shown)
        // A video just watched comes first, and is the one shown (rather than the page staying on
        // the video that was first before).
        .onChange(of: records.first?.videoId) { _, first in
            guard shown != first else { return }
            withAnimation(.soft) { shown = first }
        }
        .onChange(of: shown ?? records.first?.videoId, initial: true) { _, id in lamp.videoId = id }
        .scrollIndicators(.hidden)
        // The picture stretches up past the hero's top when Home is pulled down.
        .shelfScrolling()
        // Each picture runs the whole width, behind whatever is at the sides, or the next one showed there.
        .ignoresSafeArea(.container, edges: .horizontal)
        .frame(height: height)
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { sides = $0 }
        .overlay(alignment: .bottom) {
            if records.count > 1 { dots.padding(.bottom, 14) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Continue Watching")
    }

    /// Which page is showing, and how many there are.
    private var dots: some View {
        let current = records.firstIndex { $0.videoId == shown } ?? 0
        return HStack(spacing: 7) {
            ForEach(records.indices, id: \.self) { index in
                Circle()
                    .fill(.white.opacity(index == current ? 1 : 0.35))
                    .frame(width: 6, height: 6)
            }
        }
        .animation(.press, value: current)
        .accessibilityHidden(true)
    }
}

/// One video of the hero: its picture under the title and the words over a darkened foot.
private struct HeroPage: View {
    let record: WatchRecord
    let sides: EdgeInsets
    @Environment(\.channelAvatars) private var avatars
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // The page's own size decides; the picture fills it, cropped (filling must not widen the page).
        Color.clear
            .overlay {
                // Between the title at the top and the words at the foot.
                HeroArtwork(videoId: record.videoId, progress: record.progress, maxPixels: 1600, target: UnitPoint(x: 0.5, y: 0.36)) {
                    // (Solid: the page's light is behind it.)
                    Rectangle().fill(Color(white: 0.17))
                }
            }
            .clipped()
            // Dark at the top for the title and status bar, and at the foot for the words.
            .overlay {
                // Dark enough at the top for the white title over any picture (white lettering too).
                // Large words reach most of the way up, so there it's dark all the way down.
                let tall = typeSize.isAccessibilitySize
                LinearGradient(stops: [.init(color: .black.opacity(0.72), location: 0),
                                       .init(color: .black.opacity(0.5), location: 0.18),
                                       .init(color: .black.opacity(tall ? 0.55 : 0.05), location: 0.34),
                                       .init(color: .black.opacity(tall ? 0.75 : 0.65), location: 0.6),
                                       .init(color: .black.opacity(0.92), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            // Into the page below, whatever its light, rather than a hard edge.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
                }
            }
            // Pulled down past the top, the picture stretches up into the gap instead of leaving a
            // black band above it (the words below stay as they are).
            .visualEffect { content, geometry in
                let pull = max(0, geometry.frame(in: .scrollView(axis: .vertical)).minY)
                return content.scaleEffect(1 + pull / max(geometry.size.height, 1), anchor: .bottom)
            }
            .accessibilityHidden(true)
            .overlay(alignment: .bottomLeading) {
                words
                    .padding(.horizontal, Layout.pagePadding)
                    .padding(.leading, sides.leading)
                    .padding(.trailing, sides.trailing)
                    .padding(.bottom, 40)
            }
        .environment(\.colorScheme, .dark)  // white words on the darkened picture, in either appearance
        .contextMenu {
            ContinueMenuItems(record: record)
            Divider()
            VideoContextMenu(video: record.summary)
        } preview: {
            // The same card any video lifts as (the page's picture and words are layers a preview can't lift).
            VideoPreviewCard(video: record.summary, note: nil, progress: record.progress)
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AvatarView(url: record.channelId.flatMap { avatars[$0] }, name: record.author ?? "", size: 24)
                Text([record.author, "Continue Watching"].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            Text(record.summary.displayTitle)
                .font(.title.weight(.heavy))
                .foregroundStyle(.white)
                .lineLimit(2)
            if let progress = record.progress {
                HStack(spacing: 10) {
                    ProgressView(value: progress)
                        .tint(.white)
                        .frame(width: 90)
                    if let left = remaining {
                        Text(left).font(.footnote).foregroundStyle(.white.opacity(0.75))
                    }
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 10) {
                NavigationLink(value: Route.video(record.summary)) {
                    Label("Resume", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .simultaneousGesture(TapGesture().onEnded { SiriLearning.continuedWatching() })
                .buttonStyle(.glassProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .controlSize(.large)
                WatchLaterButton(video: record.summary)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .buttonBorderShape(.circle)
            }
            // (For both: the round one is as tall as Resume beside it.)
            .font(.headline)
            .padding(.top, 6)
            .frame(maxWidth: 480)
        }
        // The title has the page's width (an iPad's too); the buttons stay a comfortable size.
        .frame(maxWidth: 900, alignment: .leading)
    }

    private var remaining: String? {
        guard let length = record.lengthSeconds else { return nil }
        let minutes = max(1, Int((Double(length) - record.position) / 60))
        return "\(minutes) min left"
    }
}
#endif

#if !os(tvOS)
/// Whether Home is scrolled past the start of its timeline (see `FeedView.heldVideos`). A class, so setting it as the
/// page scrolls redraws nothing.
@MainActor
final class HomeScrollPlace {
    var isDown = false
}
#endif

#if os(iOS)
@MainActor @Observable
final class HomePull {
    /// How far a pull has to go for letting go to refresh.
    static let trigger: CGFloat = 70
    var amount: CGFloat = 0
    var refreshing = false
    /// Bumped as a pull starts a refresh (a light tap).
    var triggers = 0
}

/// The system's pull to refresh, where Home has no hero picture to keep clear of it.
private struct SystemRefresh: ViewModifier {
    let enabled: Bool
    let action: @Sendable () async -> Void

    func body(content: Content) -> some View {
        if enabled { content.refreshable { await action() } } else { content }
    }
}

/// Pull to refresh over the hero: a spinner in a small glass circle under the title, fading in as the
/// page is pulled and staying until the refresh is done.
private struct HomeRefreshIndicator: View {
    let pull: HomePull

    var body: some View {
        let progress = pull.refreshing ? 1 : min(pull.amount / HomePull.trigger, 1)
        ProgressView()
            .tint(.white)
            .padding(10)
            .glassEffect(.regular, in: .circle)
            .environment(\.colorScheme, .dark)
            .scaleEffect(0.6 + 0.4 * progress)
            .opacity(progress)
            .animation(.press, value: pull.refreshing)
            .allowsHitTesting(false)
            .accessibilityHidden(!pull.refreshing)
            .accessibilityLabel("Refreshing")
    }
}
#endif

/// Continue Watching's big picture: the video's thumbnail at its sharpest, or a still from where it was
/// left (Settings), placed so that its subject is clear of the words (see `HeroFraming`).
struct HeroArtwork<Placeholder: View>: View {
    let videoId: String
    let progress: Double?
    let maxPixels: Int
    /// The part of the frame that's clear of words.
    var target: UnitPoint = .center
    @ViewBuilder var placeholder: () -> Placeholder
    @AppStorage(HeroPicture.stillKey) private var showsStill = false
    @State private var worked: [String: HeroFraming.Choice] = [:]

    var body: some View {
        let preferred = showsStill ? HeroPicture.number(progress: progress) : nil
        let key = "\(videoId)|\(preferred ?? 0)"
        let choice = worked[key] ?? HeroFraming.known(videoId, preferred: preferred)
        let still = choice?.still ?? preferred ?? 0
        FramedFill(focus: choice.map { UnitPoint(x: $0.x, y: $0.y) } ?? .center, target: target) {
            ZStack {
                RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(videoId)/maxresdefault.jpg"), maxPixels: maxPixels,
                            fallback: URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"), placeholder: placeholder)
                if showsStill, still > 0 {
                    let urls = HeroPicture.still(videoId, number: still)
                    RemoteImage(url: urls.url, maxPixels: maxPixels, fallback: urls.fallback, lastResort: urls.lastResort) { Color.clear }
                        .scaleEffect(HeroPicture.stillZoom)
                }
            }
        }
        .task(id: key) {
            let found = await HeroFraming.shared.choice(for: videoId, preferred: preferred)
            guard !Task.isCancelled, let found, found != choice else { return }
            withAnimation(.soft) { worked[key] = found }
        }
    }
}

// MARK: - Continue Watching hero (Mac)

#if os(macOS)
/// The top of Home on the Mac: the video you started last, big, with its picture softly behind the
/// card. Resume, keep it in Watch Later, or step through the others you've started.
struct MacContinueHero: View {
    let records: [WatchRecord]
    let lamp: HomeLamp
    @State private var index = 0
    @Environment(\.channelAvatars) private var avatars
    @Environment(\.modelContext) private var context

    var body: some View {
        // Empty for a moment while the card animates away (its last video removed).
        if let record = records.indices.contains(index) ? records[index] : records.first {
            card(record).onChange(of: record.videoId, initial: true) { _, id in lamp.videoId = id }
        }
    }

    @AppStorage(HeroPicture.stillKey) private var showsStill = false
    /// The stills chosen for videos (0: none was good enough).
    @State private var stills: [String: Int] = [:]

    /// The still to show, as a fraction of the way through (a good frame near where it was left).
    private func stillPlace(_ record: WatchRecord) -> Double? {
        guard showsStill else { return nil }
        let number = stills[record.videoId] ?? HeroFraming.known(record.videoId, preferred: HeroPicture.number(progress: record.progress))?.still
        return number.map { [nil, 0.25, 0.5, 0.75][$0] } ?? record.progress ?? 0.5
    }

    private func card(_ record: WatchRecord) -> some View {
        HStack(alignment: .center, spacing: 28) {
            NavigationLink(value: Route.video(record.summary)) {
                VideoThumbnail(video: record.summary, progress: record.progress, cornerRadius: Corner.card, maxPixels: 1200,
                               stillAt: stillPlace(record))
            }
            .task(id: "\(record.videoId)|\(showsStill)") {
                guard showsStill else { return }
                let id = record.videoId
                if let choice = await HeroFraming.shared.choice(for: id, preferred: HeroPicture.number(progress: record.progress)) { stills[id] = choice.still }
            }
            .buttonStyle(.plain)
            .hoverLift()
            .frame(maxWidth: 560)
            .accessibilityLabel("Resume \(record.summary.displayTitle)")
            VStack(alignment: .leading, spacing: 10) {
                Text(["Continue Watching", remaining(record)].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.accentWords)
                Text(record.summary.displayTitle)
                    .font(.system(size: 26, weight: .bold))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let author = record.author {
                    HStack(spacing: 8) {
                        AvatarView(url: record.channelId.flatMap { avatars[$0] }, name: author, size: 22)
                        Text([author, record.lengthSeconds.map(formatDuration)].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.muted)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 10) {
                    NavigationLink(value: Route.video(record.summary)) {
                        Label("Resume", systemImage: "play.fill").lineLimit(1).fixedSize().padding(.horizontal, 6)
                    }
                    .simultaneousGesture(TapGesture().onEnded { SiriLearning.continuedWatching() })
                    .buttonStyle(.glassProminent)
                    .tint(.accentFill)
                    // (Its symbol alone where the card is too narrow for the words.)
                    ViewThatFits(in: .horizontal) {
                        WatchLaterButton(video: record.summary).fixedSize()
                        WatchLaterButton(video: record.summary).labelStyle(.iconOnly).fixedSize()
                    }
                    .buttonStyle(.glass)
                }
                .controlSize(.large)
                .padding(.top, 8)
                if records.count > 1 { pager.padding(.top, 4) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(record.videoId)
            .transition(.opacity)
        }
        .padding(22)
        .background {
            // The picture's colours behind the whole card, frosted so the words read on any picture
            // in either appearance.
            RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(record.videoId)/mqdefault.jpg"), maxPixels: 320) { Color.clear }
                .scaledToFill()
                .blur(radius: 40)
                .overlay { Rectangle().fill(.regularMaterial) }
                .accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius: Corner.panel, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Corner.panel, style: .continuous).strokeBorder(.primary.opacity(0.08)) }
        // (Lifted with its own corners, on iPad.)
        #if os(iOS)
        .contentShape(.contextMenuPreview, .rect(cornerRadius: Corner.panel, style: .continuous))
        #endif
        .contextMenu {
            ContinueMenuItems(record: record) { index = 0 }
            Divider()
            VideoContextMenu(video: record.summary)
        }
        .onChange(of: records.count) { if index >= records.count { index = 0 } }
        // A video just watched comes first, and is the one shown.
        .onChange(of: records.first?.videoId) { if index != 0 { withAnimation(.press) { index = 0 } } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Continue Watching")
    }

    /// "2 of 5", between buttons to the one before and after.
    private var pager: some View {
        HStack(spacing: 8) {
            Button("Previous", systemImage: "chevron.left") { step(-1) }
                .disabled(index == 0)
            Text("\(index + 1) of \(records.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.muted)
                .contentTransition(.numericText(value: Double(index)))
            Button("Next", systemImage: "chevron.right") { step(1) }
                .disabled(index >= records.count - 1)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Step through the videos you've started")
    }

    private func step(_ delta: Int) {
        withAnimation(.press) { index = max(0, min(records.count - 1, index + delta)) }
    }

    private func remaining(_ record: WatchRecord) -> String? {
        guard let length = record.lengthSeconds else { return nil }
        let minutes = max(1, Int((Double(length) - record.position) / 60))
        return "\(minutes) min left"
    }
}
#endif

// MARK: - Channel strip

/// Followed channels as avatars, freshest uploads first; a red ring marks channels with an unwatched
/// video from the last day.
struct ChannelStrip: View {
    let subscriptions: [Subscription]
    let videos: [VideoSummary]
    let watched: Set<String>

    #if os(tvOS)
    private let size: CGFloat = 120
    private var strideSpacing: CGFloat { 56 }
    @ScaledMetric(relativeTo: .caption) private var nameWidth: CGFloat = 190
    #elseif os(macOS)
    private let size: CGFloat = 62
    private var strideSpacing: CGFloat { 28 }
    #else
    private let size: CGFloat = 62
    private var strideSpacing: CGFloat { 10 }
    #endif

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: strideSpacing) {
                // (Worked out once for the row, not for each picture in it.)
                let fresh = fresh
                ForEach(ordered) { sub in
                    NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
                        VStack(spacing: 8) {
                            AvatarView(url: sub.avatarURL, name: sub.name, size: size - 14).onScreenItem(channel: sub.channelId)
                                .padding(4)
                                .overlay {
                                    Circle().strokeBorder(fresh.contains(sub.channelId)
                                                          // (The app's accent: red into orange as it always was, or the profile's own colour.)
                                                          ? AnyShapeStyle(LinearGradient(colors: ProfileState.shared.accentIndex == 0 ? [.red, .orange] : [.metubeRed, .metubeRed.opacity(0.55)],
                                                                                         startPoint: .topTrailing, endPoint: .bottomLeading))
                                                          : AnyShapeStyle(.primary.opacity(0.12)), lineWidth: 3)
                                }
                            Text(sub.name)
                                #if os(tvOS)
                                .tvFont(26, weight: .medium, like: .caption)
                                .lineLimit(2, reservesSpace: true)
                                .multilineTextAlignment(.center)
                                .frame(width: nameWidth)
                                #elseif os(macOS)
                                // The Mac has room: names get the gap between pictures too.
                                .font(.system(size: 11.5))
                                .lineLimit(2, reservesSpace: true)
                                .multilineTextAlignment(.center)
                                .frame(width: size + strideSpacing - 4)
                                #else
                                .font(.caption)
                                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                // (Room for two lines in each: the row is as tall as its first.)
                                .lineLimit(2, reservesSpace: true)
                                .multilineTextAlignment(.center)
                                .frame(width: size + 16)
                                #endif
                                .foregroundStyle(.muted)
                        }
                    }
                    #if os(tvOS)
                    .buttonStyle(.tvAvatar)
                    #else
                    .buttonStyle(.plain)
                    #endif
                    #if os(macOS)
                    .hoverLift()
                    .help(sub.name)
                    #endif
                    .accessibilityLabel(fresh.contains(sub.channelId) ? "\(sub.name), new videos" : sub.name)
                }
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .shelfScrolling()
        .reachableRow()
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

// MARK: - Apple TV hero

#if os(tvOS)
/// The top of the Apple TV home, the whole screen: what you've started, one at a time, its artwork
/// full bleed and the title over it, with Resume and Watch Later. Right past them goes on to the next,
/// left to the one before (and, at the first, to the sidebar). It moves on by itself
/// while you're elsewhere on the page, never while you're on its buttons. The first row of the page
/// shows under it, so there's plainly more below.
struct TVHomeHero: View {
    let records: [WatchRecord]
    @State private var index = 0
    /// Pages turned on their own since anyone was on the buttons.
    @State private var turnedAlone = 0
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focus: Control?
    @Environment(\.channelAvatars) private var avatars

    /// `before` and `after`: past either end of the buttons, where focus only passes through.
    private enum Control: Hashable { case before, resume, watchLater, after }

    /// The screen less the top of the first row.
    static let height: CGFloat = 860

    private var record: WatchRecord { records[min(index, records.count - 1)] }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            artwork
            VStack(alignment: .leading, spacing: 22) {
                // What changes from one video to the next; the buttons under it stay put, so focus
                // stays on Next as you step through.
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 14) {
                        AvatarView(url: record.channelId.flatMap { avatars[$0] }, name: record.author ?? "", size: 44)
                        Text([record.author, remaining].compactMap { $0 }.joined(separator: " · "))
                            .font(.headline).foregroundStyle(.white.opacity(0.9))
                    }
                    Text(record.summary.displayTitle)
                        .tvFont(68, weight: .heavy, like: .title2, most: 1.3)
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                        // Within the darkened side of the picture.
                        .frame(maxWidth: 860, alignment: .leading)
                        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                    if let progress = record.progress, progress > 0 {
                        ProgressView(value: progress).tint(.metubeRed).frame(width: 420)
                    }
                }
                .id(record.videoId)
                .transition(.opacity)
                HStack(spacing: 26) {
                    NavigationLink(value: Route.video(record.summary)) {
                        Label("Resume", systemImage: "play.fill")
                    }
                    .buttonStyle(TVActionButtonStyle(fill: .metubeRed))
                    .focused($focus, equals: .resume)
                    .contextMenu { ContinueMenuItems(record: record) { index = 0 } }
                    WatchLaterButton(video: record.summary)
                        .buttonStyle(TVActionButtonStyle(fill: nil, round: true))
                        .focused($focus, equals: .watchLater)
                }
                // Only for a move made from the buttons, so focus coming from elsewhere on the page never lands here.
                .overlay(alignment: .leading) {
                    Color.clear.frame(width: 20, height: 60).focusable(focus == .resume && index > 0).focused($focus, equals: .before).offset(x: -34)
                }
                .overlay(alignment: .trailing) {
                    Color.clear.frame(width: 20, height: 60).focusable(focus == .watchLater && index < records.count - 1).focused($focus, equals: .after).offset(x: 34)
                }
                .onChange(of: focus) { _, place in
                    guard place == .before || place == .after else { return }
                    index = min(max(index + (place == .after ? 1 : -1), 0), records.count - 1)
                    focus = .resume
                }
                .padding(.top, 6)
                if records.count > 1 { dots }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, Layout.pagePadding)
            .padding(.bottom, 70)
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .animation(.easeInOut(duration: 0.6), value: index)
        .focusSection()
        // On to the next while nobody's on the buttons; one timer at a time, for the one showing.
        // Twice round with nobody there, it rests on the one showing, so a TV left on Home isn't
        // kept busy turning pages; coming to the buttons starts it again.
        .task(id: [index, turnedAlone < records.count * 2 ? 1 : 0, scenePhase == .active ? 1 : 0]) {
            guard records.count > 1, scenePhase == .active, turnedAlone < records.count * 2 else { return }
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, focus == nil else { return }
            turnedAlone += 1
            step()
        }
        .onChange(of: focus) { _, place in if place != nil { turnedAlone = 0 } }
        .onChange(of: records.map(\.videoId)) { old, new in
            // A video just watched comes first, and is the one shown.
            if index >= records.count || old.first != new.first { index = 0 }
        }
    }

    /// The video's own artwork, sharp and full bleed, darkened on the left and towards the foot of the
    /// screen so the title reads over it.
    private var artwork: some View {
        // The words are on the left.
        HeroArtwork(videoId: record.videoId, progress: record.progress, maxPixels: 1920, target: UnitPoint(x: 0.72, y: 0.32)) {
            Color.black
        }
        .frame(height: Self.height + 220)
        .frame(maxWidth: .infinity)
        .clipped()
        // YouTube artwork often has big lettering of its own: the side the title is on is kept well
        // dark, the rest of the picture bright.
        .overlay {
            LinearGradient(stops: [.init(color: .black.opacity(0.92), location: 0), .init(color: .black.opacity(0.78), location: 0.42),
                                   .init(color: .black.opacity(0.3), location: 0.62), .init(color: .clear, location: 0.8)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .overlay {
            LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.7), location: 0.75), .init(color: .black, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        // Running up under the sidebar's pill and down behind the first row.
        .frame(height: Self.height, alignment: .top)
        .ignoresSafeArea()
        .id(record.videoId)
        .transition(.opacity)
        .accessibilityHidden(true)
    }

    private var dots: some View {
        HStack(spacing: 10) {
            ForEach(records.indices, id: \.self) { position in
                Capsule()
                    .fill(.white.opacity(position == index ? 0.95 : 0.4))
                    .frame(width: position == index ? 26 : 10, height: 10)
            }
        }
        .animation(.soft, value: index)
        .accessibilityHidden(true)
    }

    private var remaining: String? {
        guard let length = record.lengthSeconds, length > 0 else { return "Continue Watching" }
        let minutes = max(1, Int((Double(length) - record.position) / 60))
        return "\(minutes) min left"
    }

    private func step() {
        index = (index + 1) % records.count
    }
}
#endif

/// Which of Home's own rows show (Settings › Content). Not `@AppStorage` in the page, which redraws
/// on any saved setting: read here, and saved when changed.
@MainActor @Observable
final class HomeRows {
    static let shared = HomeRows()
    var topPicks = UserDefaults.standard.object(forKey: "home.topPicks") as? Bool ?? true {
        didSet { UserDefaults.standard.set(topPicks, forKey: "home.topPicks") }
    }
    var continueWatching = UserDefaults.standard.object(forKey: "home.continueWatching") as? Bool ?? true {
        didSet { UserDefaults.standard.set(continueWatching, forKey: "home.continueWatching") }
    }
    var continueListening = UserDefaults.standard.object(forKey: "home.continueListening") as? Bool ?? true {
        didSet { UserDefaults.standard.set(continueListening, forKey: "home.continueListening") }
    }

    /// Read again after a backup's settings were put back.
    func reload() {
        topPicks = UserDefaults.standard.object(forKey: "home.topPicks") as? Bool ?? true
        continueWatching = UserDefaults.standard.object(forKey: "home.continueWatching") as? Bool ?? true
        continueListening = UserDefaults.standard.object(forKey: "home.continueListening") as? Bool ?? true
    }
}
