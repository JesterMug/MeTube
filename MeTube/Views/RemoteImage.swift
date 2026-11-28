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

    private init() {
        urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
        // Pictures are kept on disk (scrolling back is instant), but with no cookies.
        let config = PrivateNetwork.configuration(.default)
        config.urlCache = urlCache
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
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
                switch await Self.fetch(url, session: session, cache: urlCache) {
                case .image(let data):
                    guard !Self.isPlaceholder(data, for: url) else {
                        self?.markMissing(url, cache: urlCache)
                        return nil
                    }
                    guard let image = Self.decode(data, maxPixels: maxPixels) else {
                        // A picture that arrived damaged (cut short on the way): forgotten, not written
                        // off, so the next look fetches it afresh.
                        urlCache.removeCachedResponse(for: URLRequest(url: url))
                        return nil
                    }
                    return image
                case .notFound:
                    self?.markMissing(url, cache: urlCache)
                    return nil
                case .failed:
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

    private static func fetch(_ url: URL, session: URLSession, cache: URLCache) async -> Fetched {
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
        .task(id: url) {
            guard let url, current == nil else { return }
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
                guard !Task.isCancelled else { return }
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
