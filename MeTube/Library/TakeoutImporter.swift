#if !os(tvOS)
import Foundation
import SwiftData

/// Imports a YouTube export from Google Takeout (takeout.google.com → YouTube and YouTube Music):
/// subscriptions, playlists (Watch Later and Liked videos included) and watch history.
///
/// Takeout layouts vary by year and language, so files are found by name anywhere under the chosen
/// folder rather than by a fixed path:
/// - `subscriptions.csv`: Channel Id, Channel Url, Channel Title
/// - `<playlist title>-videos.csv` (or `<title>.csv` in older exports): Video ID, timestamp
/// - `watch-history.json`: [{ title: "Watched …", titleUrl, subtitles: [{ name, url }], time }]
///   (the HTML history format can't be read; choose JSON in Takeout)
///
/// Everything merges into the existing library: nothing already there is duplicated or overwritten.
enum TakeoutImporter {
    struct Result {
        var subscriptionsAdded = 0
        var playlistsAdded = 0
        var playlistVideosAdded = 0
        var historyAdded = 0
        var historyWasHTML = false

        var summary: String {
            var lines = ["Added \(subscriptionsAdded) subscriptions, \(playlistVideosAdded) videos in \(playlistsAdded) new playlists, and \(historyAdded) history entries."]
            if historyWasHTML {
                lines.append("Watch history was exported as HTML, which can't be read. Export again with JSON chosen for history to bring it in.")
            }
            return lines.joined(separator: "\n\n")
        }
    }

    enum ImportError: LocalizedError {
        case nothingFound
        var errorDescription: String? {
            "No YouTube data was found there. Choose the unzipped Takeout folder (or the YouTube folder inside it)."
        }
    }

    @MainActor
    static func run(from root: URL, into context: ModelContext) throws -> Result {
        let files = allFiles(under: root)
        var result = Result()
        var found = false

        if let subscriptions = files.first(where: { $0.lastPathComponent.lowercased() == "subscriptions.csv" }) {
            found = true
            importSubscriptions(from: subscriptions, into: context, result: &result)
        }

        let playlistFiles = files.filter { isPlaylistCSV($0) }
        if !playlistFiles.isEmpty { found = true }
        for file in playlistFiles {
            importPlaylist(from: file, into: context, result: &result)
        }

        if let history = files.first(where: { $0.lastPathComponent.lowercased() == "watch-history.json" }) {
            found = true
            importHistory(from: history, into: context, result: &result)
        } else if files.contains(where: { $0.lastPathComponent.lowercased() == "watch-history.html" }) {
            found = true
            result.historyWasHTML = true
        }

        guard found else { throw ImportError.nothingFound }
        try context.save()
        return result
    }

    #if os(macOS)
    /// Takeout downloads arrive zipped; unzip next to a temporary folder first (macOS's `ditto`).
    static func unzipIfNeeded(_ url: URL) throws -> URL {
        guard url.pathExtension.lowercased() == "zip" else { return url }
        let destination = URL.temporaryDirectory.appending(path: "MeTube-Takeout-\(UUID().uuidString)", directoryHint: .isDirectory)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", url.path, destination.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return destination
    }
    #endif

    // MARK: Subscriptions

    @MainActor
    private static func importSubscriptions(from file: URL, into context: ModelContext, result: inout Result) {
        for row in csvRows(file).dropFirst() where row.count >= 3 {
            let id = row[0].trimmingCharacters(in: .whitespaces)
            guard id.hasPrefix("UC"), context.subscription(for: id) == nil else { continue }
            context.insert(Subscription(channelId: id, name: row[2]))
            result.subscriptionsAdded += 1
        }
    }

    // MARK: Playlists

    private static func isPlaylistCSV(_ file: URL) -> Bool {
        let name = file.lastPathComponent.lowercased()
        guard name.hasSuffix(".csv"), name != "subscriptions.csv", name != "playlists.csv",
              file.pathComponents.contains(where: { $0.lowercased() == "playlists" }) else { return false }
        return true
    }

    @MainActor
    private static func importPlaylist(from file: URL, into context: ModelContext, result: inout Result) {
        var title = file.deletingPathExtension().lastPathComponent
        if title.lowercased().hasSuffix("-videos") { title = String(title.dropLast("-videos".count)) }
        let rows = csvRows(file)
        guard let header = rows.first, let idColumn = header.firstIndex(where: { $0.lowercased().contains("video id") }) else { return }
        let timeColumn = header.firstIndex { $0.lowercased().contains("timestamp") || $0.lowercased().contains("time added") }

        let playlist: Playlist
        if title.caseInsensitiveCompare("Watch later") == .orderedSame {
            playlist = context.watchLater()
        } else if title.caseInsensitiveCompare("Liked videos") == .orderedSame {
            playlist = context.liked()
        } else if let existing = context.playlist("takeout:\(title)") {
            playlist = existing
        } else {
            playlist = Playlist(playlistId: "takeout:\(title)", name: title)
            context.insert(playlist)
            result.playlistsAdded += 1
        }
        var existing = Set(context.items(in: playlist.playlistId).map(\.videoId))
        for row in rows.dropFirst() where row.count > idColumn {
            let videoId = row[idColumn].trimmingCharacters(in: .whitespaces)
            guard videoId.count == 11, existing.insert(videoId).inserted else { continue }
            let added = timeColumn.flatMap { row.count > $0 ? parseDate(row[$0]) : nil } ?? .now
            let summary = VideoSummary(id: videoId, title: "", author: nil, channelId: nil, duration: nil,
                                       thumbnail: nil, views: nil, published: nil)
            context.insert(PlaylistItem(playlistId: playlist.playlistId, video: summary, addedAt: added))
            result.playlistVideosAdded += 1
        }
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

    @MainActor
    private static func importHistory(from file: URL, into context: ModelContext, result: inout Result) {
        guard let data = try? Data(contentsOf: file),
              let entries = try? JSONDecoder().decode([HistoryEntry].self, from: data) else { return }
        var seen: Set<String> = []
        // Every viewing in the export also goes into the watch log (for the yearly recap); IDs made
        // from the video and time mean importing the same export twice adds nothing.
        let profile = Profiles.currentId
        var logged = Set(((try? context.fetch(FetchDescriptor<WatchSession>(
            predicate: #Predicate { $0.profileId == profile && $0.source == "takeout" }))) ?? []).map(\.sessionId))
        for entry in entries {
            // Ads appear in history as "From Google Ads"; YouTube Music plays aren't videos to resume.
            guard entry.header == "YouTube", entry.details?.contains(where: { $0.name == "From Google Ads" }) != true,
                  let videoId = entry.titleUrl.flatMap(videoId(fromWatchURL:)) else { continue }
            let title = (entry.title ?? "").replacingOccurrences(of: #"^Watched\s+"#, with: "", options: .regularExpression)
            let channel = entry.subtitles?.first
            let channelId = channel?.url.flatMap { URL(string: $0)?.pathComponents.last }.flatMap { $0.hasPrefix("UC") ? $0 : nil }
            let watched = entry.time.flatMap(parseDate) ?? .now
            if WatchLog.isEnabled, entry.time != nil {
                let id = WatchLog.importedId("takeout", videoId: videoId, at: watched, profile: profile)
                if logged.insert(id).inserted {
                    context.insert(WatchSession(sessionId: id, videoId: videoId, title: title, channelId: channelId,
                                                channelName: channel?.name, startedAt: watched, lengthSeconds: nil, source: "takeout"))
                }
            }
            // History: the most recent viewing of each video (the export lists newest first).
            guard seen.insert(videoId).inserted, context.watchRecord(for: videoId) == nil else { continue }
            context.insert(WatchRecord(videoId: videoId, title: title, author: channel?.name, channelId: channelId,
                                       lengthSeconds: nil, lastWatched: watched))
            result.historyAdded += 1
        }
    }

    // MARK: Helpers

    private static func allFiles(under root: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    static func videoId(fromWatchURL string: String) -> String? {
        guard let components = URLComponents(string: string) else { return nil }
        if let id = components.queryItems?.first(where: { $0.name == "v" })?.value, id.count == 11 { return id }
        if components.host?.contains("youtu.be") == true {
            let id = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return id.count == 11 ? id : nil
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

    /// A small RFC 4180 reader: quoted fields may contain commas, quotes ("") and newlines.
    static func csvRows(_ file: URL) -> [[String]] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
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

/// After an import, fills in what Takeout leaves out: playlist video titles and channels (via YouTube's
/// public oEmbed endpoint) and avatars for imported channels (via the engine). Runs quietly in the
/// background, a few requests at a time, and only touches items still missing the information.
@MainActor
enum TakeoutBackfill {
    static func run(in context: ModelContext) {
        Task {
            let untitled = (try? context.fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.title == "" }))) ?? []
            for batch in stride(from: 0, to: untitled.count, by: 6).map({ Array(untitled[$0..<min($0 + 6, untitled.count)]) }) {
                let resolved = await withTaskGroup(of: (String, OEmbed?).self) { group in
                    for item in batch { group.addTask { (item.videoId, await OEmbed.fetch(item.videoId)) } }
                    var found: [String: OEmbed] = [:]
                    for await (id, info) in group { if let info { found[id] = info } }
                    return found
                }
                for item in batch {
                    guard let info = resolved[item.videoId] else { continue }
                    item.title = info.title
                    item.author = info.author_name
                }
                try? context.save()
            }

            let bare = (try? context.fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.avatarURL == nil }))) ?? []
            for sub in bare {
                if let page = try? await YouTubeEngine.shared.channel(sub.channelId) {
                    sub.avatarURL = page.avatar
                    if sub.name.isEmpty { sub.name = page.name }
                }
            }
            try? context.save()
        }
    }

    private struct OEmbed: Decodable, Sendable {
        let title: String
        let author_name: String?

        static func fetch(_ videoId: String) async -> OEmbed? {
            var components = URLComponents(string: "https://www.youtube.com/oembed")!
            components.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoId)"),
                                     URLQueryItem(name: "format", value: "json")]
            guard let url = components.url, let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try? JSONDecoder().decode(OEmbed.self, from: data)
        }
    }
}
#endif
