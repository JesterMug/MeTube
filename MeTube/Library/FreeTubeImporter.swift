#if os(macOS)
import Foundation
import SwiftData

/// Imports subscriptions and watch history from a local FreeTube install.
///
/// FreeTube stores data as NeDB files: one JSON document per line, where a later line with the same
/// `_id` replaces an earlier one and `{"$$deleted": true}` removes it.
enum FreeTubeImporter {
    struct Result {
        var subscriptionsAdded = 0
        var historyAdded = 0
        var historyUpdated = 0
        var playlistsAdded = 0
        var playlistVideosAdded = 0
        /// Only history was asked for.
        var historyOnly = false
        var summary: String {
            if historyOnly {
                return "Added \(historyAdded) history entries" + (historyUpdated > 0 ? " and updated \(historyUpdated) you'd watched since." : ".")
            }
            var text = "Added \(subscriptionsAdded) subscriptions and \(historyAdded) history entries"
                + (historyUpdated > 0 ? " (updated \(historyUpdated) existing)" : "")
            text += ", plus \(playlistVideosAdded) videos in \(playlistsAdded) new playlists."
            return text
        }
    }

    enum ImportError: LocalizedError {
        case notFound
        var errorDescription: String? { "That folder has no FreeTube data. Choose the FreeTube folder in Library › Application Support." }
    }

    /// `directory`: FreeTube's folder (the one holding `history.db`), chosen by the person.
    @MainActor
    static func run(into context: ModelContext, from directory: URL, historyOnly: Bool = false) throws -> Result {
        // Any one of the three is enough: history alone, say, for someone who never subscribed there.
        let profiles = (try? documents(in: directory.appending(path: "profiles.db"))) ?? []
        let history = (try? documents(in: directory.appending(path: "history.db"))) ?? []
        let lists = (try? documents(in: directory.appending(path: "playlists.db"))) ?? []
        guard !(profiles.isEmpty && history.isEmpty && lists.isEmpty) else { throw ImportError.notFound }
        var result = Result()

        // "allChannels" is FreeTube's main profile; it holds every subscription.
        let allChannels = profiles.first { $0["_id"] as? String == "allChannels" }
        for channel in historyOnly ? [] : allChannels?["subscriptions"] as? [[String: Any]] ?? [] {
            guard let id = channel["id"] as? String, context.subscription(for: id) == nil else { continue }
            let subscription = Subscription(channelId: id, name: channel["name"] as? String ?? id,
                                            avatarURL: channel["thumbnail"] as? String)
            subscription.origin = ImportOrigin.freeTube
            context.insert(subscription)
            result.subscriptionsAdded += 1
        }

        for entry in history {
            guard let id = entry["videoId"] as? String else { continue }
            let watched = (entry["timeWatched"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .now
            let position = entry["watchProgress"] as? Double ?? 0
            // The watch log (for the yearly recap): FreeTube keeps one viewing per video.
            if WatchLog.isEnabled, entry["timeWatched"] != nil {
                let sessionId = WatchLog.importedId("freetube", videoId: id, at: watched, profile: Profiles.currentId)
                var existing = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.sessionId == sessionId })
                existing.fetchLimit = 1
                if ((try? context.fetchCount(existing)) ?? 0) == 0 {
                    context.insert(WatchSession(sessionId: sessionId, videoId: id, title: entry["title"] as? String ?? "",
                                                channelId: entry["authorId"] as? String, channelName: entry["author"] as? String,
                                                startedAt: watched, seconds: position,
                                                lengthSeconds: (entry["lengthSeconds"] as? Double).map(Int.init),
                                                source: "freetube"))
                }
            }
            if let existing = context.watchRecord(for: id) {
                if watched > existing.lastWatched {
                    existing.lastWatched = watched
                    existing.position = position
                    result.historyUpdated += 1
                }
                continue
            }
            context.insert(WatchRecord(
                videoId: id,
                title: entry["title"] as? String ?? "",
                author: entry["author"] as? String,
                channelId: entry["authorId"] as? String,
                lengthSeconds: (entry["lengthSeconds"] as? Double).map(Int.init) ?? entry["lengthSeconds"] as? Int,
                position: position,
                lastWatched: watched
            ))
            result.historyAdded += 1
        }
        if !historyOnly { importPlaylists(from: lists, into: context, result: &result) }
        try context.save()
        result.historyOnly = historyOnly
        return result
    }

    /// FreeTube's "Watch Later" and "Favorites" become Watch Later and Liked Videos; other non-empty
    /// playlists keep their names.
    /// Playlist IDs are derived from FreeTube's, so importing again only adds what's new.
    @MainActor
    private static func importPlaylists(from playlists: [[String: Any]], into context: ModelContext, result: inout Result) {
        for doc in playlists {
            guard let sourceId = doc["_id"] as? String,
                  let videos = doc["videos"] as? [[String: Any]], !videos.isEmpty else { continue }
            let playlist: Playlist
            if sourceId == "watchLater" {
                playlist = context.watchLater()
            } else if sourceId == "favorites" {
                // FreeTube's Favorites are your likes.
                playlist = context.liked()
            } else if let existing = context.playlist("freetube:\(sourceId)") {
                playlist = existing
            } else {
                let created = (doc["createdAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .now
                playlist = Playlist(playlistId: "freetube:\(sourceId)", name: doc["playlistName"] as? String ?? "Playlist",
                                    details: (doc["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }, createdAt: created)
                context.insert(playlist)
                result.playlistsAdded += 1
            }
            let existing = Set(context.items(in: playlist.playlistId).map(\.videoId))
            for video in videos {
                guard let id = video["videoId"] as? String, !existing.contains(id) else { continue }
                let summary = VideoSummary(id: id, title: video["title"] as? String ?? "", author: video["author"] as? String,
                                           channelId: video["authorId"] as? String, duration: nil, thumbnail: nil, views: nil, published: nil)
                let length = (video["lengthSeconds"] as? Double).map(Int.init) ?? video["lengthSeconds"] as? Int
                let added = (video["timeAdded"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .now
                let item = PlaylistItem(playlistId: playlist.playlistId, video: summary, lengthSeconds: length, addedAt: added)
                item.origin = ImportOrigin.freeTube
                context.insert(item)
                result.playlistVideosAdded += 1
            }
        }
    }

    /// Reads an NeDB file and returns its live documents.
    private static func documents(in file: URL) throws -> [[String: Any]] {
        guard let data = try? String(contentsOf: file, encoding: .utf8) else { throw ImportError.notFound }
        var byId: [String: [String: Any]] = [:]
        var order: [String] = []
        for line in data.split(whereSeparator: \.isNewline) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = json["_id"] as? String else { continue }
            if json["$$deleted"] as? Bool == true { byId[id] = nil; continue }
            if byId[id] == nil { order.append(id) }
            byId[id] = json
        }
        return order.compactMap { byId[$0] }
    }
}
#endif
