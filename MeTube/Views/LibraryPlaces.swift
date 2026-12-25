#if !os(tvOS)
import SwiftData
import SwiftUI

/// A playlist as its cover, its name under it.
struct PlaylistTile: View {
    let name: String
    let videos: [VideoSummary]
    let cover: Data?
    let detail: String
    /// Who it's shared with.
    var sharing: String?

    #if os(macOS)
    static let columns = [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 20, alignment: .top)]
    #else
    static let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16, alignment: .top)]
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PlaylistCover(videos: videos, image: cover, corner: Corner.panel, seed: name)
                .shadow(color: .black.opacity(0.18), radius: 14, y: 8)
                .hoverLift()
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                Text(detail).font(.subheadline.monospacedDigit()).foregroundStyle(.muted).lineLimit(1).minimumScaleFactor(0.8)
                if let sharing { Label(sharing, systemImage: "person.2.fill").font(.footnote).foregroundStyle(.muted).lineLimit(2) }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// The five places a library has, each drawn as what's in it: Watch Later fanned out, the week in History, the ring
/// round Downloads, the newest liked picture, and Recap.
struct LibraryPlaces: View {
    let watchLater: Int
    let laterCovers: [VideoSummary]
    let liked: Int
    let newestLiked: VideoSummary?
    let lastWatched: Date?
    let downloads: String

    @State private var width: CGFloat = 0
    private var isWide: Bool { width >= 700 }
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // The largest text: one under the other, each with the page's width.
                VStack(spacing: 12) { Group { later; history; kept; likedVideos; recap }.frame(minHeight: 128) }
            } else if isWide {
                VStack(spacing: 16) {
                    HStack(spacing: 16) { later.containerRelativeFrame(.horizontal) { width, _ in width * 0.4 }; history; kept }.frame(height: 210)
                    HStack(spacing: 16) { likedVideos; recap }.frame(height: 128)
                }
            } else {
                VStack(spacing: 12) {
                    later.frame(height: 156)
                    HStack(spacing: 12) { history; kept }.frame(height: 156)
                    HStack(spacing: 12) { likedVideos; recap }.frame(height: 116)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var later: some View {
        Place(title: "Watch Later", detail: videoCount(watchLater), route: .playlist(Playlist.watchLaterId)) {
            if laterCovers.isEmpty {
                PlaceSymbol(name: "clock")
            } else {
                PictureFan(videos: laterCovers, width: width >= 1000 ? 196 : 146)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.trailing, 20).padding(.top, 12)
            }
        }
    }

    private var history: some View {
        Place(title: "History", detail: lastWatched.map { "Watched \(relativeDate($0))" } ?? "Nothing yet", route: .history) {
            if lastWatched == nil { PlaceSymbol(name: "clock.arrow.circlepath") } else { SmallWeek().padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 66) }
        }
    }

    private var kept: some View {
        Place(title: "Downloads", detail: downloads, route: .downloads) { DownloadsRing(size: isWide ? 96 : 68) }
    }

    private var likedVideos: some View {
        Place(title: "Liked", detail: videoCount(liked), route: .playlist(Playlist.likedId), isOnPicture: newestLiked != nil) {
            if let newestLiked {
                Color.clear
                    .overlay {
                        RemoteImage(url: URL(string: thumbnailURL(for: newestLiked.id)), maxPixels: 640, trimsBars: true) { Color.clear }.scaledToFill()
                    }
                    .overlay { LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.68)], startPoint: .top, endPoint: .bottom) }
                    .clipped()
            } else {
                PlaceSymbol(name: "hand.thumbsup")
            }
        }
    }

    private var recap: some View {
        Place(title: "Recap", detail: "Your \(RecapPeriod.year(of: .now).title)", route: .recap, isOnPicture: true) {
            RecapBackground(theme: RecapCard.intro.theme, animated: false)
            PlaceSymbol(name: "sparkles").foregroundStyle(.white)
        }
    }
}

private struct Place<Art: View>: View {
    let title: String
    let detail: String
    let route: Route
    var isOnPicture = false
    @ViewBuilder let art: Art
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationLink(value: route) {
            ZStack(alignment: .bottomLeading) {
                Rectangle().fill(.primary.opacity(0.08))
                // (The largest text needs the room: only what's behind the words stays.)
                if isOnPicture || !typeSize.isAccessibilitySize { art }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline)
                    Text(detail).font(.footnote.monospacedDigit()).foregroundStyle(isOnPicture ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.muted))
                }
                .foregroundStyle(isOnPicture ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 16).padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(.rect(cornerRadius: Corner.panel, style: .continuous))
            .contentShape(.rect(cornerRadius: Corner.panel, style: .continuous))
        }
        .buttonStyle(.pressable)
        .hoverLift()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .accessibilityAddTraits(.isButton)
    }
}

/// A place with nothing in it yet, or no picture of its own.
private struct PlaceSymbol: View {
    let name: String
    var body: some View {
        Image(systemName: name)
            .font(.system(size: 22, weight: .semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(16)
    }
}

/// History's week, as small as a tile: each day a stack of what was watched.
private struct SmallWeek: View {
    @Query private var sessions: [WatchSession]
    private let start: Date

    init() {
        let start = WatchedWeek.start(of: .now), profile = Profiles.currentId
        self.start = start
        _sessions = Query(filter: #Predicate<WatchSession> { $0.profileId == profile && $0.startedAt >= start })
    }

    /// Each day's videos, the longest watched first, and how long.
    private var days: [[(id: String, seconds: Double)]] {
        let calendar = Calendar.current
        let byDay = Dictionary(grouping: sessions.filter { !$0.isShort }) { calendar.dateComponents([.day], from: start, to: $0.startedAt).day ?? 0 }
        return (0..<7).map { day in
            let perVideo = Dictionary((byDay[day] ?? []).map { ($0.videoId, $0.countedSeconds) }, uniquingKeysWith: +)
            return perVideo.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(4).map { ($0.key, $0.value) }
        }
    }

    var body: some View {
        let days = days
        let most = max(60, days.map { $0.reduce(0) { $0 + $1.seconds } }.max() ?? 60)
        GeometryReader { space in
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<7, id: \.self) { day in
                    VStack(spacing: 2) {
                        ForEach(days[day], id: \.id) { block in
                            Color.clear
                                .overlay { RemoteImage(url: URL(string: thumbnailURL(for: block.id)), maxPixels: 160, trimsBars: true) { Rectangle().fill(.quaternary) }.scaledToFill() }
                                .frame(height: max(4, (space.size.height - 6) * block.seconds / most))
                                .clipShape(.rect(cornerRadius: 4, style: .continuous))
                        }
                        if days[day].isEmpty { Capsule().fill(.primary.opacity(0.18)).frame(height: 4) }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: space.size.height, alignment: .bottom)
        }
        .accessibilityHidden(true)
    }
}

/// How far along what's downloading is, and full when there's nothing on its way.
private struct DownloadsRing: View {
    let size: CGFloat
    private let downloads = DownloadManager.shared

    var body: some View {
        let coming = downloads.items.filter { [.queued, .preparing, .downloading, .paused].contains($0.state) }
        let done = coming.isEmpty ? (downloads.finishedCount > 0 ? 1 : 0) : coming.reduce(0) { $0 + $1.progress } / Double(coming.count)
        ZStack {
            Circle().stroke(.primary.opacity(0.16), lineWidth: size * 0.12)
            Circle().trim(from: 0, to: done).stroke(.primary, style: StrokeStyle(lineWidth: size * 0.12, lineCap: .round)).rotationEffect(.degrees(-90))
            Image(systemName: coming.isEmpty && done == 1 ? "checkmark" : "arrow.down").font(.system(size: size * 0.3, weight: .bold)).contentTransition(.symbolEffect(.replace))
        }
        .frame(width: size, height: size)
        .animation(.soft, value: done)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(18)
        .accessibilityHidden(true)
    }
}
#endif
