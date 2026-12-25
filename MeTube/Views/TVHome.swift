#if os(tvOS)
import SwiftUI

/// One of Home's rows on Apple TV.
struct TVHomeRow: Identifiable {
    enum Content {
        case cards([Card])
        case channels([Subscription], fresh: Set<String>, last: [String: String])
        case filters
        case words(String)
    }

    struct Card: Identifiable {
        let video: VideoSummary
        /// Said over its title when the remote is on it: what's left, how old it is, why it was picked.
        var line: String?
        var record: WatchRecord?
        var note: String?
        /// A music mix, in a video's place.
        var mix: MusicMix?
        var id: String { mix?.playlistId ?? video.id }

        @MainActor var shown: TVHomePlace.Shown {
            if let mix { return .init(id: mix.playlistId, title: mix.title, line: mix.reason, channel: mix.shortArtists, video: mix.tracks.first) }
            return .init(id: video.id, title: video.displayTitle, line: line, channel: video.author, channelId: video.channelId,
                         video: video, progress: record?.progress, isStarted: record != nil)
        }
    }

    let id: String
    let title: String
    let content: Content
}

/// What the remote is on, on Home. (Apart from the page, which isn't drawn again as it moves.)
@MainActor @Observable
final class TVHomePlace {
    struct Shown: Equatable {
        let id: String
        let title: String
        var line: String?
        var channel: String?
        var channelId: String?
        /// The video behind everything.
        var video: VideoSummary?
        var progress: Double?
        var isStarted = false
    }

    private(set) var shown: Shown?
    @ObservationIgnored private var next: Task<Void, Never>?

    func show(_ new: Shown) {
        next?.cancel()
        guard new != shown else { return }
        // The first is there at once. After that, once the remote rests: not every one it passes.
        guard shown != nil else { shown = new; return }
        next = Task {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { shown = new }
        }
    }
}

/// Apple TV's Home: the video the remote is on, over the whole screen, with its name. Under it every row, one at a time.
struct TVHome<Footer: View>: View {
    let rows: [TVHomeRow]
    let progress: [String: Double]
    @Binding var groupId: String
    @Binding var hideWatched: Bool
    let onEditGroups: () -> Void
    /// Under the last row.
    @ViewBuilder let footer: Footer

    @State private var place = TVHomePlace()
    /// The row the remote is in.
    @State private var row: String?
    /// The rows' part of the screen: one of them, and the name of the next.
    private var rowsHeight: CGFloat { 452 }

    private var first: TVHomePlace.Shown? {
        for row in rows { if case .cards(let cards) = row.content, let card = cards.first { return card.shown } }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TVHomeTitle(place: place, first: first)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.bottom, 44)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { each in
                        TVHomeRowView(row: each, isCurrent: row == each.id, progress: progress, groupId: $groupId, hideWatched: $hideWatched, onEditGroups: onEditGroups) { shown in
                            if row != each.id { row = each.id }
                            if let shown { place.show(shown) }
                        }
                        .opacity(row == nil || row == each.id ? 1 : 0.7)
                        .id(each.id)
                    }
                    // (Room under them, so the last row comes to the top as well.)
                    VStack(alignment: .leading, spacing: 20) { footer }.padding(.top, 24).frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading).focusSection()
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $row, anchor: .top)
            .scrollIndicators(.hidden)
            .frame(height: rowsHeight)
            // The rows gone by leave under the title. (Sideways they run to the screen's edges.)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.045), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                    .padding(.horizontal, -200)
            }
        }
        .padding(.leading, Layout.pagePadding)
        .animation(.soft, value: row)
        .ignoresSafeArea()
        .background { TVHomePicture(place: place, first: first).ignoresSafeArea() }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// The picture behind Home, one giving way to the next.
private struct TVHomePicture: View {
    let place: TVHomePlace
    let first: TVHomePlace.Shown?
    /// The video last behind the page: a channel's own name leaves it there.
    @State private var last: TVHomePlace.Shown?

    var body: some View {
        let shown = place.shown.flatMap { $0.video == nil ? last : $0 } ?? first
        ZStack {
            Glow.base(dark: true)
            if let shown, let video = shown.video {
                Group {
                    if shown.isStarted {
                        // (Its subject clear of the words, on the left.)
                        HeroArtwork(videoId: video.id, progress: shown.progress, maxPixels: 1920, target: UnitPoint(x: 0.72, y: 0.32)) { onCard(video) }
                    } else {
                        Color.clear.overlay {
                            RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(video.id)/maxresdefault.jpg"), maxPixels: 1920,
                                        fallback: URL(string: "https://i.ytimg.com/vi/\(video.id)/hq720.jpg"), lastResort: URL(string: thumbnailURL(for: video.id))) { onCard(video) }
                                .scaledToFill()
                        }
                    }
                }
                .id(shown.id)
                .transition(.opacity)
            }
            // Dark on the side the words are on and at the foot, where the rows are.
            LinearGradient(stops: [.init(color: .black.opacity(0.9), location: 0), .init(color: .black.opacity(0.76), location: 0.38),
                                   .init(color: .black.opacity(0.3), location: 0.64), .init(color: .clear, location: 0.92)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .black.opacity(0.24), location: 0), .init(color: .clear, location: 0.18), .init(color: .clear, location: 0.36),
                                   .init(color: .black.opacity(0.88), location: 1)], startPoint: .top, endPoint: .bottom)
        }
        .animation(.easeInOut(duration: Motion.isReduced ? 0.15 : 0.5), value: shown?.id)
        .onChange(of: place.shown) { _, new in if new?.video != nil { last = new } }
        .accessibilityHidden(true)
    }

    /// The picture its card has already, until the large one is here: never a dark moment between two.
    private func onCard(_ video: VideoSummary) -> some View {
        RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(video.id)/hq720.jpg"), maxPixels: VideoThumbnail.fullWidth,
                    fallback: URL(string: thumbnailURL(for: video.id))) { Color.clear }.scaledToFill()
    }
}

/// What's left of it, its title and whose it is.
private struct TVHomeTitle: View {
    let place: TVHomePlace
    let first: TVHomePlace.Shown?
    @Environment(\.channelAvatars) private var avatars

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let shown = place.shown ?? first {
                VStack(alignment: .leading, spacing: 18) {
                    if let line = shown.line { Text(line).font(.body.weight(.semibold).monospacedDigit()).foregroundStyle(.muted).lineLimit(1) }
                    Text(shown.title)
                        .tvFont(70, weight: .bold, like: .title2, most: 1.3)
                        .tracking(-2)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .shadow(color: .black.opacity(0.35), radius: 14, y: 4)
                    if let channel = shown.channel, !channel.isEmpty {
                        HStack(spacing: 16) {
                            if let id = shown.channelId { AvatarView(url: avatars[id], name: channel, size: 50) }
                            Text(channel).font(.body.weight(.semibold)).foregroundStyle(.white.opacity(0.88)).lineLimit(1)
                        }
                    }
                }
                .frame(width: 980, alignment: .leading)
                .id(shown.id)
                .transition(.asymmetric(insertion: .offset(y: 14).combined(with: .opacity), removal: .opacity))
            }
        }
        .foregroundStyle(.white)
        .animation(.soft, value: (place.shown ?? first)?.id)
        // (The card in focus is read out with all of this.)
        .accessibilityHidden(true)
    }
}

private struct TVHomeRowView: View {
    let row: TVHomeRow
    /// The remote is in it, so it's on screen whole.
    let isCurrent: Bool
    let progress: [String: Double]
    @Binding var groupId: String
    @Binding var hideWatched: Bool
    let onEditGroups: () -> Void
    /// The remote is in this row (on something with a name, where there is one).
    let focused: (TVHomePlace.Shown?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(row.title).font(.callout.weight(.bold)).tracking(-0.4).accessibilityAddTraits(.isHeader).padding(.top, 22)
            switch row.content {
            case .cards(let cards):
                shelf { ForEach(cards) { TVHomeCard(card: $0, isSeen: isCurrent, progress: progress[$0.video.id], focused: focused) } }
            case .channels(let channels, let fresh, let last):
                shelf { ForEach(channels) { TVHomeChannel(sub: $0, isNew: fresh.contains($0.channelId), last: last[$0.channelId], focused: focused) } }
            case .filters:
                FeedFilterBar(groupId: $groupId, hideWatched: $hideWatched, onEditGroups: onEditGroups).padding(.vertical, 26)
                    .modifier(FocusWithin { focused(nil) })
            case .words(let words):
                // (Focusable, so the remote can get past it.)
                Text(words).font(.body).foregroundStyle(.muted).padding(.vertical, 40).focusable()
            }
        }
        .focusSection()
    }

    private func shelf(@ViewBuilder _ cards: () -> some View) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 40, content: cards)
                .padding(.vertical, 32)
                .padding(.trailing, Layout.pagePadding)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }
}

/// Tells when the remote comes anywhere inside.
private struct FocusWithin: ViewModifier {
    let entered: () -> Void
    @FocusState private var isIn: Bool
    func body(content: Content) -> some View { content.focused($isIn).onChange(of: isIn) { _, isIn in if isIn { entered() } } }
}

private struct TVHomeCard: View {
    let card: TVHomeRow.Card
    let isSeen: Bool
    let progress: Double?
    let focused: (TVHomePlace.Shown?) -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if let mix = card.mix {
                NavigationLink(value: Route.playlist(mix.playlistId)) {
                    CoverDrawer(tracks: mix.tracks, side: 184, rise: 27).frame(width: 211, height: 211)
                }
                .buttonStyle(.tvTile)
                .contextMenu {
                    NavigationLink(value: Route.playAll(playlistId: mix.playlistId, shuffled: false)) { Label("Play", systemImage: "play.fill") }
                    NavigationLink(value: Route.playAll(playlistId: mix.playlistId, shuffled: true)) { Label("Shuffle", systemImage: "shuffle") }
                }
                .accessibilityLabel("\(mix.title), \(mix.reason)")
            } else {
                NavigationLink(value: Route.video(card.video)) {
                    VideoThumbnail(video: card.video, progress: card.record?.progress ?? progress)
                        .frame(width: 375)
                }
                .buttonStyle(.card)
                .accessibilityLabel([card.video.spokenName, card.line].compactMap { $0 }.joined(separator: ", "))
                .speaksMarks(of: card.video)
                .videoMenu(card.video, note: card.note) {
                    if let record = card.record {
                        ContinueMenuItems(record: record)
                        Divider()
                    }
                }
            }
        }
        .focused($isFocused)
        .onChange(of: isFocused) { _, now in if now { focused(card.shown) } }
        // A pick that was seen and left alone says something too. (Every row is there from the start, most of them out of sight.)
        .task(id: isSeen ? card.id : nil) {
            guard isSeen, card.note != nil, card.mix == nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { TastePassedOver.showed(card.video.id) }
        }
    }
}

private struct TVHomeChannel: View {
    let sub: Subscription
    let isNew: Bool
    /// The title of the last thing it posted.
    let last: String?
    let focused: (TVHomePlace.Shown?) -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
            VStack(spacing: 16) {
                TVBubble(url: sub.avatarURL, name: sub.name, size: 158, isNew: isNew).onScreenItem(channel: sub.channelId)
                Text(sub.name).font(.caption.weight(.semibold)).lineLimit(1).frame(width: 196)
            }
        }
        .buttonStyle(.tvAvatar)
        .accessibilityLabel(isNew ? "\(sub.name), new videos" : sub.name)
        .accessibilityHint(last ?? "")
        .focused($isFocused)
        .onChange(of: isFocused) { _, now in
            if now { focused(.init(id: sub.channelId, title: sub.name, line: isNew ? "New today" : nil, channel: last)) }
        }
    }
}

/// A channel's picture, with a ring where there's something new.
struct TVBubble: View {
    let url: String?
    let name: String
    let size: CGFloat
    let isNew: Bool

    var body: some View {
        AvatarView(url: url, name: name, size: isNew ? size - 24 : size)
            .padding(isNew ? 12 : 0)
            .overlay { if isNew { Circle().strokeBorder(Color.metubeRed, lineWidth: 5) } }
    }
}
#endif
