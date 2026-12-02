#if !os(tvOS)
import Foundation

/// The top comments and some of their replies, kept with a download so its page has them offline.
/// They're only shown when YouTube's own can't be loaded; while they can, the live ones are shown and
/// these are brought up to date from them (no extra requests).
struct SavedComments: Codable, Sendable {
    var comments: [Comment]
    var count: String?
    /// The first page of replies to some of the top comments, by comment.
    var replies: [String: [Comment]]
    var savedAt: Date

    /// Replies are saved for this many of the top comments.
    static let threads = 5

    /// One page of comments and the replies to the first few with any: at most six requests, once, when
    /// a download finishes.
    static func fetch(_ videoId: String) async -> SavedComments? {
        guard let page = try? await YouTubeEngine.shared.comments(videoId), page.turnedOff != true else { return nil }
        var replies: [String: [Comment]] = [:]
        for comment in page.comments.filter({ $0.repliesToken != nil }).prefix(threads) {
            guard !Task.isCancelled, let token = comment.repliesToken,
                  let answer = try? await YouTubeEngine.shared.replies(continuation: token) else { continue }
            replies[comment.id] = answer.comments
        }
        return SavedComments(comments: page.comments, count: page.count, replies: replies, savedAt: .now)
    }

    // MARK: Files

    private static let queue = DispatchQueue(label: "dev.metube.saved-comments", qos: .utility)

    private static func file(_ videoId: String) -> URL {
        DownloadManager.sideFolder(for: videoId).appending(path: "comments.json")
    }

    /// Read off the main thread.
    static func load(_ videoId: String) async -> SavedComments? {
        let url = file(videoId)
        return await withCheckedContinuation { done in
            queue.async {
                let saved = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SavedComments.self, from: $0) }
                done.resume(returning: saved)
            }
        }
    }

    /// Written off the main thread, in order. Only into a download's folder that's still there.
    static func save(_ saved: SavedComments, for videoId: String) {
        let folder = DownloadManager.sideFolder(for: videoId), url = file(videoId)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        queue.async {
            guard FileManager.default.fileExists(atPath: folder.path) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// The live first page arrived for a downloaded video: the saved copy takes it, keeping the replies
    /// of comments still there.
    @MainActor static func refresh(_ videoId: String, with page: CommentPage) {
        guard DownloadManager.shared.isDownloaded(videoId), !page.comments.isEmpty else { return }
        Task {
            let old = await load(videoId)
            let ids = Set(page.comments.map(\.id))
            let replies = (old?.replies ?? [:]).filter { ids.contains($0.key) }
            save(SavedComments(comments: page.comments, count: page.count ?? old?.count, replies: replies, savedAt: .now), for: videoId)
        }
    }

    /// Live replies arrived for one of a downloaded video's top comments: kept for offline too.
    @MainActor static func refresh(_ videoId: String, replies: [Comment], to commentId: String) {
        guard DownloadManager.shared.isDownloaded(videoId), !replies.isEmpty else { return }
        Task {
            guard var saved = await load(videoId), saved.comments.prefix(20).contains(where: { $0.id == commentId }) else { return }
            saved.replies[commentId] = replies
            save(saved, for: videoId)
        }
    }
}
#endif
