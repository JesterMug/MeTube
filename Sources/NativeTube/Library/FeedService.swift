import Foundation
import Observation

/// Builds the subscription feed from each channel's public RSS feed (fast, no API quota, exact
/// upload dates). Each feed holds a channel's ~15 latest uploads.
@MainActor @Observable
final class FeedModel {
    private(set) var videos: [VideoSummary] = []
    private(set) var isLoading = false
    private(set) var lastRefresh: Date?
    private(set) var failedChannels: [String] = []

    /// Refreshes if the feed is older than `maxAge` (or never loaded).
    func refreshIfStale(channels: [(id: String, name: String)], maxAge: TimeInterval = 15 * 60) async {
        guard !channels.isEmpty else { return }
        if let lastRefresh, Date.now.timeIntervalSince(lastRefresh) < maxAge, !videos.isEmpty { return }
        await refresh(channels: channels)
    }

    func refresh(channels: [(id: String, name: String)]) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        var collected: [VideoSummary] = []
        var failed: [String] = []
        await withTaskGroup(of: (String, [VideoSummary]?).self) { group in
            var iterator = channels.makeIterator()
            func addNext() {
                guard let channel = iterator.next() else { return }
                group.addTask { (channel.name, try? await RSSFeed.fetch(channelId: channel.id)) }
            }
            for _ in 0..<8 { addNext() }  // at most 8 requests in flight
            for await (name, result) in group {
                if let result { collected += result } else { failed.append(name) }
                addNext()
            }
        }
        videos = collected.sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
        failedChannels = failed.sorted()
        lastRefresh = .now
    }
}

enum RSSFeed {
    static func fetch(channelId: String) async throws -> [VideoSummary] {
        let url = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelId)")!
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return RSSParser(channelId: channelId).parse(data)
    }
}

/// Minimal Atom parser for YouTube channel feeds.
private final class RSSParser: NSObject, XMLParserDelegate {
    private let channelId: String
    private var entries: [VideoSummary] = []
    private var inEntry = false
    private var current: [String: String] = [:]
    private var text = ""
    private var channelName: String?

    private static let dateFormatter = ISO8601DateFormatter()

    init(channelId: String) { self.channelId = channelId }

    func parse(_ data: Data) -> [VideoSummary] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return entries
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "entry": inEntry = true; current = [:]
        case "media:thumbnail" where inEntry: current["thumbnail"] = attributes["url"]
        case "media:statistics" where inEntry: current["views"] = attributes["views"]
        case "link" where inEntry:
            // Shorts are linked as /shorts/<id>; regular uploads as /watch?v=<id>.
            if attributes["href"]?.contains("/shorts/") == true { current["isShort"] = "1" }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !inEntry {
            if name == "title", channelName == nil { channelName = value }
            return
        }
        switch name {
        case "yt:videoId", "title", "published": current[name] = value
        case "name": current["author"] = value
        case "entry":
            inEntry = false
            guard let id = current["yt:videoId"], current["isShort"] == nil else { return }
            let date = current["published"].flatMap(Self.dateFormatter.date(from:))
            entries.append(VideoSummary(
                id: id,
                title: current["title"] ?? "",
                author: current["author"] ?? channelName,
                channelId: channelId,
                duration: nil,
                thumbnail: thumbnailURL(for: id),
                views: current["views"].flatMap(Int.init).map { "\($0.formatted(.number.notation(.compactName))) views" },
                published: date.map(relativeDate),
                publishedDate: date
            ))
        default: break
        }
    }
}
