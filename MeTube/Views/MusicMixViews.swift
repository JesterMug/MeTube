import SwiftData
import SwiftUI

/// Covers standing one behind another, as in an open drawer: the first in front, the rest rising
/// behind it, their tops showing. Fills the space it's given.
struct CoverDrawer: View {
    let tracks: [VideoSummary]
    var count = 4
    /// What's behind shows this much of the height, in all.
    private static let rise: CGFloat = 0.27
    @State private var opened = false

    var body: some View {
        GeometryReader { geo in
            let covers = Array(tracks.prefix(count).enumerated())
            let height = geo.size.height * (1 - Self.rise)
            let step = covers.count > 1 ? geo.size.height * Self.rise / CGFloat(covers.count - 1) : 0
            let shape = RoundedRectangle(cornerRadius: height * 0.2, style: .continuous)
            ZStack(alignment: .top) {
                ForEach(covers.reversed(), id: \.element.id) { index, video in
                    Color.clear
                        .frame(width: geo.size.width * (1 - 0.09 * CGFloat(index)), height: height)
                        .overlay { CoverPicture(video: video, pixels: Int(geo.size.width * 3)) }
                        .overlay(Color.black.opacity(0.12 * Double(index)))
                        .clipShape(shape)
                        .overlay { shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
                        .shadow(color: .black.opacity(0.45), radius: height * 0.05)
                        .offset(y: geo.size.height * Self.rise - step * CGFloat(index) - (opened ? step * 0.18 * CGFloat(index) : 0))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        #if os(macOS)
        .onHover { inside in withAnimation(.smooth(duration: 0.25)) { opened = inside } }
        #endif
        .accessibilityHidden(true)
    }
}

private struct CoverPicture: View {
    let video: VideoSummary
    let pixels: Int

    var body: some View {
        RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(video.id)/hq720.jpg"), maxPixels: min(pixels, 1000),
                    fallback: URL(string: "https://i.ytimg.com/vi/\(video.id)/hqdefault.jpg")) {
            // (Opaque: another stands behind it.)
            Rectangle().fill(.quaternary).background(.background)
        }
        .scaledToFill()
    }
}

/// A song's picture as a cover: square, with continuous corners.
struct SquareCover: View {
    let video: VideoSummary
    let side: CGFloat

    static func shape(_ side: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: side * 0.2, style: .continuous) }

    var body: some View {
        Color.clear
            .frame(width: side, height: side)
            // (A song's picture has its cover in the middle.)
            .overlay { CoverPicture(video: video, pixels: Int(side * 5)) }
            .clipShape(Self.shape(side))
    }
}

/// Top Picks' second card: the music mix.
struct MusicMixCard: View {
    let mix: MusicMix
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(mix.reason).font(.caption.weight(.semibold)).foregroundStyle(.muted).lineLimit(1)
            #if os(tvOS)
            NavigationLink(value: Route.playlist(MusicMix.id)) { drawer }.buttonStyle(MixDrawerStyle())
            captions
            #else
            NavigationLink(value: Route.playlist(MusicMix.id)) {
                VStack(alignment: .leading, spacing: 10) {
                    drawer.hoverLift()
                    captions.frame(height: TopPicksRow.captionHeight, alignment: .top)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                NavigationLink(value: Route.playAll(playlistId: MusicMix.id, shuffled: false)) { Label("Play", systemImage: "play.fill") }
                NavigationLink(value: Route.playAll(playlistId: MusicMix.id, shuffled: true)) { Label("Shuffle", systemImage: "shuffle") }
            }
            #endif
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("\(mix.reason), \(counted(mix.tracks.count, "song"))")
    }

    private var drawer: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay { CoverDrawer(tracks: mix.tracks) }
    }

    private var captions: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(mix.title).font(.headline).lineLimit(2)
            Text(mix.artists).font(.subheadline).foregroundStyle(.muted).lineLimit(1)
        }
    }
}

#if os(tvOS)
/// The drawer lifts as a whole, with no plate behind it.
private struct MixDrawerStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(focused ? (configuration.isPressed ? 1.02 : 1.06) : 1)
            .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 24, y: 14)
            .animation(.smooth(duration: 0.2), value: focused)
    }
}
#endif

/// The mix: its songs, to play from the top, shuffled, or from any of them, and to keep.
struct MusicMixPage: View {
    @Environment(\.modelContext) private var context
    private let model = MusicMixModel.shared
    @State private var saved: String?
    @State private var saves = 0

    var body: some View {
        Group {
            if let mix = model.mix {
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                        header(mix)
                        songs(mix)
                    }
                    .frame(maxWidth: Self.width, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(Layout.pagePadding)
                }
            } else {
                ContentUnavailableView("No Mix Yet", systemImage: "music.note", description: Text("It's made as you listen to music."))
            }
        }
        .navigationTitle(model.mix?.title ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #elseif os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .sensoryFeedback(.success, trigger: saves)
        .onAppear { if let mix = model.mix { PlayQueue.shared.browse(playlistId: MusicMix.id, name: mix.title, videos: mix.tracks) } }
        .onDisappear { PlayQueue.shared.stopBrowsing(MusicMix.id) }
        .onChange(of: model.mix) { _, mix in
            saved = nil
            if let mix { PlayQueue.shared.browsedPlaylistChanged(playlistId: MusicMix.id, name: mix.title, videos: mix.tracks) }
        }
    }

    #if os(tvOS)
    private static let width: CGFloat = 1400
    private static let side: CGFloat = 520
    private static let coverSide: CGFloat = 90
    #else
    private static let width: CGFloat = 900
    private static let side: CGFloat = 260
    private static let coverSide: CGFloat = 52
    #endif

    private func header(_ mix: MusicMix) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            CoverDrawer(tracks: mix.tracks).frame(width: Self.side, height: Self.side * 0.68)
            VStack(alignment: .leading, spacing: 4) {
                Text(mix.title).font(.largeTitle.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text("\(mix.reason) · \(counted(mix.tracks.count, "song"))").foregroundStyle(.muted)
            }
            buttons
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            NavigationLink(value: Route.playAll(playlistId: MusicMix.id, shuffled: false)) { Label("Play", systemImage: "play.fill") }
                .actionButtonStyle(prominent: .metubeRed)
            NavigationLink(value: Route.playAll(playlistId: MusicMix.id, shuffled: true)) { Label("Shuffle", systemImage: "shuffle") }
                .actionButtonStyle()
            if let saved {
                NavigationLink(value: Route.playlist(saved)) { Label("Saved", systemImage: "checkmark") }
                    .actionButtonStyle()
                    .accessibilityHint("Opens the playlist")
            } else {
                Button { save() } label: { Label("Save", systemImage: "plus") }
                    .actionButtonStyle()
                    .accessibilityHint("Keeps it as a playlist in your library")
            }
        }
    }

    private func songs(_ mix: MusicMix) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(mix.tracks) { track in
                NavigationLink(value: Route.video(track)) {
                    HStack(spacing: 14) {
                        SquareCover(video: track, side: Self.coverSide)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(MusicMix.songName(track)).font(.body.weight(.medium)).lineLimit(1)
                            if let author = track.author { Text(WatchKind.artistName(fromChannel: author)).font(.subheadline).foregroundStyle(.muted).lineLimit(1) }
                        }
                        Spacer(minLength: 8)
                        if let duration = track.duration { Text(duration).font(.subheadline.monospacedDigit()).foregroundStyle(.muted) }
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                #if os(tvOS)
                .buttonStyle(.tvRow)
                #else
                .buttonStyle(.plain)
                #endif
                .videoMenu(track)
                .accessibilityElement(children: .combine)
                #if !os(tvOS)
                if track.id != mix.tracks.last?.id { Divider().padding(.leading, Self.coverSide + 14) }
                #endif
            }
        }
    }

    private func save() {
        guard let mix = model.mix else { return }
        let list = Playlist(name: mix.title)
        context.insert(list)
        let start = Date.now
        for (index, track) in mix.tracks.enumerated() {
            context.insert(PlaylistItem(playlistId: list.playlistId, video: track, addedAt: start.addingTimeInterval(-Double(index))))
        }
        try? context.save()
        withAnimation(.smooth) { saved = list.playlistId }
        saves += 1
    }
}
