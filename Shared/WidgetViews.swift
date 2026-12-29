// Apple TV has no widgets.
#if canImport(WidgetKit)
import SwiftUI
import WidgetKit
#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif

// What KoTube's widgets draw. Kept apart from the widget extension's own file (timelines, thumbnail
// downloads) so the app can draw the very same views into pictures (`--widget-render`), which is how
// their layout is checked at every size without adding each one to a Home Screen by hand.
//
// One design runs through them: the video's artwork leads, a small label in the corner says which
// list it's from, and text sits on the artwork only over a scrim. Every video opens itself.

/// The red used through the app.
let koTubeRed = Color(red: 1, green: 0.2, blue: 0.24)

/// The lists of videos a widget can show.
enum WidgetList: String, CaseIterable, Sendable {
    case continueWatching, watchLater, topPicks, latest

    var kind: String {
        switch self {
        case .continueWatching: WidgetShelf.Kind.continueWatching
        case .watchLater: WidgetShelf.Kind.watchLater
        case .topPicks: WidgetShelf.Kind.topPicks
        case .latest: WidgetShelf.Kind.latest
        }
    }

    var title: String {
        switch self {
        case .continueWatching: "Continue Watching"
        case .watchLater: "Watch Later"
        case .topPicks: "Top Picks for You"
        case .latest: "New from Your Channels"
        }
    }

    /// For the corner of a small widget.
    var shortTitle: String {
        switch self {
        case .continueWatching: "Continue"
        case .watchLater: "Watch Later"
        case .topPicks: "Top Pick"
        case .latest: "New"
        }
    }

    var symbol: String {
        switch self {
        case .continueWatching: "play.circle.fill"
        case .watchLater: "clock.fill"
        case .topPicks: "sparkles"
        case .latest: "dot.radiowaves.left.and.right"
        }
    }

    var summary: String {
        switch self {
        case .continueWatching: "Pick up where you left off."
        case .watchLater: "What's next on your Watch Later list."
        case .topPicks: "Videos picked for you, from your channels and beyond."
        case .latest: "The newest uploads from the channels you follow."
        }
    }

    var emptyTitle: String {
        switch self {
        case .continueWatching: "Nothing in progress"
        case .watchLater: "Watch Later is empty"
        case .topPicks: "No picks yet"
        case .latest: "Nothing new"
        }
    }

    var emptyDetail: String {
        switch self {
        case .continueWatching: "Videos you start appear here."
        case .watchLater: "Save videos to watch them here."
        case .topPicks: "Picks appear once you've watched a little."
        case .latest: "New uploads from your channels appear here."
        }
    }

    func videos(in shelf: WidgetShelf) -> [WidgetShelf.Video] {
        switch self {
        case .continueWatching: shelf.continueWatching
        case .watchLater: shelf.watchLater
        case .topPicks: shelf.topPicks
        case .latest: shelf.latest
        }
    }

    /// Everything in the list (Watch Later can hold more than a widget shows).
    func total(in shelf: WidgetShelf) -> Int {
        self == .watchLater ? shelf.watchLaterCount : videos(in: shelf).count
    }

    /// What tapping the widget as a whole does when there's nothing more particular under the finger.
    var link: URL {
        switch self {
        case .watchLater: DeepLink.watchLater(shuffled: false).url
        case .continueWatching: DeepLink.continueWatching.url
        case .topPicks, .latest: DeepLink.home.url
        }
    }
}

/// What a list widget shows.
struct ShelfContent {
    let list: WidgetList
    let videos: [WidgetShelf.Video]
    let total: Int
    let thumbnails: [String: PlatformImage]

    static func samples(for list: WidgetList) -> ShelfContent {
        let titles = ["The opening nobody plays any more", "Building a silent PC, part two", "Why the sky isn't the colour you think",
                      "A quiet walk through the old town"]
        let videos = titles.enumerated().map { index, title in
            WidgetShelf.Video(id: "sample\(index)", title: title, author: "Channel", progress: list == .continueWatching ? 0.4 : nil,
                              duration: "12:34", note: list == .topPicks ? "Because you watch Channel" : nil)
        }
        return ShelfContent(list: list, videos: videos, total: videos.count, thumbnails: [:])
    }
}

extension WidgetFamily {
    /// How many videos a widget of this size shows.
    var videoCount: Int {
        switch self {
        case .systemMedium: 3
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

// MARK: - List widgets

/// A list widget's content, for whichever size it's drawn at.
struct ShelfWidgetBody: View {
    let content: ShelfContent
    let family: WidgetFamily

    private var first: WidgetShelf.Video? { content.videos.first }

    var body: some View {
        switch family {
        case .systemSmall: small
        case .systemMedium: medium
        case .systemLarge, .systemExtraLarge: large
        #if os(iOS)
        case .accessoryRectangular: rectangular
        case .accessoryCircular: circular
        case .accessoryInline: inline
        #endif
        default: small
        }
    }

    // Small: the artwork is the whole widget (see `ShelfWidgetBackdrop`); this is what's written on it.
    @ViewBuilder private var small: some View {
        if let video = first {
            VStack(alignment: .leading, spacing: 0) {
                ListBadge(list: content.list, onArtwork: true)
                Spacer(minLength: 6)
                Text(video.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                if let author = video.author {
                    Text(author)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .padding(.top, 2)
                }
                if let progress = video.progress {
                    ProgressBar(progress: progress).padding(.top, 7)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .widgetURL(content.list == .watchLater ? content.list.link : DeepLink.video(id: video.id, title: video.title).url)
        } else {
            EmptyShelf(list: content.list, compact: true)
        }
    }

    // Medium: the first video's artwork on the left, what it is on the right, and the next two below.
    @ViewBuilder private var medium: some View {
        if let video = first {
            HStack(alignment: .top, spacing: 12) {
                Tappable(url: DeepLink.video(id: video.id, title: video.title).url) {
                    // The whole height of the widget: a taller picture reads better than a strip with
                    // space under it.
                    Artwork(video: video, image: content.thumbnails[video.id], radius: 12, fillsHeight: true)
                        .frame(width: 150)
                }
                // (The title beside it opens the same video, and says which it is.)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        ListBadge(list: content.list, onArtwork: false)
                        Spacer(minLength: 2)
                        if content.list == .watchLater, content.total > 1 { PlayAllButton(total: content.total, compact: true) }
                    }
                    Tappable(url: DeepLink.video(id: video.id, title: video.title).url) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(video.title)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(video.note ?? video.author ?? "")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.top, 6)
                    Spacer(minLength: 6)
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(content.videos.dropFirst().prefix(2)) { next in
                            Tappable(url: DeepLink.video(id: next.id, title: next.title).url) {
                                HStack(spacing: 6) {
                                    Image(systemName: "play.fill").font(.system(size: 7)).foregroundStyle(.tertiary)
                                    Text(next.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            EmptyShelf(list: content.list, compact: false)
        }
    }

    // Large: a header, the first video wide, and the next three as rows.
    @ViewBuilder private var large: some View {
        if let video = first {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    ListBadge(list: content.list, onArtwork: false, full: true)
                    if content.list == .watchLater, content.total > 0 {
                        Text(content.total, format: .number)
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if content.list == .watchLater, content.total > 1 { PlayAllButton(total: content.total, compact: false) }
                }
                Tappable(url: DeepLink.video(id: video.id, title: video.title).url) {
                    // A set height, the full width: at 16:9 it grew too tall for some sizes and shrank
                    // away from the edges instead.
                    Artwork(video: video, image: content.thumbnails[video.id], radius: 14, captioned: true, fillsHeight: true)
                        .frame(height: 158)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(content.videos.dropFirst().prefix(3)) { next in
                        Tappable(url: DeepLink.video(id: next.id, title: next.title).url) {
                            HStack(spacing: 10) {
                                Artwork(video: next, image: content.thumbnails[next.id], radius: 7, showsDuration: false)
                                    .frame(width: 76)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(next.title).font(.system(size: 12, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(next.note ?? next.author ?? "").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            EmptyShelf(list: content.list, compact: false)
        }
    }

    #if os(iOS)
    // Lock Screen: the title and how far through it you are.
    @ViewBuilder private var rectangular: some View {
        if let video = first {
            VStack(alignment: .leading, spacing: 3) {
                Label(content.list.shortTitle, systemImage: "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .widgetAccentable()
                // (Hidden while the device is locked, as a message's text is.)
                Text(video.title).font(.system(size: 13)).lineLimit(2).privacySensitive()
                if let progress = video.progress {
                    ProgressView(value: progress).progressViewStyle(.linear)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(DeepLink.video(id: video.id, title: video.title).url)
        } else {
            Label(content.list.emptyTitle, systemImage: content.list.symbol).font(.system(size: 13))
        }
    }

    // Lock Screen circle: how many are waiting.
    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: content.list.symbol).font(.system(size: 13, weight: .semibold)).widgetAccentable()
                Text(content.total, format: .number.notation(.compactName))
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
            .padding(6)
        }
        .widgetURL(content.list.link)
        .accessibilityLabel("\(content.total) in \(content.list.title)")
    }

    // Above the clock: one line.
    @ViewBuilder private var inline: some View {
        if let video = first {
            Label(video.title, systemImage: "play.fill").privacySensitive().widgetURL(DeepLink.video(id: video.id, title: video.title).url)
        } else {
            Label(content.list.emptyTitle, systemImage: content.list.symbol)
        }
    }
    #endif
}

/// What sits behind a list widget: the first video's artwork for the small size (under a scrim, so the
/// words on it stay readable whatever the picture), and the plain widget background otherwise.
struct ShelfWidgetBackdrop: View {
    let content: ShelfContent
    let family: WidgetFamily

    var body: some View {
        if family == .systemSmall, let video = content.videos.first {
            ZStack {
                LinearGradient(colors: [Color(red: 0.2, green: 0.07, blue: 0.1), Color(red: 0.07, green: 0.07, blue: 0.09)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let image = content.thumbnails[video.id] {
                    PlatformPicture(image: image)
                }
                LinearGradient(stops: [.init(color: .black.opacity(0.45), location: 0), .init(color: .black.opacity(0.05), location: 0.32),
                                       .init(color: .black.opacity(0.35), location: 0.55), .init(color: .black.opacity(0.88), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        } else {
            Rectangle().fill(.background)
        }
    }
}

// MARK: - Pieces

extension EnvironmentValues {
    /// Set when a widget is being drawn into a picture rather than shown: a picture has nothing to
    /// tap, and the renderer can't draw links.
    @Entry var widgetIsPicture = false
}

/// A part of a widget that opens something of its own.
private struct Tappable<Content: View>: View {
    let url: URL
    @ViewBuilder var content: Content
    @Environment(\.widgetIsPicture) private var isPicture

    var body: some View {
        if isPicture { content } else { Link(destination: url) { content } }
    }
}

/// A picture filling its space.
private struct PlatformPicture: View {
    let image: PlatformImage

    var body: some View {
        #if canImport(UIKit)
        Image(uiImage: image).resizable().widgetAccentedRenderingMode(.accentedDesaturated).scaledToFill()
        #else
        Image(nsImage: image).resizable().widgetAccentedRenderingMode(.accentedDesaturated).scaledToFill()
        #endif
    }
}

/// Which list a widget is showing: a symbol and a word or two.
private struct ListBadge: View {
    let list: WidgetList
    /// Over a picture: white on a dark pill. Otherwise the app's red on the widget's own background.
    let onArtwork: Bool
    var full = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: list.symbol).font(.system(size: full ? 13 : 10, weight: .bold))
            Text(full ? list.title : list.shortTitle)
                .font(.system(size: full ? 14 : 10.5, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(onArtwork ? AnyShapeStyle(.white) : AnyShapeStyle(full ? AnyShapeStyle(.primary) : AnyShapeStyle(koTubeRed)))
        .padding(.horizontal, onArtwork ? 7 : 0)
        .padding(.vertical, onArtwork ? 3.5 : 0)
        .background { if onArtwork { Capsule().fill(.black.opacity(0.45)) } }
        .widgetAccentable()
    }
}

private struct PlayAllButton: View {
    let total: Int
    let compact: Bool

    var body: some View {
        Tappable(url: DeepLink.watchLater(shuffled: false).url) {
            Label(compact ? "All" : "Play All", systemImage: "play.fill")
                .font(.system(size: compact ? 10.5 : 12, weight: .semibold))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, compact ? 7 : 9)
                .padding(.vertical, compact ? 3 : 4)
                .background(koTubeRed.opacity(0.16), in: .capsule)
                .foregroundStyle(koTubeRed)
        }
        .accessibilityLabel("Play all \(total) videos")
    }
}

/// The red line along the bottom of something started.
private struct ProgressBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(koTubeRed).frame(width: max(3, geo.size.width * min(max(progress, 0), 1))).widgetAccentable()
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

/// A video's artwork at 16:9, rounded, with its length (or how far through it is) on it; `captioned`
/// writes the title and channel across the bottom too.
private struct Artwork: View {
    let video: WidgetShelf.Video
    let image: PlatformImage?
    let radius: CGFloat
    var showsDuration = true
    var captioned = false
    /// As tall as it's given (the picture is cropped to fit) instead of 16:9.
    var fillsHeight = false

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(fillsHeight ? nil : 16 / 9, contentMode: .fit)
            .frame(maxHeight: fillsHeight ? .infinity : nil)
            .overlay { if let image { PlatformPicture(image: image) } }
            .overlay {
                if captioned {
                    LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.85), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if captioned {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(video.title).font(.system(size: 14, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                        Text(video.note ?? video.author ?? "").font(.system(size: 11)).opacity(0.8).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.bottom, video.progress == nil ? 9 : 12)
                }
            }
            .overlay(alignment: captioned ? .topTrailing : .bottomTrailing) {
                if showsDuration, video.progress == nil, let duration = video.duration {
                    Text(duration)
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(.black.opacity(0.7), in: .rect(cornerRadius: 4))
                        .padding(5)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress = video.progress {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.35))
                            Rectangle().fill(koTubeRed).frame(width: geo.size.width * min(max(progress, 0), 1)).widgetAccentable()
                        }
                    }
                    .frame(height: 3)
                }
            }
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
    }
}

private struct EmptyShelf: View {
    let list: WidgetList
    let compact: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: list.symbol)
                .font(.system(size: compact ? 26 : 30))
                .foregroundStyle(koTubeRed.opacity(0.85))
                .widgetAccentable()
            Text(list.emptyTitle).font(.system(size: 13, weight: .semibold))
            Text(list.emptyDetail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(DeepLink.home.url)
    }
}

// MARK: - Recap widget

/// This year's Recap at a glance: how long, who most, and the personality. Opens the Recap.
struct RecapWidgetBody: View {
    let recap: WidgetShelf.Recap?
    let family: WidgetFamily

    static let sample = WidgetShelf.Recap(title: "2026", amount: "124", unit: "hours", videos: 429, topChannel: "Channel",
                                          personality: "The Late\u{2011}Night Marathoner", symbol: "flame.fill")

    var body: some View {
        Group {
            if let recap {
                if family == .systemSmall { small(recap) } else { medium(recap) }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 28)).widgetAccentable()
                    Text("Your Recap").font(.system(size: 13, weight: .semibold))
                    Text("It fills in as you watch.").font(.system(size: 11)).opacity(0.75)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(.white)
        .widgetURL(DeepLink.recap.url)
    }

    private func headline(_ recap: WidgetShelf.Recap, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: -2) {
            Text(recap.amount)
                .font(.system(size: size, weight: .black, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text("\(recap.unit) watched").font(.system(size: 12, weight: .semibold)).opacity(0.85)
        }
    }

    private func badge(_ recap: WidgetShelf.Recap) -> some View {
        Label("\(recap.title) Recap", systemImage: "sparkles")
            .font(.system(size: 10.5, weight: .bold))
            .labelStyle(.titleAndIcon)
            .widgetAccentable()
    }

    private func small(_ recap: WidgetShelf.Recap) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            badge(recap)
            Spacer(minLength: 4)
            headline(recap, size: 44)
            Spacer(minLength: 6)
            Label(recap.personality, systemImage: recap.symbol)
                .font(.system(size: 11, weight: .semibold))
                .labelStyle(.titleAndIcon)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func medium(_ recap: WidgetShelf.Recap) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                badge(recap)
                Spacer(minLength: 4)
                headline(recap, size: 52)
            }
            .frame(maxHeight: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) {
                fact("Personality", recap.personality, symbol: recap.symbol)
                if let channel = recap.topChannel { fact("Top channel", channel, symbol: "person.crop.circle.fill") }
                fact("Videos", recap.videos.formatted(), symbol: "play.rectangle.fill")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func fact(_ label: String, _ value: String, symbol: String) -> some View {
        // (Centred on the two lines beside it: at the top, the symbol sat above them.)
        HStack(alignment: .center, spacing: 7) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 16).opacity(0.9)
            VStack(alignment: .leading, spacing: 0) {
                Text(label.uppercased()).font(.system(size: 8.5, weight: .bold)).tracking(0.6).opacity(0.7)
                Text(value).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
    }
}

/// The Recap's own colours.
struct RecapWidgetBackdrop: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 1, green: 0.27, blue: 0.23), Color(red: 0.55, green: 0.1, blue: 0.45), Color(red: 0.12, green: 0.05, blue: 0.25)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
#endif
