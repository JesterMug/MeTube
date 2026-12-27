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
            appState.announce(saved ? "Removed from Watch Later" : "Saved to Watch Later")
        }
        Menu("Add to Playlist", systemImage: "text.badge.plus") {
            ForEach(playlists.filter { !$0.isBuiltIn }) { list in
                Button(list.name) {
                    context.add(video, to: list)
                    appState.announce("Added to \(list.name)")
                }
            }
            if playlists.contains(where: { !$0.isBuiltIn }) { Divider() }
            Button("New Playlist…", systemImage: "plus") { appState.requestNewPlaylist(adding: video) }
        }
        SharedPlaylistMenuItems(video: video)
        #if !os(macOS)
        // (The Mac drags rows. Liked Videos keeps the order things were liked in.)
        if let playlistContext, playlistContext != Playlist.likedId {
            Menu("Move in Playlist", systemImage: "arrow.up.arrow.down") {
                Button("To Top", systemImage: "arrow.up.to.line") { move(nil, in: playlistContext) }
                Button("Earlier", systemImage: "arrow.up") { move(-1, in: playlistContext) }
                Button("Later", systemImage: "arrow.down") { move(1, in: playlistContext) }
            }
        }
        #endif
        if let playlistContext, playlistContext != Playlist.likedId, playlistContext != Playlist.watchLaterId || !saved {
            Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                context.remove(video.id, from: playlistContext)
            }
        }
    }

    #if !os(macOS)
    private func move(_ places: Int?, in playlistId: String) {
        withAnimation(.soft) { context.move(video.id, in: playlistId, by: places) }
    }
    #endif
}

/// Where a list is scrolled to. (Apart from its page: only what shows it is drawn again as it changes.)
@MainActor @Observable
final class ListScroll {
    /// The heading's own name has gone under the bar.
    var isPastName = false
    @ObservationIgnored var isMoving = false
}

#if os(iOS)
/// iPhone: the list's name in the bar, once the heading's has scrolled away.
struct BarName: View {
    let name: String
    let scroll: ListScroll

    var body: some View {
        // (Beside four buttons there's little room: a short name shrinks to fit rather than losing its end.)
        Text(name).font(.headline).lineLimit(1).minimumScaleFactor(0.7).opacity(scroll.isPastName ? 1 : 0).animation(.easeOut(duration: 0.2), value: scroll.isPastName)
    }
}
#endif

/// Keeps the dial to what's left to watch, with nothing of its own to show.
private struct LaterWatched: View {
    let later: LaterFit
    var body: some View { Color.clear.onChange(of: WatchProgress.shared.byVideo) { _, now in later.watched(now) } }
}

/// One playlist (or Watch Later) as a grid, newest additions first.
struct PlaylistView: View {
    let playlistId: String
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @Query(filter: Playlist.inProfile) private var lists: [Playlist]
    @Query(filter: PlaylistItem.inProfile) private var items: [PlaylistItem]
    /// (Read straight from its store, and not in the page's own body on iPhone and iPad: a video playing moves it every
    /// half minute, and the whole page would be drawn again each time.)
    private var progress: [String: Double] { WatchProgress.shared.byVideo }
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var renaming = false
    @State private var newName = ""
    @State private var editingAbout = false
    @State private var pickingCover = false
    @State private var confirmRemoveCover = false
    @State private var confirmDelete = false
    @State private var confirmRemoveWatched = false
    @State private var confirmClear = false
    @State private var pickingForMe = false
    /// On screen, not covered by another page.
    @State private var isShowing = false
    /// Chosen in Pick for Me; played once the sheet has closed.
    @State private var pickedVideo: VideoSummary?
    @State private var query = ""
    /// Watch Later's dial, and what fits.
    @State private var later = LaterFit()
    /// Its videos, how many there are and how long they last: read when the list changes, not on each redraw. A list can
    /// hold a thousand, each read from its encrypted fields.
    @State private var summaries: [VideoSummary] = []
    @State private var countLine: String?
    @State private var scroll = ListScroll()
    /// The ones that fit in the time on the dial, once it has come to rest (nil with any length).
    private var fitting: Set<String>? { later.settled }
    @State private var rereading: Task<Void, Never>?
    #if !os(tvOS)
    /// How much of the heading there's room for: all of it, all of it smaller, or no pictures beside the dial.
    private enum HeadingRoom { case full, tight, least }
    @State private var headingRoom = HeadingRoom.full
    private var isTight: Bool { headingRoom != .full }
    #endif
    @State private var isSharing = false
    @State private var confirmShare = false
    @State private var sharingFailed = false
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    /// Bumped as a video is removed or moved by a swipe: a tap of feedback.
    @State private var swiped = 0
    #endif
    #if os(macOS)
    /// The Mac shows a playlist as a table (sortable, many at once) or as a grid of pictures.
    @State private var tableSetting = Self.showsTableSetting
    private static let showsTableSetting = WatchedSetting("playlist.showsTable", default: true)
    private var showsTable: Bool { tableSetting.value }
    /// Videos picked to go, while that's being asked.
    @State private var doomed: [String] = []
    /// How many (still said as the question closes).
    @State private var doomedCount = 0
    @State private var tableSelection: Set<String> = []
    @State private var sortOrder: [KeyPathComparator<PlaylistRow>] = []
    /// The table's rows, built when what they show changes (the list, lengths, progress, the search,
    /// the sort), not on every redraw: Watch Later can hold a thousand videos, each read from its
    /// encrypted fields, and building them all each time kept the Mac busy while a video played.
    @State private var builtRows: [PlaylistRow] = []
    @State private var rowsRebuild: Task<Void, Never>?
    #endif

    private var canShare: Bool {
        #if DEBUG
        // (A simulator has no iCloud: the question can still be looked at, and sharing then says it failed.)
        if DemoSample.isOn { return true }
        #endif
        return SharedPlaylists.shared.isAvailable
    }

    /// Makes a shared playlist of this one and goes to its page, which opens the sheet to invite people.
    /// Without a copy, this one goes: the shared one takes its place.
    private func share(_ playlist: Playlist, keepingCopy: Bool) {
        isSharing = true
        Task {
            do {
                let sharedId = try await SharedPlaylists.shared.share(playlist.name, about: playlist.about, cover: playlist.cover, items: items)
                // `isSharing` stays set from here: this page is on its way out, and the playlist
                // vanishing must not be taken for a deletion (which leaves the page its own way).
                // Only now that the shared one is safely made.
                if keepingCopy { isSharing = false } else { context.deletePlaylist(playlist) }
                #if !os(macOS)
                // (On the Mac this page is the sidebar's selection, which the link below changes;
                // dismissing there would close the window.)
                dismiss()
                #endif
                DeepLinkRouter.shared.open(.sharedPlaylist(id: sharedId))
            } catch {
                Log.library.error("sharing a playlist failed: \(error.logged, privacy: .public)")
                isSharing = false
                sharingFailed = true
            }
        }
    }

    /// A picture for the cover, or (nil) back to the one made from its videos.
    private func setCover(_ data: Data?) {
        guard let playlist, !playlist.isDeleted, playlist.modelContext != nil, data != playlist.cover else { return }
        let before = playlist.cover
        withAnimation(.soft) {
            playlist.cover = data
            playlist.updatedAt = .now
        }
        context.saveOrLog()
        appState.announce(data == nil ? "Cover Image Removed" : before == nil ? "Cover Image Added" : "Cover Image Changed") {
            guard !playlist.isDeleted, playlist.modelContext != nil else { return }
            withAnimation(.soft) {
                playlist.cover = before
                playlist.updatedAt = .now
            }
            context.saveOrLog()
        }
    }

    /// What the search leaves (everything, with nothing typed). Play and Shuffle still mean the whole list.
    private var shownItems: [PlaylistItem] {
        // (With nothing typed, nothing is read of any of them.)
        query.isEmpty ? items : items.filter { ListSearch.matches(query, title: $0.title, author: $0.author) }
    }

    init(playlistId: String) {
        self.playlistId = playlistId
        let profile = Profiles.currentId
        _lists = Query(filter: #Predicate<Playlist> { $0.playlistId == playlistId && $0.profileId == profile })
        _items = Query(filter: #Predicate<PlaylistItem> { $0.playlistId == playlistId && $0.profileId == profile }, sort: \.addedAt, order: .reverse)
    }

    private var playlist: Playlist? { lists.first }
    private var pageTitle: String { playlist?.name ?? (isWatchLater ? "Watch Later" : isLiked ? "Liked Videos" : "Playlist") }

    private var isWatchLater: Bool { playlistId == Playlist.watchLaterId }


    private func playPicked() {
        guard let video = pickedVideo else { return }
        pickedVideo = nil
        DeepLinkRouter.shared.open(.video(id: video.id, title: video.title))
    }
    private var isLiked: Bool { playlistId == Playlist.likedId }

    /// Reads it again once a burst of saves has settled.
    private func reread(after delay: Duration) {
        rereading?.cancel()
        rereading = Task {
            try? await Task.sleep(for: delay)
            // (Lengths being filled in and iCloud's changes can wait for the list to stop, but not for ever.)
            for _ in 0..<40 where scroll.isMoving && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(150)) }
            if !Task.isCancelled { read() }
        }
    }

    /// The whole list, read now.
    @discardableResult private func read() -> [VideoSummary] {
        rereading?.cancel()
        let videos = items.map(\.summary)
        summaries = videos
        countLine = wholeLine
        if isWatchLater { later.load(items.compactMap { item in Incoming.length(item.lengthSeconds).flatMap { $0 > 0 ? .init(id: item.videoId, title: item.title, seconds: $0) : nil } }, progress: progress) }
        return videos
    }

    /// What Play plays: what fits, or the shortest where nothing does, or everything.
    private var chosenVideos: [VideoSummary] { items.filter { later.plays($0.videoId) }.map(\.summary) }

    /// Its videos as already read (or read now, in the moment before that).
    private var readVideos: [VideoSummary] { summaries.count == items.count ? summaries : items.map(\.summary) }

    /// The ones that fit first, and the rest after them, dimmed.
    private var listed: [PlaylistItem] {
        guard let fitting else { return shownItems }
        let shown = shownItems
        return shown.filter { fitting.contains($0.videoId) } + shown.filter { !fitting.contains($0.videoId) }
    }

    /// The same from the copies already read.
    private var listedVideos: [VideoSummary] {
        let shown = query.isEmpty ? readVideos : readVideos.filter { ListSearch.matches(query, title: $0.title, author: $0.author) }
        guard let fitting else { return shown }
        return shown.filter { fitting.contains($0.id) } + shown.filter { !fitting.contains($0.id) }
    }

    /// Plays what's chosen from the top, or shuffled.
    private func play(shuffled: Bool) {
        let name = context.playable(playlistId).name
        let chosen = chosenVideos
        guard let first = PlayQueue.shared.play(list: playlistId, name: name, videos: chosen, shuffled: shuffled, isPart: chosen.count < items.count) else { return }
        DeepLinkRouter.shared.open(.video(id: first.id, title: first.title))
    }

    #if !os(tvOS)
    private func heading(isCentred: Bool) -> some View {
        ListHeading(title: isLiked ? "Liked" : pageTitle, summary: isWatchLater ? "" : isLiked ? summaryLine : "Playlist · \(summaryLine)",
                    about: playlist?.about, isCentred: isCentred, isTight: isTight) {
            if isWatchLater {
                if isCentred || headingRoom != .least { LaterFan(later: later, videos: readVideos, width: isTight ? 140 : 220) }
            } else if !isLiked {
                CoverButton(videos: items.prefix(4).map(\.summary), image: playlist?.cover, size: isCentred ? Self.phoneCover : headingRoom == .full ? 240 : headingRoom == .tight ? 212 : 176) { pickingCover = true }
            }
        } line: {
            if isWatchLater { LaterLine(later: later, whole: summaryLine).font(.subheadline.monospacedDigit()).foregroundStyle(.muted) }
        } buttons: {
            ListButtons {
                Button { play(shuffled: false) } label: { LaterPlayTitle(later: later).fixedSize().frame(maxWidth: isCentred ? .infinity : nil) }
            } more: {
                Button("Shuffle", systemImage: "shuffle") { play(shuffled: true) }.help("Play them in any order")
                if !isCentred { PlaylistDownloadButton(playlistId: playlistId, videos: readVideos) }
                if isWatchLater {
                    Button("Pick for Me", systemImage: "wand.and.stars") { pickingForMe = true }
                        .help(AppleIntelligence.isReady ? "Something that fits your time and your mood" : "Something that fits the time you have")
                }
                #if os(macOS)
                optionsMenu.help("More for this list")
                #endif
            }
        }
    }

    /// iPhone's: as large as leaves the name, Play and the first videos on the screen with it.
    static let phoneCover: CGFloat = 248

    private func dial(size: CGFloat) -> some View {
        VStack(spacing: 8) {
            Text("How long have you got?").font(.subheadline.weight(.semibold)).foregroundStyle(.muted).multilineTextAlignment(.center).accessibilityHidden(true)
            LaterDial(later: later, size: size)
        }
    }

    private func laterStrip(height: CGFloat) -> some View {
        LaterStrip(later: later, height: height) { video in
            withAnimation(.click) { later.turn(to: min(DialStep.most, max(DialStep.minutes, Int((Double(video.seconds) / 300).rounded(.up)) * DialStep.minutes))) }
            later.settle()
        }
    }

    /// The heading beside the dial, then the strip under them (the Mac and iPad).
    private var wideHeading: some View {
        VStack(alignment: .leading, spacing: isTight ? 14 : 22) {
            HStack(spacing: 28) {
                heading(isCentred: false)
                if isWatchLater, !later.videos.isEmpty { dial(size: isTight ? 150 : 232) }
            }
            if isWatchLater { laterStrip(height: isTight ? 40 : 62) }
        }
    }
    #endif
    private var watchedIds: Set<String> { Set(progress.filter { Watched.isFinished(progress: $0.value, length: nil) }.keys) }

    var body: some View {
        Group {
            if items.isEmpty {
                EmptyPage(isWatchLater ? "Nothing Saved Yet" : isLiked ? "No Liked Videos" : "No Videos Yet",
                          symbol: isWatchLater ? "clock" : isLiked ? "hand.thumbsup" : "list.and.film",
                          isWatchLater ? "Save videos from their menu to watch them later."
                              : isLiked ? "Like a video and it's kept here, on all your devices."
                              : "Add videos from their menu with Add to Playlist.") {
                    #if os(tvOS)
                    if !isWatchLater, !isLiked { optionsMenu.actionButtonStyle() }
                    #else
                    FindSomethingButton()
                    #endif
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                #if os(iOS)
                // (An iPad puts its videos in order as a list: rows can be dragged and removed there.)
                if sizeClass == .compact || editMode.isEditing { phoneList } else { padPage.toolbar { editButton }.namesItself() }
                #elseif os(macOS)
                if showsTable { macTable } else { gridPage }
                #else
                tvPage
                #endif
            }
        }
        .environment(\.playlistContext, playlistId)
        .fillsInPlaylistLengths(of: playlistId)
        #if !os(tvOS)
        .onGeometryChange(for: HeadingRoom.self) { space in
            space.size.width < 790 ? .least : space.size.width < 980 || space.size.height < 600 ? .tight : .full
        } action: { headingRoom = $0 }
        #endif
        .onAppear { if summaries.isEmpty { read() } else { reread(after: .milliseconds(100)) } }
        // (Which videos and in what order, told without reading any of them.)
        .onChange(of: items.map(ObjectIdentifier.init)) {
            let videos = read()
            // A video opened from this page plays the playlist from there. (Changes to a playlist while
            // it plays are followed from the root view, whether or not its page is open.)
            PlayQueue.shared.browsedPlaylistChanged(playlistId: playlistId, name: pageTitle, videos: videos)
        }
        // What's been watched to its end isn't offered by the dial any more.
        .background { if isWatchLater { LaterWatched(later: later) } }
        .onReceive(NotificationCenter.libraryShapeChanged) { reread(after: .milliseconds(400)) }
        .onDisappear { rereading?.cancel(); scroll.isMoving = false }
        #if DEBUG
        .task { if isWatchLater { DemoLaunch.turnDial { later.turn(to: $0) } } }
        #if os(iOS)
        .task { DemoLaunch.scrollList() }
        #endif
        #endif
        // Asked for from Control Center: opened by the Watch Later page on screen (as it appears, or
        // at once if it's already there), never by one covered by another page.
        .onPageShowing { showing in
            isShowing = showing
            guard showing else { return PlayQueue.shared.stopBrowsing(playlistId) }
            PlayQueue.shared.browse(playlistId: playlistId, name: pageTitle, videos: readVideos)
            if isWatchLater, DeepLinkRouter.shared.takePickForMe(), !items.isEmpty { pickingForMe = true }
        }
        .onChange(of: DeepLinkRouter.shared.pickForMeRequests) {
            // (With nothing saved, the page's own message says so instead.)
            if isShowing, isWatchLater, DeepLinkRouter.shared.takePickForMe(), !items.isEmpty { pickingForMe = true }
        }
        .sheet(isPresented: $pickingForMe, onDismiss: playPicked) {
            PickForMeView { pickedVideo = $0 }
        }
        // Watch Later and Liked are sidebar pages on Apple TV (the pill names them); a playlist opened
        // from Playlists keeps its name.
        // (Apple TV: the page has its own heading, except with nothing in it.)
        .navigationTitle(items.isEmpty && !isWatchLater && !isLiked ? pageTitle : tvUntitled(pageTitle))
        .houseLights(.list(cover: playlist?.cover, first: items.first?.videoId))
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
        .listSearch($query, in: pageTitle)
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .primaryAction) {
                Picker("View", selection: $tableSetting.value.animation(.press)) {
                    Label("As List", systemImage: "list.bullet").tag(true)
                    Label("As Pictures", systemImage: "square.grid.2x2").tag(false)
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .help("As a list, or as pictures")
                .disabled(items.isEmpty)
            }
            #endif
            #if os(iOS)
            ToolbarItemGroup(placement: .primaryAction) {
                // (Beside Play on iPad.)
                if !items.isEmpty, sizeClass == .compact { PlaylistDownloadButton(playlistId: playlistId, videos: readVideos, inToolbar: true) }
                optionsMenu
            }
            #elseif os(macOS)
            // (Beside Play, with something in the list.)
            if items.isEmpty { ToolbarItem(placement: .primaryAction) { optionsMenu } }
            #endif
        }
        #if os(macOS)
        .namesItself(!items.isEmpty)
        #endif
        #if os(tvOS)
        // Full screen, as the other editors on Apple TV: a sheet there is too narrow for its title.
        .fullScreenCover(isPresented: $editingAbout) {
            if let playlist {
                PlaylistAboutEditor(playlist: playlist)
                    .frame(maxWidth: 1100)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.ultraThickMaterial)
            }
        }
        #else
        .sheet(isPresented: $editingAbout) {
            if let playlist { PlaylistAboutEditor(playlist: playlist) }
        }
        #endif
        #if os(tvOS)
        .fullScreenCover(isPresented: $pickingCover) {
            TVCoverChooser(name: pageTitle, videos: items.prefix(4).map(\.summary), current: playlist?.cover) { setCover($0) }
        }
        #else
        .coverChoosing(isPresented: $pickingCover, videos: items.map(\.summary), current: playlist?.cover) { setCover($0) }
        #endif
        #if DEBUG
        .task { if CommandLine.arguments.contains("--demo-edit-about"), playlist != nil { editingAbout = true } }
        #endif
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                guard let playlist, !name.isEmpty, name != playlist.name else { return }
                playlist.name = name
                playlist.updatedAt = .now
                context.saveOrLog()
                appState.announce("Playlist Renamed")
            }
        }
    }

    /// Rename, delete and the rest. In the bar above the page, except on Apple TV: focus can't get up to
    /// a bar from Play All, so there it's in the same row.
    private var optionsMenu: some View {
        Menu {
            Button("Add All to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") {
                for item in items { PlayQueue.shared.add(item.summary) }
                appState.announce(items.count == 1 ? "1 Video Queued" : "\(items.count) Videos Queued")
            }
            .disabled(items.isEmpty)
            #if !os(tvOS)
            // (Left out rather than dimmed: a menu within a menu is drawn as if it were available.)
            if !items.isEmpty {
                Menu("Download All", systemImage: "arrow.down.circle") {
                    ForEach(DownloadManager.heights, id: \.self) { height in
                        Button { DownloadManager.shared.download(all: items.map(\.summary), height: height, group: playlistId) } label: {
                            Text(verbatim: "\(height)p")
                        }
                    }
                    // A playlist of music, as music.
                    Button("Audio Only", systemImage: "music.note") {
                        DownloadManager.shared.download(all: items.map(\.summary), height: DownloadManager.audio, group: playlistId)
                    }
                }
            }
            #endif
            Divider()
            // (Not for Liked Videos: a like says you enjoyed it, and watching it doesn't take that back.)
            if !isLiked {
                Button("Remove Watched Videos…", systemImage: "checkmark.circle") { confirmRemoveWatched = true }
                    .disabled(items.isEmpty)
            }
            if isWatchLater {
                Button("Clear Watch Later…", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .disabled(items.isEmpty)
            }
            if !isWatchLater, !isLiked, let playlist {
                #if !os(tvOS)
                Button("Share Playlist…", systemImage: "person.crop.circle.badge.plus") { confirmShare = true }
                    .disabled(isSharing || !canShare)
                #endif
                Button("Rename…", systemImage: "pencil") { newName = playlist.name; renaming = true }
                Button(playlist.about == nil ? "Add Description…" : "Edit Description…", systemImage: "text.alignleft") { editingAbout = true }
                Button(playlist.cover == nil ? "Choose Cover Image…" : "Change Cover Image…", systemImage: "photo") { pickingCover = true }
                if playlist.cover != nil {
                    Button("Remove Cover Image…", systemImage: "trash", role: .destructive) { confirmRemoveCover = true }
                }
                Button("Delete Playlist…", systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
        } label: {
            Label("Playlist Options", systemImage: "ellipsis")
        }
        // Asked from the button that opened the menu, so each question appears beside it
        // rather than at the bottom of the page.
        .confirmationDialog("Remove the cover image?", isPresented: $confirmRemoveCover, titleVisibility: .visible) {
            Button("Remove Cover Image", role: .destructive) { setCover(nil) }
        } message: {
            Text("The cover goes back to the playlist's videos, on all your devices.")
        }
        .confirmationDialog("Delete “\(playlist?.name ?? "")”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                guard let playlist else { return }
                context.deletePlaylist(playlist)
                appState.announce("Playlist Deleted")
            }
        } message: {
            Text("Only this list is removed, on all your devices. The videos stay on YouTube.")
        }
        #if !os(tvOS)
        .confirmationDialog("Share “\(playlist?.name ?? "")”?", isPresented: $confirmShare, titleVisibility: .visible) {
            Button("Share and Keep a Copy") { if let playlist { share(playlist, keepingCopy: true) } }
            Button("Share Without a Copy") { if let playlist { share(playlist, keepingCopy: false) } }
        } message: {
            Text("Everyone you share it with sees its videos, description and cover. Keep a copy to have your own as well, which only you change.")
        }
        #endif
        .confirmationDialog("Clear Watch Later?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Remove All \(items.count) Videos", role: .destructive) {
                withAnimation(.soft) { for item in items { context.delete(item) } }
                context.saveOrLog()
                appState.announce("Watch Later Cleared")
            }
        } message: {
            Text("This removes them on all your devices.")
        }
        .confirmationDialog("Remove videos you've finished?", isPresented: $confirmRemoveWatched, titleVisibility: .visible) {
            Button("Remove Watched Videos", role: .destructive) {
                let watched = items.filter { watchedIds.contains($0.videoId) }
                withAnimation(.soft) { for item in watched { context.delete(item) } }
                context.saveOrLog()
                appState.announce(watched.isEmpty ? "Nothing Watched to Remove"
                                  : watched.count == 1 ? "1 Watched Video Removed" : "\(watched.count) Watched Videos Removed")
            }
        }
    }

    #if os(tvOS)
    /// Watch Later has its dial. The rest have their cover and buttons on the left and their videos on the right.
    @ViewBuilder private var tvPage: some View {
        if isWatchLater {
            TVLaterPage(later: later, all: readVideos, summary: summaryLine, videos: listedVideos, progress: progress, play: { play(shuffled: $0) }, pick: { pickingForMe = true }) { optionsMenu }
        } else {
            TVSidePage {
                TVSideArt(side: 420) { PlaylistCover(videos: items.prefix(4).map(\.summary), image: playlist?.cover, corner: 51).frame(width: $0, height: $0) }
                    .shadow(color: .black.opacity(0.45), radius: 50, y: 28)
                    .padding(.bottom, 20)
                TVSideTitle(title: isLiked ? "Liked" : pageTitle, detail: summaryLine, about: playlist?.about)
                TVButtonRow {
                    Button { play(shuffled: false) } label: { Label("Play All", systemImage: "play.fill").lineLimit(1).fixedSize() }
                        .actionButtonStyle(prominent: .metubeRed)
                        .startsHere()
                    Button { play(shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle").lineLimit(1).fixedSize() }
                        .actionButtonStyle()
                    optionsMenu.buttonStyle(TVActionButtonStyle(round: true))
                }
                .padding(.top, 14)
            } list: {
                ForEach(listedVideos) { video in TVVideoRow(video: video, progress: progress[video.id]) }
            }
        }
    }
    #else
    private var gridPage: some View {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        wideHeading.padding(.bottom, 8)
                        let videos = listedVideos
                        if videos.isEmpty {
                            ContentUnavailableView.search(text: query).frame(maxWidth: .infinity, minHeight: 240)
                        } else {
                            VideoGrid(videos: videos, lit: fitting)
                        }
                    }
                    .padding(.horizontal, Layout.sidePadding).padding(.vertical, Layout.pagePadding)
                }
                .onScrollPhaseChange { _, phase in scroll.isMoving = phase != .idle }
    }
    #endif

    #if os(macOS)
    /// The cover, the name and the buttons, then the videos as a table: double-click (or Return) plays
    /// from that video on, the columns sort, and the menu acts on every selected video.
    private var macTable: some View {
        VStack(spacing: 0) {
            wideHeading
                .padding(.horizontal, Layout.sidePadding)
                .padding(.top, 8)
                .padding(.bottom, 14)
            // (Before the first build has landed, the rows are built here once.)
            let rows = builtRows.isEmpty && !items.isEmpty ? macRows : builtRows
            Table(of: PlaylistRow.self, selection: $tableSelection, sortOrder: $sortOrder) {
                TableColumn("#", value: \.position) { row in
                    Text(row.position.formatted())
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.muted)
                }
                .width(min: 28, ideal: 36, max: 52)
                TableColumn("Title", value: \.title) { row in
                    HStack(spacing: 12) {
                        VideoThumbnail(video: row.summary, progress: row.progress, cornerRadius: Corner.small, maxPixels: 220)
                            .frame(width: 88)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title).lineLimit(2)
                            if let state = row.state {
                                Text(state).font(.caption).foregroundStyle(.muted)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .opacity(fitting?.contains(row.id) == false ? 0.4 : 1)
                }
                .width(min: 260, ideal: 460)
                TableColumn("Channel", value: \.channel) { row in
                    Text(row.channel).foregroundStyle(.muted).lineLimit(1)
                }
                .width(min: 100, ideal: 170)
                TableColumn("Length", value: \.length) { row in
                    Text(row.length > 0 ? formatDuration(row.length) : "–")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.muted)
                }
                .width(min: 56, ideal: 70, max: 90)
                TableColumn("Added", value: \.added) { row in
                    Text(Self.addedText(row.added)).foregroundStyle(.muted).lineLimit(1)
                }
                .width(min: 70, ideal: 96, max: 130)
            } rows: {
                // Each row drags as its YouTube link (so it can go to Messages or a browser too); dropped
                // between rows of this list, it moves there.
                ForEach(rows) { row in
                    TableRow(row).draggable(row.summary.watchURL)
                }
                .dropDestination(for: URL.self) { index, urls in
                    reorder(urls.compactMap(Self.videoId(in:)), toRow: index, of: rows)
                }
            }
            .tableStyle(.inset)
            .alternatingRowBackgrounds(.disabled)
            .contextMenu(forSelectionType: String.self) { ids in
                tableMenu(for: ids)
            } primaryAction: { ids in
                if let id = Self.firstPicked(ids, in: rows.map(\.id)), let item = items.first(where: { $0.videoId == id }) {
                    DeepLinkRouter.shared.open(.video(id: item.videoId, title: item.title))
                }
            }
            .onDeleteCommand(perform: isLiked ? nil : { askToRemove(items.filter { tableSelection.contains($0.videoId) }) })
            .confirmationDialog("Remove \(videoCount(doomedCount)) from “\(pageTitle)”?",
                                isPresented: Binding(get: { !doomed.isEmpty }, set: { if !$0 { doomed = [] } }), titleVisibility: .visible) {
                Button("Remove \(doomedCount)", role: .destructive) { removeDoomed() }
            } message: {
                Text("They're removed from this playlist on all your devices.")
            }
            .overlay {
                if rows.isEmpty { ContentUnavailableView.search(text: query) }
            }
        }
        .onAppear { rebuildRows() }
        .onChange(of: query) { rebuildRows() }
        .onChange(of: sortOrder) { rebuildRows() }
        .onChange(of: progress) { followProgress() }
        .onChange(of: items.map(ObjectIdentifier.init)) { rebuildRows() }
        // Saves (a video added or moved, lengths filled in, iCloud) arrive in bursts: once they settle.
        // (The place a playing video is at isn't one of them: its bar follows `progress`.)
        .onReceive(NotificationCenter.libraryShapeChanged) { rebuildRows(after: .milliseconds(400)) }
        .onDisappear { rowsRebuild?.cancel() }
    }

    /// The selected videos (or the one clicked): play, queue, move up, remove.
    @ViewBuilder private func tableMenu(for ids: Set<String>) -> some View {
        let chosen = items.filter { ids.contains($0.videoId) }
        if chosen.count == 1, let item = chosen.first {
            Button("Play", systemImage: "play.fill") { DeepLinkRouter.shared.open(.video(id: item.videoId, title: item.title)) }
            VideoContextMenu(video: item.summary)
            if !isLiked {
                Divider()
                Button("Move to Top", systemImage: "arrow.up.to.line") { moveToTop(chosen) }
                    .disabled(items.first?.videoId == item.videoId)
            }
        } else if !chosen.isEmpty {
            // Next and the queue only mean something while a video is playing or paused.
            if NowPlaying.shared.model != nil {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    for item in chosen.reversed() { PlayQueue.shared.playNext(item.summary) }
                }
                Button("Add \(chosen.count) to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") {
                    for item in chosen { PlayQueue.shared.add(item.summary) }
                }
            }
            if !isLiked {
                Divider()
                Button("Move to Top", systemImage: "arrow.up.to.line") { moveToTop(chosen) }
                Button("Remove \(chosen.count) Videos…", systemImage: "minus.circle", role: .destructive) { askToRemove(chosen) }
            }
        }
    }

    /// The rows, in the list's own order (newest first) or the order a column was sorted by.
    private var macRows: [PlaylistRow] {
        let progress = progress
        var rows = shownItems.enumerated().map { offset, item in
            PlaylistRow(item: item, position: offset + 1, progress: progress[item.videoId])
        }
        if !sortOrder.isEmpty { rows.sort(using: sortOrder) }
        return rows
    }

    /// Builds the rows again (at once, or after saves have settled for a moment: they come in bursts).
    private func rebuildRows(after delay: Duration = .zero) {
        rowsRebuild?.cancel()
        rowsRebuild = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            builtRows = macRows
        }
    }

    /// Only the rows whose videos moved on.
    private func followProgress() {
        let progress = progress
        var rows = builtRows
        for (index, row) in builtRows.enumerated() where row.progress != progress[row.id] && !row.item.isDeleted && row.item.modelContext != nil {
            rows[index] = PlaylistRow(item: row.item, position: row.position, progress: progress[row.id])
        }
        builtRows = rows
    }

    /// The video a dragged link is to, if it's a YouTube watch link.
    private static func videoId(in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
    }

    /// Moves the dropped videos (those of this list; a link from elsewhere is left alone) to just before
    /// the row they were dropped on, in the order they're shown. The list is newest first, so they take
    /// dates between their new neighbours'. Liked Videos keeps the order things were liked in.
    private func reorder(_ ids: [String], toRow index: Int, of rows: [PlaylistRow]) {
        guard !isLiked else { return }
        let dropped = Set(ids)
        let moving = rows.map(\.item).filter { dropped.contains($0.videoId) }
        guard !moving.isEmpty else { return }
        // Placed before the first row at the drop that isn't moving, else after the last one above it.
        let order = items.filter { !dropped.contains($0.videoId) }
        let before = rows.dropFirst(index).first { !dropped.contains($0.id) }
        let after = rows.prefix(index).last { !dropped.contains($0.id) }
        let at: Int
        if let before, let position = order.firstIndex(where: { $0.videoId == before.id }) {
            at = position
        } else if let after, let position = order.firstIndex(where: { $0.videoId == after.id }) {
            at = position + 1
        } else {
            at = 0
        }
        withAnimation(.soft) {
            PlaylistOrder.place(moving, at: at, among: order)
            playlist?.updatedAt = .now
            context.saveOrLog()
            // Moved by hand: the list shows in its own order again.
            sortOrder = []
        }
        tableSelection = Set(moving.map(\.videoId))
    }

    /// Return on several rows plays the first of them, as they're listed.
    static func firstPicked(_ ids: Set<String>, in shown: [String]) -> String? { shown.first { ids.contains($0) } }

    /// One goes at once. Several are asked about first, as in History.
    private func askToRemove(_ chosen: [PlaylistItem]) {
        if chosen.count > 1 { doomedCount = chosen.count; doomed = chosen.map(\.videoId) } else { remove(chosen) }
    }

    private func removeDoomed() {
        let ids = Set(doomed)
        doomed = []
        let chosen = items.filter { ids.contains($0.videoId) }
        guard !chosen.isEmpty else { return }
        remove(chosen)
        appState.announce("\(videoCount(chosen.count)) Removed")
    }

    private func remove(_ chosen: [PlaylistItem]) {
        guard !chosen.isEmpty else { return }
        // All at once, saved once (each on its own was a save, a redraw of everything and an upload apiece).
        let ids = chosen.map(\.videoId)
        withAnimation(.soft) {
            for item in chosen where !item.isDeleted { context.delete(item) }
            context.playlist(playlistId)?.updatedAt = .now
            context.saveOrLog()
        }
        #if !os(tvOS)
        // Kept nowhere else now: out of Spotlight too.
        LibraryIndex.forget(videos: ids.filter { context.knownSummary(for: $0) == nil })
        #endif
        tableSelection.subtract(ids)
    }

    /// To the top of the list (where Play All starts), in the order they were chosen.
    private func moveToTop(_ chosen: [PlaylistItem]) {
        let now = Date.now
        withAnimation(.soft) {
            for (offset, item) in chosen.enumerated() { item.addedAt = now.addingTimeInterval(-Double(offset) * 0.01) }
            playlist?.updatedAt = .now
            context.saveOrLog()
        }
        sortOrder = []
    }

    /// "Today", "Yesterday", the weekday this week, else the date.
    private static func addedText(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if date > .now.addingTimeInterval(-6 * 86_400) { return date.formatted(.dateTime.weekday(.wide)) }
        let sameYear = calendar.isDate(date, equalTo: .now, toGranularity: .year)
        return sameYear ? date.formatted(.dateTime.day().month(.abbreviated)) : date.formatted(.dateTime.day().month(.abbreviated).year())
    }
    #endif

    #if os(iOS)
    /// Removing, moving and reordering are for playlists of your own and Watch Later, with nothing
    /// typed in the search (Liked Videos follows what you've liked).
    private var canEdit: Bool { !isLiked && query.isEmpty && fitting == nil }

    /// iPhone: the cover, name and Play and Shuffle centred at the top, then the videos as rows you can
    /// swipe (Play Next one way; Remove and To Top the other) and, with Edit, drag into order.
    private var phoneList: some View {
        List {
            phoneHeader
                .listRowInsets(EdgeInsets(top: 4, leading: Layout.pagePadding, bottom: 14, trailing: Layout.pagePadding))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            if shownItems.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(listed) { item in
                    RelatedRow(video: item.summary, pictureWidth: 152)
                        .opacity(fitting?.contains(item.videoId) == false ? 0.4 : 1)
                        .listRowInsets(EdgeInsets(top: 7, leading: Layout.pagePadding, bottom: 7, trailing: Layout.pagePadding))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .leading) {
                            // Only while something is playing or paused: with nothing, there's no next.
                            if NowPlaying.shared.model != nil {
                                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                                    PlayQueue.shared.playNext(item.summary)
                                }
                                .tint(.indigo)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            if !isLiked {
                                Button("Remove", systemImage: "trash", role: .destructive) { remove(item) }
                                    .tint(.red)
                                if canEdit, item.persistentModelID != items.first?.persistentModelID {
                                    Button("To Top", systemImage: "arrow.up.to.line") { moveToTop(item) }
                                        .tint(.orange)
                                }
                            }
                        }
                }
                .onDelete(perform: canEdit ? { offsets in offsets.map { shownItems[$0] }.forEach(remove) } : nil)
                .onMove(perform: canEdit ? move : nil)
            }
        }
        .listStyle(.plain)
        .navigationLinkIndicatorVisibility(.hidden)
        .environment(\.editMode, $editMode)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 250 } action: { _, past in scroll.isPastName = past }
        .onScrollPhaseChange { _, phase in scroll.isMoving = phase != .idle }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { BarName(name: pageTitle, scroll: scroll) }
            editButton
        }
        .onChange(of: canEdit) { _, can in if !can { editMode = .inactive } }
        .feels(.tap, trigger: swiped)
    }

    @ToolbarContentBuilder private var editButton: some ToolbarContent {
        if canEdit {
            ToolbarItem(placement: .topBarTrailing) {
                Button(editMode.isEditing ? "Done" : "Edit") {
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                }
                .fontWeight(editMode.isEditing ? .semibold : .regular)
            }
        }
    }

    private var phoneHeader: some View {
        VStack(spacing: isWatchLater ? 14 : 22) {
            if isWatchLater {
                // The dial leads: what it chooses is what Play plays.
                LaterFan(later: later, videos: readVideos, width: 164)
                VStack(spacing: 4) {
                    Text(pageTitle).font(.largeTitle.weight(.bold)).tracking(-0.8).accessibilityAddTraits(.isHeader)
                    LaterLine(later: later, whole: summaryLine).font(.subheadline.monospacedDigit()).foregroundStyle(.muted)
                }
                if !later.videos.isEmpty { dial(size: 224) }
                laterStrip(height: 40)
                watchLaterButtons
            } else {
                heading(isCentred: true)
            }
        }
        .frame(maxWidth: .infinity)
        .buttonStyle(.borderless)
    }

    private var watchLaterButtons: some View {
        ListButtons {
            Button { play(shuffled: false) } label: { LaterPlayTitle(later: later).frame(maxWidth: .infinity) }
        } more: {
            Button("Shuffle", systemImage: "shuffle") { play(shuffled: true) }
            Button("Pick for Me", systemImage: "wand.and.stars") { pickingForMe = true }
        }
    }

    /// iPad: a playlist's cover and buttons stay at the side while its videos scroll. Watch Later, Liked, and any list
    /// in a narrow window: the heading over the pictures.
    private var padPage: some View {
        GeometryReader { space in
            if isWatchLater || isLiked || space.size.width < 900 {
                gridPage
            } else {
                HStack(alignment: .top, spacing: 28) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            CoverButton(videos: items.prefix(4).map(\.summary), image: playlist?.cover, size: 320) { pickingCover = true }
                            sideHeading
                        }
                        .padding(.vertical, Layout.pagePadding)
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: 320)
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            if listedVideos.isEmpty { ContentUnavailableView.search(text: query).frame(minHeight: 240) }
                            ForEach(listedVideos.enumerated(), id: \.element.id) { place, video in
                                ListRow(video: video, place: place + 1)
                            }
                        }
                        .padding(.vertical, Layout.pagePadding)
                    }
                }
                .padding(.leading, Layout.pagePadding + 12).padding(.trailing, Layout.pagePadding)
            }
        }
    }

    private var sideHeading: some View {
        ListHeading(title: pageTitle, summary: "Playlist · \(summaryLine)", about: playlist?.about) { EmptyView() } line: { EmptyView() } buttons: {
            ListButtons {
                Button { play(shuffled: false) } label: { Label("Play All", systemImage: "play.fill").lineLimit(1).frame(maxWidth: .infinity) }
            } more: {
                Button("Shuffle", systemImage: "shuffle") { play(shuffled: true) }
                PlaylistDownloadButton(playlistId: playlistId, videos: readVideos)
            }
        }
    }

    private func remove(_ item: PlaylistItem) {
        withAnimation(.soft) { context.remove(item.videoId, from: playlistId) }
        swiped += 1
    }

    /// To the top of the list (which is also where Play starts): it counts as just added.
    private func moveToTop(_ item: PlaylistItem) {
        withAnimation(.soft) {
            item.addedAt = .now
            playlist?.updatedAt = .now
            context.saveOrLog()
        }
        swiped += 1
    }

    /// The list is newest first, so a moved video takes a date between its new neighbours'.
    private func move(from source: IndexSet, to destination: Int) {
        let moving = source.map { items[$0] }
        let rest = items.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        PlaylistOrder.place(moving, at: destination - source.count(where: { $0 < destination }), among: rest)
        playlist?.updatedAt = .now
        context.saveOrLog()
        swiped += 1
    }
    #endif

    private var summaryLine: String { countLine ?? wholeLine }

    private var wholeLine: String {
        let total = items.compactMap(\.lengthSeconds).totalLength
        let count = "\(items.count) video\(items.count == 1 ? "" : "s")"
        guard total > 0 else { return count }
        let lengthless = PlaylistLengths.withoutLength()
        return count + " · " + playlistLength(total, more: items.contains { $0.lengthSeconds == nil && !lengthless.contains($0.videoId) })
    }
}

/// Counts, lengths and artwork per playlist, worked out on the background worker (a library can hold
/// thousands of saved videos, and a page would otherwise re-read them all after every save).
@MainActor @Observable
final class PlaylistFacts {
    static let shared = PlaylistFacts()

    private(set) var stats: [String: PlaylistStats] = [:]
    private(set) var isRead = false
    @ObservationIgnored private var profile = ""

    func read() async {
        let now = Profiles.currentId
        if profile != now { (profile, stats, isRead) = (now, [:], false) }
        let new = await LibraryMaintenance.background().playlistStats(profile: now)
        guard !Task.isCancelled, profile == now else { return }
        if new != stats { stats = new }
        if !isRead { isRead = true }
    }

    /// The ones added to last (or made last, with nothing in them yet), newest first.
    static func latest(_ count: Int, of lists: [Playlist], stats: [String: PlaylistStats]) -> [Playlist] {
        let dated = lists.map { ($0, max($0.createdAt, stats[$0.playlistId]?.newestAt ?? .distantPast)) }
        return dated.sorted { $0.1 > $1.1 }.prefix(count).map(\.0)
    }

    #if !os(tvOS)
    /// A playlist's cover, its name, how many videos and how long.
    func tile(_ list: Playlist) -> PlaylistTile {
        let stats = stats[list.playlistId] ?? PlaylistStats(), total = stats.seconds
        // ("+" while some lengths are still being looked up: the total so far, not the whole.)
        return PlaylistTile(name: list.name, videos: stats.covers, cover: list.cover,
                            detail: videoCount(stats.count) + (total > 0 ? " · " + playlistLength(total, more: stats.unknownLengths > 0) : ""))
    }
    #endif
}

#if !os(tvOS)
/// Every playlist by name, from Library's heading: under their letters on iPhone once there are many.
struct AllPlaylistsView: View {
    @Environment(AppState.self) private var appState
    @Query(filter: Playlist.inProfile, sort: \Playlist.name) private var playlists: [Playlist]
    private let facts = PlaylistFacts.shared
    @State private var query = ""
    @State private var refresh: Task<Void, Never>?
    private static let top = "top"
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isTable: Bool { sizeClass == .compact }
    #else
    private let isTable = false
    #endif

    var body: some View {
        let all = playlists.filter { !$0.isBuiltIn }
        let shown = query.isEmpty ? all : all.filter { ListSearch.matches(query, title: $0.name, author: nil) }
        let sections = isTable && query.isEmpty && all.count > 20 ? Letters.sections(shown, by: \.name) : [("", shown)]
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if query.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Playlists").font(.largeTitle.weight(.bold)).tracking(-0.8).accessibilityAddTraits(.isHeader)
                            Text(all.count == 1 ? "1 playlist" : "\(all.count.formatted()) playlists").font(.subheadline.monospacedDigit()).foregroundStyle(.muted)
                        }
                        .id(Self.top)
                    }
                    ForEach(sections, id: \.0) { letter, lists in
                        VStack(alignment: .leading, spacing: 10) {
                            if !letter.isEmpty { Text(letter).font(.headline).foregroundStyle(.muted).padding(.leading, 12).accessibilityAddTraits(.isHeader) }
                            PlaylistWall(lists: lists, id: \.playlistId, route: { .playlist($0.playlistId) }, tile: facts.tile)
                        }
                        .id(letter)
                    }
                }
                // (What a search finds is seen from its first, wherever the page was.)
                .onChange(of: query) { proxy.scrollTo(query.isEmpty ? Self.top : "", anchor: .top) }
                .padding(.leading, Layout.sidePadding).padding(.trailing, sections.count > 4 ? 32 : Layout.sidePadding)
                .padding(.top, 4).padding(.bottom, Layout.pagePadding)
            }
            #if os(iOS)
            .overlay(alignment: .trailing) {
                if sections.count > 4 { LetterSlider(letters: sections.map(\.0)) { proxy.scrollTo($0, anchor: .top) }.padding(.trailing, 1) }
            }
            #endif
        }
        .overlay {
            if shown.isEmpty {
                if query.isEmpty { EmptyPage("No Playlists", symbol: "list.and.film", "Use Add to Playlist on any video, or start one here.") } else { ContentUnavailableView.search(text: query) }
            }
        }
        .navigationTitle("Playlists")
        .houseLights()
        .listSearch($query, in: "Playlists")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Playlist", systemImage: "plus") { appState.requestNewPlaylist(adding: nil) }.help("New Playlist")
            }
        }
        .namesItself(searching: !query.isEmpty)
        .task { await facts.read() }
        .onReceive(NotificationCenter.libraryShapeChanged) {
            // (Saves come in bursts: read once after each.)
            refresh?.cancel()
            refresh = Task { try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { await facts.read() } }
        }
    }
}
#endif

/// iPhone and iPad: Recap, then Watch Later, Liked, History and Downloads in one list, then playlists
/// (as covers, or a table on iPhone), the few added to last once there are many. The Mac and Apple TV list those in the sidebar, and this page is the playlists.
struct LibraryView: View {
    @Environment(AppState.self) private var appState
    @Query(filter: Playlist.inProfile, sort: \Playlist.name) private var playlists: [Playlist]
    private let facts = PlaylistFacts.shared
    private var stats: [String: PlaylistStats] { facts.stats }
    #if !os(tvOS)
    /// The last few watched, and when: from the same list as History's page, so the two never disagree. (Nil: not read yet.)
    @State private var recent: (videos: [VideoSummary], at: Date?)?
    #endif
    @State private var statsRefresh: Task<Void, Never>?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The tabs are along the top there, and the page names itself.
    private var isPad: Bool { sizeClass == .regular }
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                // Apple TV: Recap, Watch Later, Liked and History each have a place in the sidebar, so
                // this page is the playlists.
                #if os(iOS)
                if isPad { Text("Library").font(.largeTitle.weight(.bold)).tracking(-0.8).padding(.bottom, -10).accessibilityAddTraits(.isHeader) }
                #endif
                #if !os(tvOS)
                LibraryPlaces(watchLater: count(Playlist.watchLaterId), laterCovers: stats[Playlist.watchLaterId]?.covers ?? [],
                              liked: count(Playlist.likedId), likedCovers: stats[Playlist.likedId]?.covers ?? [],
                              recent: recent, downloads: downloadsDetail)
                #endif
                #if os(tvOS)
                tvPlaylists
                #else
                VStack(alignment: .leading, spacing: 14) {
                    let all = playlists.filter { !$0.isBuiltIn }, few = few(of: all)
                    HStack {
                        if few.count < all.count {
                            NavigationLink(value: Route.playlists) {
                                HStack(spacing: 4) {
                                    Text("Playlists").sectionTitle()
                                    Image(systemName: "chevron.forward").font(.title3.weight(.semibold)).foregroundStyle(.muted)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.pressable)
                            .accessibilityLabel("All \(all.count.formatted()) Playlists")
                            .accessibilityAddTraits(.isHeader)
                        } else {
                            Text("Playlists").sectionTitle()
                        }
                        if appState.importingPlaylist { ProgressView().padding(.leading, 6) }
                        Spacer()
                        Button("New Playlist", systemImage: "plus") { appState.requestNewPlaylist(adding: nil) }
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.semibold))
                            .actionButtonStyle()
                    }
                    if all.isEmpty {
                        Text("No playlists yet. Use Add to Playlist on any video, or New Playlist to start one or paste a YouTube playlist link.")
                            .foregroundStyle(.muted)
                            .padding(.vertical, 8)
                    }
                    PlaylistWall(lists: few, id: \.playlistId, route: { .playlist($0.playlistId) }, tile: facts.tile,
                                 all: few.count < all.count ? all.count : nil)
                        // (Which few isn't known until they've been read.)
                        .opacity(few.count == all.count || facts.isRead ? 1 : 0)
                        .animation(.soft, value: facts.isRead)
                }
                #endif
                SharedPlaylistRows()
            }
            .padding(.horizontal, Layout.sidePadding).padding(.vertical, Layout.pagePadding)
        }
        .navigationTitle("Library")
        .houseLights()
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)  // the tab bar already says where you are
        #endif
        #if os(iOS)
        .tabPageTitle()
        #endif
        .task { await refreshStats() }
        .task { await SharedPlaylists.shared.refresh() }
        .fillsInPlaylistLengths()
        .onReceive(NotificationCenter.libraryShapeChanged) { scheduleStatsRefresh() }
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: Route.settings) { Label("Settings", systemImage: "gearshape") }
            }
        }
        #endif
    }

    #if !os(tvOS)
    private var downloadsDetail: String {
        let downloads = DownloadManager.shared
        if downloads.activeCount > 0 { return "Downloading \(downloads.activeCount)" }
        let done = downloads.items.filter { $0.state == .finished }
        return done.isEmpty ? "Watch offline" : "\(done.count) · \(formatBytes(downloads.totalBytes))"
    }
    #endif

    private func count(_ id: String) -> Int { stats[id]?.count ?? 0 }

    private func refreshStats() async {
        let profile = Profiles.currentId
        await facts.read()
        #if !os(tvOS)
        let watched = await LibraryMaintenance.background().historyStart(profile: profile, limit: 24).days.flatMap(\.entries).filter(\.isLatest)
        #endif
        guard !Task.isCancelled else { return }
        #if !os(tvOS)
        let videos = watched.lazy.filter { !ShortVideos.contains($0.videoId) }.prefix(3).map(\.summary), at = watched.first?.at
        if recent == nil || recent?.videos != Array(videos) || recent?.at != at { recent = (Array(videos), at) }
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
    /// The ones added to last, newest first: hundreds of them would leave the end of the page out of reach.
    private func few(of all: [Playlist]) -> [Playlist] {
        #if os(iOS)
        let most = isPad ? 12 : 6
        guard all.count > most else { return all }
        return PlaylistFacts.latest(most, of: all, stats: stats)
        #else
        return all
        #endif
    }
    #endif

    #if os(tvOS)
    /// As covers, with the way to a new one after them.
    private var tvPlaylists: some View {
        VStack(alignment: .leading, spacing: 30) {
            if appState.importingPlaylist { ProgressView() }
            TVCoverRows(items: playlists.filter { !$0.isBuiltIn }) { list in
                    let listStats = stats[list.playlistId] ?? PlaylistStats(), total = listStats.seconds
                    // ("+" while some lengths are still being looked up: the total so far, not the whole.)
                    TVCoverTile(name: list.name, videos: listStats.covers, cover: list.cover, route: .playlist(list.playlistId),
                                detail: videoCount(listStats.count) + (total > 0 ? " · " + playlistLength(total, more: listStats.unknownLengths > 0) : ""))
                    .onScreenItem(playlist: list.playlistId)
            } last: {
                TVNewPlaylistTile { appState.requestNewPlaylist(adding: nil) }
            }
            if !playlists.contains(where: { !$0.isBuiltIn }) {
                Text("No playlists yet. Use Add to Playlist on any video, or New Playlist to start one or paste a YouTube playlist link.")
                    .foregroundStyle(.muted)
            }
        }
        .padding(.top, 20)
    }
    #endif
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
        #if os(iOS)
        .feels(.tap, trigger: saved)
        #endif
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
        Button(matches.isEmpty ? "Like" : "Unlike", systemImage: matches.isEmpty ? "hand.thumbsup" : "hand.thumbsup.fill") {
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

#if !os(tvOS)
/// A playlist's download button, beside Play All and Shuffle: downloads the videos one at a time from
/// the top, shows how far along that is as a ring, and cancels them all or one by one.
struct PlaylistDownloadButton: View {
    let playlistId: String
    let videos: [VideoSummary]
    /// In the bar over the page, which draws its own glass.
    var inToolbar = false
    private let downloads = DownloadManager.shared

    var body: some View {
        let ids = Set(videos.map(\.id))
        let mine = downloads.items.filter { ids.contains($0.id) }
        let pending = mine.filter { [.queued, .preparing, .downloading, .paused].contains($0.state) }
        let finished = mine.count { $0.state == .finished }
        let have = Set(mine.lazy.filter { $0.state != .failed }.map(\.id))
        let missing = videos.filter { !have.contains($0.id) }
        // This run: the ones still to come and the ones done.
        let total = pending.count + finished
        let done = Double(finished) + pending.reduce(0) { $0 + ($1.state == .queued ? 0 : $1.progress) }
        Menu {
            if pending.isEmpty {
                if missing.isEmpty {
                    Text(finished == 1 ? "Downloaded" : "All \(finished) Downloaded")
                } else {
                    Section(missing.count == videos.count ? "Download \(videoCount(missing.count))"
                                                          : "Download the Other \(videoCount(missing.count))") {
                        ForEach(DownloadManager.heights, id: \.self) { height in
                            Button { start(missing, height: height) } label: { Text(verbatim: "\(height)p") }
                        }
                        Button("Audio Only", systemImage: "music.note") { start(missing, height: DownloadManager.audio) }
                    }
                }
            } else {
                Section("\(finished) of \(total) Downloaded") {
                    Button("Cancel All", systemImage: "xmark.circle", role: .destructive) {
                        downloads.cancel(pending.map(\.id))
                    }
                }
                // In the order they'll download: the one going first, then the rest.
                Section("Downloading") {
                    ForEach(pending.sorted { order($0) < order($1) }.prefix(15)) { item in
                        Button(role: .destructive) { downloads.remove(item.id) } label: {
                            Label(item.summary.displayTitle, systemImage: item.state == .queued ? "clock" : "xmark")
                        }
                    }
                    if pending.count > 15 { Text("and \(pending.count - 15) more") }
                }
            }
        } label: {
            Label {
                Text(pending.isEmpty ? (missing.isEmpty ? "Downloaded" : "Download") : "Downloading")
            } icon: {
                if !pending.isEmpty {
                    ProgressRing(progress: total > 0 ? done / Double(total) : 0,
                                 paused: !pending.contains { $0.state != .paused }, size: 18)
                        .overlay { Image(systemName: "stop.fill").font(.system(size: 6, weight: .bold)).foregroundStyle(Color.metubeRed) }
                } else {
                    Image(systemName: missing.isEmpty ? "checkmark.circle.fill" : "arrow.down.circle")
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            // (One size whether it shows the ring or the symbol: the button and Play and Shuffle beside it
            // stay put when a download starts.)
            .frame(width: 22, height: 22)
            .labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .modifier(DownloadButtonLook(inToolbar: inToolbar))
        .disabled(videos.isEmpty)
        .accessibilityLabel(pending.isEmpty ? (missing.isEmpty ? "Downloaded" : "Download") : "Downloading, \(finished) of \(total)")
        #if os(macOS)
        .help(pending.isEmpty ? (missing.isEmpty ? "Every video is downloaded" : "Download these videos") : "\(finished) of \(total) downloaded")
        #endif
    }

    private struct DownloadButtonLook: ViewModifier {
        let inToolbar: Bool
        func body(content: Content) -> some View {
            if inToolbar { content } else { content.menuStyle(.button).buttonStyle(RoundGlassStyle()) }
        }
    }

    private func order(_ item: DownloadManager.Item) -> (Int, Date) {
        (item.state == .queued ? 1 : 0, item.addedAt)
    }

    private func start(_ videos: [VideoSummary], height: Int) {
        downloads.download(all: videos, height: height, group: playlistId)
    }
}
#endif

#if !os(tvOS)
/// A playlist's newest picture with the next two peeking out above it, as a stack of cards, and
/// how many videos are in it.
struct PlaylistStack: View {
    let videos: [VideoSummary]
    let count: Int
    var width: CGFloat = 112
    /// A picture chosen for its cover: in front, square, with the videos behind it.
    var cover: Data? = nil
    /// The newest picture's own shape (width over height): a song's square cover makes a square stack.
    @State private var shape: CGFloat = 16 / 9
    private var height: CGFloat { width * 9 / 16 }
    private var front: CGFloat { height * shape }

    var body: some View {
        ZStack(alignment: .bottom) {
            layer(videos.count > 2 ? videos[2] : nil, width: front - 24).offset(y: -8).opacity(0.4)
            layer(videos.count > 1 ? videos[1] : nil, width: front - 12).offset(y: -4).opacity(0.7)
            layer(videos.first, width: front, cover: cover)
                .overlay(alignment: .bottomTrailing) {
                    if count > 0 {
                        Text("\(count)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: .capsule)
                            .padding(5)
                    }
                }
        }
        .padding(.top, 8)
        // (In the width a wide one takes, centred, so the names beside the stacks stay in line.)
        .frame(width: width)
        .animation(.press, value: shape)
        .task(id: "\(videos.first?.id ?? "")\(cover?.count ?? 0)") {
            // A chosen cover is square, whatever the videos are.
            if cover != nil { shape = 1; return }
            guard let first = videos.first, let url = URL(string: thumbnailURL(for: first.id)),
                  let found = await ImageCache.shared.shape(of: url, maxPixels: 480) else { return }
            // Square-ish or wide: nothing in between is worth a stack of its own shape.
            shape = found < 1.25 ? 1 : 16 / 9
        }
    }

    private func layer(_ video: VideoSummary?, width: CGFloat, cover: Data? = nil) -> some View {
        Color.clear
            .frame(width: max(0, width), height: height)
            .overlay {
                if let chosen = cover.flatMap(ProfileAvatar.image(from:)) {
                    chosen.resizable().scaledToFill()
                } else if let video {
                    RemoteImage(url: URL(string: thumbnailURL(for: video.id)), maxPixels: 480, trimsBars: true) { Rectangle().fill(.quaternary) }
                        .scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                        .overlay { if videos.isEmpty { Image(systemName: "list.and.film").foregroundStyle(.muted) } }
                }
            }
            .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
    }
}
#endif

/// A playlist's square cover: four of its videos' pictures, or one filling it when there are fewer.
struct PlaylistCover: View {
    let videos: [VideoSummary]
    /// A picture chosen for it: shown in place of its videos'.
    var image: Data? = nil
    var corner = Corner.card
    /// Which wave an empty one is: always the same for the same playlist.
    var seed = ""
    /// How large each of the four pictures is read.
    var quarter = 480

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let chosen = image.flatMap(ProfileAvatar.image(from:)) {
                    chosen.resizable().scaledToFill()
                } else if videos.count >= 4 {
                    Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                        GridRow { picture(videos[0], quarter); picture(videos[1], quarter) }
                        GridRow { picture(videos[2], quarter); picture(videos[3], quarter) }
                    }
                } else if let first = videos.first {
                    picture(first)
                } else {
                    RemoteImage(url: CoverArt.wave(for: seed).file, maxPixels: 480) { Rectangle().fill(.quaternary) }.scaledToFill()
                }
            }
            .clipShape(.rect(cornerRadius: corner, style: .continuous))
            .accessibilityHidden(true)
    }

    private func picture(_ video: VideoSummary, _ pixels: Int = 480) -> some View {
        Color.clear
            .overlay {
                RemoteImage(url: URL(string: thumbnailURL(for: video.id)), maxPixels: pixels, trimsBars: true) { Rectangle().fill(.quaternary) }
                    .scaledToFill()
            }
            .clipped()
    }
}

#if os(macOS)
/// One video of a playlist as the Mac's table shows it, with the values its columns sort by.
struct PlaylistRow: Identifiable {
    let item: PlaylistItem
    /// Read from the item once, as the row is made (its fields are encrypted, and cells redraw often).
    let summary: VideoSummary
    let position: Int
    let progress: Double?
    let id: String
    let title: String
    let channel: String
    let length: Int
    let added: Date

    @MainActor init(item: PlaylistItem, position: Int, progress: Double?) {
        self.item = item
        self.position = position
        self.progress = progress
        id = item.videoId
        summary = item.summary
        title = summary.displayTitle
        channel = item.author ?? ""
        // The stored length, else the one the picture's badge shows (learnt since it was saved).
        length = item.lengthSeconds ?? DurationStore.shared.seconds(for: item.videoId) ?? 0
        added = item.addedAt
    }

    /// "Half watched", "Watched", or nothing for a video not started.
    var state: String? {
        guard let progress, progress > 0.02 else { return nil }
        if Watched.isFinished(progress: progress, length: nil) { return "Watched" }
        return progress < 0.35 ? "Started" : progress < 0.65 ? "Half watched" : "Nearly finished"
    }
}
#endif

/// Adds, changes or removes a playlist's description. It shows under the name on the playlist's page,
/// and syncs with the playlist.
struct PlaylistAboutEditor: View {
    /// The description as it is now (read again as it changes elsewhere).
    private let current: () -> String?
    /// Deleted (or left) while open here: there's nothing to edit.
    private let isGone: () -> Bool
    private let store: (String?) -> Void
    /// Who sees it: your devices, or everyone on a shared playlist.
    private let reach: String
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var text: String
    @State private var confirmRemove = false
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool

    init(playlist: Playlist) {
        current = { playlist.isDeleted || playlist.modelContext == nil ? nil : playlist.about }
        isGone = { playlist.isDeleted || playlist.modelContext == nil }
        store = { new in
            guard !playlist.isDeleted, let context = playlist.modelContext else { return }
            playlist.about = new
            playlist.updatedAt = .now
            context.saveOrLog()
        }
        reach = "on all your devices"
        _text = State(initialValue: playlist.about ?? "")
    }

    /// A shared playlist's: everyone on it sees it.
    init(shared id: String) {
        current = { SharedPlaylists.shared.list(id)?.about }
        isGone = { SharedPlaylists.shared.list(id) == nil }
        store = { SharedPlaylists.shared.setAbout(id, to: $0) }
        reach = "for everyone on it"
        _text = State(initialValue: SharedPlaylists.shared.list(id)?.about ?? "")
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hadOne: Bool { current() != nil }
    private var changed: Bool { trimmed != (current() ?? "") }
    /// Shown only near the limit, so there's no surprise when typing stops.
    private var countNote: String? {
        text.count > Playlist.longestAbout - 500
            ? "\(text.count.formatted()) of \(Playlist.longestAbout.formatted()) characters" : nil
    }

    var body: some View {
        // Deleted elsewhere while open here: a deleted playlist can't be read.
        if isGone() {
            NavigationStack {
                EmptyPage("Playlist Deleted", symbol: "music.note.list", "This playlist was deleted elsewhere.")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
        } else {
            editor
        }
    }

    private var editor: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Description", text: $text, prompt: Text("What's this playlist for?"), axis: .vertical)
                        .lineLimit(4...12)
                        // A paragraph, so no name beside it, and it reads from the left.
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                        .focused($focused)
                        .onChange(of: text) { if text.count > Playlist.longestAbout { text = String(text.prefix(Playlist.longestAbout)) } }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("It shows under the playlist's name, \(reach).")
                        if let countNote { Text(countNote).monospacedDigit() }
                    }
                }
                if hadOne {
                    Section {
                        Button("Remove Description", systemImage: "trash", role: .destructive) { confirmRemove = true }
                            #if os(macOS)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                            #endif
                            // Asked beside the button.
                            .confirmationDialog("Remove the description?", isPresented: $confirmRemove, titleVisibility: .visible) {
                                Button("Remove Description", role: .destructive) { save(nil) }
                            } message: {
                                Text("It's removed \(reach).")
                            }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(hadOne ? "Edit Description" : "Add Description")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { if changed { confirmDiscard = true } else { dismiss() } }
                        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                            Button("Discard Changes", role: .destructive) { dismiss() }
                            Button("Keep Editing", role: .cancel) {}
                        }
                }
                ToolbarItem(placement: .confirmationAction) {
                    // Emptied, saving removes it, after asking.
                    Button("Save") { if trimmed.isEmpty { confirmRemove = true } else { save(trimmed) } }
                        .disabled(!changed)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 320)
        #endif
        // Unsaved words aren't lost to a stray swipe.
        .interactiveDismissDisabled(changed)
        .onAppear { focused = !hadOne }
    }

    private func save(_ new: String?) {
        let had = hadOne
        store(new)
        appState.announce(new == nil ? "Description Removed" : had ? "Description Saved" : "Description Added")
        dismiss()
    }
}
