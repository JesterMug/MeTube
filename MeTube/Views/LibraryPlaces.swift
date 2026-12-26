#if !os(tvOS)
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

/// The five places a library has. Each is made the same way (its symbol, its name, a line about it) with the last few
/// pictures in it fanned out in the corner.
struct LibraryPlaces: View {
    let watchLater: Int
    let laterCovers: [VideoSummary]
    let liked: Int
    let likedCovers: [VideoSummary]
    /// The last few watched, and when (nil: not read yet).
    let recent: (videos: [VideoSummary], at: Date?)?
    let downloads: String

    @State private var width: CGFloat = 0
    private var isWide: Bool { width >= 700 }
    @Environment(\.dynamicTypeSize) private var typeSize
    private static let gap: CGFloat = 12, row: CGFloat = 136

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // The largest text: one under the other, each with the page's width.
                VStack(spacing: Self.gap) { Group { later; history; kept; likedVideos; recap }.frame(minHeight: 136) }
            } else if isWide {
                // Watch Later as tall as the four beside it.
                HStack(spacing: 16) {
                    later.frame(width: ((width - 32) * 0.36).rounded())
                    VStack(spacing: 16) {
                        HStack(spacing: 16) { history; kept }.frame(height: Self.row)
                        HStack(spacing: 16) { likedVideos; recap }.frame(height: Self.row)
                    }
                }
                .frame(height: Self.row * 2 + 16)
            } else {
                VStack(spacing: Self.gap) {
                    later.frame(height: 148)
                    HStack(spacing: Self.gap) { history; kept }.frame(height: Self.row)
                    HStack(spacing: Self.gap) { likedVideos; recap }.frame(height: Self.row)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var later: some View {
        Place(title: "Watch Later", detail: videoCount(watchLater), symbol: "clock.fill", color: .orange, route: .playlist(Playlist.watchLaterId), artTop: isWide ? 58 : 14) {
            if !laterCovers.isEmpty { PictureFan(videos: laterCovers, width: isWide ? min(210, width * 0.21) : 146) }
        }
    }

    private var history: some View {
        Place(title: "History", detail: recent.map { $0.at.map { "Watched \(relativeDate($0))" } ?? "Nothing yet" } ?? " ",
              symbol: "clock.arrow.circlepath", color: .blue, route: .history) { fan(recent?.videos ?? []) }
    }

    private var kept: some View {
        Place(title: "Downloads", detail: downloads, symbol: "arrow.down", color: .green, route: .downloads) { DownloadsArt(width: small) }
    }

    private var likedVideos: some View {
        Place(title: "Liked", detail: videoCount(liked), symbol: "hand.thumbsup.fill", color: .pink, route: .playlist(Playlist.likedId)) { fan(likedCovers) }
    }

    private var recap: some View {
        Place(title: "Recap", detail: "Your \(RecapPeriod.year(of: .now).title)", symbol: "sparkles", color: .purple, route: .recap) { RecapFan(height: small * 0.82) }
    }

    /// The four smaller ones' pictures.
    private var small: CGFloat { isWide ? 88 : 72 }

    @ViewBuilder private func fan(_ videos: [VideoSummary]) -> some View {
        if !videos.isEmpty { PictureFan(videos: videos, width: small) }
    }
}

private struct Place<Art: View>: View {
    let title: String
    let detail: String
    let symbol: String
    let color: Color
    let route: Route
    /// How far down its pictures are.
    var artTop: CGFloat = 14
    @ViewBuilder let art: Art
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationLink(value: route) {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(color.gradient, in: .rect(cornerRadius: 10, style: .continuous))
                Spacer(minLength: 12)
                Text(title).font(.headline)
                Text(detail).font(.footnote.monospacedDigit()).foregroundStyle(.muted).contentTransition(.numericText())
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            // (The largest text needs the room: the words alone.)
            .overlay(alignment: .topTrailing) { if !typeSize.isAccessibilitySize { art.padding(.trailing, 12).padding(.top, artTop) } }
            .background(.primary.opacity(0.08))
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

/// The newest downloads fanned out, or how far along the ones on their way are.
private struct DownloadsArt: View {
    let width: CGFloat
    private let downloads = DownloadManager.shared

    var body: some View {
        let coming = downloads.items.filter { [.queued, .preparing, .downloading, .paused].contains($0.state) }
        if !coming.isEmpty {
            let done = coming.reduce(0) { $0 + $1.progress } / Double(coming.count)
            ZStack {
                Circle().stroke(.primary.opacity(0.16), lineWidth: 5)
                Circle().trim(from: 0, to: done).stroke(.primary, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
                Text(done, format: .percent.precision(.fractionLength(0))).font(.system(size: 12, weight: .bold).monospacedDigit()).contentTransition(.numericText())
            }
            .frame(width: 50, height: 50)
            .animation(.soft, value: done)
            .padding(4)
        } else {
            let kept = downloads.items.filter { $0.state == .finished }.prefix(3).map(\.summary)
            if !kept.isEmpty { PictureFan(videos: Array(kept), width: width, kept: { DownloadManager.thumbnailFile(for: $0) }) }
        }
    }
}

/// Three of Recap's cards, fanned out as the pictures are.
private struct RecapFan: View {
    let height: CGFloat
    private static let cards: [(theme: RecapTheme, turn: Double, x: CGFloat, y: CGFloat)] = [
        (RecapCard.time.theme, -13, -0.36, 0.05), (RecapCard.personality.theme, 12, 0.36, 0.05), (RecapCard.intro.theme, -1, 0, 0),
    ]

    var body: some View {
        let width = height * 0.7
        ZStack {
            ForEach(Self.cards.indices, id: \.self) { place in
                let card = Self.cards[place]
                RecapBackground(theme: card.theme, animated: false)
                    .overlay { if place == Self.cards.count - 1 { Image(systemName: "sparkles").font(.system(size: height * 0.3, weight: .semibold)).foregroundStyle(.white) } }
                    .frame(width: width, height: height)
                    .clipShape(.rect(cornerRadius: height * 0.15, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 7, y: 4)
                    .rotationEffect(.degrees(card.turn))
                    .offset(x: card.x * width, y: card.y * height)
            }
        }
        .frame(width: width * 1.9, height: height * 1.1)
        .accessibilityHidden(true)
    }
}
#endif
