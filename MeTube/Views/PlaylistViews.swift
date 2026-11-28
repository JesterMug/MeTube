import SwiftData
import SwiftUI

extension EnvironmentValues {
    /// Set inside a playlist page so video menus can offer "Remove from Playlist".
    @Entry var playlistContext: String? = nil
}

/// "Watch Later" and "Add to Playlist ▸" for a video; used in context menus and the watch page's Save menu.
struct SaveMenuItems: View {
    let video: VideoSummary
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @Environment(\.playlistContext) private var playlistContext
    @Query(filter: Playlist.inProfile, sort: \Playlist.name) private var playlists: [Playlist]
    @Query(filter: PlaylistItem.inProfile) private var inWatchLater: [PlaylistItem]

    init(video: VideoSummary) {
        self.video = video
        let id = video.id, watchLater = Playlist.watchLaterId
        let profile = Profiles.currentId
        _inWatchLater = Query(filter: #Predicate<PlaylistItem> { $0.playlistId == watchLater && $0.videoId == id && $0.profileId == profile })
    }

    var body: some View {
        let saved = !inWatchLater.isEmpty
        Button(saved ? "Remove from Watch Later" : "Save to Watch Later", systemImage: saved ? "clock.badge.checkmark" : "clock") {
            context.toggleWatchLater(video)
        }
        Menu("Add to Playlist", systemImage: "text.badge.plus") {
            ForEach(playlists.filter { !$0.isBuiltIn }) { list in
                Button(list.name) { context.add(video, to: list) }
            }
            if playlists.contains(where: { !$0.isBuiltIn }) { Divider() }
            Button("New Playlist…", systemImage: "plus") { appState.requestNewPlaylist(adding: video) }
        }
        SharedPlaylistMenuItems(video: video)
        if let playlistContext, playlistContext != Playlist.likedId, playlistContext != Playlist.watchLaterId || !saved {
            Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                context.remove(video.id, from: playlistContext)
            }
        }
    }
}

/// One playlist (or Watch Later) as a grid, newest additions first.
struct PlaylistView: View {
    let playlistId: String
    @Environment(\.modelContext) private var context
    @Query(filter: Playlist.inProfile) private var lists: [Playlist]
    @Query(filter: PlaylistItem.inProfile) private var items: [PlaylistItem]
    @Environment(\.watchProgress) private var progress
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var confirmRemoveWatched = false
    @State private var confirmClear = false
    @State private var pickingForMe = false
    /// Chosen in Pick for Me; played once the sheet has closed.
    @State private var pickedVideo: VideoSummary?
    @State private var query = ""
    @State private var isSharing = false
    @State private var sharingFailed = false
    @Environment(\.dismiss) private var dismiss

    /// Makes this playlist a shared one and goes to its page, which opens the sheet to invite people.
    private func share(_ playlist: Playlist) {
        isSharing = true
        Task {
            do {
                let sharedId = try await SharedPlaylists.shared.share(playlist.name, items: items)
                // `isSharing` stays set from here: this page is on its way out, and the playlist
                // vanishing must not be taken for a deletion (which leaves the page its own way).
                // Only now that the shared one is safely made.
                context.deletePlaylist(playlist)
                #if !os(macOS)
                // (On the Mac this page is the sidebar's selection, which the link below changes;
                // dismissing there would close the window.)
                dismiss()
                #endif
                DeepLinkRouter.shared.open(.sharedPlaylist(id: sharedId))
            } catch {
                Log.library.error("sharing a playlist failed: \(error.localizedDescription, privacy: .public)")
                isSharing = false
                sharingFailed = true
            }
        }
    }

    /// What the search leaves (everything, with nothing typed). Play and Shuffle still mean the whole list.
    private var shownItems: [PlaylistItem] {
        items.filter { ListSearch.matches(query, title: $0.title, author: $0.author) }
    }

    init(playlistId: String) {
        self.playlistId = playlistId
        let profile = Profiles.currentId
        _lists = Query(filter: #Predicate<Playlist> { $0.playlistId == playlistId && $0.profileId == profile })
        _items = Query(filter: #Predicate<PlaylistItem> { $0.playlistId == playlistId && $0.profileId == profile }, sort: \.addedAt, order: .reverse)
    }

    private var playlist: Playlist? { lists.first }
    private var pageTitle: String { playlist?.name ?? (isWatchLater ? "Watch Later" : isLiked ? "Liked Videos" : "Playlist") }

    @ViewBuilder private func playButtons(fill: Bool) -> some View {
        NavigationLink(value: Route.playAll(playlistId: playlistId, shuffled: false)) {
            Label("Play All", systemImage: "play.fill")
                .lineLimit(1).fixedSize()
                .frame(maxWidth: fill ? .infinity : nil)
        }
        .actionButtonStyle(prominent: .metubeRed)
        NavigationLink(value: Route.playAll(playlistId: playlistId, shuffled: true)) {
            Label("Shuffle", systemImage: "shuffle")
                .lineLimit(1).fixedSize()
                .frame(maxWidth: fill ? .infinity : nil)
        }
        .actionButtonStyle()
    }
    private var isWatchLater: Bool { playlistId == Playlist.watchLaterId }

    /// Watch Later's way to choose: something that fits the time you have (and, with Apple
    /// Intelligence, your mood).
    private var pickForMeButton: some View {
        Button { pickingForMe = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "wand.and.stars").font(.title3.weight(.semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pick for Me").font(.headline)
                    Text(AppleIntelligence.isReady ? "Fits your time and your mood" : "Something that fits the time you have")
                        .font(.subheadline).foregroundStyle(.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.pressable)
        .hoverLift()
        #endif
    }

    private func playPicked() {
        guard let video = pickedVideo else { return }
        pickedVideo = nil
        DeepLinkRouter.shared.open(.video(id: video.id, title: video.title))
    }
    private var isLiked: Bool { playlistId == Playlist.likedId }
    private var watchedIds: Set<String> { Set(progress.filter { Watched.isFinished(progress: $0.value, length: nil) }.keys) }

    var body: some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView(isWatchLater ? "Nothing Saved Yet" : isLiked ? "No Liked Videos" : "Empty Playlist",
                                       systemImage: isWatchLater ? "clock" : isLiked ? "hand.thumbsup" : "list.and.film",
                                       description: Text(isWatchLater ? "Save videos from their menu to watch them later."
                                                         : isLiked ? "Like a video and it's kept here, on all your devices."
                                                         : "Add videos from their menu with Add to Playlist."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        #if os(macOS)
                        HStack(spacing: 10) { playButtons(fill: false) }.controlSize(.large)
                        #else
                        // One row when it fits; otherwise the count goes above and the buttons share the
                        // width. Buttons never shrink or wrap their labels.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                Text(summaryLine).foregroundStyle(.muted).lineLimit(1).fixedSize()
                                Spacer(minLength: 12)
                                playButtons(fill: false)
                            }
                            VStack(alignment: .leading, spacing: 12) {
                                Text(summaryLine).foregroundStyle(.muted)
                                HStack(spacing: 12) { playButtons(fill: true) }
                            }
                        }
                        #if !os(tvOS)
                        .controlSize(.large)
                        #endif
                        #endif
                        if isWatchLater { pickForMeButton }
                        if shownItems.isEmpty {
                            ContentUnavailableView.search(text: query).frame(maxWidth: .infinity, minHeight: 240)
                        } else {
                            #if os(iOS)
                            if sizeClass == .compact {
                                // iPhone: compact rows, like a music playlist, so long lists stay quick to scan.
                                LazyVStack(alignment: .leading, spacing: 14) {
                                    ForEach(shownItems) { item in RelatedRow(video: item.summary) }
                                }
                            } else {
                                VideoGrid(videos: shownItems.map(\.summary))
                            }
                            #else
                            VideoGrid(videos: shownItems.map(\.summary))
                            #endif
                        }
                    }
                    .padding(Layout.pagePadding)
                }
            }
        }
        #if os(macOS)
        .navigationSubtitle(items.isEmpty ? "" : summaryLine)
        #endif
        .environment(\.playlistContext, playlistId)
        .fillsInPlaylistLengths(of: playlistId)
        // A video opened from this page plays the playlist from there. (Changes to a playlist while
        // it plays are followed from the root view, whether or not its page is open.)
        .onAppear { PlayQueue.shared.browse(playlistId: playlistId, name: pageTitle, videos: items.map(\.summary)) }
        .onChange(of: items.map(\.videoId)) {
            PlayQueue.shared.browsedPlaylistChanged(playlistId: playlistId, name: pageTitle, videos: items.map(\.summary))
        }
        .onDisappear { PlayQueue.shared.stopBrowsing(playlistId) }
        .sheet(isPresented: $pickingForMe, onDismiss: playPicked) {
            PickForMeView { pickedVideo = $0 }
        }
        // Watch Later and Liked are sidebar pages on Apple TV (the pill names them); a playlist opened
        // from Playlists keeps its name.
        .navigationTitle(isWatchLater || isLiked ? tvUntitled(pageTitle) : pageTitle)
        .onScreen(PlaylistEntity.self, id: playlistId, title: pageTitle)
        // The playlist is gone (deleted here, or on another device while this page was open): the page
        // goes with it, rather than staying up as an empty "Playlist". Watch Later and Liked Videos
        // are always there, and sharing leaves the page its own way.
        .onChange(of: playlist == nil) { wasGone, gone in
            guard !wasGone, gone, !isWatchLater, !isLiked, !isSharing else { return }
            #if os(macOS)
            // The sidebar's selection is this playlist: on to Home (dismissing would close the window).
            DeepLinkRouter.shared.open(.home)
            #else
            dismiss()
            #endif
        }
        .alert("Couldn't Share the Playlist", isPresented: $sharingFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("iCloud couldn't make the shared playlist. Your playlist is unchanged. Try again in a moment.")
        }
        .listSearch($query, prompt: "Search \(pageTitle)")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Add All to Queue", systemImage: "text.badge.plus.ltr") {
                        for item in items.reversed() { PlayQueue.shared.add(item.summary) }
                    }
                    .disabled(items.isEmpty)
                    #if !os(tvOS)
                    Menu("Download All", systemImage: "arrow.down.circle") {
                        ForEach(DownloadManager.heights, id: \.self) { height in
                            Button { DownloadManager.shared.download(all: items.map(\.summary), height: height) } label: {
                                Text(verbatim: "\(height)p")
                            }
                        }
                        // A playlist of music, as music.
                        Button("Audio Only", systemImage: "music.note") {
                            DownloadManager.shared.download(all: items.map(\.summary), height: DownloadManager.audio)
                        }
                    }
                    .disabled(items.isEmpty)
                    #endif
                    Divider()
                    Button("Remove Watched Videos", systemImage: "checkmark.circle") { confirmRemoveWatched = true }
                    if isWatchLater {
                        Button("Clear Watch Later…", systemImage: "trash", role: .destructive) { confirmClear = true }
                            .disabled(items.isEmpty)
                    }
                    if !isWatchLater, !isLiked, let playlist {
                        #if !os(tvOS)
                        Button("Share Playlist…", systemImage: "person.crop.circle.badge.plus") { share(playlist) }
                            .disabled(isSharing || !SharedPlaylists.shared.isAvailable)
                        #endif
                        Button("Rename…", systemImage: "pencil") { newName = playlist.name; renaming = true }
                        Button("Delete Playlist", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    }
                } label: {
                    Label("Playlist Options", systemImage: "ellipsis")
                }
                // Asked from the button that opened the menu, so each question appears beside it
                // rather than at the bottom of the page.
                .confirmationDialog("Delete “\(playlist?.name ?? "")”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete Playlist", role: .destructive) { if let playlist { context.deletePlaylist(playlist) } }
                } message: {
                    Text("The videos stay on YouTube; only this list is removed, on all your devices.")
                }
                .confirmationDialog("Clear Watch Later?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Remove All \(items.count) Videos", role: .destructive) {
                        withAnimation(.smooth) { for item in items { context.delete(item) } }
                        try? context.save()
                    }
                } message: {
                    Text("This removes them on all your devices.")
                }
                .confirmationDialog("Remove videos you've finished?", isPresented: $confirmRemoveWatched, titleVisibility: .visible) {
                    Button("Remove Watched Videos", role: .destructive) {
                        for item in items where watchedIds.contains(item.videoId) { context.delete(item) }
                        try? context.save()
                    }
                }
            }
        }
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                guard let playlist, !name.isEmpty else { return }
                playlist.name = name
                playlist.updatedAt = .now
                try? context.save()
            }
        }
    }

    private var summaryLine: String {
        let total = items.compactMap(\.lengthSeconds).reduce(0, +)
        let count = "\(items.count) video\(items.count == 1 ? "" : "s")"
        guard total > 0 else { return count }
        let lengthless = PlaylistLengths.withoutLength()
        return count + " · " + playlistLength(total, more: items.contains { $0.lengthSeconds == nil && !lengthless.contains($0.videoId) })
    }
}

/// iPhone and iPad: Recap, then Watch Later, Liked, History and Downloads as large tiles, then playlists
/// with artwork. The Mac and Apple TV list those in the sidebar, and this page is the playlists.
struct LibraryView: View {
    @Environment(AppState.self) private var appState
    @Query(filter: Playlist.inProfile, sort: \Playlist.name) private var playlists: [Playlist]
    /// Counts, lengths and artwork per playlist, worked out on the background worker (a library can hold
    /// thousands of saved videos, and the page would otherwise re-read them all after every save).
    @State private var stats: [String: PlaylistStats] = [:]
    #if !os(tvOS)
    @State private var hasHistory = false
    #endif
    @State private var statsRefresh: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                // Apple TV: Recap, Watch Later, Liked and History each have a place in the sidebar, so
                // this page is the playlists.
                #if !os(tvOS)
                NavigationLink(value: Route.recap) { RecapBanner() }
                    .buttonStyle(.pressable)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: tileSpacing), GridItem(.flexible(), spacing: tileSpacing)],
                          spacing: tileSpacing) {
                    tile("Watch Later", "clock", detail: videoCount(count(Playlist.watchLaterId)),
                         colors: [Color(red: 0.23, green: 0.17, blue: 0.42), Color(red: 0.11, green: 0.09, blue: 0.21)],
                         route: .playlist(Playlist.watchLaterId))
                    tile("Liked", "hand.thumbsup", detail: videoCount(count(Playlist.likedId)),
                         colors: [Color(red: 0.42, green: 0.16, blue: 0.27), Color(red: 0.2, green: 0.08, blue: 0.13)],
                         route: .playlist(Playlist.likedId))
                    tile("History", "clock.arrow.circlepath", detail: hasHistory ? "Pick up again" : "Nothing yet",
                         colors: [Color(red: 0.12, green: 0.29, blue: 0.35), Color(red: 0.07, green: 0.15, blue: 0.18)],
                         route: .history)
                    tile("Downloads", "arrow.down.circle", detail: downloadsDetail,
                         colors: [Color(red: 0.36, green: 0.13, blue: 0.16), Color(red: 0.17, green: 0.07, blue: 0.09)],
                         route: .downloads)
                }
                #endif
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        #if !os(tvOS)
                        Text("Playlists").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                        #endif
                        if appState.importingPlaylist { ProgressView().padding(.leading, 6) }
                        Spacer()
                        Button("New") { appState.requestNewPlaylist(adding: nil) }.font(.headline)
                    }
                    if !playlists.contains(where: { !$0.isBuiltIn }) {
                        Text("No playlists yet. Use Add to Playlist on any video, or New to start one or to paste a YouTube playlist link.")
                            .foregroundStyle(.muted)
                            .padding(.vertical, 8)
                    }
                    ForEach(playlists.filter { !$0.isBuiltIn }) { list in
                        NavigationLink(value: Route.playlist(list.playlistId)) { playlistRow(list) }
                            #if os(tvOS)
                            .buttonStyle(.tvRow)
                            #else
                            .buttonStyle(.plain)
                            #endif
                    }
                }
                SharedPlaylistRows()
            }
            .padding(Layout.pagePadding)
        }
        .navigationTitle("Library")
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)  // the tab bar already says where you are
        #endif
        #if os(iOS)
        .tabPageTitle()
        #endif
        .task { await refreshStats() }
        .task { await SharedPlaylists.shared.refresh() }
        .fillsInPlaylistLengths()
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in scheduleStatsRefresh() }
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: Route.settings) { Label("Settings", systemImage: "gearshape") }
            }
        }
        #endif
    }

    #if !os(tvOS)
    private let tileSpacing: CGFloat = 14
    private let tileScale: CGFloat = 1
    private let tileHeight: CGFloat = 120
    #endif

    #if os(tvOS)
    private let rowThumbWidth: CGFloat = 224, rowThumbHeight: CGFloat = 126
    #else
    private let rowThumbWidth: CGFloat = 104, rowThumbHeight: CGFloat = 58
    #endif

    #if !os(tvOS)
    private var downloadsDetail: String {
        let downloads = DownloadManager.shared
        if downloads.activeCount > 0 { return "Downloading \(downloads.activeCount)" }
        let done = downloads.items.filter { $0.state == .finished }
        return done.isEmpty ? "Watch offline" : "\(done.count) · \(formatBytes(downloads.totalBytes))"
    }
    #endif

    #if os(tvOS)
    private var rowTitleFont: Font { .title3.weight(.semibold) }
    private var rowDetailFont: Font { .callout }
    #else
    private var rowTitleFont: Font { .system(size: 15.5, weight: .semibold) }
    private var rowDetailFont: Font { .system(size: 13) }
    #endif

    #if os(tvOS)
    private var rowBadgeFont: Font { .system(size: 24, weight: .bold) }
    #else
    private var rowBadgeFont: Font { .system(size: 11, weight: .bold) }
    #endif

    private func count(_ id: String) -> Int { stats[id]?.count ?? 0 }

    private func refreshStats() async {
        let worker = await LibraryMaintenance.background()
        let profile = Profiles.currentId
        let newStats = await worker.playlistStats(profile: profile)
        #if !os(tvOS)
        let history = await worker.hasHistory(profile: profile)  // the History tile (the sidebar on Apple TV)
        #endif
        guard !Task.isCancelled else { return }
        if newStats != stats { stats = newStats }
        #if !os(tvOS)
        if history != hasHistory { hasHistory = history }
        #endif
    }

    /// Saves come in bursts (every 15 s while a video plays): one refresh per burst.
    private func scheduleStatsRefresh() {
        statsRefresh?.cancel()
        statsRefresh = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await refreshStats()
        }
    }

    #if !os(tvOS)
    private func tile(_ title: String, _ symbol: String, detail: String, colors: [Color], route: Route) -> some View {
        NavigationLink(value: route) {
            VStack(alignment: .leading) {
                Image(systemName: symbol).font(.system(size: tileScale * 26, weight: .semibold))
                Spacer(minLength: 24)
                Text(title).font(.system(size: tileScale * 16, weight: .bold))
                Text(detail).font(.system(size: tileScale * 13)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: tileHeight, alignment: .leading)
            .background(LinearGradient(colors: colors, startPoint: UnitPoint(x: 0.34, y: 0), endPoint: UnitPoint(x: 0.66, y: 1)),
                        in: .rect(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.pressable)
    }
    #endif

    private func playlistRow(_ list: Playlist) -> some View {
        let listStats = stats[list.playlistId] ?? PlaylistStats()
        let total = listStats.seconds
        return HStack(spacing: 14) {
            Group {
                if let newest = listStats.newest {
                    VideoThumbnail(video: newest, cornerRadius: 12, showsDuration: false)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay { Image(systemName: "list.and.film").foregroundStyle(.muted) }
                }
            }
            .frame(width: rowThumbWidth, height: rowThumbHeight)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                Text("\(listStats.count)")
                    .font(rowBadgeFont)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: .rect(cornerRadius: 6, style: .continuous))
                    .padding(5)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(list.name).font(rowTitleFont).lineLimit(2)
                // "+" while some lengths are still being looked up: the total so far, not the whole.
                Text(videoCount(listStats.count) + (total > 0 ? " · " + playlistLength(total, more: listStats.unknownLengths > 0) : ""))
                    .font(rowDetailFont).foregroundStyle(.muted)
            }
            Spacer()
            #if !os(tvOS)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            #endif
        }
        .contentShape(Rectangle())
    }
}

/// A single toggle for the Apple TV detail page, where menus are less convenient.
struct WatchLaterButton: View {
    let video: VideoSummary
    @Environment(\.modelContext) private var context
    @Query(filter: PlaylistItem.inProfile) private var matches: [PlaylistItem]

    init(video: VideoSummary) {
        self.video = video
        let id = video.id, watchLater = Playlist.watchLaterId
        let profile = Profiles.currentId
        _matches = Query(filter: #Predicate<PlaylistItem> { $0.playlistId == watchLater && $0.videoId == id && $0.profileId == profile })
    }

    var body: some View {
        let saved = !matches.isEmpty
        Button { context.toggleWatchLater(video) } label: {
            Label(saved ? "Saved" : "Watch Later", systemImage: saved ? "checkmark" : "clock")
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: saved)
        }
    }
}

/// Like / Unlike as its own menu item (long-press menus), apart from Save and playlists.
struct LikeMenuItem: View {
    let video: VideoSummary
    @Environment(\.modelContext) private var context
    @Query(filter: PlaylistItem.inProfile) private var matches: [PlaylistItem]

    init(video: VideoSummary) {
        self.video = video
        let id = video.id, liked = Playlist.likedId
        let profile = Profiles.currentId
        _matches = Query(filter: #Predicate<PlaylistItem> { $0.playlistId == liked && $0.videoId == id && $0.profileId == profile })
    }

    var body: some View {
        Button(matches.isEmpty ? "Like" : "Unlike", systemImage: matches.isEmpty ? "hand.thumbsup" : "hand.thumbsup.slash") {
            context.toggleLike(video)
        }
    }
}

extension View {
    /// Imported videos come without lengths: filled in while this page is up, gently, so each
    /// playlist's total ("· 4 hr") appears and stays. (The saves refresh the pages' figures.)
    func fillsInPlaylistLengths(of playlist: String? = nil) -> some View {
        task {
            let profile = Profiles.currentId
            while !Task.isCancelled, await PlaylistLengths.catchUp(profile: profile, playlist: playlist) {
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// A playlist's total, the same wherever it's shown: "6 hr 48 min", "24 min". With "+" while some
/// lengths are still being looked up (imported videos arrive without one): the total so far.
func playlistLength(_ seconds: Int, more: Bool) -> String {
    let hours = seconds / 3600, minutes = (seconds % 3600) / 60
    let text = hours > 0 ? (minutes > 0 ? "\(hours) hr \(minutes) min" : "\(hours) hr") : "\(max(minutes, 1)) min"
    return more ? text + "+" : text
}
