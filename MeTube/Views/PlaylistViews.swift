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

/// One playlist (or Watch Later) as a grid, newest additions first.
struct PlaylistView: View {
    let playlistId: String
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @Query(filter: Playlist.inProfile) private var lists: [Playlist]
    @Query(filter: PlaylistItem.inProfile) private var items: [PlaylistItem]
    @Environment(\.watchProgress) private var progress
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
    #if !os(tvOS)
    /// Watch Later's dial: how long there is (nil: any length).
    @State private var minutes: Int?
    /// Every video with a known length, for the strip. (Kept: each is read from its encrypted fields.)
    @State private var strip: [LengthStrip.Item] = []
    /// Its videos, read once rather than on each redraw (the dial redraws the page at every step).
    @State private var summaries: [VideoSummary] = []
    /// The ones that fit in the time on the dial (nil with any length).
    @State private var fitting: Set<String>?
    @State private var stripRebuild: Task<Void, Never>?
    /// A short window, or a narrow one: a smaller heading, so the videos have the room.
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
    /// iPhone: the name shows in the bar once the header's own name has scrolled away.
    @State private var barTitleShown = false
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
        guard let playlist, !playlist.isDeleted, playlist.modelContext != nil else { return }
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

    #if os(tvOS)
    @ViewBuilder private var playButtons: some View {
        NavigationLink(value: Route.playAll(playlistId: playlistId, shuffled: false)) {
            Label("Play All", systemImage: "play.fill").lineLimit(1).fixedSize()
        }
        .actionButtonStyle(prominent: .metubeRed)
        NavigationLink(value: Route.playAll(playlistId: playlistId, shuffled: true)) {
            Label("Shuffle", systemImage: "shuffle").lineLimit(1).fixedSize()
        }
        .actionButtonStyle()
        optionsMenu.actionButtonStyle()
    }
    #endif
    private var isWatchLater: Bool { playlistId == Playlist.watchLaterId }

    #if os(tvOS)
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
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .quietCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.card)
    }
    #endif

    private func playPicked() {
        guard let video = pickedVideo else { return }
        pickedVideo = nil
        DeepLinkRouter.shared.open(.video(id: video.id, title: video.title))
    }
    private var isLiked: Bool { playlistId == Playlist.likedId }

    #if !os(tvOS)
    private func rebuildStrip(after delay: Duration = .zero) {
        stripRebuild?.cancel()
        stripRebuild = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let now = items.compactMap { item in
                item.lengthSeconds.flatMap { $0 > 0 ? LengthStrip.Item(id: item.videoId, title: item.title, seconds: $0) : nil }
            }
            if now != strip { strip = now }
            summaries = items.map(\.summary)
            // (No lengths, no dial: nothing would be left to turn it back with.)
            if strip.isEmpty { minutes = nil }
            refit()
        }
    }

    /// What fits in the time on the dial. (Not what's been watched to its end, and only what's left of one that's been started.)
    private func refit() {
        guard isWatchLater, let minutes else { fitting = nil; return }
        let progress = progress
        let left = strip.map { item -> Int? in
            let seen = progress[item.id] ?? 0
            return Watched.isFinished(progress: seen, length: nil) ? nil : Int(Double(item.seconds) * (1 - seen))
        }
        fitting = Set(TimeFit.fitting(left, minutes: minutes).map { strip[$0].id })
    }

    /// The shortest one, where not even that fits.
    private var shortest: LengthStrip.Item? { strip.min { $0.seconds < $1.seconds } }

    /// What Play plays: what fits, or the shortest where nothing does, or everything.
    private var chosenVideos: [VideoSummary] {
        guard let fitting else { return items.map(\.summary) }
        if fitting.isEmpty { return items.filter { $0.videoId == shortest?.id }.map(\.summary) }
        return items.filter { fitting.contains($0.videoId) }.map(\.summary)
    }

    /// The first few of those, for the heading: only they are read.
    private var fanned: [VideoSummary] {
        let shortest = fitting?.isEmpty == true ? shortest?.id : nil
        return items.lazy.filter { item in fitting.map { $0.contains(item.videoId) || item.videoId == shortest } ?? true }.prefix(3).map(\.summary)
    }

    private var headingLine: String {
        guard let fitting else { return summaryLine }
        guard !fitting.isEmpty else { return shortest.map { "The shortest is \(playlistLength($0.seconds, more: false))" } ?? summaryLine }
        let total = strip.reduce(0) { $0 + (fitting.contains($1.id) ? $1.seconds : 0) }
        return "\(videoCount(fitting.count)) \(fitting.count == 1 ? "fits" : "fit"), \(playlistLength(total, more: false)) in all"
    }

    private var playTitle: String {
        guard let fitting else { return "Play All" }
        return fitting.isEmpty ? "Play It Anyway" : fitting.count == 1 ? "Play This One" : "Play These \(fitting.count)"
    }

    /// The ones that fit first, and the rest after them, dimmed.
    private var listed: [PlaylistItem] {
        guard let fitting else { return shownItems }
        let shown = shownItems
        return shown.filter { fitting.contains($0.videoId) } + shown.filter { !fitting.contains($0.videoId) }
    }

    /// Plays what's chosen from the top, or shuffled.
    private func play(shuffled: Bool) {
        let name = context.playable(playlistId).name
        guard let first = PlayQueue.shared.play(list: playlistId, name: name, videos: chosenVideos, shuffled: shuffled) else { return }
        DeepLinkRouter.shared.open(.video(id: first.id, title: first.title))
    }

    /// A piece of the strip pressed: in Watch Later the dial turns to its length, elsewhere it plays from there.
    private func chose(_ item: LengthStrip.Item) {
        if isWatchLater {
            withAnimation(.click) { minutes = min(TimeDial.most, max(TimeDial.step, Int((Double(item.seconds) / 300).rounded(.up)) * TimeDial.step)) }
        } else {
            DeepLinkRouter.shared.open(.video(id: item.id, title: item.title))
        }
    }

    private func heading(isCentred: Bool) -> some View {
        ListHeading(title: isLiked ? "Liked" : pageTitle, summary: isWatchLater || isLiked ? headingLine : "Playlist · \(headingLine)",
                    about: playlist?.about, isCentred: isCentred, isTight: isTight) {
            if isWatchLater {
                if isCentred || headingRoom != .least { PictureFan(videos: fanned, width: isTight ? 140 : 220) }
            } else if !isLiked {
                CoverButton(videos: items.prefix(4).map(\.summary), image: playlist?.cover, size: isTight ? 118 : isCentred ? 200 : 196) { pickingCover = true }
            }
        } line: {
            EmptyView()
        } buttons: {
            ListButtons {
                Button { play(shuffled: false) } label: {
                    Label(playTitle, systemImage: "play.fill").lineLimit(1).fixedSize().frame(maxWidth: isCentred ? .infinity : nil).contentTransition(.numericText())
                }
            } more: {
                Button("Shuffle", systemImage: "shuffle") { play(shuffled: true) }.help("Play them in any order")
                if !isCentred { PlaylistDownloadButton(playlistId: playlistId, videos: summaries.count == items.count ? summaries : items.map(\.summary)) }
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

    @ViewBuilder private var lengths: some View {
        if strip.count > 1, !isLiked {
            LengthStrip(items: strip, lit: fitting, height: isTight ? 40 : isWatchLater ? 62 : 52, choose: chose)
        }
    }

    private func dial(size: CGFloat) -> some View {
        VStack(spacing: 8) {
            Text("How long have you got?").font(.subheadline.weight(.semibold)).foregroundStyle(.muted).accessibilityHidden(true)
            TimeDial(minutes: $minutes, size: size)
        }
    }

    /// The heading beside the dial, then the strip (the Mac and iPad).
    private var wideHeading: some View {
        VStack(alignment: .leading, spacing: isTight ? 14 : 22) {
            HStack(spacing: 28) {
                heading(isCentred: false)
                if isWatchLater, !strip.isEmpty { dial(size: isTight ? 150 : 232) }
            }
            lengths
        }
    }
    #endif
    private var watchedIds: Set<String> { Set(progress.filter { Watched.isFinished(progress: $0.value, length: nil) }.keys) }

    var body: some View {
        Group {
            if items.isEmpty {
                EmptyPage(isWatchLater ? "Nothing Saved Yet" : isLiked ? "No Liked Videos" : "No Videos Yet",
                          symbol: isWatchLater ? "clock" : isLiked ? "heart" : "list.and.film",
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
                gridPage
                #endif
            }
        }
        .environment(\.playlistContext, playlistId)
        .fillsInPlaylistLengths(of: playlistId)
        #if !os(tvOS)
        .onGeometryChange(for: HeadingRoom.self) { space in
            space.size.width < 790 ? .least : space.size.width < 980 || space.size.height < 600 ? .tight : .full
        } action: { headingRoom = $0 }
        .onAppear { rebuildStrip() }
        .onChange(of: items.count) { rebuildStrip() }
        .onReceive(NotificationCenter.libraryShapeChanged) { rebuildStrip(after: .milliseconds(400)) }
        .onChange(of: minutes) { withAnimation(.soft) { refit() } }
        .onDisappear { stripRebuild?.cancel() }
        #endif
        // A video opened from this page plays the playlist from there. (Changes to a playlist while
        // it plays are followed from the root view, whether or not its page is open.)
        .onChange(of: items.map(\.videoId)) {
            PlayQueue.shared.browsedPlaylistChanged(playlistId: playlistId, name: pageTitle, videos: items.map(\.summary))
        }
        // Asked for from Control Center: opened by the Watch Later page on screen (as it appears, or
        // at once if it's already there), never by one covered by another page.
        .onPageShowing { showing in
            isShowing = showing
            guard showing else { return PlayQueue.shared.stopBrowsing(playlistId) }
            PlayQueue.shared.browse(playlistId: playlistId, name: pageTitle, videos: items.map(\.summary))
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
                if !items.isEmpty, sizeClass == .compact { PlaylistDownloadButton(playlistId: playlistId, videos: summaries.count == items.count ? summaries : items.map(\.summary), inToolbar: true) }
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
        #if !os(tvOS)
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
                #if !os(tvOS)
                Button(playlist.cover == nil ? "Choose Cover Image…" : "Change Cover Image…", systemImage: "photo") { pickingCover = true }
                if playlist.cover != nil {
                    Button("Remove Cover Image…", systemImage: "trash", role: .destructive) { confirmRemoveCover = true }
                }
                #endif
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

    private var gridPage: some View {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        #if os(tvOS)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(pageTitle).font(.title2.weight(.bold)).lineLimit(2)
                                .accessibilityAddTraits(.isHeader)
                            Text(summaryLine).foregroundStyle(.muted)
                        }
                        #endif
                        #if os(tvOS)
                        if let about = playlist?.about {
                            DescriptionText(text: about).frame(maxWidth: 720, alignment: .leading)
                        }
                        // (Room for the one in focus to grow.)
                        HStack(spacing: 28) { playButtons }
                            .padding(.vertical, 12)
                            .reachableRow()
                        if isWatchLater { pickForMeButton }
                        #else
                        wideHeading.padding(.bottom, 8)
                        #endif
                        if shownItems.isEmpty {
                            ContentUnavailableView.search(text: query).frame(maxWidth: .infinity, minHeight: 240)
                        } else {
                            #if os(tvOS)
                            VideoGrid(videos: shownItems.map(\.summary))
                            #else
                            VideoGrid(videos: listed.map(\.summary), lit: fitting)
                            #endif
                        }
                    }
                    .padding(.horizontal, Layout.sidePadding).padding(.vertical, Layout.pagePadding)
                }
    }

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
        .onChange(of: progress) { rebuildRows() }
        .onChange(of: items.count) { rebuildRows() }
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
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 250 } action: { _, past in
            withAnimation(.easeOut(duration: 0.2)) { barTitleShown = past }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(pageTitle).font(.headline).lineLimit(1).opacity(barTitleShown ? 1 : 0)
            }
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
                PictureFan(videos: fanned, width: 164)
                VStack(spacing: 4) {
                    Text(pageTitle).font(.largeTitle.weight(.bold)).tracking(-0.8).accessibilityAddTraits(.isHeader)
                    Text(headingLine).font(.subheadline.monospacedDigit()).foregroundStyle(.muted).contentTransition(.numericText())
                }
                if !strip.isEmpty { dial(size: 224) }
                lengths
                watchLaterButtons
            } else {
                heading(isCentred: true)
                lengths
            }
        }
        .frame(maxWidth: .infinity)
        .buttonStyle(.borderless)
    }

    private var watchLaterButtons: some View {
        ListButtons {
            Button { play(shuffled: false) } label: { Label(playTitle, systemImage: "play.fill").lineLimit(1).frame(maxWidth: .infinity).contentTransition(.numericText()) }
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
                            lengths
                        }
                        .padding(.vertical, Layout.pagePadding)
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: 320)
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            if shownItems.isEmpty { ContentUnavailableView.search(text: query).frame(minHeight: 240) }
                            ForEach(shownItems.enumerated(), id: \.element.videoId) { place, item in
                                ListRow(video: item.summary, place: place + 1, progress: progress[item.videoId])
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
        ListHeading(title: pageTitle, summary: "Playlist · \(headingLine)", about: playlist?.about) { EmptyView() } line: { EmptyView() } buttons: {
            ListButtons {
                Button { play(shuffled: false) } label: { Label("Play All", systemImage: "play.fill").lineLimit(1).frame(maxWidth: .infinity) }
            } more: {
                Button("Shuffle", systemImage: "shuffle") { play(shuffled: true) }
                PlaylistDownloadButton(playlistId: playlistId, videos: summaries.count == items.count ? summaries : items.map(\.summary))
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

    private var summaryLine: String {
        let total = items.compactMap(\.lengthSeconds).reduce(0, +)
        let count = "\(items.count) video\(items.count == 1 ? "" : "s")"
        guard total > 0 else { return count }
        let lengthless = PlaylistLengths.withoutLength()
        return count + " · " + playlistLength(total, more: items.contains { $0.lengthSeconds == nil && !lengthless.contains($0.videoId) })
    }
}

/// iPhone and iPad: Recap, then Watch Later, Liked, History and Downloads in one list, then playlists
/// as covers. The Mac and Apple TV list those in the sidebar, and this page is the playlists.
struct LibraryView: View {
    @Environment(AppState.self) private var appState
    @Query(filter: Playlist.inProfile, sort: \Playlist.name) private var playlists: [Playlist]
    /// Counts, lengths and artwork per playlist, worked out on the background worker (a library can hold
    /// thousands of saved videos, and the page would otherwise re-read them all after every save).
    @State private var stats: [String: PlaylistStats] = [:]
    #if !os(tvOS)
    /// The video watched last: History's picture (nil with nothing watched).
    @State private var latestWatched: VideoSummary?
    @State private var latestWatchedAt = Date.now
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
                              liked: count(Playlist.likedId), newestLiked: stats[Playlist.likedId]?.newest,
                              lastWatched: latestWatched == nil ? nil : latestWatchedAt, downloads: downloadsDetail)
                #endif
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        #if !os(tvOS)
                        Text("Playlists").sectionTitle()
                        #endif
                        if appState.importingPlaylist { ProgressView().padding(.leading, 6) }
                        Spacer()
                        Button("New Playlist", systemImage: "plus") { appState.requestNewPlaylist(adding: nil) }
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.semibold))
                            .actionButtonStyle()
                    }
                    if !playlists.contains(where: { !$0.isBuiltIn }) {
                        Text("No playlists yet. Use Add to Playlist on any video, or New Playlist to start one or paste a YouTube playlist link.")
                            .foregroundStyle(.muted)
                            .padding(.vertical, 8)
                    }
                    #if os(tvOS)
                    ForEach(playlists.filter { !$0.isBuiltIn }) { list in
                        NavigationLink(value: Route.playlist(list.playlistId)) { playlistRow(list).onScreenItem(playlist: list.playlistId) }
                            .buttonStyle(.tvRow)
                            // (The row's own margin, so its picture is in line with the page.)
                            .padding(.horizontal, -24)
                    }
                    #else
                    // As covers: two across on iPhone, more where there's room.
                    LazyVGrid(columns: PlaylistTile.columns, alignment: .leading, spacing: 20) {
                        ForEach(playlists.filter { !$0.isBuiltIn }) { list in
                            NavigationLink(value: Route.playlist(list.playlistId)) { playlistTile(list).onScreenItem(playlist: list.playlistId) }
                                .buttonStyle(.pressable)
                        }
                    }
                    #endif
                }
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

    #if os(tvOS)
    private let rowThumbWidth: CGFloat = 224, rowThumbHeight: CGFloat = 126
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
    private var rowBadgeFont: Font { .caption2.weight(.bold) }
    #endif

    private func count(_ id: String) -> Int { stats[id]?.count ?? 0 }

    private func refreshStats() async {
        let worker = await LibraryMaintenance.background()
        let profile = Profiles.currentId
        let newStats = await worker.playlistStats(profile: profile)
        #if !os(tvOS)
        let latest = await worker.latestWatched(profile: profile)  // the History tile (the sidebar on Apple TV)
        #endif
        guard !Task.isCancelled else { return }
        if newStats != stats { stats = newStats }
        #if !os(tvOS)
        if latest?.video.id != latestWatched?.id { latestWatched = latest?.video }
        if let at = latest?.at, at != latestWatchedAt { latestWatchedAt = at }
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
    /// A playlist as its cover, with its name, how many videos and how long.
    private func playlistTile(_ list: Playlist) -> some View {
        let listStats = stats[list.playlistId] ?? PlaylistStats()
        let total = listStats.seconds
        // ("+" while some lengths are still being looked up: the total so far, not the whole.)
        return PlaylistTile(name: list.name, videos: listStats.covers, cover: list.cover,
                            detail: videoCount(listStats.count) + (total > 0 ? " · " + playlistLength(total, more: listStats.unknownLengths > 0) : ""))
    }
    #endif

    #if os(tvOS)
    private func playlistRow(_ list: Playlist) -> some View {
        let listStats = stats[list.playlistId] ?? PlaylistStats()
        let total = listStats.seconds
        return HStack(spacing: 14) {
            Group {
                if let newest = listStats.newest {
                    VideoThumbnail(video: newest, cornerRadius: Corner.picture, showsDuration: false, namesVideo: false)
                } else {
                    RoundedRectangle(cornerRadius: Corner.picture, style: .continuous).fill(.quaternary)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay { Image(systemName: "list.and.film").foregroundStyle(.muted) }
                }
            }
            .frame(width: rowThumbWidth, height: rowThumbHeight)
            .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                Text("\(listStats.count)")
                    .font(rowBadgeFont)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: .rect(cornerRadius: Corner.small, style: .continuous))
                    .padding(5)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(list.name).font(rowTitleFont).lineLimit(2)
                // "+" while some lengths are still being looked up: the total so far, not the whole.
                Text(videoCount(listStats.count) + (total > 0 ? " · " + playlistLength(total, more: listStats.unknownLengths > 0) : ""))
                    .font(rowDetailFont).foregroundStyle(.muted)
            }
            Spacer()
        }
        .contentShape(Rectangle())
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
        Button(matches.isEmpty ? "Like" : "Unlike", systemImage: matches.isEmpty ? "heart" : "heart.slash") {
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
/// A playlist's square cover: four of its videos' pictures, or one filling it when there are fewer.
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

struct PlaylistCover: View {
    let videos: [VideoSummary]
    /// A picture chosen for it: shown in place of its videos'.
    var image: Data? = nil
    var corner = Corner.card
    /// Which wave an empty one is: always the same for the same playlist.
    var seed = ""

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let chosen = image.flatMap(ProfileAvatar.image(from:)) {
                    chosen.resizable().scaledToFill()
                } else if videos.count >= 4 {
                    Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                        GridRow { picture(videos[0]); picture(videos[1]) }
                        GridRow { picture(videos[2]); picture(videos[3]) }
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

    private func picture(_ video: VideoSummary) -> some View {
        Color.clear
            .overlay {
                RemoteImage(url: URL(string: thumbnailURL(for: video.id)), maxPixels: 480, trimsBars: true) { Rectangle().fill(.quaternary) }
                    .scaledToFill()
            }
            .clipped()
    }
}
#endif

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
