import SwiftData
import SwiftUI

/// Subscriptions: new uploads from every followed channel, grouped Today / Yesterday / This Week / Earlier,
/// with group chips, Continue Watching, and (iPhone) a strip of channel avatars on top.
struct FeedView: View {
    @Environment(FeedModel.self) private var feed
    @Environment(AppState.self) private var appState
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

    /// Among the songs Home knows of (Continue Listening's).
    @MainActor static func isKnownMusic(_ videoId: String) -> Bool { knownMusic?.contains(videoId) == true }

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
    /// it's resumed. Not what's been taken out of the row.
    private var listening: [WatchRecord] {
        _ = ShortVideos.Changes.shared.serial
        #if os(tvOS)
        return Array(records.lazy.filter { musicIds.contains($0.videoId) && !$0.isShort && !$0.isTakenOut }.prefix(12))
        #else
        let offline = !Connection.shared.isConnected
        return Array(records.lazy.filter {
            musicIds.contains($0.videoId) && !$0.isShort && !$0.isTakenOut && (!offline || DownloadManager.shared.isDownloaded($0.videoId))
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
        let stamp = "\(version)|\(activeGroup?.groupId ?? "")|\(activeGroup?.channelIds.hashValue ?? 0)|\(pickedId ?? "")|\(hideWatched)|\(watched.hashValue)"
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
        } else if let channel = pickedId {
            videos = videos.filter { $0.channelId == channel }
        }
        if hideWatched { videos = videos.filter { !watched.contains($0.id) } }
        return videos
    }

    /// The first videos are still on their way.
    private var isWaitingForVideos: Bool { feed.videos.isEmpty && feed.isLoading }
    /// Something was started: it can be gone on with meanwhile. (Apple TV's page leads with the new videos.)
    private var showsWhatIsHere: Bool {
        #if os(tvOS)
        false
        #else
        !inProgress.isEmpty
        #endif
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
                plainlyLit(emptyState)
            } else if isWaitingForVideos, !showsWhatIsHere {
                plainlyLit(ProgressView("Loading \(RecapFormat.count(subscriptions.count, "channel"))…").frame(maxWidth: .infinity, maxHeight: .infinity))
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
        .fullScreenCover(isPresented: $editingGroups.clearOfVideo()) { GroupsEditor(startsNewGroup: groupList.isEmpty) }
        #else
        .sheet(isPresented: $editingGroups.clearOfVideo()) { GroupsEditor(startsNewGroup: groupList.isEmpty) }
        #endif
        #if os(macOS)
        // The window's own title and subtitle, and the page's controls in its toolbar.
        .navigationSubtitle(macSubtitle)
        .toolbar { macToolbar }
        #endif
        // iPhone and iPad: the profile switcher.
        #if os(iOS)
        .toolbar {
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
        // As channels are followed or left, and on coming back to the app after a while.
        .task(id: [Set(subscriptions.map(\.channelId)).hashValue, scenePhase == .background ? 0 : 1]) {
            guard scenePhase != .background else { return }
            await feed.refreshIfStale(channels: channels)
        }
        #if !os(tvOS)
        // Unsubscribed from the channel whose videos these are: everyone's again.
        .onChange(of: subscriptions.count) {
            if let id = filters.channelId, !subscriptions.contains(where: { $0.channelId == id }) { filters.channelId = nil }
        }
        #endif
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
        // Told what's liked or not, personalisation turned off, or a name taken out: the picks and mixes follow at once.
        .onChange(of: TasteChanges.shared.serial) {
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                await TopPicksModel.shared.refresh(feed: feed.videos, subscribed: Set(subscriptions.map(\.channelId)), anew: true)
                await MusicMixModel.shared.refresh()
            }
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
        TVHome(rows: tvRows, progress: progress, groupId: $filters.groupId, hideWatched: $filters.hideWatched) { editingGroups = true } footer: {
            // A new device: the rest of the library still on its way from iCloud.
            CloudFillingLine()
            if !feed.failedChannels.isEmpty { failedChannelsNote }
        }
            .task(id: inProgress.map(\.videoId)) { await ChannelAvatars.shared.fill(inProgress, followed: channelAvatars, in: context) }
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

    #if os(tvOS)
    /// Watch Later's newest, for its row.
    @Query(Self.savedForLater) private var later: [PlaylistItem]
    private static var savedForLater: FetchDescriptor<PlaylistItem> {
        let list = Playlist.watchLaterId, profile = Profiles.currentId
        var descriptor = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == list && $0.profileId == profile },
                                                       sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        descriptor.fetchLimit = 20
        return descriptor
    }

    /// How many of the newest are in the first row of them. The rest follow by day.
    private static let newest = 20

    /// Every row of Home, in order.
    private var tvRows: [TVHomeRow] {
        func card(_ video: VideoSummary) -> TVHomeRow.Card { .init(video: video, line: [video.views, video.age].compactMap { $0 }.joined(separator: " · ")) }
        var rows: [TVHomeRow] = []
        let started = inProgress, videos = visibleVideos
        if !started.isEmpty {
            rows.append(.init(id: "started", title: "Continue Watching", content: .cards(started.map { record in
                let left = record.lengthSeconds.map { "\(max(1, Int((Double($0) - record.position) / 60))) min left" }
                let line = [left ?? "Continue Watching", PlayQueue.shared.listNote(for: record.videoId)].compactMap { $0 }.joined(separator: " · ")
                return .init(video: record.asPlayed, line: line, record: record)
            })))
        }
        if videos.isEmpty {
            let nothing = !Connection.shared.isConnected && feed.videos.isEmpty ? "New videos show up here when you're back online."
                : feed.videos.isEmpty && !feed.failedChannels.isEmpty ? "None of your channels answered. Try again in a moment."
                : hideWatched ? "You're all caught up." : activeGroup.map { "Nothing new from \($0.name)." } ?? "Nothing to show with these filters."
            rows.append(.init(id: "new", title: "New from Your Channels", content: .words(nothing)))
        } else {
            rows.append(.init(id: "new", title: activeGroup?.name ?? "New from Your Channels", content: .cards(videos.prefix(Self.newest).map(card))))
        }
        rows.append(.init(id: "filters", title: "Show", content: .filters))
        if !subscriptions.isEmpty {
            rows.append(.init(id: "channels", title: "Your Channels", content: .channels(ChannelNews.latestFirst(subscriptions, videos: feed.videos),
                                                                                         fresh: ChannelNews.fresh(in: feed.videos, progress: progress),
                                                                                         last: Dictionary(feed.videos.compactMap { video in video.channelId.map { ($0, video.displayTitle) } }, uniquingKeysWith: { first, _ in first }))))
        }
        if showsTopPicks {
            var cards = topPicks.map { TVHomeRow.Card(video: $0.video, line: $0.reason, note: $0.reason) }
            // The music mixes, second.
            let mixes = [MusicMixModel.shared.mix, MusicMixModel.shared.other].compactMap(\.self).compactMap { mix in
                mix.tracks.first.map { TVHomeRow.Card(video: $0, mix: mix) }
            }
            cards.insert(contentsOf: mixes, at: min(1, cards.count))
            rows.append(.init(id: "picks", title: "Top Picks for You", content: .cards(cards)))
        }
        if !later.isEmpty {
            rows.append(.init(id: "later", title: "Watch Later", content: .cards(later.map { .init(video: $0.summary, line: $0.lengthSeconds.map(formatDuration) ?? "Watch Later") })))
        }
        let shown = Set(videos.prefix(Self.newest).map(\.id))
        for section in sections {
            let rest = section.videos.filter { !shown.contains($0.id) }
            if !rest.isEmpty { rows.append(.init(id: section.title, title: section.title, content: .cards(rest.map(card)))) }
        }
        return rows
    }
    #else
    private var page: some View {
        pageContent
            // Whose each started video is, where that's missing.
            .task(id: inProgress.map(\.videoId)) { await ChannelAvatars.shared.fill(inProgress, followed: channelAvatars, in: context) }
    }

    private var pageContent: some View {
        ScrollView {
            // Not a lazy stack: the rows above are few, and the videos are one grid (see `VideoSections`).
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                if showsDownloadsOnly { offlineSections } else { feedSections }
            }
            .padding(.horizontal, Layout.pagePadding)
            .padding(.vertical, Layout.pagePadding / 2)
        }
        .scrollClipDisabled()
        .refreshable {
            // Where you were on your other devices too, at once rather than on iCloud's schedule.
            async let places: Bool = NowWatching.shared.refresh()
            await feed.refresh(channels: channels)
            _ = await places
        }
    }

    /// Home's own rows: what you started, your channels, picks and the feed.
    @ViewBuilder private var feedSections: some View {
        #if os(macOS)
        // What you started, then what the timeline shows and whose is new. What's picked for you and what you
        // were listening to come after the newest videos.
        if !inProgress.isEmpty { CardStack(records: inProgress, lamp: lamp) }
        HomeBar(subscriptions: subscriptions, videos: feed.videos) { editingGroups = true }
        #else
        // What you started, whose is new, and what's picked for you. The chips are just over the timeline they change.
        if !inProgress.isEmpty { CardStack(records: inProgress, lamp: lamp) }
        HomeBar(subscriptions: subscriptions, videos: feed.videos) { editingGroups = true }
            .padding(.vertical, -8)
        ownRows
        ScrollView(.horizontal) { HomeChips { editingGroups = true } }
            .scrollIndicators(.hidden)
            .shelfScrolling()
        #endif
        // A new device: the rest of the library still on its way from iCloud.
        CloudFillingLine()
        if let picked { PickedChannel(channel: picked, count: visibleVideos.count) }
        if isWaitingForVideos {
            ProgressView("Loading \(RecapFormat.count(subscriptions.count, "channel"))…").frame(maxWidth: .infinity, minHeight: 160)
        } else if visibleVideos.isEmpty, !hideWatched, activeGroup == nil, !Connection.shared.isConnected {
            EmptyPage("No Connection", symbol: "wifi.slash", "New videos show up here when you're back online.")
        } else if feed.videos.isEmpty, !feed.failedChannels.isEmpty {
            // Not one channel answered: said, with a way on, rather than an empty page.
            EmptyPage("Couldn't Load New Videos", symbol: "exclamationmark.triangle", "None of your channels answered. Try again in a moment.") {
                Button("Try Again") { Task { await feed.refresh(channels: channels) } }
                    .actionButtonStyle(prominent: .metubeRed)
                    .disabled(feed.isLoading)
            }
        } else if visibleVideos.isEmpty {
            EmptyPage(hideWatched ? "All Caught Up" : "No Videos", symbol: hideWatched ? "checkmark.circle" : "folder",
                      (activeGroup?.name ?? pickedName).map { "Nothing new from \($0)." } ?? "Nothing to show with these filters.")
        }
        #if os(macOS)
        // (They come after the newest videos, where there are any.)
        if visibleVideos.isEmpty { ownRows }
        #endif
        if !visibleVideos.isEmpty {
            timeline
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
        }
        if !feed.failedChannels.isEmpty, !feed.videos.isEmpty {
            failedChannelsNote
        }
    }

    /// The newest videos, by day.
    private var timeline: some View {
        #if os(macOS)
        VideoSections(sections: sections.map { ($0.title, $0.videos) }, note: feedNote, leads: true) { video in
            VideoCard(video: video, progress: progress[video.id])
        } between: {
            ownRows
        }
        #else
        VideoSections(sections: sections.map { ($0.title, $0.videos) }, note: feedNote) { video in
            VideoCard(video: video, progress: progress[video.id])
        }
        #endif
    }

    /// What's picked for you, and what you were listening to: with everyone's videos, not one group's or channel's.
    @ViewBuilder private var ownRows: some View {
        if showsTopPicks { TopPicksRow(picks: topPicks) }
        if showsListening && isUnfiltered {
            ContinueListeningRow(records: listening, mixes: [MusicMixModel.shared.mix, MusicMixModel.shared.other].compactMap(\.self))
        }
    }

    private var picked: Subscription? {
        guard activeGroup == nil, let id = filters.channelId else { return nil }
        return subscriptions.first { $0.channelId == id }
    }
    private var pickedId: String? { picked?.channelId }
    private var pickedName: String? { picked?.name }
    #endif
    #if os(tvOS)
    private let pickedId: String? = nil
    #endif
    /// (iPhone and iPad have the chips under these rows, which stay put as a group is chosen: the chips would jump.)
    private var isUnfiltered: Bool {
        #if os(iOS)
        pickedId == nil
        #else
        activeGroup == nil && pickedId == nil
        #endif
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
        if !inProgress.isEmpty { CardStack(records: inProgress, lamp: lamp) }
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

    /// Top Picks belong to the whole feed, not to one group of channels.
    /// Only with some history to pick from, and while it's switched on in Settings.
    private var showsTopPicks: Bool { HomeRows.shared.topPicks && !records.isEmpty && isUnfiltered && topPicks.count >= 3 }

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

    @ToolbarContentBuilder private var macToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await feed.refresh(channels: channels) } }
                .symbolEffect(.rotate, isActive: feed.isLoading)
                .disabled(feed.isLoading)
                .help("Refresh")
        }
    }
    #endif

    /// Home with no videos to light it. (Elsewhere the page's own light covers this.)
    private func plainlyLit(_ page: some View) -> some View {
        #if os(tvOS)
        page.houseLights()
        #else
        page
        #endif
    }

    @ViewBuilder private var emptyState: some View {
        LibraryEmptyState { noSubscriptions }
    }

    @ViewBuilder private var noSubscriptions: some View {
        #if os(macOS)
        let message = "Subscribe from any channel page, or bring yours over from FreeTube."
        #else
        let message = "Subscribe from any channel page and new uploads show up here."
        #endif
        EmptyPage("No Subscriptions Yet", symbol: "play.square.stack", message) {
            #if os(macOS)
            Button("Import from FreeTube") { appState.importFromFreeTube(into: context) }
                .actionButtonStyle(prominent: .metubeRed)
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
    /// In Continue Listening: said as it is for music.
    var isMusic = false
    /// After either, for the row or pager it was in.
    var after: () -> Void = {}
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState

    var body: some View {
        // To its end: in History as watched, counted in what you watch and what you like.
        Button(isMusic ? "Mark as Played" : "Mark as Watched", systemImage: "checkmark.circle") {
            // (Gone since the menu opened, folded into another device's copy say: nothing to change.)
            guard isLive else { after(); return }
            let profile = record.profileId
            withAnimation(.soft) {
                WatchLog.markWatched(record, in: context)
                after()
            }
            appState.announce(isMusic ? "Marked as Played" : "Marked as Watched")
            if TasteProfile.isEnabled { Task { await GetToKnow.shared.rebuild(profile) } }
        }
        // Back to the start: it stays in History, and no longer counts as started.
        Button("Remove from \(row)", systemImage: "minus.circle") {
            guard isLive else { after(); return }
            withAnimation(.soft) {
                WatchLog.leave([record.videoId])
                record.position = 0
                context.saveOrLog()
                after()
            }
            appState.announce("Removed from \(row)")
        }
    }

    private var row: String { isMusic ? "Continue Listening" : "Continue Watching" }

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
    private static let small: CGFloat = 132
    #else
    private static let small: CGFloat = 124
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    /// (Large text: bigger covers and a second line, or a name is a few letters.)
    private var side: CGFloat { typeSize.isAccessibilitySize ? 176 : Self.small }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Continue Listening").sectionTitle()
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(mixes, id: \.playlistId) { mix in MixTile(mix: mix, side: side) }
                    ForEach(records) { record in
                        NavigationLink(value: Route.video(record.asPlayed)) { cover(record) }
                            .buttonStyle(.plain)
                            .videoMenu(record.asPlayed) {
                                ContinueMenuItems(record: record, isMusic: true)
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
            .frame(width: side, height: side)
            .overlay(alignment: .bottomLeading) {
                // (On the cover, so every cover's words stay in line.)
                PlayingListNote(videoId: record.videoId, isShort: true)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.black.opacity(0.6), in: .capsule)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .padding(6)
            }
            .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
            Text(WatchKind.songTitle(record.title, artist: artist)).font(.subheadline.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? 2 : 1, reservesSpace: true)
            Text(artist.isEmpty ? (record.author ?? "") : artist).font(.footnote).foregroundStyle(.muted).lineLimit(1)
        }
        .frame(width: side, alignment: .leading)
        .contentShape(.rect)
        .hoverLift()
        .accessibilityElement(children: .combine)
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

#if os(tvOS)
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
