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
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @Query private var inWatchLater: [PlaylistItem]

    init(video: VideoSummary) {
        self.video = video
        let id = video.id, watchLater = Playlist.watchLaterId
        _inWatchLater = Query(filter: #Predicate<PlaylistItem> { $0.playlistId == watchLater && $0.videoId == id })
    }

    var body: some View {
        let saved = !inWatchLater.isEmpty
        Button(saved ? "Remove from Watch Later" : "Save to Watch Later", systemImage: saved ? "clock.badge.xmark" : "clock.badge.plus") {
            context.toggleWatchLater(video)
        }
        Menu("Add to Playlist", systemImage: "text.badge.plus") {
            ForEach(playlists.filter { !$0.isWatchLater }) { list in
                Button(list.name) { context.add(video, to: list) }
            }
            if playlists.contains(where: { !$0.isWatchLater }) { Divider() }
            Button("New Playlist…", systemImage: "plus") { appState.requestNewPlaylist(adding: video) }
        }
        if let playlistContext, playlistContext != Playlist.watchLaterId || !saved {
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
    @Query private var lists: [Playlist]
    @Query private var items: [PlaylistItem]
    @Query private var records: [WatchRecord]
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var confirmRemoveWatched = false

    init(playlistId: String) {
        self.playlistId = playlistId
        _lists = Query(filter: #Predicate<Playlist> { $0.playlistId == playlistId })
        _items = Query(filter: #Predicate<PlaylistItem> { $0.playlistId == playlistId }, sort: \.addedAt, order: .reverse)
    }

    private var playlist: Playlist? { lists.first }
    private var isWatchLater: Bool { playlistId == Playlist.watchLaterId }
    private var watchedIds: Set<String> { Set(records.filter { ($0.progress ?? 0) >= 0.9 }.map(\.videoId)) }

    var body: some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView(isWatchLater ? "Nothing Saved Yet" : "Empty Playlist",
                                       systemImage: isWatchLater ? "clock" : "list.and.film",
                                       description: Text(isWatchLater ? "Save videos from their menu to watch them later."
                                                                      : "Add videos from their menu with Add to Playlist."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(summaryLine).foregroundStyle(.secondary)
                        VideoGrid(videos: items.map(\.summary))
                    }
                    .padding(Layout.pagePadding)
                }
            }
        }
        .environment(\.playlistContext, playlistId)
        .navigationTitle(playlist?.name ?? (isWatchLater ? "Watch Later" : "Playlist"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if !watchedIds.isDisjoint(with: items.map(\.videoId)) {
                        Button("Remove Watched Videos", systemImage: "checkmark.circle") { confirmRemoveWatched = true }
                    }
                    if !isWatchLater, let playlist {
                        Button("Rename…", systemImage: "pencil") { newName = playlist.name; renaming = true }
                        Button("Delete Playlist", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    }
                } label: {
                    Label("Playlist Options", systemImage: "ellipsis")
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
        .confirmationDialog("Delete “\(playlist?.name ?? "")”?", isPresented: $confirmDelete) {
            Button("Delete Playlist", role: .destructive) { if let playlist { context.deletePlaylist(playlist) } }
        } message: {
            Text("The videos stay on YouTube; only this list is removed, on all your devices.")
        }
        .confirmationDialog("Remove videos you've finished?", isPresented: $confirmRemoveWatched) {
            Button("Remove Watched Videos", role: .destructive) {
                for item in items where watchedIds.contains(item.videoId) { context.delete(item) }
                try? context.save()
            }
        }
    }

    private var summaryLine: String {
        let total = items.compactMap(\.lengthSeconds).reduce(0, +)
        let count = "\(items.count) video\(items.count == 1 ? "" : "s")"
        guard total > 0 else { return count }
        let hours = total / 3600, minutes = (total % 3600) / 60
        return count + " · " + (hours > 0 ? "\(hours) hr \(minutes) min" : "\(minutes) min")
    }
}

/// iPhone and Apple TV: Watch Later, History and playlists in one tab. The Mac lists these in the sidebar.
struct LibraryView: View {
    @Environment(AppState.self) private var appState
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @Query private var items: [PlaylistItem]

    var body: some View {
        List {
            Section {
                NavigationLink(value: Route.playlist(Playlist.watchLaterId)) {
                    row("Watch Later", "clock", count(Playlist.watchLaterId))
                }
                NavigationLink(value: Route.history) {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
            }
            Section("Playlists") {
                ForEach(playlists.filter { !$0.isWatchLater }) { list in
                    NavigationLink(value: Route.playlist(list.playlistId)) { row(list.name, "list.and.film", count(list.playlistId)) }
                }
                Button { appState.requestNewPlaylist(adding: nil) } label: { Label("New Playlist", systemImage: "plus") }
            }
        }
        .navigationTitle("Library")
    }

    private func count(_ id: String) -> Int { items.lazy.filter { $0.playlistId == id }.count }

    private func row(_ title: String, _ symbol: String, _ count: Int) -> some View {
        LabeledContent {
            Text("\(count)").monospacedDigit()
        } label: {
            Label(title, systemImage: symbol)
        }
    }
}

/// A single toggle for the Apple TV detail page, where menus are less convenient.
struct WatchLaterButton: View {
    let video: VideoSummary
    @Environment(\.modelContext) private var context
    @Query private var matches: [PlaylistItem]

    init(video: VideoSummary) {
        self.video = video
        let id = video.id, watchLater = Playlist.watchLaterId
        _matches = Query(filter: #Predicate<PlaylistItem> { $0.playlistId == watchLater && $0.videoId == id })
    }

    var body: some View {
        let saved = !matches.isEmpty
        Button { context.toggleWatchLater(video) } label: {
            Label(saved ? "Saved" : "Watch Later", systemImage: saved ? "checkmark" : "clock")
                .contentTransition(.symbolEffect(.replace))
        }
    }
}
