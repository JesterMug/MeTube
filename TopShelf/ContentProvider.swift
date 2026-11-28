import TVServices

/// KoTube's row above its icon on the Apple TV Home Screen: Continue Watching, then Watch Later, from
/// the shelf the app keeps in the shared App Group container. Choosing a video opens its page in
/// KoTube; Play starts it.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        guard let shelf = WidgetShelf.load() else { return completionHandler(nil) }
        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        if !shelf.continueWatching.isEmpty { sections.append(section("Continue Watching", shelf.continueWatching)) }
        if !shelf.watchLater.isEmpty { sections.append(section("Watch Later", shelf.watchLater)) }
        // Nothing started or saved: the system shows KoTube's own Top Shelf picture instead.
        completionHandler(sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections))
    }

    private func section(_ title: String, _ videos: [WidgetShelf.Video]) -> TVTopShelfItemCollection<TVTopShelfSectionedItem> {
        let items = videos.map { video in
            let item = TVTopShelfSectionedItem(identifier: video.id)
            item.title = video.title
            item.imageShape = .hdtv
            if let image = video.sharpThumbnailURL {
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
