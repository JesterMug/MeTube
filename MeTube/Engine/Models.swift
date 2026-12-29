import Foundation
import os

struct VideoSummary: Codable, Identifiable, Hashable {
    /// How long ago it came out, as of now: a feed kept since this morning doesn't still say "2 min ago".
    var age: String? { publishedDate.map { relativeDate($0) } ?? published }

    let id: String
    let title: String
    let author: String?
    let channelId: String?
    let duration: String?
    let thumbnail: String?
    let views: String?
    let published: String?
    /// Exact upload date when known (subscription feed); search results only have relative text.
    var publishedDate: Date? = nil
    /// A Short (vertical, under a minute). Only ever present when Shorts are turned on in Settings.
    var isShort: Bool? = nil
    /// Opened from where it's listed as played before (Home's started rows, History): it plays as it did last,
    /// in its playlist or by itself (see `PlayedLists`).
    var asPlayed: Bool? = nil

    /// Built from parts: whatever the ID holds (it can come from an import or a link), this is a valid address.
    var watchURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/watch"
        components.queryItems = [URLQueryItem(name: "v", value: id)]
        return components.url ?? URL(fileURLWithPath: "/")
    }
}

struct SearchResults: Codable {
    let videos: [VideoSummary]
    /// Filled when channels were searched for (see `SearchFilters.Kind`).
    var channels: [ChannelResult]? = nil
    /// Filled when playlists were searched for.
    var playlists: [PlaylistResult]? = nil
    /// Kinds of results the engine couldn't read (YouTube changed a layout), for the log.
    var unread: [String]? = nil
    var next: String? = nil
}

/// A channel found by searching: enough to show it and open its page.
struct ChannelResult: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    var handle: String? = nil
    /// "90.1K subscribers".
    var subscribers: String? = nil
    var avatar: String? = nil
}

/// A YouTube playlist found by searching.
struct PlaylistResult: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    var author: String? = nil
    /// "41 videos".
    var videoCount: String? = nil
    var thumbnail: String? = nil
}

struct SearchSuggestions: Codable {
    let suggestions: [String]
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
    /// Which of the engine's playback routes these streams came from ("hls", "pot", "ios", "tv").
    var route: String? = nil
    /// The routes passed over for it, and why ("hls: no HLS manifest"), for the log.
    var skippedRoutes: [String] = []
    var captions: [CaptionTrack] = []
    /// Preview frames for scrubbing.
    var storyboard: Storyboard?
    /// The uploader's own tags.
    var tags: [String]?

    /// From a route whose streams play to the end. (The others stop about a minute in.)
    var playsInFull: Bool { route.map { $0 == "hls" || $0 == "pot" } ?? true }

    private enum CodingKeys: String, CodingKey {
        case id, title, author, channelId, description, lengthSeconds, viewCount, isLive, hlsManifestUrl, formats, captions, storyboard, tags, route
        case skippedRoutes = "skipped"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        channelId = try c.decodeIfPresent(String.self, forKey: .channelId)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        lengthSeconds = try c.decodeIfPresent(Int.self, forKey: .lengthSeconds)
        viewCount = try c.decodeIfPresent(Int.self, forKey: .viewCount)
        isLive = try c.decode(Bool.self, forKey: .isLive)
        hlsManifestUrl = try c.decodeIfPresent(String.self, forKey: .hlsManifestUrl)
        formats = try c.decode([StreamFormat].self, forKey: .formats)
        captions = try c.decodeIfPresent([CaptionTrack].self, forKey: .captions) ?? []
        storyboard = try? c.decodeIfPresent(Storyboard.self, forKey: .storyboard)
        tags = try? c.decodeIfPresent([String].self, forKey: .tags)
        route = try c.decodeIfPresent(String.self, forKey: .route)
        skippedRoutes = try c.decodeIfPresent([String].self, forKey: .skippedRoutes) ?? []
    }
}

/// A caption track YouTube offers for a video (timedtext URL; fetched as json3 and converted to WebVTT).
struct CaptionTrack: Codable, Hashable {
    let url: String
    let language: String
    let name: String
    let isAuto: Bool
}

struct WatchExtras: Codable {
    var description: String?
    let published: String?
    let relativeDate: String?
    let channelAvatar: String?
    let subscriberCount: String?
    let related: [VideoSummary]
    var chapters: [Chapter] = []
    /// The category YouTube files the video under ("Music", "Gaming"), when it says.
    var category: String?
    /// YouTube lists it as an episode of a podcast.
    var isPodcast = false
    /// The song YouTube names in the description of a music video.
    var song: SongCredit?
    /// The line above the title, and where it's played back most (see `VideoKind`).
    var above: String?
    var replayed: Double?

    var kind: VideoKind { VideoKind(category: category, isPodcast: isPodcast) }

    private enum CodingKeys: String, CodingKey { case description, published, relativeDate, channelAvatar, subscriberCount, related, chapters, category, isPodcast, song, above, replayed }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        published = try c.decodeIfPresent(String.self, forKey: .published)
        relativeDate = try c.decodeIfPresent(String.self, forKey: .relativeDate)
        channelAvatar = try c.decodeIfPresent(String.self, forKey: .channelAvatar)
        subscriberCount = try c.decodeIfPresent(String.self, forKey: .subscriberCount)
        related = try c.decode([VideoSummary].self, forKey: .related)
        chapters = try c.decodeIfPresent([Chapter].self, forKey: .chapters) ?? []
        category = try c.decodeIfPresent(String.self, forKey: .category)
        isPodcast = try c.decodeIfPresent(Bool.self, forKey: .isPodcast) ?? false
        song = try? c.decodeIfPresent(SongCredit.self, forKey: .song)
        above = try? c.decodeIfPresent(String.self, forKey: .above)
        replayed = try? c.decodeIfPresent(Double.self, forKey: .replayed)
    }

    /// Filled in with what's already known of the video: its description as written (the page has it with long links
    /// cut short), and its kind from the watch log, so YouTube isn't asked about that again.
    mutating func fill(description written: String?, tag: String?) {
        if let written, !written.isEmpty { description = written }
        if category == nil { category = WatchKind.category(ofTag: tag) }
        if tag == WatchKind.podcast { isPodcast = true }
    }

    /// Everything `videoKind` would say, once the category is known: not asked for again to learn from the video.
    func kind(of details: VideoDetails) -> VideoKind? {
        guard category != nil || isPodcast else { return nil }
        return VideoKind(category: category, isPodcast: isPodcast, lengthSeconds: details.lengthSeconds, title: details.title, author: details.author,
                         channelId: details.channelId, channelAvatar: channelAvatar, description: description.map { String($0.prefix(1200)) },
                         chapters: chapters.prefix(16).map(\.title), song: song, replayed: replayed, tags: details.tags, above: above)
    }
}

/// A song as YouTube names it.
struct SongCredit: Codable, Hashable, Sendable {
    var title: String?
    var artist: String?
    var artists: [String]?
    var album: String?
}

/// What YouTube Music plays after a song, and how it names the song itself.
struct MusicRadio: Codable, Sendable {
    var song: SongCredit?
    var tracks: [VideoSummary]
}

/// What YouTube itself says a video is (see `WatchKind`, which turns it into what the log records).
struct VideoKind: Codable, Sendable, Hashable {
    var category: String?
    var isPodcast = false
    /// Upright and three minutes or less (see `ShortVideos`). Nil from an engine too old to say.
    var isShort: Bool?
    /// The video's length, when asked about on its own (`videoKind`); 0 for a live stream.
    var lengthSeconds: Int?
    /// Who it's by (asked about on its own).
    var title: String?
    var author: String?
    var channelId: String?
    var channelAvatar: String?
    var description: String?
    var chapters: [String]?
    var song: SongCredit?
    /// Where it's played back most, as a share of its length.
    var replayed: Double?
    /// The uploader's tags, and the line YouTube puts above the title (a place, hashtags).
    var tags: [String]?
    var above: String?
    /// The website's own question about it was answered too (a refusal is an answer with no length): what's missing
    /// here, YouTube doesn't say.
    var isWholeAnswer: Bool?
}

/// YouTube's preview frames for scrubbing: sheets of small thumbnails, `columns` × `rows` per sheet,
/// one frame every `interval` milliseconds. `url` has `$M` where the sheet number goes.
struct Storyboard: Codable, Hashable {
    let url: String
    let width: Int
    let height: Int
    let count: Int
    let columns: Int
    let rows: Int
    let interval: Int
    let sheets: Int

    var framesPerSheet: Int { max(columns * rows, 1) }

    /// The frame for `seconds` into a video that is `duration` seconds long.
    func frameIndex(at seconds: Double, duration: Double) -> Int {
        let step = interval > 0 ? Double(interval) / 1000 : max(duration / Double(max(count, 1)), 0.1)
        return min(max(Int(seconds / step), 0), max(count - 1, 0))
    }

    func sheetURL(_ sheet: Int) -> URL? { URL(string: url.replacingOccurrences(of: "$M", with: String(sheet))) }
}

struct Chapter: Codable, Hashable, Identifiable {
    let title: String
    /// Start time in seconds.
    let start: Double
    let thumbnail: String?
    var id: Double { start }
}

struct Comment: Codable, Identifiable, Hashable {
    let id: String
    let author: String
    let authorId: String?
    let avatar: String?
    let text: String
    let published: String?
    let likes: String?
    let replies: String?
    let isPinned: Bool
    let isOwner: Bool
    /// Pass to `YouTubeEngine.replies(continuation:)` for the first page of replies. Absent when there are none.
    var repliesToken: String? = nil
    /// A GIF or picture posted with it.
    var image: CommentImage? = nil
}

struct CommentImage: Codable, Hashable, Sendable {
    let url: String
    var width: Int?
    var height: Int?
    var animated = false

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        url = try values.decode(String.self, forKey: .url)
        width = try values.decodeIfPresent(Int.self, forKey: .width)
        height = try values.decodeIfPresent(Int.self, forKey: .height)
        animated = try values.decodeIfPresent(Bool.self, forKey: .animated) ?? false
    }
}

struct CommentPage: Codable {
    let comments: [Comment]
    /// The total ("1.2K"), on a video's first page only.
    var count: String? = nil
    let next: String?
    /// The video's comments are turned off (first page only).
    var turnedOff: Bool? = nil
}

struct ChannelPage: Codable {
    let id: String
    let name: String
    let handle: String?
    let subscriberCount: String?
    let videoCount: String?
    let description: String?
    let avatar: String?
    let banner: String?
    let videos: [VideoSummary]
    let next: String?
}

/// How a channel's videos are ordered (YouTube's own chips).
enum ChannelSort: String, CaseIterable, Identifiable {
    case latest = "Latest", popular = "Popular", oldest = "Oldest"
    var id: String { rawValue }
    var label: String { rawValue }
    var symbol: String {
        switch self {
        case .latest: "clock"
        case .popular: "flame"
        case .oldest: "calendar"
        }
    }
}

struct YouTubePlaylist: Codable {
    let title: String
    let author: String?
    let videos: [VideoSummary]
    /// "41 videos" (all of them, when only some were fetched).
    var videoCount: String? = nil
    /// What its maker wrote about it (from engines before it, nil).
    var description: String? = nil

    /// The playlist ID in a YouTube link ("…?list=PL…"), or a bare ID.
    static func id(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: trimmed),
           let list = components.queryItems?.first(where: { $0.name == "list" })?.value, !list.isEmpty {
            return list
        }
        let bare = trimmed.range(of: #"^(PL|OLAK5uy_|UU|FL)[A-Za-z0-9_-]{10,}$"#, options: .regularExpression)
        return bare != nil ? trimmed : nil
    }
}

struct VideoPage: Codable {
    let videos: [VideoSummary]
    let next: String?
}

/// Optional search filters. Raw values are what the engine's `search` function expects.
struct SearchFilters: Equatable {
    /// What to search for: videos, channels or playlists.
    enum Kind: String, CaseIterable, Identifiable {
        case videos = "video", channels = "channel", playlists = "playlist"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .videos: "Videos"
            case .channels: "Channels"
            case .playlists: "Playlists"
            }
        }
        var symbol: String {
            switch self {
            case .videos: "play.rectangle"
            case .channels: "person.crop.circle"
            case .playlists: "list.and.film"
            }
        }
    }

    enum UploadDate: String, CaseIterable, Identifiable {
        case hour, today, week, month, year
        var id: String { rawValue }
        var label: String {
            switch self {
            case .hour: "Last hour"
            case .today: "Today"
            case .week: "This week"
            case .month: "This month"
            case .year: "This year"
            }
        }
    }

    enum Duration: String, CaseIterable, Identifiable {
        case short, medium, long
        var id: String { rawValue }
        var label: String {
            switch self {
            case .short: "Under 4 minutes"
            case .medium: "4–20 minutes"
            case .long: "Over 20 minutes"
            }
        }
    }

    enum SortBy: String, CaseIterable, Identifiable {
        case relevance
        case uploadDate = "upload_date"
        case viewCount = "view_count"
        case rating
        var id: String { rawValue }
        var label: String {
            switch self {
            case .relevance: "Relevance"
            case .uploadDate: "Upload date"
            case .viewCount: "View count"
            case .rating: "Rating"
            }
        }
    }

    var kind = Kind.videos
    var uploadDate: UploadDate?
    var duration: Duration?
    var sortBy: SortBy?

    var isEmpty: Bool { kind == .videos && !narrowsVideos }
    /// A date, length or sort is set (YouTube has them for videos only).
    var narrowsVideos: Bool { uploadDate != nil || duration != nil || sortBy != nil }
}

/// Searches already run, kept for a few minutes: running one again (a recent search, going back and forth
/// between filters) shows at once instead of waiting on the network.
@MainActor
enum SearchCache {
    private static var entries: [String: (date: Date, results: SearchResults)] = [:]

    private static func key(_ query: String, _ filters: SearchFilters) -> String {
        "\(query.lowercased())|\(filters.kind.rawValue)|\(filters.uploadDate?.rawValue ?? "")|\(filters.duration?.rawValue ?? "")|\(filters.sortBy?.rawValue ?? "")"
    }

    static func results(for query: String, _ filters: SearchFilters) -> SearchResults? {
        guard let entry = entries[key(query, filters)], Date.now.timeIntervalSince(entry.date) < 300 else { return nil }
        return entry.results
    }

    static func clear() { entries = [:] }

    static func store(_ results: SearchResults, for query: String, _ filters: SearchFilters) {
        if entries.count > 30 { entries = entries.filter { Date.now.timeIntervalSince($0.value.date) < 300 } }
        entries[key(query, filters)] = (.now, results)
    }
}

extension YouTubeEngine {
    func search(_ query: String, filters: SearchFilters = SearchFilters()) async throws -> SearchResults {
        var args: [String: Any] = ["query": query]
        if filters.kind != .videos {
            // Channels and playlists: YouTube's date, length and sort filters are for videos only.
            args["kind"] = filters.kind.rawValue
            let page = try await call("search", args, as: SearchResults.self)
            if let unread = page.unread {
                Log.engine.error("search for \(filters.kind.rawValue, privacy: .public)s: couldn't read \(unread.joined(separator: ", "), privacy: .public)")
            }
            return page
        }
        if let uploadDate = filters.uploadDate { args["uploadDate"] = uploadDate.rawValue }
        if let duration = filters.duration { args["duration"] = duration.rawValue }
        if let sortBy = filters.sortBy { args["sortBy"] = sortBy.rawValue }
        return try await call("search", args, as: SearchResults.self)
    }

    /// The next page of a search (`next` from the previous page).
    func searchMore(_ token: String) async throws -> SearchResults {
        try await call("search", ["query": "", "token": token], as: SearchResults.self)
    }

    /// YouTube's autocomplete for what's been typed so far.
    func searchSuggestions(_ query: String) async throws -> [String] {
        try await call("suggestions", ["query": query], as: SearchSuggestions.self).suggestions
    }

    /// - Parameters:
    ///   - avoid: routes that already failed for this video.
    ///   - route: only this route (debugging).
    ///   - fresh: asked again whatever is held (a download, which needs its links for a long while).
    ///   - embeds: YouTube's own player is there to fall back on, so the last route's streams aren't worked out
    ///     (over two seconds the first time, with everything else waiting): its answer has none.
    func video(_ id: String, avoid: [String] = [], route: String? = nil, fresh: Bool = false, embeds: Bool = false) async throws -> VideoDetails {
        // After a refused stream (`avoid`), or one route only: always afresh.
        if !avoid.isEmpty || route != nil || fresh {
            if isShared { for kind in ["video", "page"] { RequestCache.shared.forget("\(kind)|\(id)") } }
            return try await fetchVideo(id, avoid: avoid, route: route, embeds: embeds)
        }
        // (One without streams is kept only for who asked so. One without the full streams isn't kept: it may
        // have them the next time it's opened.)
        return try await cached(embeds ? "page|\(id)" : "video|\(id)", lasting: 180, asks: "video", keepIf: { !$0.isLive && $0.playsInFull }) { try await self.fetchVideo(id, avoid: [], route: nil, embeds: embeds) }
    }

    private func fetchVideo(_ id: String, avoid: [String], route: String?, embeds: Bool) async throws -> VideoDetails {
        // (With YouTube's own player to go to, the iPhone app's streams are never played: they stop a minute in.
        // Asked for all the same, they were one more question for each video, just when it's being refused.)
        var args: [String: Any] = ["id": id, "avoid": embeds && !avoid.contains("ios") ? avoid + ["ios"] : avoid]
        if let route { args["route"] = route }
        if embeds { args["embeds"] = true }
        let details: VideoDetails
        do {
            details = try await call("video", args)
        } catch where Connection.isUp && (EngineTrouble.isConnection(error) || EngineTrouble.isPassing(error.localizedDescription)) {
            // It didn't get through, or came back empty: once more, a moment later.
            try await Task.sleep(for: .seconds(1))
            return try await call("video", args)
        }
        // The full streams were missed for a passing reason: asked for once more, before settling for a way
        // that stops part way (or for YouTube's own player).
        guard route == nil, !details.playsInFull, EngineTrouble.missedFullStreams(details.skippedRoutes) else { return details }
        try await Task.sleep(for: .milliseconds(700))
        args = ["id": id, "avoid": [String](), "route": "hls"]
        guard let full: VideoDetails = try? await call("video", args) else { return details }
        Log.playback.notice("full streams came on asking again")
        return full
    }

    func watchExtras(_ id: String) async throws -> WatchExtras {
        try await cached("extras|\(id)", lasting: 300, asks: "watchExtras") { try await self.call("watchExtras", ["id": id]) }
    }

    func musicRadio(_ id: String) async throws -> MusicRadio {
        try await cached("radio|\(id)", lasting: 900, asks: "musicRadio") { try await self.call("musicRadio", ["id": id]) }
    }

    func captionTracks(_ id: String) async throws -> [CaptionTrack] {
        struct Answer: Decodable { let tracks: [CaptionTrack] }
        let answer: Answer = try await call("captionTracks", ["id": id])
        return answer.tracks
    }

    func videoKind(_ id: String) async throws -> VideoKind {
        if isShared, let known = Self.learnt.withLock({ $0.kinds[id] }) { return known }
        return try await cached("kind|\(id)", lasting: 900, asks: "videoKind") { try await self.call("videoKind", ["id": id, "web": !EngineRest.asides.isRefused()]) }
    }

    /// What was learnt of a video by watching it, so `videoKind` needn't ask: the last couple of hundred, for as long as
    /// the app is open. (It's read for Personalisation at some later, quieter time.)
    func keep(_ kind: VideoKind, of id: String) {
        guard isShared else { return }
        Self.learnt.withLock { learnt in
            if learnt.kinds.updateValue(kind, forKey: id) == nil { learnt.order.append(id) }
            if learnt.order.count > 200 { learnt.kinds[learnt.order.removeFirst()] = nil }
        }
    }
    private static let learnt = OSAllocatedUnfairLock(initialState: (kinds: [String: VideoKind](), order: [String]()))

    /// What YouTube files a video under. Asked on its own, and only when nothing else says (see `EngineRest.asides`):
    /// nil while YouTube doesn't answer that.
    func category(of id: String) async -> String? {
        struct Answer: Decodable, Sendable { let category: String? }
        guard !EngineRest.asides.isRefused() else { return nil }
        let answer: Answer? = try? await quietly(onScreen: true) { engine in
            try await engine.cached("category|\(id)", lasting: 3600, asks: "category", keepIf: { $0.category != nil }) { try await engine.call("category", ["id": id]) }
        }
        return answer?.category
    }

    /// The app's own engine's answers are shared and kept a little while; one being tried out
    /// (an update being tested) always asks.
    /// `asks`: the engine's function, for what waits its time to ask (see `paced`). Not for what's here already.
    private func cached<Value: Sendable>(_ key: String, lasting seconds: TimeInterval, asks function: String, keepIf: @escaping @Sendable (Value) -> Bool = { _ in true },
                                         fetch: @escaping @Sendable () async throws -> Value) async throws -> Value {
        guard isShared else { return try await fetch() }
        // (Its turn is waited for before it's entered as being fetched: someone opening the same video meanwhile
        // asks for themselves, rather than joining one that's waiting for them.)
        guard EngineTurns.current == .quiet else { return try await RequestCache.shared.value(key, lasting: seconds, keepIf: keepIf, fetch: fetch) }
        if !RequestCache.shared.has(key) { try await paced(function) }
        return try await turns.take { try await RequestCache.shared.value(key, lasting: seconds, keepIf: keepIf, fetch: fetch) }
    }

    private var isShared: Bool { self === YouTubeEngine.shared }

    func comments(_ id: String, continuation: String? = nil) async throws -> CommentPage {
        var args: [String: Any] = ["id": id]
        if let continuation { args["token"] = continuation }
        return try await call("comments", args)
    }

    /// Replies to a comment: `continuation` is a comment's `repliesToken`, then each page's `next`.
    func replies(continuation: String) async throws -> CommentPage {
        try await call("replies", ["token": continuation])
    }

    func channel(_ id: String) async throws -> ChannelPage {
        try await call("channel", ["id": id])
    }

    /// A channel's videos or Shorts, sorted.
    func channelTab(_ id: String, shorts: Bool, sort: ChannelSort) async throws -> VideoPage {
        try await call("channelTab", ["id": id, "tab": shorts ? "shorts" : "videos", "sort": sort.rawValue])
    }

    /// A YouTube playlist's title and videos: all of them (up to 2,000) to import it, or the first
    /// `limit` or so to show it.
    func playlist(_ id: String, limit: Int = 2000) async throws -> YouTubePlaylist {
        try await call("playlist", ["id": id, "limit": limit])
    }

    func channelVideos(continuation: String) async throws -> VideoPage {
        try await call("channelVideos", ["token": continuation])
    }

    /// The channel an @handle belongs to, or nil when there's no such channel.
    func channelId(forHandle handle: String) async throws -> String? {
        struct Result: Decodable { let id: String? }
        let result: Result = try await call("channelForHandle", ["handle": handle])
        return result.id
    }
}
