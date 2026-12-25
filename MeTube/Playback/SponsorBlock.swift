import CryptoKit
import Foundation

/// Community-submitted segments to skip (https://sponsor.ajay.app).
/// Lookups use the hash-prefix API: only the first 4 hex characters of SHA-256(videoId) leave the device,
/// and the matching video is picked out of the response locally.
enum SponsorBlock {
    struct Segment: Hashable, Identifiable {
        let id: String
        let category: SponsorCategory
        let start: Double
        let end: Double
    }

    /// The segments dealt with in this viewing: skipped, or started inside.
    struct Dealt {
        private var ids: Set<String> = []
        private var kept: Set<String> = []
        func contains(_ id: String) -> Bool { ids.contains(id) }
        mutating func add(_ id: String) { ids.insert(id) }
        /// Gone back to with Undo: wanted, this time and the next.
        mutating func keep(_ id: String) { ids.insert(id); kept.insert(id) }
        /// From the start again (Replay, Loop).
        mutating func startAgain() { ids = kept }
    }

    private struct Response: Decodable {
        let videoID: String
        let segments: [RawSegment]
    }
    private struct RawSegment: Decodable {
        let UUID: String
        let category: String
        let actionType: String
        let segment: [Double]
    }

    static func segments(for videoId: String, categories: [SponsorCategory]) async -> [Segment] {
        guard !categories.isEmpty else { return [] }
        let prefix = SHA256.hash(data: Data(videoId.utf8)).map { String(format: "%02x", $0) }.joined().prefix(4)
        guard var components = URLComponents(string: "https://sponsor.ajay.app/api/skipSegments/\(prefix)") else { return [] }
        let list = "[" + categories.map { "\"\($0.rawValue)\"" }.joined(separator: ",") + "]"
        components.queryItems = [URLQueryItem(name: "categories", value: list),
                                 URLQueryItem(name: "actionTypes", value: "[\"skip\"]")]
        guard let address = components.url else { return [] }
        var request = URLRequest(url: address)
        request.timeoutInterval = 10
        do {
            let (data, response) = try await PrivateNetwork.session.data(for: request)
            // 404 means no segments for any video with this prefix.
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let videos = try JSONDecoder().decode([Response].self, from: data)
            return (videos.first { $0.videoID == videoId }?.segments ?? []).compactMap { raw in
                guard raw.actionType == "skip", raw.segment.count == 2,
                      let category = SponsorCategory(rawValue: raw.category),
                      raw.segment[1] - raw.segment[0] >= 1 else { return nil }
                return Segment(id: raw.UUID, category: category, start: raw.segment[0], end: raw.segment[1])
            }
            .sorted { $0.start < $1.start }
        } catch {
            Log.playback.error("SponsorBlock: \(error.logged, privacy: .public)")
            return []
        }
    }
}
