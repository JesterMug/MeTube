import Foundation

/// What the Home Screen widgets show, written by the app into the shared App Group container and read
/// by the widget extension (which can't open the iCloud library itself). Small on purpose: a few
/// videos per list, no images (the widget fetches and caches thumbnails itself).
struct WidgetShelf: Codable, Equatable {
    struct Video: Codable, Equatable, Hashable, Identifiable {
        let id: String
        let title: String
        let author: String?
        /// 0...1 through the video, when it's been started.
        var progress: Double?
        /// "12:34"
        var duration: String?
        /// Why it's there, for a Top Pick ("Because you watch ChessCorner").
        var note: String?

        /// The 320 × 180 thumbnail; widgets are small enough that the larger ones only cost memory.
        /// The small thumbnail every video has (320×180).
        var thumbnailURL: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg") }
        /// YouTube's 1280×720 one, which most videos have: a widget's artwork fills it edge to edge.
        var sharpThumbnailURL: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/hq720.jpg") }
    }

    /// This year's Recap at a glance.
    struct Recap: Codable, Equatable, Hashable {
        /// "2026"
        var title: String
        /// "124" and "hours" (or minutes), as the Recap's own headline says it.
        var amount: String
        var unit: String
        var videos: Int
        var topChannel: String?
        /// "The Relentless Binge Watcher", and its symbol.
        var personality: String
        var symbol: String
    }

    /// Started but not finished, most recent first.
    var continueWatching: [Video] = []
    /// Newest first, as the Watch Later page lists them.
    var watchLater: [Video] = []
    /// All of Watch Later, not just the few above.
    var watchLaterCount = 0
    /// Home's Top Picks for You, in order.
    var topPicks: [Video] = []
    /// The newest uploads from followed channels that haven't been watched.
    var latest: [Video] = []
    var recap: Recap?

    init(continueWatching: [Video] = [], watchLater: [Video] = [], watchLaterCount: Int = 0, topPicks: [Video] = [],
         latest: [Video] = [], recap: Recap? = nil) {
        self.continueWatching = continueWatching
        self.watchLater = watchLater
        self.watchLaterCount = watchLaterCount
        self.topPicks = topPicks
        self.latest = latest
        self.recap = recap
    }

    /// Lists added later are optional in the file, so a shelf written by an older version still reads.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        continueWatching = try container.decodeIfPresent([Video].self, forKey: .continueWatching) ?? []
        watchLater = try container.decodeIfPresent([Video].self, forKey: .watchLater) ?? []
        watchLaterCount = try container.decodeIfPresent(Int.self, forKey: .watchLaterCount) ?? 0
        topPicks = try container.decodeIfPresent([Video].self, forKey: .topPicks) ?? []
        latest = try container.decodeIfPresent([Video].self, forKey: .latest) ?? []
        recap = try container.decodeIfPresent(Recap.self, forKey: .recap)
    }

    /// Mac apps use the team-prefixed form; iPhone and iPad need the "group." form.
    #if os(macOS)
    static let appGroup = "U9WPST4RF7.dev.metube.app"
    #else
    static let appGroup = "group.dev.metube.app"
    #endif

    #if !os(tvOS)
    private static var fileURL: URL? {
        // Inside Library: macOS doesn't let apps write at the top of a group container.
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        let directory = base.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "WidgetShelf.json")
    }
    #endif

    /// Thumbnails the widget has downloaded, kept in the shared container between timeline reloads.
    static var thumbnailDirectory: URL? {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        let directory = base.appending(path: "Library/Caches/Thumbnails", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    #if os(tvOS)
    /// Apple TV keeps no files outside caches (a write anywhere else fails on the device, though the
    /// simulator allows it), so the shelf, a few KB, lives in the group's own settings, which last.
    private static let defaultsKey = "WidgetShelf"

    static func load() -> WidgetShelf? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(WidgetShelf.self, from: data)
    }

    /// Writes the shelf; returns false when nothing changed (so the Top Shelf isn't asked again for nothing).
    @discardableResult
    func save() -> Bool {
        guard let defaults = UserDefaults(suiteName: Self.appGroup), Self.load() != self,
              let data = try? JSONEncoder().encode(self) else { return false }
        defaults.set(data, forKey: Self.defaultsKey)
        return true
    }
    #else
    static func load() -> WidgetShelf? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetShelf.self, from: data)
    }

    /// Writes the shelf; returns false when nothing changed (so widgets aren't reloaded for nothing).
    @discardableResult
    func save() -> Bool {
        guard let url = Self.fileURL else { return false }
        if Self.load() == self { return false }
        guard let data = try? JSONEncoder().encode(self) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
    #endif

    /// The same, whatever how far through each video is.
    var withoutProgress: WidgetShelf {
        func still(_ videos: [Video]) -> [Video] { videos.map { var video = $0; video.progress = nil; return video } }
        var shelf = self
        shelf.continueWatching = still(continueWatching)
        shelf.watchLater = still(watchLater)
        shelf.topPicks = still(topPicks)
        shelf.latest = still(latest)
        return shelf
    }

    /// Widget kinds, for reloading one at a time.
    enum Kind {
        static let continueWatching = "ContinueWatching"
        static let watchLater = "WatchLater"
        static let topPicks = "TopPicks"
        static let latest = "LatestUploads"
        static let recap = "Recap"
    }
}

/// `kotube://` links: what widgets open, and what Shortcuts and other apps can use to drive KoTube.
///
///     kotube://watch?v=ID          a video
///     kotube://continue            the most recent unfinished video
///     kotube://watch?v=ID&t=90     a video from a moment in it
///     kotube://watch-later         Watch Later from the top
///     kotube://liked               Liked videos from the top
///     kotube://search?q=QUERY      search (empty: the search field)
///     kotube://recap               the Recap page
///     kotube://pick-for-me         Watch Later, choosing something that fits your time
///     kotube://home                Home
///     kotube://downloads           Downloads
///     kotube://library             Library
///     kotube://channel?id=ID       a channel's page
enum DeepLink: Equatable, Sendable {
    /// `at`: the moment to start from, in seconds (a link's `t=`).
    case video(id: String, title: String?, at: Double? = nil)
    case continueWatching
    case watchLater(shuffled: Bool)
    case liked(shuffled: Bool)
    case search(String)
    case recap
    case home
    /// From Siri and Shortcuts only (no link form): one of your playlists from the top, and a channel's page.
    case playlist(id: String, shuffled: Bool)
    case channel(id: String, name: String?)
    /// A playlist's page (playing it from the top is `.playlist`).
    case playlistPage(id: String)
    /// After accepting an invitation: the shared playlist's page.
    case sharedPlaylist(id: String)
    /// Watch Later, with Pick for Me open (the Control Center control).
    case pickForMe
    /// The Downloads page (the downloads Live Activity).
    case downloads
    /// The Library page (Siri and Shortcuts).
    case library

    static let scheme = "kotube"

    init?(url: URL) {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = { (name: String) in components?.queryItems?.first { $0.name == name }?.value }
        let shuffled = query("shuffle") == "1"
        if url.scheme == Self.scheme {
            switch url.host() ?? "" {
            case "watch":
                // Any app can open these links: only a well-formed video ID, and a title of sane length.
                guard let id = query("v"), Self.isVideoId(id) else { return nil }
                self = .video(id: id, title: query("title").map { String($0.prefix(200)) }, at: Self.startTime(in: url.absoluteString))
            case "continue": self = .continueWatching
            case "watch-later": self = .watchLater(shuffled: shuffled)
            case "liked": self = .liked(shuffled: shuffled)
            case "search": self = .search(query("q") ?? "")
            case "recap": self = .recap
            case "pick-for-me": self = .pickForMe
            case "home": self = .home
            case "downloads": self = .downloads
            case "library": self = .library
            case "channel":
                // Any app can open these links: only something shaped like a channel ID.
                guard let id = query("id"), id.range(of: #"^UC[A-Za-z0-9_-]{22}$"#, options: .regularExpression) != nil else { return nil }
                self = .channel(id: id, name: query("name").map { String($0.prefix(100)) })
            default: return nil
            }
        } else if let id = Self.youTubeVideoId(in: url.absoluteString) {
            // A YouTube link handed to the app (Shortcuts, Open in KoTube).
            self = .video(id: id, title: nil, at: Self.startTime(in: url.absoluteString))
        } else {
            return nil
        }
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .video(let id, let title, let start):
            components.host = "watch"
            components.queryItems = [URLQueryItem(name: "v", value: id)] + (title.map { [URLQueryItem(name: "title", value: $0)] } ?? [])
                + (start.map { [URLQueryItem(name: "t", value: String(Int($0)))] } ?? [])
        case .continueWatching:
            components.host = "continue"
        case .watchLater(let shuffled):
            components.host = "watch-later"
            if shuffled { components.queryItems = [URLQueryItem(name: "shuffle", value: "1")] }
        case .liked(let shuffled):
            components.host = "liked"
            if shuffled { components.queryItems = [URLQueryItem(name: "shuffle", value: "1")] }
        case .search(let query):
            components.host = "search"
            if !query.isEmpty { components.queryItems = [URLQueryItem(name: "q", value: query)] }
        case .channel(let id, let name):
            components.host = "channel"
            components.queryItems = [URLQueryItem(name: "id", value: id)] + (name.map { [URLQueryItem(name: "name", value: $0)] } ?? [])
        // No link form (these come from Siri and Shortcuts, inside the app): Home, if one is ever asked for.
        case .playlist, .playlistPage, .sharedPlaylist:
            components.host = "home"
        case .recap:
            components.host = "recap"
        case .pickForMe:
            components.host = "pick-for-me"
        case .home:
            components.host = "home"
        case .downloads:
            components.host = "downloads"
        case .library:
            components.host = "library"
        }
        return components.url ?? URL(fileURLWithPath: "/")
    }

    /// The moment a link starts at (`t=90`, `t=1m30s`, `start=90`, `#t=90`), in seconds; nil without one.
    static func startTime(in text: String) -> Double? {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let fragment = components.fragment.flatMap { $0.hasPrefix("t=") ? String($0.dropFirst(2)) : nil }
        guard let written = (components.queryItems?.first { $0.name == "t" || $0.name == "start" }?.value ?? fragment)?.lowercased(),
              written.wholeMatch(of: /(\d{1,6}s?)|((\d{1,3}h)?(\d{1,4}m)?(\d{1,5}s)?)/) != nil else { return nil }
        var total = 0.0, number = ""
        for character in written + "s" {
            if character.isNumber { number.append(character); continue }
            total += (Double(number) ?? 0) * (character == "h" ? 3600 : character == "m" ? 60 : 1)
            number = ""
        }
        return total > 0 ? total : nil
    }

    /// The video in a YouTube link: youtube.com/watch?v=, youtu.be/, /shorts/, /live/, /embed/, or a bare ID.
    static func isVideoId(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil
    }

    static func youTubeVideoId(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isId = isVideoId
        if isId(trimmed) { return trimmed }
        guard let components = URLComponents(string: trimmed), let host = components.host?.lowercased(),
              host.hasSuffix("youtube.com") || host.hasSuffix("youtu.be") || host.hasSuffix("youtube-nocookie.com")
        else { return nil }
        if let v = components.queryItems?.first(where: { $0.name == "v" })?.value, isId(v) { return v }
        let parts = components.path.split(separator: "/").map(String.init)
        if host.hasSuffix("youtu.be"), let first = parts.first, isId(first) { return first }
        if parts.count >= 2, ["shorts", "live", "embed", "v"].contains(parts[0]), isId(parts[1]) { return parts[1] }
        return nil
    }
}
