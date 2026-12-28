import Foundation
import Observation
import SwiftData

/// Which playlist each video was last played in: what Home and History say of it, and what it plays in
/// again when it's opened from there. A video last played by itself has none.
///
/// It's each video's own, whatever plays now: leaving a playlist, playing something else or closing the app
/// changes nothing for the others. Kept on this device, for each profile, for the videos played last.
@MainActor @Observable
final class PlayedLists {
    static let shared = PlayedLists(folder: PlayedLists.folder, profile: Profiles.currentId)

    /// A playlist as videos were played in it.
    struct Kept: Codable, Equatable {
        let playlistId: String
        var name: String
        /// Its videos as they were, for a list that's made and not kept (a music mix, Downloads): by the next
        /// day the mix is another one.
        var videos: [VideoSummary]?
    }

    private struct Played: Codable {
        let video: String
        /// Its list, by its name in `Saved.lists`.
        let list: String
    }

    private struct Saved: Codable {
        var lists: [String: Kept] = [:]
        /// The last one played is last.
        var played: [Played] = []
    }

    /// The playlist's name, by video: only of those that still play in theirs (it's there, and holds them).
    private(set) var names: [String: String] = [:]

    @ObservationIgnored private var saved = Saved()
    /// Taken out of their playlist since, or the playlist is gone: nothing is said of them. (Not forgotten:
    /// a library iCloud hasn't filled yet has no playlists either.)
    @ObservationIgnored private var goneFromLibrary: Set<String> = []
    @ObservationIgnored private var goneFromShared: Set<String> = []
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private var profile: String
    @ObservationIgnored private var writing: Task<Void, Never>?
    static let most = 200

    /// Without a folder it's kept in memory only (the checks).
    init(folder: URL? = nil, profile: String = "") {
        (self.folder, self.profile) = (folder, profile)
        read()
    }

    // MARK: What was played

    /// A video plays as one of a playlist's.
    func played(_ id: String, in list: PlayQueue.PlayingList) {
        let key: String
        if Self.isMade(list.playlistId) {
            let videos = Set(list.videos.map(\.id))
            key = saved.lists.first { $0.value.playlistId == list.playlistId && Set($0.value.videos?.map(\.id) ?? []) == videos }?.key
                ?? "\(list.playlistId)#\(UUID().uuidString)"
            if saved.lists[key] == nil { saved.lists[key] = Kept(playlistId: list.playlistId, name: list.name, videos: list.videos) }
        } else {
            key = list.playlistId
            saved.lists[key] = Kept(playlistId: list.playlistId, name: list.name)
        }
        saved.played.removeAll { $0.video == id }
        saved.played.append(Played(video: id, list: key))
        goneFromLibrary.remove(id)
        goneFromShared.remove(id)
        changed()
    }

    /// A video plays by itself (or its history is gone).
    func forget(_ ids: [String]) {
        let ids = Set(ids)
        guard saved.played.contains(where: { ids.contains($0.video) }) else { return }
        saved.played.removeAll { ids.contains($0.video) }
        changed()
    }

    func forgetAll() {
        saved = Saved()
        changed()
    }

    /// The playlist a video was last played in, if it still plays in it.
    func list(for id: String) -> Kept? {
        guard names[id] != nil, let played = saved.played.last(where: { $0.video == id }) else { return nil }
        return saved.lists[played.list]
    }

    /// Made as it's asked for, and not kept in the library.
    private static func isMade(_ playlistId: String) -> Bool {
        MusicMix.isMix(playlistId) || playlistId.hasPrefix(PlayQueue.downloadsPrefix)
    }

    // MARK: Following the library

    /// The library changed: a playlist renamed or deleted, a video taken out of one.
    func follow(_ context: ModelContext) {
        let mine = saved.played.filter { !Self.isMade($0.list) && !$0.list.hasPrefix(SharedPlaylist.idPrefix) && saved.lists[$0.list]?.videos == nil }
        guard !mine.isEmpty else { return }
        let ids = mine.map(\.video), profile = profile
        guard let items = try? context.fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { ids.contains($0.videoId) && $0.profileId == profile })) else { return }
        follow(holding: Set(items.map { "\($0.playlistId)|\($0.videoId)" }), of: mine.map { ($0.video, $0.list) }) { context.playlistName($0) }
    }

    /// (Apart from the library itself, for the checks.) `holding`: "playlist|video", for each that's in one.
    func follow(holding: Set<String>, name: (String) -> String) {
        follow(holding: holding, of: saved.played.filter { saved.lists[$0.list]?.videos == nil }.map { ($0.video, $0.list) }, name: name)
    }

    private func follow(holding: Set<String>, of mine: [(video: String, list: String)], name: (String) -> String) {
        goneFromLibrary = Set(mine.filter { !holding.contains("\($0.list)|\($0.video)") }.map(\.video))
        for list in Set(mine.map(\.list)) where mine.contains(where: { $0.list == list && !goneFromLibrary.contains($0.video) }) {
            let now = name(list)
            if saved.lists[list]?.name != now { saved.lists[list]?.name = now }
        }
        changed()
    }

    /// The shared playlists changed.
    func followShared(_ lists: [SharedPlaylist]) {
        let mine = saved.played.filter { $0.list.hasPrefix(SharedPlaylist.idPrefix) }
        guard !mine.isEmpty else { return }
        let now = Dictionary(lists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        goneFromShared = Set(mine.filter { played in now[played.list]?.items.contains { $0.videoId == played.video } != true }.map(\.video))
        for list in now.values where saved.lists[list.id] != nil { saved.lists[list.id]?.name = list.name }
        changed()
    }

    // MARK: Keeping

    /// Another profile is showing: its own.
    func open(profile: String) {
        self.profile = profile
        read()
    }

    private func changed() {
        if saved.played.count > Self.most { saved.played.removeFirst(saved.played.count - Self.most) }
        let used = Set(saved.played.map(\.list))
        if saved.lists.contains(where: { !used.contains($0.key) }) { saved.lists = saved.lists.filter { used.contains($0.key) } }
        name()
        write()
    }

    private func name() {
        let now = Dictionary(saved.played.compactMap { played -> (String, String)? in
            guard !goneFromLibrary.contains(played.video), !goneFromShared.contains(played.video), let list = saved.lists[played.list] else { return nil }
            return (played.video, list.name)
        }, uniquingKeysWith: { _, last in last })
        // (Only a real change is announced: every row that says one looks here.)
        if now != names { names = now }
    }

    private static var folder: URL {
        #if os(tvOS)
        URL.cachesDirectory.appending(path: "MeTube", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "MeTube", directoryHint: .isDirectory)
        #endif
    }

    private static func file(_ profile: String, in folder: URL) -> URL {
        folder.appending(path: "played-lists-\(profile.isEmpty ? "main" : profile).json")
    }

    private func read() {
        (goneFromLibrary, goneFromShared) = ([], [])
        saved = folder.flatMap { try? Data(contentsOf: Self.file(profile, in: $0)) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        name()
    }

    /// Off the main thread, one after another, so the last one stands.
    private func write() {
        guard let folder else { return }
        let saved = saved, file = Self.file(profile, in: folder), before = writing
        writing = Task.detached(priority: .utility) {
            await before?.value
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
        }
    }

    /// What's being written has been (the checks).
    func written() async { await writing?.value }

    /// A profile was deleted.
    static func erase(_ profile: String) {
        if profile == shared.profile { shared.forgetAll() }
        try? FileManager.default.removeItem(at: file(profile, in: folder))
    }
}
