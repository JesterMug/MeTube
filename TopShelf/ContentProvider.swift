import TVServices

/// KoTube's row above its icon on the Apple TV Home Screen: Continue Watching, then Watch Later, from
/// the shelf the app keeps in the shared App Group container. Choosing a video opens its page in
/// KoTube; Play starts it.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        guard let shelf = WidgetShelf.load() else { return completionHandler(nil) }
        let watching = Array(shelf.continueWatching.prefix(10)), later = Array(shelf.watchLater.prefix(10))
        Task {
            let pictures = await Self.pictures(for: watching + later)
            var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
            if !watching.isEmpty { sections.append(Self.section("Continue Watching", watching, pictures)) }
            if !later.isEmpty { sections.append(Self.section("Watch Later", later, pictures)) }
            // Nothing started or saved: the system shows KoTube's own Top Shelf picture instead.
            completionHandler(sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections))
        }
    }

    /// Each video's picture: YouTube's 1280×720 one where it has it, otherwise the 320×180 one every
    /// video has (older videos have no large size, and the shelf can't fall back by itself: it would
    /// show an empty card). Asked for all at once, each given two seconds.
    private static func pictures(for videos: [WidgetShelf.Video]) async -> [String: URL] {
        await withTaskGroup(of: (String, URL?).self) { group in
            for video in videos {
                group.addTask {
                    guard let sharp = video.sharpThumbnailURL else { return (video.id, video.thumbnailURL) }
                    var request = URLRequest(url: sharp, timeoutInterval: 2)
                    request.httpMethod = "HEAD"
                    let found = (try? await PrivateNetwork.session.data(for: request).1 as? HTTPURLResponse)?.statusCode == 200
                    return (video.id, found ? sharp : video.thumbnailURL)
                }
            }
            var pictures: [String: URL] = [:]
            for await (id, url) in group { pictures[id] = url }
            return pictures
        }
    }

    private static func section(_ title: String, _ videos: [WidgetShelf.Video], _ pictures: [String: URL]) -> TVTopShelfItemCollection<TVTopShelfSectionedItem> {
        let items = videos.map { video in
            let item = TVTopShelfSectionedItem(identifier: video.id)
            item.title = video.title
            item.imageShape = .hdtv
            if let image = pictures[video.id] ?? video.thumbnailURL {
                item.setImageURL(image, for: .screenScale1x)
                item.setImageURL(image, for: .screenScale2x)
            }
            if let progress = video.progress, progress > 0 { item.playbackProgress = progress }
            let link = DeepLink.video(id: video.id, title: video.title).url
            item.displayAction = TVTopShelfAction(url: link)
            item.playAction = TVTopShelfAction(url: link)
            return item
        }
        let collection = TVTopShelfItemCollection(items: items)
        collection.title = title
        return collection
    }
}
