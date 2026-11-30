import ImageIO
import SwiftUI

/// Thumbnails, avatars and banners, decoded off the main thread and kept in memory.
///
/// SwiftUI's `AsyncImage` keeps no decoded images: a card that scrolls back into view starts from
/// its placeholder, fetches again and decodes on the main thread, which shows as flicker and
/// stutter while scrolling. Here an image already seen is drawn in the same frame, and new ones are
/// downsampled to the size they're shown at and fully decoded in the background.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let memory: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 160 * 1024 * 1024  // decoded bytes
        return cache
    }()
    private let lock = NSLock()
    private var inFlight: [String: Task<CGImage?, Never>] = [:]
    /// Addresses the server said don't exist (a size a video wasn't given), and when it said so: not
    /// asked again for a while, and the caller's fallback is used straight away. Only for a while,
    /// because a video just published gets its pictures some minutes after it appears in a feed.
    private var missing: [URL: Date] = [:]
    static let missingFor: TimeInterval = 300
    private let urlCache: URLCache
    private let session: URLSession
    /// A picture failed to arrive (offline, a lookup that failed): the next one that does arrive means
    /// the connection is back, and every picture still waiting is asked for again at once.
    private var failedSinceLastLoad = false
    /// While pictures are failing, one of them is asked for again every few seconds (and only that
    /// one), so the moment the connection is back everything else loads, not after each picture's own
    /// growing wait.
    private var probing = false

    private init() {
        urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
        // Pictures are kept on disk (scrolling back is instant), but with no cookies.
        let config = PrivateNetwork.configuration(.default)
        config.urlCache = urlCache
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config, delegate: SpeedMeter.shared, delegateQueue: nil)
    }

    private static func key(_ url: URL, _ maxPixels: Int) -> String { "\(maxPixels)|\(url.absoluteString)" }

    func cached(_ url: URL, maxPixels: Int) -> CGImage? {
        memory.object(forKey: Self.key(url, maxPixels) as NSString)
    }

    /// Whether `url` is known not to exist, so the fallback can be drawn without waiting.
    func isMissing(_ url: URL) -> Bool { lock.withLock { isMissingLocked(url) } }

    /// (With the lock held.) A "not found" older than a few minutes is forgotten.
    private func isMissingLocked(_ url: URL) -> Bool {
        guard let since = missing[url] else { return false }
        if Date.now.timeIntervalSince(since) < Self.missingFor { return true }
        missing[url] = nil
        return false
    }

    /// The image at `url`, or nil if there's none: a "not found" (whatever picture the server sends with
    /// it) is never shown or cached, and a dropped connection is tried again before giving up.
    func image(for url: URL, maxPixels: Int) async -> CGImage? {
        let key = Self.key(url, maxPixels)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        let task: Task<CGImage?, Never> = lock.withLock {
            if isMissingLocked(url) { return Task { nil } }
            if let running = inFlight[key] { return running }
            let session = session, urlCache = urlCache
            let task = Task.detached(priority: .userInitiated) { [weak self] () -> CGImage? in
                switch await Self.fetchSmallest(url, session: session, cache: urlCache) {
                case .image(let data):
                    guard !Self.isPlaceholder(data, for: url) else {
                        self?.markMissing(url, cache: urlCache)
                        return nil
                    }
                    guard let image = Self.decode(data, maxPixels: maxPixels) else {
                        // A picture that arrived damaged (cut short on the way): forgotten, not written
                        // off, so the next look fetches it afresh.
                        urlCache.removeCachedResponse(for: URLRequest(url: url))
                        if let webp = URL(string: url.absoluteString.replacingOccurrences(of: "/vi/", with: "/vi_webp/").replacingOccurrences(of: ".jpg", with: ".webp")) {
                            urlCache.removeCachedResponse(for: URLRequest(url: webp))
                        }
                        return nil
                    }
                    self?.arrived()
                    return image
                case .notFound:
                    self?.markMissing(url, cache: urlCache)
                    return nil
                case .failed:
                    self?.noteFailure(url)
                    return nil
                }
            }
            inFlight[key] = task
            return task
        }
        let image = await task.value
        lock.withLock { inFlight[key] = nil }
        if let image {
            memory.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
        }
        return image
    }

    private enum Fetched { case image(Data), notFound, failed }

    /// YouTube's bigger pictures also come as WebP, the same picture in about half the bytes; asked
    /// for first, and the JPEG when a video has none. While saving data, the smaller JPEG there surely is.
    private static func fetchSmallest(_ url: URL, session: URLSession, cache: URLCache) async -> Fetched {
        let parts = url.pathComponents
        guard url.host() == "i.ytimg.com", parts.count == 4, parts[1] == "vi", url.pathExtension == "jpg", url.query == nil else {
            return await fetch(url, session: session, cache: cache)
        }
        let name = url.deletingPathExtension().lastPathComponent
        guard ["hq720", "maxresdefault"].contains(name) || name.hasPrefix("maxres") || name.hasPrefix("sd") else {
            return await fetch(url, session: session, cache: cache)
        }
        if DataSaver.isActive, let small = URL(string: "https://i.ytimg.com/vi/\(parts[2])/mqdefault.jpg"),
           cache.cachedResponse(for: URLRequest(url: url)) == nil, ["hq720", "maxresdefault"].contains(name) {
            return await fetch(small, session: session, cache: cache)
        }
        // A JPEG already here is used, not fetched again in another form.
        if cache.cachedResponse(for: URLRequest(url: url)) == nil,
           let webp = URL(string: "https://i.ytimg.com/vi_webp/\(parts[2])/\(name).webp"),
           case .image(let data) = await fetch(webp, session: session, cache: cache), !isPlaceholder(data, for: url),
           CGImageSourceCreateWithData(data as CFData, nil).map(CGImageSourceGetCount) ?? 0 > 0 {
            return .image(data)
        }
        return await fetch(url, session: session, cache: cache)
    }

    #if DEBUG
    /// `--demo-picture-outage <seconds>`: pictures fail for that long after launch, as if the
    /// connection had dropped (to see the placeholders, and everything loading the moment it's back).
    private static let demoOutageEnds: Date? = {
        let args = CommandLine.arguments
        guard let at = args.firstIndex(of: "--demo-picture-outage"), at + 1 < args.count, let seconds = Double(args[at + 1]) else { return nil }
        return Date.now.addingTimeInterval(seconds)
    }()
    #endif

    private static func fetch(_ url: URL, session: URLSession, cache: URLCache) async -> Fetched {
        #if DEBUG
        if let ends = demoOutageEnds, Date.now < ends { return .failed }
        #endif
        var request = URLRequest(url: url)
        for attempt in 0..<3 {
            if attempt > 0 {
                // Second and third tries skip the cache, so a bad answer saved earlier doesn't come back.
                request.cachePolicy = .reloadIgnoringLocalCacheData
                try? await Task.sleep(for: .milliseconds((attempt == 1 ? 400 : 1500) + Int.random(in: 0...200)))
                if Task.isCancelled { return .failed }
            }
            // The picture server asked for a moment's rest: every picture waits it out, not just this one.
            await Courtesy.shared.waitIfPaused(url.host ?? "")
            do {
                let (data, response) = try await session.data(for: request)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 200
                switch status {
                case 200..<300 where !data.isEmpty: return .image(data)
                case 404, 410: return .notFound
                case 429, 500...:  // busy: try again (after the server's own wait, when it gives one)
                    cache.removeCachedResponse(for: request)
                    if let http, let delay = PrivateNetwork.busyDelay(http, attempt: attempt) {
                        await Courtesy.shared.pause(url.host ?? "", for: delay)
                    }
                    continue
                default: cache.removeCachedResponse(for: request); return .failed
                }
            } catch let error as URLError where [.cancelled, .badURL, .unsupportedURL].contains(error.code) {
                return .failed
            } catch {
                continue  // offline for a moment, timed out, connection lost
            }
        }
        return .failed
    }

    private func noteFailure(_ url: URL) {
        #if DEBUG
        if DemoLaunch.debugRedraws { print("pictures: failed \(url.absoluteString)") }
        #endif
        let start = lock.withLock {
            failedSinceLastLoad = true
            guard !probing else { return false }
            probing = true
            return true
        }
        guard start else { return }
        let session = session, cache = urlCache
        Task.detached(priority: .utility) { [weak self] in
            var wait = 4.0
            while true {
                try? await Task.sleep(for: .seconds(wait))
                let result = await Self.fetch(url, session: session, cache: cache)
                if case .failed = result {
                    wait = min(wait * 1.6, 30)
                    continue
                }
                self?.endProbe()
                // It came (and is in the disk cache for the picture's own next try): the connection is back.
                if case .image = result { self?.arrived() }
                return
            }
        }
    }

    private func endProbe() { lock.withLock { probing = false } }

    /// A picture arrived: if others failed before it, the connection is back, so they're tried again.
    private func arrived() {
        let recovered = lock.withLock {
            defer { failedSinceLastLoad = false }
            return failedSinceLastLoad
        }
        if recovered { Task { @MainActor in ImageRetry.shared.connectionBack() } }
    }

    private func markMissing(_ url: URL, cache: URLCache) {
        cache.removeCachedResponse(for: URLRequest(url: url))
        lock.withLock { missing[url] = .now }
    }

    /// YouTube's grey "no thumbnail" picture (120×90), which some servers send with a success status
    /// for a size a video doesn't have.
    /// Judged by the file's own pixel size (read from its header, before any downsampling), so a real
    /// thumbnail drawn small is never mistaken for it.
    private static func isPlaceholder(_ data: Data, for url: URL) -> Bool {
        guard url.host()?.hasSuffix("ytimg.com") == true,
              url.deletingPathExtension().lastPathComponent != "default",
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return false }
        return width <= 120 && height <= 90
    }

    /// Downsamples and fully decodes, so drawing it later costs nothing.
    private static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Bumped when pictures can load again after some failed (see `ImageCache.arrived`): every picture
/// still waiting starts over at once, instead of sitting out its growing wait.
@MainActor @Observable
final class ImageRetry {
    static let shared = ImageRetry()
    private(set) var round = 0
    func connectionBack() {
        round += 1
        #if DEBUG
        if DemoLaunch.debugRedraws { print("pictures: connection back, every picture asked again (round \(round))") }
        #endif
    }
}

/// What a picture's loading follows: its address, and each time the connection comes back.
private struct RetryID: Equatable {
    let url: URL?
    let round: Int
}

/// A remote image that fills its frame (crop to fill), with a placeholder until it arrives.
struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    /// Longest side to decode at, in pixels (about the largest size it's shown at, times screen scale).
    var maxPixels: Int = 720
    /// Tried when `url` doesn't load (a sharper size a video may not have, then the size it surely has).
    var fallback: URL? = nil
    /// Tried when neither of those loads.
    var lastResort: URL? = nil
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var loaded: CGImage?
    @State private var loadedURL: URL?

    var body: some View {
        let image = current
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                placeholder()
            }
        }
        .animation(.easeOut(duration: 0.18), value: image == nil)
        // Runs again whenever the image comes back on screen without one, so a thumbnail that failed
        // (offline, a busy server) loads the next time it's seen.
        .task(id: RetryID(url: url, round: ImageRetry.shared.round)) {
            guard let url else { return }
            // Already in memory (another card showing the same picture loaded it meanwhile): drawn
            // now. Without this the card kept its placeholder, as nothing else redraws it.
            if let ready = current {
                if loadedURL != url { loaded = ready; loadedURL = url }
                return
            }
            // A picture that doesn't come (a dropped connection, a busy server) is asked for again
            // while it's still on screen, a little later each time, rather than left blank until
            // the card is scrolled away and back.
            // After the quick tries it asks again now and then for as long as it's on screen, further
            // apart each time, so a picture is never blank for good but nothing is asked for in a hurry.
            var attempt = 0
            let waits: [Double] = [0, 3, 8, 20, 60, 120, 300, 300, 300, 300]
            while attempt < waits.count {
                // Every address is known not to exist (a video just published has no pictures yet):
                // nothing to ask until that's forgotten, and then only a few more times.
                let allMissing = [url, fallback, lastResort].compactMap({ $0 }).allSatisfy(ImageCache.shared.isMissing)
                let wait = allMissing ? ImageCache.missingFor + 5 : waits[attempt]
                attempt = allMissing ? max(attempt + 1, waits.count - 3) : attempt + 1
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                var image: CGImage?
                for candidate in [url, fallback, lastResort].compactMap({ $0 }) where image == nil {
                    image = await ImageCache.shared.image(for: candidate, maxPixels: maxPixels)
                }
                guard !Task.isCancelled else { return }
                if let image {
                    loaded = image
                    loadedURL = url
                    return
                }
            }
        }
    }

    /// What to draw now: the cache answers synchronously, so a card scrolled back into view is complete
    /// in its very first frame.
    private var current: CGImage? {
        guard let url else { return nil }
        if loadedURL == url, let loaded { return loaded }
        let cache = ImageCache.shared
        return cache.cached(url, maxPixels: maxPixels) ?? fallback.flatMap { cache.cached($0, maxPixels: maxPixels) }
            ?? lastResort.flatMap { cache.cached($0, maxPixels: maxPixels) }
    }
}
