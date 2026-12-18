import AppIntents
import ImageIO
import SwiftUI
import WidgetKit

// KoTube's widgets: four lists of videos (Continue Watching, Watch Later, Top Picks, New from Your
// Channels) and the year's Recap; and two Control Center controls (Watch Later, Pick for Me). This file is the WidgetKit side: which widgets there are, their
// timelines and their thumbnails. What they draw is in Shared/WidgetViews.swift.

@main
struct KoTubeWidgets: WidgetBundle {
    var body: some Widget {
        ContinueWatchingWidget()
        TopPicksWidget()
        LatestUploadsWidget()
        WatchLaterWidget()
        RecapWidget()
        PlayWatchLaterControl()
        PickForMeControl()
        #if os(iOS)
        DownloadLiveActivity()
        SleepTimerLiveActivity()
        #endif
    }
}

// MARK: - Controls

/// Control Center, the Lock Screen and the Action button: Watch Later from the newest video. It opens
/// KoTube and plays there (see Shared/ControlIntents.swift), so nothing runs in the background.
struct PlayWatchLaterControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.metube.app.control.watch-later") {
            ControlWidgetButton(action: PlayWatchLaterControlIntent()) {
                Label("Watch Later", systemImage: "play.square.stack")
            }
        }
        .displayName("Play Watch Later")
        .description("Plays Watch Later from the newest video.")
    }
}

/// Watch Later, with Pick for Me choosing something that fits the time you have.
struct PickForMeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.metube.app.control.pick-for-me") {
            ControlWidgetButton(action: PickForMeControlIntent()) {
                Label("Pick for Me", systemImage: "wand.and.stars")
            }
        }
        .displayName("Pick for Me")
        .description("Chooses something from Watch Later that fits the time you have.")
    }
}

// MARK: - Widgets

struct ContinueWatchingWidget: Widget {
    var body: some WidgetConfiguration {
        ShelfConfiguration(list: .continueWatching, families: Self.families).body
    }

    private static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline]
        #else
        [.systemSmall, .systemMedium, .systemLarge]
        #endif
    }
}

struct WatchLaterWidget: Widget {
    var body: some WidgetConfiguration {
        ShelfConfiguration(list: .watchLater, families: Self.families).body
    }

    private static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .systemLarge, .accessoryCircular]
        #else
        [.systemSmall, .systemMedium, .systemLarge]
        #endif
    }
}

struct TopPicksWidget: Widget {
    var body: some WidgetConfiguration {
        ShelfConfiguration(list: .topPicks, families: [.systemSmall, .systemMedium, .systemLarge]).body
    }
}

struct LatestUploadsWidget: Widget {
    var body: some WidgetConfiguration {
        ShelfConfiguration(list: .latest, families: [.systemSmall, .systemMedium, .systemLarge]).body
    }
}

struct RecapWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShelf.Kind.recap, provider: RecapProvider()) { entry in
            RecapWidgetView(entry: entry)
        }
        .configurationDisplayName("Recap")
        .description("Your year of watching at a glance.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// The configuration the four list widgets share.
private struct ShelfConfiguration {
    let list: WidgetList
    let families: [WidgetFamily]

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: list.kind, provider: ShelfProvider(list: list)) { entry in
            ShelfWidgetView(entry: entry)
        }
        .configurationDisplayName(list.title)
        .description(list.summary)
        .supportedFamilies(families)
    }
}

// MARK: - Timelines

struct ShelfEntry: TimelineEntry {
    let date: Date
    let content: ShelfContent
    /// Sample content for the widget gallery.
    var isPlaceholder = false
}

struct ShelfProvider: TimelineProvider {
    let list: WidgetList

    func placeholder(in context: Context) -> ShelfEntry {
        ShelfEntry(date: .now, content: .samples(for: list), isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (ShelfEntry) -> Void) {
        let shelf = WidgetShelf.load()
        if context.isPreview && (shelf.map { list.videos(in: $0).isEmpty } ?? true) {
            completion(placeholder(in: context))
            return
        }
        Task { completion(await entry(for: context.family)) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ShelfEntry>) -> Void) {
        // The app reloads the widget whenever the list changes; nothing here changes with time.
        // (But a picture that couldn't be fetched, offline say, is asked for again in a while.)
        Task {
            let entry = await entry(for: context.family)
            let missing = context.family.showsThumbnails && entry.content.videos.first.map { entry.content.thumbnails[$0.id] == nil } == true
            completion(Timeline(entries: [entry], policy: missing ? .after(.now.addingTimeInterval(15 * 60)) : .never))
        }
    }

    private func entry(for family: WidgetFamily) async -> ShelfEntry {
        let shelf = WidgetShelf.load() ?? WidgetShelf()
        let videos = Array(list.videos(in: shelf).prefix(family.videoCount))
        // Only the pictures this size draws: the first for small, the first plus the rows for large.
        let pictured = family == .systemLarge || family == .systemExtraLarge ? videos : Array(videos.prefix(1))
        // The first is the widget's artwork (sharp); the rest are small rows.
        let thumbnails = family.showsThumbnails ? await ThumbnailCache.images(for: pictured, artwork: videos.first?.id) : [:]
        return ShelfEntry(date: .now, content: ShelfContent(list: list, videos: videos, total: list.total(in: shelf), thumbnails: thumbnails))
    }
}

struct RecapEntry: TimelineEntry {
    let date: Date
    let recap: WidgetShelf.Recap?
    var isPlaceholder = false
}

struct RecapProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecapEntry {
        RecapEntry(date: .now, recap: RecapWidgetBody.sample, isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (RecapEntry) -> Void) {
        let recap = WidgetShelf.load()?.recap
        completion(context.isPreview && recap == nil ? placeholder(in: context) : RecapEntry(date: .now, recap: recap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecapEntry>) -> Void) {
        completion(Timeline(entries: [RecapEntry(date: .now, recap: WidgetShelf.load()?.recap)], policy: .never))
    }
}

/// Thumbnails downloaded once and kept in the shared container; ones no longer shown are deleted.
/// Saved at the size a widget draws them (sharp on a Retina screen, a fraction of the original's
/// weight: a widget has little memory to draw with).
enum ThumbnailCache {
    /// Longest side kept, in pixels, for a widget's artwork. A widget's pictures have a budget (too
    /// many pixels in all and the system draws the widget blank), so only the artwork is kept this
    /// large; a row's picture is the small thumbnail as it comes (320×180, drawn at about 230).
    private static let side = 640
    /// In the file names, so pictures saved at other sizes by earlier versions are fetched again:
    /// "<id>.a3.jpg" for artwork, "<id>.r3.jpg" for a row.
    private static let suffixes = (artwork: ".a3.jpg", row: ".r3.jpg")

    private static func fetch(_ url: URL?) async -> Data? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard let (data, response) = try? await PrivateNetwork.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    /// The picture no larger than `side`, as a JPEG.
    private static func sized(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: side,
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    static func images(for videos: [WidgetShelf.Video], artwork: String?) async -> [String: PlatformImage] {
        guard let directory = WidgetShelf.thumbnailDirectory else { return [:] }
        var images: [String: PlatformImage] = [:]
        await withTaskGroup(of: (String, PlatformImage?).self) { group in
            for video in videos {
                group.addTask {
                    let isArtwork = video.id == artwork
                    let file = directory.appending(path: video.id + (isArtwork ? suffixes.artwork : suffixes.row))
                    if let data = try? Data(contentsOf: file), let image = PlatformImage(data: data) { return (video.id, image) }
                    // Artwork: the sharp one, else (a video without it) the small one every video has.
                    var fetched = isArtwork ? await fetch(video.sharpThumbnailURL) : nil
                    if fetched == nil { fetched = await fetch(video.thumbnailURL) }
                    guard let fetched, let data = sized(fetched), let image = PlatformImage(data: data) else { return (video.id, nil) }
                    try? data.write(to: file, options: .atomic)
                    return (video.id, image)
                }
            }
            for await (id, image) in group { images[id] = image }
        }
        // Every list's videos are kept: each widget downloads only its own, and all share the folder.
        let shown = WidgetShelf.load().map { shelf in WidgetList.allCases.flatMap { $0.videos(in: shelf) }.map(\.id) } ?? []
        prune(directory, keeping: Set(shown))
        return images
    }

    private static func prune(_ directory: URL, keeping ids: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        // Anything that isn't a current video's picture in a current form goes (earlier versions' files too).
        for file in files where ![suffixes.artwork, suffixes.row].contains(where: { suffix in
            file.lastPathComponent.hasSuffix(suffix) && ids.contains(String(file.lastPathComponent.dropLast(suffix.count)))
        }) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

// MARK: - Views

struct ShelfWidgetView: View {
    let entry: ShelfEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        ShelfWidgetBody(content: entry.content, family: family)
            .containerBackground(for: .widget) { ShelfWidgetBackdrop(content: entry.content, family: family) }
            .redacted(reason: entry.isPlaceholder ? .placeholder : [])
    }
}

struct RecapWidgetView: View {
    let entry: RecapEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        RecapWidgetBody(recap: entry.recap, family: family)
            .containerBackground(for: .widget) { RecapWidgetBackdrop() }
            .redacted(reason: entry.isPlaceholder ? .placeholder : [])
    }
}

// MARK: - Downloads Live Activity

#if os(iOS)
/// Downloads on the Lock Screen and in the Dynamic Island (see Shared/DownloadActivityViews.swift).
/// Tapping it opens Downloads.
struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            DownloadActivityLockScreen(state: context.state, isStale: context.isStale)
                .widgetURL(DeepLink.downloads.url)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    DownloadActivityGlyph(state: state, lineWidth: 4).frame(width: 44, height: 44).padding(.leading, 4).frame(maxHeight: .infinity)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if state.phase == .downloading, !context.isStale {
                        Text(state.percent).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(koTubeRed)
                            .padding(.trailing, 4).frame(maxHeight: .infinity)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.headline).font(.headline).lineLimit(1)
                        Text(state.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if state.phase != .finished {
                        DownloadActivityBar(progress: state.progress).padding(.horizontal, 4).padding(.top, 4)
                    }
                }
            } compactLeading: {
                DownloadActivityGlyph(state: state, lineWidth: 2.5).frame(width: 22, height: 22)
            } compactTrailing: {
                Text(compactText(state, isStale: context.isStale)).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(koTubeRed)
            } minimal: {
                DownloadActivityGlyph(state: state, lineWidth: 2.5)
            }
            .widgetURL(DeepLink.downloads.url)
            .keylineTint(koTubeRed)
        }
    }

    /// Beside the camera: the percentage while downloading, the count once it's out of date.
    private func compactText(_ state: DownloadActivityAttributes.ContentState, isStale: Bool) -> String {
        switch state.phase {
        case .downloading where isStale: state.total > 1 ? "\(state.finished)/\(state.total)" : ""
        case .downloading: state.percent
        case .paused: "Paused"
        case .finished: state.finished == 0 ? "Failed" : "Done"
        }
    }
}

// MARK: - Sleep timer Live Activity

/// The sleep timer on the Lock Screen and in the Dynamic Island (see Shared/SleepTimerActivityViews.swift).
/// Tapping it opens KoTube.
struct SleepTimerLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SleepTimerActivityAttributes.self) { context in
            SleepTimerActivityLockScreen(state: context.state, isStale: context.isStale)
        } dynamicIsland: { context in
            let state = context.state
            let interval = context.isStale ? nil : state.interval
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    SleepTimerActivityGlyph().frame(width: 44, height: 44).padding(.leading, 4).frame(maxHeight: .infinity)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let interval {
                        SleepTimerActivityCountdown(interval: interval)
                            .font(.title3.weight(.semibold)).foregroundStyle(koTubeRed)
                            .frame(width: 96, alignment: .trailing).padding(.trailing, 4).frame(maxHeight: .infinity)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sleep Timer").font(.headline).lineLimit(1)
                        Text(context.isStale ? "KoTube has stopped playing" : state.endsAt == nil ? "Stops when this video ends" : "Stops playing")
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    SleepTimerActivityButtons(isTimed: state.endsAt != nil && !context.isStale).padding(.top, 6)
                }
            } compactLeading: {
                Image(systemName: "moon.zzz.fill").foregroundStyle(koTubeRed)
            } compactTrailing: {
                if let interval {
                    SleepTimerActivityCountdown(interval: interval)
                        .font(.caption.weight(.semibold)).foregroundStyle(koTubeRed).frame(maxWidth: 46)
                } else {
                    Text(context.isStale ? "Done" : "End").font(.caption.weight(.semibold)).foregroundStyle(koTubeRed)
                }
            } minimal: {
                Image(systemName: "moon.zzz.fill").foregroundStyle(koTubeRed)
            }
            .keylineTint(koTubeRed)
        }
    }
}
#endif
