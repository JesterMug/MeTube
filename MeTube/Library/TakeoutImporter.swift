#if !os(tvOS)
import Foundation
import SwiftData

/// Imports a YouTube export from Google Takeout (takeout.google.com → YouTube and YouTube Music):
/// subscriptions, playlists (Watch Later and Liked videos included), the YouTube Music library and
/// watch history.
///
/// Takeout layouts vary by year and language, so files are found by name anywhere under the chosen
/// folder rather than by a fixed path:
/// - `subscriptions.csv`: Channel Id, Channel Url, Channel Title
/// - `<playlist title>-videos.csv` (or `<title>.csv` in older exports): Video ID, timestamp
/// - `playlists.csv`: every playlist, by title (tells a deleted playlist from one left out)
/// - `music library songs.csv`: Video ID, Song Title, Album Title, Artist Name 1, Artist Name 2, …
///   (becomes the Music Library playlist, newest first as in the file)
/// - `watch-history.json`: [{ title: "Watched …", titleUrl, subtitles: [{ name, url }], time }]
///   (the HTML history format can't be read; choose JSON in Takeout)
///
/// Importing again brings the library up to date with YouTube: what's new is added, newer viewings
/// move History along, and what was removed on YouTube since the last import is removed here too.
/// Only what an import brought in is ever removed: channels and videos added in KoTube stay, and so
/// does anything the export leaves out (a part not chosen in Takeout, history YouTube deleted itself).
enum TakeoutImporter {
    struct Result: Sendable {
        var subscriptionsAdded = 0
        var subscriptionsRemoved = 0
        var playlistsAdded = 0
        var playlistsRemoved = 0
        var playlistVideosAdded = 0
        var playlistVideosRemoved = 0
        var songsAdded = 0
        var songsRemoved = 0
        var historyAdded = 0
        /// Plays from YouTube Music's history, kept for Recap's music card (they aren't History entries).
        var musicPlaysAdded = 0
        var historyUpdated = 0
        var historyRemoved = 0
        var historyWasHTML = false
        /// The export is older than the one imported before: what it lacks may have been added on
        /// YouTube since, so nothing was removed.
        var olderThanLast = false
        /// Nothing earlier to compare with (the first import on this device), though the library
        /// already had some of it: removals carry over from the next import.
        var removalsStartNextTime = false

        var summary: String {
            var added: [String] = []
            if subscriptionsAdded > 0 { added.append(counted(subscriptionsAdded, "subscription")) }
            if playlistVideosAdded > 0 {
                added.append(counted(playlistVideosAdded, "video") + " to playlists"
                             + (playlistsAdded > 0 ? " (\(counted(playlistsAdded, "new playlist")))" : ""))
            }
            if songsAdded > 0 { added.append(counted(songsAdded, "song") + " to Music Library") }
            if historyAdded > 0 { added.append(counted(historyAdded, "history entry", "history entries")) }
            if musicPlaysAdded > 0 { added.append(counted(musicPlaysAdded, "YouTube Music play") + " for Recap") }
            var lines = [added.isEmpty ? "Nothing new to add." : "Added \(added.formatted(.list(type: .and)))."]
            if historyUpdated > 0 {
                lines.append("Updated when you last watched \(counted(historyUpdated, "video")).")
            }
            var removed: [String] = []
            if subscriptionsRemoved > 0 { removed.append(counted(subscriptionsRemoved, "subscription")) }
            if playlistsRemoved > 0 { removed.append(counted(playlistsRemoved, "playlist")) }
            if playlistVideosRemoved > 0 { removed.append(counted(playlistVideosRemoved, "playlist video")) }
            if songsRemoved > 0 { removed.append(counted(songsRemoved, "song")) }
            if historyRemoved > 0 { removed.append(counted(historyRemoved, "history entry", "history entries")) }
            if olderThanLast {
                lines.append("This export is older than the one you imported before, so nothing was removed.")
            } else if !removed.isEmpty {
                lines.append("Removed what you removed on YouTube: \(removed.formatted(.list(type: .and))).")
            } else if removalsStartNextTime, !olderThanLast {
                lines.append("From your next import on, subscriptions, playlist videos and songs you remove on YouTube are removed here too.")
            }
            if historyWasHTML {
                lines.append("Watch history was exported as HTML, which can't be read. Export again with JSON chosen for history to bring it in.")
            }
            return lines.joined(separator: "\n\n")
        }
    }

    /// What the last import on this device brought in, so the next can tell what was removed on
    /// YouTube in between. Kept per profile, next to the library.
    struct Snapshot: Codable, Sendable, Equatable {
        var importedAt: Date
        /// Channel IDs in the export's subscriptions.
        var subscriptions: Set<String>?
        /// Video IDs in each exported playlist, by KoTube playlist ID.
        var playlists: [String: Set<String>]
        /// The latest date the export holds (a viewing, or a video added to a playlist): how recent it
        /// is. Nil in snapshots kept before this was.
        var newest: Date? = nil
    }

    enum ImportError: LocalizedError {
        case nothingFound, tooLarge, noRoom
        var errorDescription: String? {
            switch self {
            case .nothingFound: "No YouTube data was found there. Choose the unzipped Takeout folder (or the YouTube folder inside it)."
            case .tooLarge: "This file unzips to far more than a YouTube export should, so it was stopped. If you trust it, unzip it yourself and choose the folder."
            case .noRoom: "There isn't enough free space on this Mac to unzip it."
            }
        }
    }

    /// Imports the export at `root` into `profile`'s library, given the snapshot of the previous
    /// import (nil if none), and returns what changed with the snapshot to keep for next time.
    ///
    /// `progress` is told what's being read and how far along the whole import is (0...1), a few
    /// times a second at most.
    static func run(from root: URL, into context: ModelContext, profile: String, previous: Snapshot?,
                    now: Date = .now, progress: (@Sendable (String, Double) -> Void)? = nil) throws -> (result: Result, snapshot: Snapshot) {
        progress?("Looking through the export…", 0)
        let files = allFiles(under: root)
        var result = Result()
        // An export older than the last one imported (a zip found again later): what it lacks may have
        // been added on YouTube since, so it only adds, and the last import stays the one to compare with.
        let historyFile = files.first { $0.lastPathComponent.lowercased() == "watch-history.json" }
        // (Read once: a long history is tens of megabytes.)
        let history = historyFile.flatMap(historyEntries(in:))
        let newest = newestDate(history: history, in: files)
        let lastImport = previous
        var previous = previous
        if let before = previous?.newest, let newest, newest < before.addingTimeInterval(-86_400) {
            result.olderThanLast = true
            previous = nil
        }
        // Another YouTube account's export (hardly a channel in common): it adds to the library, and takes
        // nothing of the first one's away.
        if let known = previous?.subscriptions, known.count >= 10, let exported = files.first(where: { $0.lastPathComponent.lowercased() == "subscriptions.csv" }).flatMap(csvRows).map({ Set(channels(in: $0).keys) }), exported.count >= 5,
           exported.intersection(known).count * 5 < min(exported.count, known.count) {
            previous = nil
        }
        var snapshot = Snapshot(importedAt: now, subscriptions: previous?.subscriptions, playlists: previous?.playlists ?? [:], newest: newest)
        var found = false

        // How the bar divides: a step for subscriptions, one per playlist, one for the music library,
        // and the watch history (by far the longest when there is one) as much as everything else.
        let playlistCount = files.filter(isPlaylistCSV).count
        let small = Double(2 + playlistCount), total = small * (historyFile == nil ? 1 : 2) + 1
        var done = 0.0
        func step(_ label: String) { progress?(label, done / total); done += 1 }

        if let file = files.first(where: { $0.lastPathComponent.lowercased() == "subscriptions.csv" }) {
            found = true
            step("Subscriptions…")
            importSubscriptions(from: file, into: context, profile: profile, previous: previous, snapshot: &snapshot, result: &result)
        }

        let playlistFiles = files.filter(isPlaylistCSV)
        let playlistIndex = files.first { $0.lastPathComponent.lowercased() == "playlists.csv" }
        if !playlistFiles.isEmpty || playlistIndex != nil { found = true }
        var exportedLists: Set<String> = []
        let descriptions = playlistIndex.flatMap(playlistDescriptions(in:)) ?? [:]
        for (index, file) in playlistFiles.enumerated() {
            step("Playlist \(index + 1) of \(playlistFiles.count)…")
            if let id = importPlaylist(from: file, into: context, profile: profile, previous: previous, snapshot: &snapshot, result: &result) {
                exportedLists.insert(id)
                // Its description on YouTube, when it has none here yet.
                if id.hasPrefix(importedPrefix), let about = descriptions[playlistTitle(of: file).lowercased()],
                   let list = fetchPlaylist(id, profile: profile, in: context), list.takesSourceAbout {
                    list.about = about
                }
            }
        }
        if let playlistIndex, let titles = playlistTitles(in: playlistIndex) {
            removeDeletedPlaylists(titles: titles, exported: exportedLists, from: context, profile: profile,
                                   previous: previous, snapshot: &snapshot, result: &result)
        }

        if let file = files.first(where: isMusicLibraryCSV) {
            found = true
            step("Music library…")
            importMusicLibrary(from: file, into: context, profile: profile, previous: previous, snapshot: &snapshot, result: &result)
        }

        if historyFile != nil {
            found = true
            progress?("Watch history…", small / total)
            importHistory(history ?? [], into: context, profile: profile, result: &result) { fraction, count in
                progress?("Watch history: \(count.formatted()) viewings…", (small + small * fraction) / total)
            }
        } else if files.contains(where: { $0.lastPathComponent.lowercased() == "watch-history.html" }) {
            found = true
            result.historyWasHTML = true
        }

        guard found else { throw ImportError.nothingFound }
        progress?("Saving…", (total - 1) / total)
        try context.save()
        progress?("Saving…", 1)
        if result.olderThanLast, let lastImport {
            result.removalsStartNextTime = false
            return (result, lastImport)
        }
        // Stamped once everything is in: what this import added is dated before it, and anything
        // added in KoTube from now on is dated after it (so a later import never removes it).
        snapshot.importedAt = .now
        return (result, snapshot)
    }

    #if os(macOS)
    /// Takeout downloads arrive zipped; unzips into a new temporary folder (macOS's `ditto`), which
    /// the caller removes when done. Nil when `url` isn't a zip.
    ///
    /// A small file can unzip to more than the disk holds, and what a zip says of its own size can be wrong:
    /// what's written is measured as it goes, and stopped past `limit` or when the disk is nearly full.
    static func unzipIfNeeded(_ url: URL, limit: Int64? = nil) async throws -> URL? {
        guard url.pathExtension.lowercased() == "zip" else { return nil }
        let zipped = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        // (Lists and history shrink a lot but are small. Only your own videos make an export large, and those hardly shrink.)
        let limit = limit ?? max(4_000_000_000, zipped * 3)
        let destination = URL.temporaryDirectory.appending(path: "KoTube-Takeout-\(UUID().uuidString)", directoryHint: .isDirectory)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", url.path, destination.path]
        do {
            try process.run()
            while process.isRunning {
                try await Task.sleep(for: .milliseconds(100))
                try checkRoom(for: destination, limit: limit)
            }
            // (It can be done before it was first measured.)
            try checkRoom(for: destination, limit: limit)
            guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
            return destination
        } catch {
            if process.isRunning { process.terminate(); process.waitUntilExit() }
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// Left free on the disk by a large export. (One without your videos in it takes next to nothing, and is let through.)
    private static let spare: Int64 = 2_000_000_000

    private static func checkRoom(for folder: URL, limit: Int64) throws {
        var written: Int64 = 0
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        while let file = files?.nextObject() as? URL {
            written += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if written > limit { throw ImportError.tooLarge }
        }
        guard written > 200_000_000 else { return }
        // (With what macOS would clear away to make room.)
        let free = try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let free, free < spare { throw ImportError.noRoom }
    }
    #endif

    // MARK: Subscriptions

    /// The channels a subscriptions file lists: ID and name.
    private static func channels(in rows: [[String]]) -> [String: String] {
        var exported: [String: String] = [:]
        for row in rows.dropFirst() where row.count >= 3 {
            let id = row[0].trimmingCharacters(in: .whitespaces)
            if id.hasPrefix("UC"), exported[id] == nil { exported[id] = row[2] }
        }
        return exported
    }

    private static func importSubscriptions(from file: URL, into context: ModelContext, profile: String, previous: Snapshot?,
                                            snapshot: inout Snapshot, result: inout Result) {
        // Unreadable: leave the library (and the snapshot) as they are rather than read it as "none".
        guard let rows = csvRows(file), !rows.isEmpty else { return }
        let exported = channels(in: rows)
        let existing = (try? context.fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        var have = Set(existing.map(\.channelId))
        if previous == nil, !have.isDisjoint(with: exported.keys) { result.removalsStartNextTime = true }

        for (id, name) in exported.sorted(by: { $0.key < $1.key }) where have.insert(id).inserted {
            let subscription = Subscription(channelId: id, name: name)
            subscription.profileId = profile
            subscription.origin = ImportOrigin.takeout
            context.insert(subscription)
            result.subscriptionsAdded += 1
        }
        // Unsubscribed on YouTube since the last import (unless subscribed again in KoTube since).
        if let previous, let before = previous.subscriptions {
            for subscription in existing where before.contains(subscription.channelId) && exported[subscription.channelId] == nil
                && subscription.subscribedAt < previous.importedAt {
                context.delete(subscription)
                result.subscriptionsRemoved += 1
            }
        }
        snapshot.subscriptions = Set(exported.keys)
    }

    // MARK: Playlists

    private static let importedPrefix = "takeout:"

    private static func isPlaylistCSV(_ file: URL) -> Bool {
        let name = file.lastPathComponent.lowercased()
        guard name.hasSuffix(".csv"), name != "subscriptions.csv", name != "playlists.csv",
              file.pathComponents.contains(where: { $0.lowercased() == "playlists" }) else { return false }
        return true
    }

    private static func playlistTitle(of file: URL) -> String {
        let title = file.deletingPathExtension().lastPathComponent
        return title.lowercased().hasSuffix("-videos") ? String(title.dropLast("-videos".count)) : title
    }

    /// The KoTube playlist an exported one goes into: Watch Later and Liked videos into KoTube's own.
    private static func playlistId(forTitle title: String) -> String {
        if title.caseInsensitiveCompare("Watch later") == .orderedSame { return Playlist.watchLaterId }
        if title.caseInsensitiveCompare("Liked videos") == .orderedSame { return Playlist.likedId }
        return importedPrefix + title
    }

    /// Imports one playlist's videos; returns its KoTube playlist ID (nil when the file couldn't be read).
    private static func importPlaylist(from file: URL, into context: ModelContext, profile: String, previous: Snapshot?,
                                       snapshot: inout Snapshot, result: inout Result) -> String? {
        // Older exports start with a block about the playlist itself, then a blank line, then the videos
        // under their own heading: the videos start below whichever row names a video ID column.
        guard let allRows = csvRows(file),
              let headerRow = allRows.firstIndex(where: { row in row.contains { $0.lowercased().contains("video id") } }) else { return nil }
        let rows = Array(allRows[headerRow...])
        let header = rows[0]
        guard let idColumn = column(in: header, where: { $0.contains("video id") }) else { return nil }
        let timeColumn = column(in: header) { $0.contains("timestamp") || $0.contains("time added") }
        let title = playlistTitle(of: file)
        let id = playlistId(forTitle: title)

        if fetchPlaylist(id, profile: profile, in: context) == nil {
            let name = id == Playlist.watchLaterId ? "Watch Later" : id == Playlist.likedId ? "Liked Videos" : title
            let playlist = Playlist(playlistId: id, name: name)
            playlist.profileId = profile
            context.insert(playlist)
            if id.hasPrefix(importedPrefix) { result.playlistsAdded += 1 }
        }

        let videos = rows.dropFirst().compactMap { row -> ExportedVideo? in
            guard let video = videoId(in: row, at: idColumn) else { return nil }
            return ExportedVideo(id: video, addedAt: timeColumn.flatMap { row.count > $0 ? parseDate(row[$0]) : nil })
        }
        let (added, removed) = merge(videos, into: id, context: context, profile: profile, previous: previous,
                                     snapshot: &snapshot, result: &result)
        result.playlistVideosAdded += added
        result.playlistVideosRemoved += removed
        return id
    }

    /// One video an exported list holds, with what the export says about it.
    struct ExportedVideo {
        let id: String
        var title = ""
        var author: String?
        /// When it was added to the list; nil keeps the export's order (first is newest).
        var addedAt: Date?
    }

    /// Brings the KoTube playlist `id` in line with the exported list: adds the videos it doesn't have
    /// (and fills in titles it's missing), then removes the ones the last import brought in that the
    /// export no longer has. Returns how many were added and removed.
    private static func merge(_ videos: [ExportedVideo], into id: String, context: ModelContext, profile: String,
                              previous: Snapshot?, snapshot: inout Snapshot, result: inout Result) -> (added: Int, removed: Int) {
        let items = fetchItems(in: id, profile: profile, from: context)
        if previous == nil, !items.isEmpty { result.removalsStartNextTime = true }
        var have = Dictionary(items.map { ($0.videoId, $0) }, uniquingKeysWith: { first, _ in first })
        var exported: Set<String> = []
        var added = 0
        let dates = Self.addedDates(for: videos, have: have, now: .now)
        for video in videos where exported.insert(video.id).inserted {
            if let item = have[video.id] {
                if item.title.isEmpty, !video.title.isEmpty {
                    item.title = video.title
                    item.author = video.author
                }
                continue
            }
            let summary = VideoSummary(id: video.id, title: video.title, author: video.author, channelId: nil, duration: nil,
                                       thumbnail: nil, views: nil, published: nil)
            let item = PlaylistItem(playlistId: id, video: summary, addedAt: dates[video.id] ?? .now)
            item.profileId = profile
            item.origin = ImportOrigin.takeout
            context.insert(item)
            have[video.id] = item
            added += 1
        }
        var removed = 0
        if let previous, let before = previous.playlists[id] {
            removed = removeItems(items, wereIn: before, notIn: exported, before: previous.importedAt, from: context)
        }
        if added > 0 || removed > 0 { fetchPlaylist(id, profile: profile, in: context)?.updatedAt = .now }
        snapshot.playlists[id] = exported
        return (added, removed)
    }

    /// When each video new to the playlist counts as added. A KoTube playlist is newest first, so its
    /// order is its dates (see `PlaylistOrder`).
    ///
    /// Dated in order, newest or oldest first: the real dates (as a playlist added to over time).
    /// Put in an order of its own by hand: the export's order, each a moment below the one above and
    /// above the one below (dated as it really was where that fits). Undated: the export's order.
    /// Videos already here keep their place, and new ones go in beside their neighbours in the export.
    static func addedDates(for exported: [ExportedVideo], have: [String: PlaylistItem], now: Date) -> [String: Date] {
        var seen: Set<String> = []
        var videos = exported.filter { seen.insert($0.id).inserted }
        let stamps = videos.compactMap(\.addedAt)
        // Oldest first (YouTube's own order when new videos go at the bottom): read from the bottom up.
        if stamps.count == videos.count, zip(stamps, stamps.dropFirst()).allSatisfy({ $0 <= $1 }),
           zip(stamps, stamps.dropFirst()).contains(where: { $0 < $1 }) {
            videos.reverse()
        }
        var order: [Date?] = videos.map { have[$0.id]?.addedAt }
        var dates: [String: Date] = [:]
        for index in videos.indices where order[index] == nil {
            let above = order[..<index].last { $0 != nil } ?? nil
            let below = order[(index + 1)...].first { $0 != nil } ?? nil
            var date = videos[index].addedAt ?? now
            if let above, date >= above { date = above.addingTimeInterval(-0.001) }
            if let below, date <= below {
                if let above, above > below { date = below.addingTimeInterval(above.timeIntervalSince(below) / 2) }
                else if above == nil { date = below.addingTimeInterval(0.001) }
            }
            order[index] = date
            dates[videos[index].id] = date
        }
        return dates
    }

    // MARK: Music library

    /// `music library songs.csv`, in the "music (library and uploads)" folder.
    private static func isMusicLibraryCSV(_ file: URL) -> Bool {
        let name = file.lastPathComponent.lowercased()
        return name.hasSuffix(".csv") && name.contains("library songs")
    }

    /// Songs saved to the YouTube Music library go into the Music Library playlist, titled and
    /// credited as in YouTube Music. Re-importing adds and removes songs as for any other playlist.
    private static func importMusicLibrary(from file: URL, into context: ModelContext, profile: String, previous: Snapshot?,
                                           snapshot: inout Snapshot, result: inout Result) {
        guard let rows = csvRows(file), let header = rows.first,
              let idColumn = column(in: header, where: { $0.contains("video id") }) else { return }
        let titleColumn = column(in: header) { $0.contains("song title") } ?? column(in: header) { $0.contains("title") && !$0.contains("album") }
        let artistColumns = header.indices.filter { header[$0].lowercased().contains("artist") }

        let songs = rows.dropFirst().compactMap { row -> ExportedVideo? in
            guard let video = videoId(in: row, at: idColumn) else { return nil }
            let title = titleColumn.flatMap { row.count > $0 ? row[$0].trimmingCharacters(in: .whitespaces) : nil } ?? ""
            let artists = artistColumns.compactMap { row.count > $0 ? row[$0].trimmingCharacters(in: .whitespaces) : nil }.filter { !$0.isEmpty }
            return ExportedVideo(id: video, title: title, author: artists.isEmpty ? nil : artists.joined(separator: ", "))
        }
        let id = Playlist.musicLibraryId
        if fetchPlaylist(id, profile: profile, in: context) == nil {
            // An empty library makes no playlist; one removed in KoTube comes back with the next import.
            guard !songs.isEmpty else { return }
            let playlist = Playlist(playlistId: id, name: "Music Library", details: "From YouTube Music")
            playlist.profileId = profile
            context.insert(playlist)
        }
        let (added, removed) = merge(songs, into: id, context: context, profile: profile, previous: previous,
                                     snapshot: &snapshot, result: &result)
        result.songsAdded += added
        result.songsRemoved += removed
    }

    // MARK: CSV columns

    /// The first column whose (lowercased) heading matches.
    private static func column(in header: [String], where matches: (String) -> Bool) -> Int? {
        header.firstIndex { matches($0.lowercased()) }
    }

    /// The video ID in `row`'s `column`, if it holds one.
    private static func videoId(in row: [String], at column: Int) -> String? {
        guard row.count > column else { return nil }
        let id = row[column].trimmingCharacters(in: .whitespaces)
        return id.count == 11 && Incoming.isPlainId(id) ? id : nil
    }

    /// Playlists an earlier import brought in that are gone from YouTube's list of playlists: their
    /// imported videos go, and the playlist too once nothing is left in it.
    private static func removeDeletedPlaylists(titles: Set<String>, exported: Set<String>, from context: ModelContext, profile: String,
                                               previous: Snapshot?, snapshot: inout Snapshot, result: inout Result) {
        guard let previous else { return }
        for (id, before) in previous.playlists where id.hasPrefix(importedPrefix) && !exported.contains(id) {
            guard !titles.contains(id.dropFirst(importedPrefix.count).lowercased()) else { continue }
            let items = fetchItems(in: id, profile: profile, from: context)
            let removed = removeItems(items, wereIn: before, notIn: [], before: previous.importedAt, from: context)
            result.playlistVideosRemoved += removed
            snapshot.playlists[id] = nil
            if removed == items.count, let playlist = fetchPlaylist(id, profile: profile, in: context) {
                context.delete(playlist)
                result.playlistsRemoved += 1
            }
        }
    }

    /// Deletes the items the last import brought in (`before`) that this one doesn't have, unless
    /// they were added again since; returns how many.
    private static func removeItems(_ items: [PlaylistItem], wereIn before: Set<String>, notIn exported: Set<String>,
                                    before importedAt: Date, from context: ModelContext) -> Int {
        var removed = 0
        for item in items where before.contains(item.videoId) && !exported.contains(item.videoId) && item.addedAt < importedAt {
            context.delete(item)
            removed += 1
        }
        return removed
    }

    /// Titles in `playlists.csv` (lowercased), or nil if it can't be read.
    private static func playlistTitles(in file: URL) -> Set<String>? {
        guard let rows = csvRows(file), let header = rows.first,
              let column = header.firstIndex(where: { $0.lowercased().contains("title") }) else { return nil }
        return Set(rows.dropFirst().compactMap { row in
            row.count > column ? row[column].trimmingCharacters(in: .whitespaces).lowercased() : nil
        })
    }

    /// Each playlist's description in YouTube's list of playlists, by its title (lowercased). Only
    /// those that have one.
    private static func playlistDescriptions(in file: URL) -> [String: String]? {
        guard let rows = csvRows(file), let header = rows.first,
              let titleColumn = column(in: header, where: { $0.contains("title") && !$0.contains("language") }),
              let aboutColumn = column(in: header, where: { $0.contains("description") && !$0.contains("language") }) else { return nil }
        var found: [String: String] = [:]
        for row in rows.dropFirst() where row.count > max(titleColumn, aboutColumn) {
            let about = row[aboutColumn].trimmingCharacters(in: .whitespacesAndNewlines)
            if !about.isEmpty { found[row[titleColumn].trimmingCharacters(in: .whitespaces).lowercased()] = about }
        }
        return found
    }

    private static func fetchPlaylist(_ id: String, profile: String, in context: ModelContext) -> Playlist? {
        try? context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.playlistId == id && $0.profileId == profile })).first
    }

    private static func fetchItems(in id: String, profile: String, from context: ModelContext) -> [PlaylistItem] {
        (try? context.fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == id && $0.profileId == profile }))) ?? []
    }

    // MARK: History

    private struct HistoryEntry: Decodable {
        let header: String?
        let title: String?
        let titleUrl: String?
        let subtitles: [Subtitle]?
        let time: String?
        let details: [Detail]?
        struct Subtitle: Decodable { let name: String?; let url: String? }
        struct Detail: Decodable { let name: String? }
    }

    private struct Viewing {
        let videoId: String
        let title: String
        let channelId: String?
        let channelName: String?
        let watched: Date?
        /// Played in YouTube Music: it counts in Recap's music, and isn't a video to resume in History.
        let isMusic: Bool
    }

    private static func historyEntries(in file: URL) -> [HistoryEntry]? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return try? JSONDecoder().decode([HistoryEntry].self, from: data)
    }

    private static func importHistory(_ entries: [HistoryEntry], into context: ModelContext, profile: String, result: inout Result,
                                      progress: (Double, Int) -> Void = { _, _ in }) {
        // Ads appear in history as "From Google Ads". YouTube Music plays come along for Recap only.
        let viewings: [Viewing] = entries.compactMap { entry in
            let isMusic = entry.header == "YouTube Music"
            guard entry.header == "YouTube" || isMusic, entry.details?.contains(where: { $0.name == "From Google Ads" }) != true,
                  let videoId = entry.titleUrl.flatMap(videoId(fromWatchURL:)) else { return nil }
            let channel = entry.subtitles?.first
            return Viewing(videoId: videoId,
                           title: (entry.title ?? "").replacingOccurrences(of: #"^Watched\s+"#, with: "", options: .regularExpression),
                           channelId: channel?.url.flatMap { URL(string: $0)?.pathComponents.last }.flatMap { $0.hasPrefix("UC") ? $0 : nil },
                           channelName: channel?.name,
                           watched: entry.time.flatMap(parseDate),
                           isMusic: isMusic)
        }

        var records: [String: WatchRecord] = [:]
        for record in (try? context.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile }))) ?? [] {
            if let kept = records[record.videoId], kept.lastWatched >= record.lastWatched { continue }
            records[record.videoId] = record
        }
        let source = "takeout"
        let logged = (try? context.fetch(FetchDescriptor<WatchSession>(
            predicate: #Predicate { $0.profileId == profile && $0.source == source }))) ?? []
        var loggedIds = Set(logged.map(\.sessionId))
        var exportedIds: Set<String> = []
        var seen: Set<String> = []

        for (index, viewing) in viewings.enumerated() {
            if index % 500 == 0 { progress(Double(index) / Double(max(viewings.count, 1)), index) }
            // Every viewing also goes into the watch log (for Recap); IDs made from the video and the
            // time mean importing the same export twice adds nothing.
            if let watched = viewing.watched {
                let id = WatchLog.importedId(source, videoId: viewing.videoId, at: watched, profile: profile)
                exportedIds.insert(id)
                if WatchLog.isEnabled, loggedIds.insert(id).inserted {
                    let session = WatchSession(sessionId: id, videoId: viewing.videoId, title: viewing.title, channelId: viewing.channelId,
                                               channelName: viewing.channelName, startedAt: watched, lengthSeconds: nil, source: source)
                    session.profileId = profile
                    if viewing.isMusic {
                        session.kind = WatchKind.music
                        result.musicPlaysAdded += 1
                    }
                    context.insert(session)
                }
            }
            // History: the most recent viewing of each video (the export lists newest first). A song
            // played in YouTube Music isn't something to pick up where you left off.
            guard !viewing.isMusic, seen.insert(viewing.videoId).inserted else { continue }
            let watched = viewing.watched ?? .now
            if let record = records[viewing.videoId] {
                if record.title.isEmpty { record.title = viewing.title }
                if record.author == nil { record.author = viewing.channelName }
                if record.channelId == nil { record.channelId = viewing.channelId }
                if let date = viewing.watched, date > record.lastWatched {
                    record.lastWatched = date
                    result.historyUpdated += 1
                }
            } else {
                let record = WatchRecord(videoId: viewing.videoId, title: viewing.title, author: viewing.channelName,
                                         channelId: viewing.channelId, lengthSeconds: nil, lastWatched: watched)
                record.profileId = profile
                context.insert(record)
                records[viewing.videoId] = record
                result.historyAdded += 1
            }
        }

        // Viewings removed from YouTube's history: only within the time the export covers, so history
        // YouTube deleted on its own (auto-delete) stays here, Recap included.
        // (And not after the export was made: what was watched since isn't in it.)
        guard let oldest = viewings.compactMap(\.watched).min(), let newest = viewings.compactMap(\.watched).max() else { return }
        let removed = logged.filter { $0.startedAt >= oldest && $0.startedAt <= newest && !exportedIds.contains($0.sessionId) }
        guard !removed.isEmpty else { return }
        // Nearly nothing in common with what's here from those days: another account's export, which says
        // nothing of what was taken out of this one's.
        let covered = logged.count { $0.startedAt >= oldest && $0.startedAt <= newest }
        guard covered < 20 || (covered - removed.count) * 5 >= covered else { return }
        let removedIds = Set(removed.map(\.sessionId))
        let removedTimes = Dictionary(grouping: removed, by: \.videoId).mapValues { Set($0.map { Int($0.startedAt.timeIntervalSince1970) }) }
        removed.forEach { context.delete($0) }
        for (videoId, times) in removedTimes {
            guard let record = records[videoId] else { continue }
            let others = ((try? context.fetch(FetchDescriptor<WatchSession>(
                predicate: #Predicate { $0.profileId == profile && $0.videoId == videoId }))) ?? [])
                .filter { !removedIds.contains($0.sessionId) }
            // "history" entries are estimates made from the record itself, not viewings of their own.
            let viewingsLeft = others.filter { $0.source != "history" }
            if viewingsLeft.isEmpty, record.position == 0 {
                others.forEach { context.delete($0) }
                context.delete(record)
                result.historyRemoved += 1
            } else if times.contains(Int(record.lastWatched.timeIntervalSince1970)), let latest = viewingsLeft.map(\.startedAt).max() {
                // Its latest viewing was the one removed: History falls back to the one before.
                record.lastWatched = latest
            }
        }
    }

    // MARK: Helpers

    /// The latest date in the export: its newest viewing, or the newest video added to a playlist.
    private static func newestDate(history: [HistoryEntry]?, in files: [URL]) -> Date? {
        var newest: Date?
        func see(_ date: Date?) { if let date, date > newest ?? .distantPast { newest = date } }
        // (Newest first: a look at the first few is enough.)
        for entry in (history ?? []).prefix(50) { see(entry.time.flatMap(parseDate)) }
        for file in files where isPlaylistCSV(file) {
            guard let rows = csvRows(file), let headerRow = rows.firstIndex(where: { row in row.contains { $0.lowercased().contains("video id") } }),
                  let timeColumn = column(in: rows[headerRow], where: { $0.contains("timestamp") || $0.contains("time added") }) else { continue }
            for row in rows[(headerRow + 1)...] where row.count > timeColumn { see(parseDate(row[timeColumn])) }
        }
        return newest
    }

    private static func allFiles(under root: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    static func videoId(fromWatchURL string: String) -> String? {
        guard let components = URLComponents(string: string) else { return nil }
        if let id = components.queryItems?.first(where: { $0.name == "v" })?.value, id.count == 11, Incoming.isPlainId(id) { return id }
        if components.host?.contains("youtu.be") == true {
            let id = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return id.count == 11 && Incoming.isPlainId(id) ? id : nil
        }
        return nil
    }

    private static func parseDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: trimmed) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: trimmed) { return date }
        // Older playlist exports: "2021-03-04 05:06:07 UTC"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        return formatter.date(from: trimmed)
    }

    /// A small RFC 4180 reader: quoted fields may contain commas, quotes ("") and newlines. Nil when
    /// the file can't be read.
    static func csvRows(_ file: URL) -> [[String]]? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var iterator = text.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar?
        while let scalar = pending ?? iterator.next() {
            pending = nil
            if quoted {
                if scalar == "\"" {
                    let next = iterator.next()
                    if next == "\"" { field.unicodeScalars.append("\"") } else { quoted = false; pending = next }
                } else {
                    field.unicodeScalars.append(scalar)
                }
                continue
            }
            switch scalar {
            case "\"": quoted = true
            case ",": row.append(field); field = ""
            case "\n", "\r":
                if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
                row = []; field = ""
            default: field.unicodeScalars.append(scalar)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows.map { $0.map { $0.replacingOccurrences(of: "\u{FEFF}", with: "") } }
    }
}

extension TakeoutImporter.Snapshot {
    private static func url(for profile: String) -> URL {
        URL.applicationSupportDirectory.appending(path: "MeTube/Takeout", directoryHint: .isDirectory)
            .appending(path: "\(profile.isEmpty ? "main" : Incoming.fileName(for: profile)).json")
    }

    static func load(profile: String) -> Self? {
        guard let data = try? Data(contentsOf: url(for: profile)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(profile: String) {
        let url = Self.url(for: profile)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(self).write(to: url, options: .atomic)
        } catch {
            Log.library.error("Couldn't keep the import snapshot: \(error.logged, privacy: .public)")
        }
    }

    static func forget(profile: String) {
        try? FileManager.default.removeItem(at: url(for: profile))
    }
}

extension LibraryMaintenance {
    /// Runs a Takeout import on the background context: a history export can hold tens of thousands
    /// of viewings.
    func importTakeout(from folder: URL, profile: String, previous: TakeoutImporter.Snapshot?,
                       progress: (@Sendable (String, Double) -> Void)? = nil) throws
        -> (result: TakeoutImporter.Result, snapshot: TakeoutImporter.Snapshot) {
        do {
            return try TakeoutImporter.run(from: folder, into: modelContext, profile: profile, previous: previous, progress: progress)
        } catch {
            // Half an import isn't left waiting to be saved with whatever this worker does next.
            modelContext.rollback()
            throw error
        }
    }
}

/// After an import, fills in what Takeout leaves out: playlist video titles and channels (via YouTube's
/// public oEmbed endpoint) and avatars for imported channels (via the engine). Runs quietly in the
/// background, a few requests at a time, and only touches items still missing the information.
@MainActor
enum TakeoutBackfill {
    private static let askedKey = "takeout.asked", askedAtKey = "takeout.askedAt"

    /// Titles still missing from an import that was cut short (the app closed, the connection lost): a
    /// hundred more, once a day, a while after launch. A video asked for twice with no answer is gone.
    static func resumeIfNeeded(in context: ModelContext) async {
        let defaults = UserDefaults.standard
        guard Connection.isUp, !DataSaver.isActive,
              Date.now.timeIntervalSince1970 - defaults.double(forKey: askedAtKey) > 20 * 3600 else { return }
        var descriptor = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.title == "" })
        descriptor.fetchLimit = 2000
        var asked = defaults.dictionary(forKey: askedKey) as? [String: Int] ?? [:]
        let untitled = ((try? context.fetch(descriptor)) ?? []).filter { asked[$0.videoId, default: 0] < 2 }.prefix(100)
        guard !untitled.isEmpty else { return }
        defaults.set(Date.now.timeIntervalSince1970, forKey: askedAtKey)
        // (Once for each video, however many playlists it's in.)
        for (id, items) in Dictionary(grouping: untitled, by: \.videoId) {
            guard Connection.isUp else { break }
            if let info = await OEmbed.fetch(id) {
                for item in items where !item.isDeleted && item.modelContext != nil {
                    item.title = info.title
                    item.author = info.author_name
                }
            } else if Connection.isUp {
                asked[id, default: 0] += 1
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        defaults.set(asked, forKey: askedKey)
        context.saveOrLog()
    }

    ///
    /// Saved every few dozen titles, not after each handful: every save has the whole app look at the
    /// library again, and a save every second or so for minutes on end is what made the app seize up
    /// after an import. `progress` hears how many titles are in, of how many.
    static func run(in context: ModelContext, progress: @escaping @MainActor (Int, Int) -> Void = { _, _ in }) {
        Task {
            let untitled = (try? context.fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.title == "" }))) ?? []
            var unsaved = 0, filled = 0
            defer { progress(untitled.count, untitled.count) }
            for batch in stride(from: 0, to: untitled.count, by: 6).map({ Array(untitled[$0..<min($0 + 6, untitled.count)]) }) {
                progress(filled, untitled.count)
                let resolved = await withTaskGroup(of: (String, OEmbed?).self) { group in
                    // (Only their IDs go along: the library's own records are read here and nowhere else.)
                    let ids = batch.filter { !$0.isDeleted && $0.modelContext != nil }.map(\.videoId)
                    for id in ids { group.addTask { (id, await OEmbed.fetch(id)) } }
                    var found: [String: OEmbed] = [:]
                    for await (id, info) in group { if let info { found[id] = info } }
                    return found
                }
                // (Removed while its title was being asked for: nothing to fill in.)
                for item in batch where !item.isDeleted && item.modelContext != nil {
                    guard let info = resolved[item.videoId] else { continue }
                    item.title = info.title
                    item.author = info.author_name
                }
                filled += batch.count
                unsaved += batch.count
                if unsaved >= 60 {
                    context.saveOrLog()
                    unsaved = 0
                }
            }
            context.saveOrLog()
            // The titles are in: said now, not after the channel pictures below (which can take minutes).
            progress(untitled.count, untitled.count)

            let bare = (try? context.fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.avatarURL == nil }))) ?? []
            for sub in bare {
                guard !Task.isCancelled else { break }
                guard !sub.isDeleted, sub.modelContext != nil else { continue }
                let id = sub.channelId
                if let page = try? await YouTubeEngine.shared.quietly({ try await $0.channel(id) }), !sub.isDeleted, sub.modelContext != nil {
                    sub.avatarURL = page.avatar
                    if sub.name.isEmpty { sub.name = page.name }
                }
            }
            context.saveOrLog()
        }
    }

    private struct OEmbed: Decodable, Sendable {
        let title: String
        let author_name: String?

        static func fetch(_ videoId: String) async -> OEmbed? {
            var components = URLComponents(string: "https://www.youtube.com/oembed")!
            components.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoId)"),
                                     URLQueryItem(name: "format", value: "json")]
            guard let url = components.url, let (data, response) = try? await PrivateNetwork.session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try? JSONDecoder().decode(OEmbed.self, from: data)
        }
    }
}
#endif
