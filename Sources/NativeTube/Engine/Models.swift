import Foundation

struct VideoSummary: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let author: String?
    let channelId: String?
    let duration: String?
    let thumbnail: String?
    let views: String?
    let published: String?
}

struct SearchResults: Codable {
    let videos: [VideoSummary]
}

struct ByteRange: Codable, Hashable {
    let start: Int
    let end: Int
    var length: Int { end - start + 1 }
}

struct StreamFormat: Codable, Hashable {
    let itag: Int
    let url: String
    let mimeType: String
    let width: Int?
    let height: Int?
    let bitrate: Int
    let fps: Int?
    let initRange: ByteRange?
    let indexRange: ByteRange?
    let contentLength: Int?
    let hasVideo: Bool
    let hasAudio: Bool
    let isDrc: Bool
    let audioTrackId: String?
    let audioTrackName: String?
    let isDefaultAudio: Bool

    /// "video/mp4; codecs=\"avc1.64002A\"" → "video/mp4"
    var container: String { mimeType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? mimeType }

    /// "video/mp4; codecs=\"avc1.64002A\"" → "avc1.64002A"
    var codecs: String {
        guard let range = mimeType.range(of: "codecs=") else { return "" }
        return mimeType[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
    }

    var isMP4: Bool { container == "video/mp4" || container == "audio/mp4" }
}

struct VideoDetails: Codable {
    let id: String
    let title: String
    let author: String?
    let channelId: String?
    let description: String?
    let lengthSeconds: Int?
    let viewCount: Int?
    let isLive: Bool
    let hlsManifestUrl: String?
    let formats: [StreamFormat]
}

extension YouTubeEngine {
    func search(_ query: String) async throws -> [VideoSummary] {
        try await call("search", ["query": query], as: SearchResults.self).videos
    }

    func video(_ id: String) async throws -> VideoDetails {
        try await call("video", ["id": id])
    }
}
