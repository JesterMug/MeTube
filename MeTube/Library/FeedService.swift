import Foundation
import Observation

/// Builds the subscription feed from each channel's public RSS feed (fast, no API quota, exact
/// upload dates). Each feed holds a channel's ~15 latest uploads.
@MainActor @Observable
final class FeedModel {
    private(set) var videos: [VideoSummary] = [] {
        didSet {
            revision += 1
            let ids = videos.map(\.id).hashValue
            if ids != contents { contents = ids }
        }
    }
    /// Moves with any change to the feed, view counts included.
    private(set) var revision = 0
    /// Moves when the feed holds other videos than before. (Their number says nothing: a channel's feed
    /// keeps its newest 15, so one coming in pushes one out.)
    private(set) var contents = 0
    private(set) var isLoading = false
    private(set) var lastRefresh: Date?
    /// The channels that couldn't be reached at the last refresh.
    private var failed: [(id: String, name: String)] = []
    var failedChannels: [String] { failed.map(\.name) }
    /// When the feed shown from the disk cache was saved (until the first refresh of this launch).
    private(set) var cachedAt: Date?

    /// "Updating…" while a refresh runs, otherwise when the feed was last brought up to date.
    var statusText: String? {
        if isLoading { return "Updating…" }
        guard let date = lastRefresh ?? cachedAt else { return nil }
        return "Updated \(relativeDate(date))"
    }

    /// The last feed, saved so the next launch shows it at once while a refresh runs behind it.
    private struct Saved: Codable {
        let videos: [VideoSummary]
        let date: Date
    }
    /// One saved feed per profile.
    private static var cacheFile: URL {
        let id = Profiles.currentId
        return URL.cachesDirectory.appending(path: id.isEmpty ? "MeTube/feed.json" : "MeTube/feed-\(id).json")
    }
    /// The profile the feed shown belongs to.
    private var profileId = Profiles.currentId

    init() {
        #if DEBUG
        if let every = DemoLaunch.feedArrivals {
            startDemoFeed(every: every)
            return
        }
        #endif
        SpeedLog.timed("saved feed read") { loadSaved() }
    }

    #if DEBUG
    /// `--demo-feed-arrivals <seconds>`: a made-up feed, with three new videos every so often (nothing asked
    /// of YouTube, nothing saved): what Home does with them wherever you are on it.
    private func startDemoFeed(every: Double) {
        func made(_ name: String, _ age: TimeInterval) -> VideoSummary {
            VideoSummary(id: "feed-\(name)", title: "Video \(name)", author: "Sample Channel", channelId: "UCsample", duration: "10:00",
                         thumbnail: nil, views: nil, published: nil, publishedDate: Date.now.addingTimeInterval(-age))
        }
        videos = (1...300).map { made("\($0)", Double($0) * 5400) }
        lastRefresh = .now
        Task {
            for round in 1...20 {
                try? await Task.sleep(for: .seconds(every))
                videos = (1...3).map { made("new \(round).\($0)", Double($0)) } + videos
                print("home: three more arrived (\(round))")
            }
        }
    }
    #endif

    private func loadSaved() {
        if let data = try? Data(contentsOf: Self.cacheFile),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            videos = saved.videos
            cachedAt = saved.date
            #if DEBUG
            // `--demo-feed-behind <n>`: the saved feed without its newest n videos, so the next refresh
            // brings them in (to see what Home does with new videos while you're down the page).
            if let behind = DemoLaunch.value("--demo-feed-behind").flatMap(Int.init), behind > 0 {
                videos = Array(saved.videos.sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }.dropFirst(behind))
                cachedAt = .distantPast
            }
            #endif
            // Not `lastRefresh`: the saved feed is shown, but still refreshed on launch.
        }
    }

    /// Another profile is showing: its own saved feed at once, refreshed by the home page as usual.
    func profileChanged() {
        guard profileId != Profiles.currentId else { return }
        startAfresh()
    }

    /// The profile showing was emptied: nothing of its feed stays (its saved copy is already gone).
    func libraryErased() { startAfresh() }

    private func startAfresh() {
        profileId = Profiles.currentId
        refreshTask?.cancel()
        refreshTask = nil
        videos = []
        cachedAt = nil
        lastRefresh = nil
        failed = []
        isLoading = false
        loadSaved()
    }

    private func save() {
        let saved = Saved(videos: videos, date: .now)
        let file = Self.cacheFile
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(saved) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    /// Refreshes if the feed is older than `maxAge` (or never loaded).
    func refreshIfStale(channels: [(id: String, name: String)], maxAge: TimeInterval = 15 * 60) async {
        // (The last one was left: its videos go too.)
        guard !channels.isEmpty else { drop(asked.union(videos.compactMap(\.channelId))); asked = []; return }
        guard Connection.isUp else { return }
        if let lastRefresh, Date.now.timeIntervalSince(lastRefresh) < maxAge, !videos.isEmpty, withShorts == PlaybackPreferences.showShorts {
            return await follow(channels)
        }
        await refresh(channels: channels)
    }

    /// The channels the feed is of, and whether it was fetched with Shorts in it.
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var withShorts = PlaybackPreferences.showShorts

    /// Up to date, but someone was followed or left since: only the new ones are asked for, and the
    /// others' videos go.
    private func follow(_ channels: [(id: String, name: String)]) async {
        let ids = Set(channels.map(\.id)), profile = profileId
        drop(asked.subtracting(ids))
        // A fetch under way began with the channels there were: it's let finish, or what it brings would
        // put back one just left, and one just followed would go unasked.
        while let underWay = refreshTask {
            await underWay.value
            if refreshTask == underWay { refreshTask = nil }
        }
        // (Changed again meanwhile, or another profile: that has a call of its own.)
        guard !Task.isCancelled, profile == profileId else { return }
        drop(asked.subtracting(ids))
        let new = channels.filter { !asked.contains($0.id) }
        guard !new.isEmpty else { return asked = ids }
        await run(retrying: true) {
            self.asked = ids
            await self.load(channels: new, retrying: true)
        }
    }

    /// Channels no longer followed: their videos go.
    private func drop(_ gone: Set<String>) {
        guard !gone.isEmpty else { return }
        let left = videos.filter { video in !(video.channelId.map(gone.contains) ?? false) }
        if left.count != videos.count { videos = left; save() }
        failed.removeAll { gone.contains($0.id) }
    }

    /// The connection is back: the channels that couldn't be reached without it are asked again, or all
    /// of them when the feed is old.
    func connectionReturned(channels: [(id: String, name: String)]) async {
        // (A network that has just come up takes a moment to answer.)
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        await refreshIfStale(channels: channels)
        await retryFailed()
    }

    /// Asks again for only the channels that couldn't be reached.
    func retryFailed() async {
        guard !failed.isEmpty else { return }
        await run(retrying: true) { await self.load(channels: self.failed, retrying: true) }
    }

    private var refreshTask: Task<Void, Never>?
    /// The one under way asks only for the channels that failed.
    private var isRetrying = false

    /// Runs in its own unstructured task so SwiftUI cancelling a view's `.task` (which happens as
    /// queries settle) can't cancel the network requests halfway. Concurrent callers share one run.
    func refresh(channels: [(id: String, name: String)]) async {
        await run {
            self.asked = Set(channels.map(\.id))
            self.withShorts = PlaybackPreferences.showShorts
            // Right at launch the network can still be coming up; if every channel fails, try once more.
            for attempt in 0..<2 {
                await self.load(channels: channels)
                guard attempt == 0, !channels.isEmpty, self.failed.count == channels.count else { break }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func run(retrying: Bool = false, _ work: @escaping @MainActor () async -> Void) async {
        // With no connection every channel would fail, slowly, and be listed as if something were wrong with it.
        guard Connection.isUp else { return }
        #if DEBUG
        guard DemoLaunch.feedArrivals == nil else { return }
        #endif
        let profile = profileId
        while let underWay = refreshTask {
            let wasRetrying = isRetrying
            await underWay.value
            if refreshTask == underWay { refreshTask = nil }
            // Everything was asked for, and only some of it fetched: the rest follows. (Not for another profile.)
            guard wasRetrying, !retrying, profile == profileId else { return }
        }
        isRetrying = retrying
        let task = Task {
            isLoading = true
            defer { isLoading = false }
            await work()
        }
        refreshTask = task
        await task.value
        if refreshTask == task { refreshTask = nil }
    }

    /// The feed with what has just been fetched in it. A channel that couldn't be reached keeps the videos
    /// it had, rather than vanishing, and so does one that wasn't asked when only some were (`retrying`).
    /// `answered`: the channels that were reached, whether or not they had anything to show.
    static func merged(fetched: [VideoSummary], old: [VideoSummary], asked: Set<String>, answered: Set<String> = [], retrying: Bool) -> [VideoSummary] {
        let reached = answered.union(fetched.compactMap(\.channelId))
        let kept = old.filter { video in
            guard let channel = video.channelId else { return false }
            return !reached.contains(channel) && (retrying || asked.contains(channel))
        }
        // (Once each: a video made by two channels is in both their feeds.)
        var seen = Set<String>()
        return (fetched + kept).sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }.filter { seen.insert($0.id).inserted }
    }

    private func load(channels: [(id: String, name: String)], retrying: Bool = false) async {
        let profile = profileId

        var collected: [VideoSummary] = []
        var failed: [(id: String, name: String)] = []
        await withTaskGroup(of: ((id: String, name: String), [VideoSummary]?).self) { group in
            var iterator = channels.makeIterator()
            func addNext() {
                guard let channel = iterator.next() else { return }
                group.addTask { (channel, try? await RSSFeed.fetch(channelId: channel.id)) }
            }
            for _ in 0..<8 { addNext() }  // at most 8 requests in flight
            for await (channel, result) in group {
                if let result { collected += result } else { failed.append(channel) }
                addNext()
            }
        }
        // The profile changed while this ran: these are someone else's channels.
        guard profile == profileId else { return }
        // The connection went meanwhile: nothing is known about the channels, and the feed is as old as it was.
        guard failed.count < channels.count || Connection.isUp else { return }
        // (Only some were asked: the others that couldn't be reached still couldn't.)
        let askedNow = Set(channels.map(\.id))
        let still = retrying ? self.failed.filter { !askedNow.contains($0.id) } : []
        self.failed = (failed + still).sorted { $0.name < $1.name }
        guard failed.count < channels.count || channels.isEmpty else { return }
        var sorted = Self.merged(fetched: collected, old: videos, asked: Set(channels.map(\.id)), answered: Set(channels.map(\.id)).subtracting(failed.map(\.id)), retrying: retrying)
        #if DEBUG
        // (`--demo-feed-behind`: the first refresh is kept behind too; Refresh brings the new ones in.)
        if let behind = DemoLaunch.value("--demo-feed-behind").flatMap(Int.init), lastRefresh == nil { sorted = Array(sorted.dropFirst(behind)) }
        #endif
        if sorted != videos { videos = sorted }
        // (Room left in a question about cards on the screen goes to the ones after them.)
        VideoLookup.shared.likely = { [weak self] in self?.videos.prefix(150).map(\.id) ?? [] }
        if !retrying || lastRefresh == nil { lastRefresh = .now }
        save()
        #if !os(tvOS)
        // Seen here, so not announced later by a background check.
        UploadNotifier.shared.markSeen(sorted)
        #endif
    }
}

enum RSSFeed {
    /// YouTube's feed endpoint fails intermittently (404/5xx), so each channel gets a few tries.
    static func fetch(channelId: String, attempts: Int = 3) async throws -> [VideoSummary] {
        // The ID may come from an import: as a query item, anything unexpected in it is escaped.
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/feeds/videos.xml"
        components.queryItems = [URLQueryItem(name: "channel_id", value: channelId)]
        guard let url = components.url else { throw URLError(.badURL) }
        var lastError: Error = URLError(.unknown)
        for attempt in 0..<attempts {
            // A little randomness, so a hundred channels' retries don't all land at once.
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(400 * attempt * attempt + Int.random(in: 0...250))) }
            do {
                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, response) = try await PrivateNetwork.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw URLError(.badServerResponse, userInfo: ["status": status]) }
                return RSSParser(channelId: channelId).parse(data)
            } catch {
                lastError = error
            }
        }
        Log.feed.error("\(channelId) failed after \(attempts) attempts: \(lastError.logged, privacy: .public)")
        throw lastError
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
            let isShort = current["isShort"] != nil
            guard let id = current["yt:videoId"], !isShort || PlaybackPreferences.showShorts else { return }
            let date = current["published"].flatMap(Self.dateFormatter.date(from:))
            entries.append(VideoSummary(
                id: id,
                title: current["title"] ?? "",
                author: current["author"] ?? channelName,
                channelId: channelId,
                duration: nil,
                thumbnail: thumbnailURL(for: id),
                views: current["views"].flatMap(Int.init).map { "\($0.formatted(.number.notation(.compactName))) views" },
                published: date.map { relativeDate($0) },
                publishedDate: date,
                isShort: isShort ? true : nil
            ))
        default: break
        }
    }
}
