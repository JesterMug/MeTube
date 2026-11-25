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
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: config)
    }()

    private static func key(_ url: URL, _ maxPixels: Int) -> String { "\(maxPixels)|\(url.absoluteString)" }

    func cached(_ url: URL, maxPixels: Int) -> CGImage? {
        memory.object(forKey: Self.key(url, maxPixels) as NSString)
    }

    func image(for url: URL, maxPixels: Int) async -> CGImage? {
        let key = Self.key(url, maxPixels)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        let task: Task<CGImage?, Never> = lock.withLock {
            if let running = inFlight[key] { return running }
            let session = session
            let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let (data, _) = try? await session.data(from: url) else { return nil }
                return Self.decode(data, maxPixels: maxPixels)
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
        .task(id: url) {
            guard let url, current == nil else { return }
            var image = await ImageCache.shared.image(for: url, maxPixels: maxPixels)
            if image == nil, let fallback { image = await ImageCache.shared.image(for: fallback, maxPixels: maxPixels) }
            guard !Task.isCancelled else { return }
            loaded = image
            loadedURL = url
        }
    }

    /// What to draw now: the cache answers synchronously, so a card scrolled back into view is complete
    /// in its very first frame.
    private var current: CGImage? {
        guard let url else { return nil }
        if loadedURL == url, let loaded { return loaded }
        return ImageCache.shared.cached(url, maxPixels: maxPixels) ?? fallback.flatMap { ImageCache.shared.cached($0, maxPixels: maxPixels) }
    }
}
