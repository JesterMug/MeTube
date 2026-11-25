import SwiftUI
import WidgetKit
#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif

@main
struct KoTubeWidgets: WidgetBundle {
    var body: some Widget {
        ContinueWatchingWidget()
        WatchLaterWidget()
    }
}

/// The red used through the app.
private let koTubeRed = Color(red: 1, green: 0.2, blue: 0.24)

// MARK: - Widgets

struct ContinueWatchingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShelf.Kind.continueWatching, provider: ShelfProvider(list: .continueWatching)) { entry in
            ShelfWidgetView(entry: entry)
        }
        .configurationDisplayName("Continue Watching")
        .description("Pick up where you left off.")
        .supportedFamilies(Self.families)
    }

    private static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular]
        #else
        [.systemSmall, .systemMedium, .systemLarge]
        #endif
    }
}

struct WatchLaterWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShelf.Kind.watchLater, provider: ShelfProvider(list: .watchLater)) { entry in
            ShelfWidgetView(entry: entry)
        }
        .configurationDisplayName("Watch Later")
        .description("What's next on your Watch Later list.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Timeline

enum ShelfList {
    case continueWatching, watchLater

    var title: String {
        switch self {
        case .continueWatching: "Continue Watching"
        case .watchLater: "Watch Later"
        }
    }

    var symbol: String {
        switch self {
        case .continueWatching: "play.circle.fill"
        case .watchLater: "clock.fill"
        }
    }
}

struct ShelfEntry: TimelineEntry {
    let date: Date
    let list: ShelfList
    let videos: [WidgetShelf.Video]
    /// Everything in the list (Watch Later can hold more than the widget shows).
    let total: Int
    let thumbnails: [String: PlatformImage]
    /// Sample content for the widget gallery.
    var isPlaceholder = false
}

struct ShelfProvider: TimelineProvider {
    let list: ShelfList

    func placeholder(in context: Context) -> ShelfEntry {
        let samples = (1...4).map {
            WidgetShelf.Video(id: "sample\($0)", title: "A video you saved to watch later", author: "Channel",
                              progress: list == .continueWatching ? 0.4 : nil, duration: "12:34")
        }
        return ShelfEntry(date: .now, list: list, videos: samples, total: 4, thumbnails: [:], isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (ShelfEntry) -> Void) {
        let shelf = WidgetShelf.load()
        if context.isPreview && (shelf.map { videos(in: $0).isEmpty } ?? true) {
            completion(placeholder(in: context))
            return
        }
        Task { completion(await entry(for: context.family)) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ShelfEntry>) -> Void) {
        // The app reloads the widget whenever the list changes; nothing here changes with time.
        Task { completion(Timeline(entries: [await entry(for: context.family)], policy: .never)) }
    }

    private func videos(in shelf: WidgetShelf) -> [WidgetShelf.Video] {
        switch list {
        case .continueWatching: shelf.continueWatching
        case .watchLater: shelf.watchLater
        }
    }

    private func entry(for family: WidgetFamily) async -> ShelfEntry {
        let shelf = WidgetShelf.load() ?? WidgetShelf()
        let videos = Array(videos(in: shelf).prefix(family.videoCount))
        let total = list == .watchLater ? shelf.watchLaterCount : shelf.continueWatching.count
        let thumbnails = family.showsThumbnails ? await ThumbnailCache.images(for: videos) : [:]
        return ShelfEntry(date: .now, list: list, videos: videos, total: total, thumbnails: thumbnails)
    }
}

extension WidgetFamily {
    var videoCount: Int {
        switch self {
        case .systemMedium: 2
        case .systemLarge, .systemExtraLarge: 4
        default: 1  // small, and the Lock Screen
        }
    }

    /// The Lock Screen shows text only.
    var showsThumbnails: Bool {
        switch self {
        case .systemSmall, .systemMedium, .systemLarge, .systemExtraLarge: true
        default: false
        }
    }
}

/// Thumbnails downloaded once and kept in the shared container; ones no longer shown are deleted.
enum ThumbnailCache {
    static func images(for videos: [WidgetShelf.Video]) async -> [String: PlatformImage] {
        guard let directory = WidgetShelf.thumbnailDirectory else { return [:] }
        var images: [String: PlatformImage] = [:]
        await withTaskGroup(of: (String, PlatformImage?).self) { group in
            for video in videos {
                group.addTask {
                    let file = directory.appending(path: "\(video.id).jpg")
                    if let data = try? Data(contentsOf: file), let image = PlatformImage(data: data) { return (video.id, image) }
                    guard let url = video.thumbnailURL else { return (video.id, nil) }
                    var request = URLRequest(url: url)
                    request.timeoutInterval = 10
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          let image = PlatformImage(data: data) else { return (video.id, nil) }
                    try? data.write(to: file, options: .atomic)
                    return (video.id, image)
                }
            }
            for await (id, image) in group { images[id] = image }
        }
        prune(directory, keeping: Set(WidgetShelf.load().map { ($0.continueWatching + $0.watchLater).map(\.id) } ?? []))
        return images
    }

    private static func prune(_ directory: URL, keeping ids: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !ids.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

// MARK: - Views

struct ShelfWidgetView: View {
    let entry: ShelfEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            #if os(iOS)
            case .accessoryRectangular: accessory
            #endif
            case .systemSmall: small
            default: shelf
            }
        }
        .containerBackground(.background, for: .widget)
        .redacted(reason: entry.isPlaceholder ? .placeholder : [])
    }

    // Small: the next video, tapping plays it (Continue Watching) or Watch Later from the top.
    @ViewBuilder private var small: some View {
        if let video = entry.videos.first {
            VStack(alignment: .leading, spacing: 8) {
                Thumbnail(video: video, image: entry.thumbnails[video.id], showsDuration: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(video.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(3)
                    if let author = video.author {
                        Text(author).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(entry.list == .watchLater ? DeepLink.watchLater(shuffled: false).url
                                                 : DeepLink.video(id: video.id, title: video.title).url)
        } else {
            empty
        }
    }

    // Medium (two videos) and large (four): a header and a grid of videos, each opening its own.
    @ViewBuilder private var shelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if entry.videos.isEmpty {
                empty
            } else {
                let columns = [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)]
                LazyVGrid(columns: columns, alignment: .leading, spacing: family == .systemLarge ? 14 : 12) {
                    ForEach(entry.videos) { video in
                        Link(destination: DeepLink.video(id: video.id, title: video.title).url) {
                            VideoTile(video: video, image: entry.thumbnails[video.id], showsAuthor: family == .systemLarge)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: entry.list.symbol)
                .foregroundStyle(koTubeRed)
                .widgetAccentable()
            Text(entry.list.title)
                .font(.system(size: 14, weight: .bold))
            if entry.list == .watchLater, entry.total > 0 {
                Text(entry.total, format: .number)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if entry.list == .watchLater, entry.total > 0 {
                Link(destination: DeepLink.watchLater(shuffled: false).url) {
                    Label("Play All", systemImage: "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(koTubeRed.opacity(0.16), in: .capsule)
                        .foregroundStyle(koTubeRed)
                }
                .accessibilityLabel("Play all \(entry.total) videos")
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: entry.list.symbol)
                .font(.system(size: family == .systemSmall ? 26 : 30))
                .foregroundStyle(koTubeRed.opacity(0.85))
                .widgetAccentable()
            Text(entry.list == .continueWatching ? "Nothing in progress" : "Watch Later is empty")
                .font(.system(size: 13, weight: .semibold))
            Text(entry.list == .continueWatching ? "Videos you start appear here." : "Save videos to watch them here.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(DeepLink.search("").url)
    }

    #if os(iOS)
    // Lock Screen: the title and how far through it you are.
    @ViewBuilder private var accessory: some View {
        if let video = entry.videos.first {
            VStack(alignment: .leading, spacing: 3) {
                Label("Continue", systemImage: "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .widgetAccentable()
                Text(video.title).font(.system(size: 13)).lineLimit(2)
                if let progress = video.progress {
                    ProgressView(value: progress).progressViewStyle(.linear)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(DeepLink.video(id: video.id, title: video.title).url)
        } else {
            Label("Nothing to continue", systemImage: "play.circle")
                .font(.system(size: 13))
        }
    }
    #endif
}

private struct VideoTile: View {
    let video: WidgetShelf.Video
    let image: PlatformImage?
    var showsAuthor = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Thumbnail(video: video, image: image, showsDuration: true)
            VStack(alignment: .leading, spacing: 1) {
                Text(video.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if showsAuthor, let author = video.author {
                    Text(author).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}

/// 16:9, rounded, with the red progress bar along the bottom when the video's been started.
private struct Thumbnail: View {
    let video: WidgetShelf.Video
    let image: PlatformImage?
    let showsDuration: Bool

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image {
                    #if canImport(UIKit)
                    Image(uiImage: image).resizable().widgetAccentedRenderingMode(.accentedDesaturated).scaledToFill()
                    #else
                    Image(nsImage: image).resizable().widgetAccentedRenderingMode(.accentedDesaturated).scaledToFill()
                    #endif
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if showsDuration, video.progress == nil, let duration = video.duration {
                    Text(duration)
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(.black.opacity(0.7), in: .rect(cornerRadius: 4))
                        .padding(4)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress = video.progress {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.35))
                            Rectangle().fill(koTubeRed).frame(width: geo.size.width * progress)
                                .widgetAccentable()
                        }
                    }
                    .frame(height: 3)
                }
            }
            .clipShape(.rect(cornerRadius: 9, style: .continuous))
    }
}
