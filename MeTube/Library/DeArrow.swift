import CryptoKit
import Foundation
import Observation

/// DeArrow (dearrow.ajay.app): community-written titles and thumbnails in place of clickbait.
/// Each video is looked up once per launch by the first 4 characters of its ID's SHA-256 (the server
/// answers for every video sharing that prefix, so it never learns which one is being watched).
/// Off in Settings › Content.
@MainActor
final class DeArrow {
    static let shared = DeArrow()

    /// One video's branding. Observable on its own, so a card only redraws when its own arrives.
    @MainActor @Observable
    final class Entry {
        fileprivate(set) var title: String?
        fileprivate(set) var thumbnailTime: Double?
        /// The question never got an answer (no connection, a slow one): worth asking again later.
        @ObservationIgnored fileprivate var failedAt: Date?
    }

    private var entries: [String: Entry] = [:]
    private var queue: [String] = []
    private var inFlight = 0
    private let session: URLSession = {
        let config = PrivateNetwork.configuration(.default)
        config.timeoutIntervalForRequest = 8
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    /// The video's title: DeArrow's when there is one, otherwise `original`.
    func title(id: String, original: String) -> String {
        guard PlaybackPreferences.deArrow, !id.isEmpty else { return original }
        return entry(id).title ?? original
    }

    /// DeArrow's thumbnail (a frame the community picked), or nil to use YouTube's.
    func thumbnail(id: String) -> URL? {
        guard PlaybackPreferences.deArrow, !id.isEmpty, let time = entry(id).thumbnailTime else { return nil }
        return URL(string: "https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=\(id)&time=\(time)")
    }

    private func entry(_ id: String) -> Entry {
        if let entry = entries[id] {
            if let failed = entry.failedAt, Date.now.timeIntervalSince(failed) > 60, Connection.isUp {
                entry.failedAt = nil
                queue.append(id)
                Task { self.pump() }
            }
            return entry
        }
        let entry = Entry()
        entries[id] = entry
        queue.append(id)
        Task { self.pump() }
        return entry
    }

    /// At most 6 lookups at a time; the most recently shown videos go first.
    private func pump() {
        while inFlight < 6, let id = queue.popLast() {
            inFlight += 1
            Task {
                await self.load(id)
                self.inFlight -= 1
                self.pump()
            }
        }
    }

    private struct Branding: Decodable {
        struct Title: Decodable { let title: String; let original: Bool; let votes: Int; let locked: Bool }
        struct Thumbnail: Decodable { let timestamp: Double?; let original: Bool; let votes: Int; let locked: Bool }
        let titles: [Title]
        let thumbnails: [Thumbnail]
    }

    private func load(_ id: String) async {
        let digest = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        guard let url = URL(string: "https://sponsor.ajay.app/api/branding/\(digest.prefix(4))") else { return }
        guard let (data, response) = try? await session.data(from: url), (response as? HTTPURLResponse).map({ $0.statusCode < 500 }) == true else {
            entries[id]?.failedAt = .now
            return
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let all = try? JSONDecoder().decode([String: Branding].self, from: data),
              let branding = all[id], let entry = entries[id] else { return }
        // The best-voted submission that isn't YouTube's own (negative votes have been voted down).
        if let title = branding.titles.first(where: { !$0.original && ($0.locked || $0.votes >= 0) })?.title {
            var cleaned = title.trimmingCharacters(in: .whitespaces)
            if cleaned.hasPrefix(">") { cleaned.removeFirst() }  // DeArrow's "don't auto-format" marker
            if !cleaned.isEmpty { entry.title = cleaned }
        }
        if let time = branding.thumbnails.first(where: { !$0.original && ($0.locked || $0.votes >= 0) })?.timestamp {
            entry.thumbnailTime = time
        }
    }
}

extension VideoSummary {
    /// The title to show: DeArrow's community title when there is one.
    @MainActor var displayTitle: String { DeArrow.shared.title(id: id, original: title) }
}
