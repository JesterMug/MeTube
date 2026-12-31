import SwiftData
import SwiftUI

/// Square covers standing one behind another, as in an open drawer: the first in front, the rest
/// rising behind it, their tops showing.
struct CoverDrawer: View {
    let tracks: [VideoSummary]
    /// The front cover's side.
    let side: CGFloat
    /// How far the rest rise above it.
    let rise: CGFloat
    var count = 4

    var body: some View {
        let covers = Array(tracks.prefix(count).enumerated())
        let step = covers.count > 1 ? rise / CGFloat(covers.count - 1) : 0
        ZStack(alignment: .top) {
            ForEach(covers.reversed(), id: \.element.id) { index, video in
                let size = side * (1 - 0.09 * CGFloat(index))
                SquareCover(video: video, side: size)
                    .overlay { SquareCover.shape(size).fill(.black.opacity(0.12 * Double(index))) }
                    .overlay { SquareCover.shape(size).strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
                    .shadow(color: .black.opacity(0.45), radius: side * 0.04)
                    .offset(y: rise - step * CGFloat(index))
            }
        }
        .frame(width: side, height: side + rise, alignment: .top)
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
    var corner: CGFloat?

    static func shape(_ side: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: side * 0.2, style: .continuous) }

    var body: some View {
        Color.clear
            .frame(width: side, height: side)
            // (A song's picture has its cover in the middle.)
            .overlay { CoverPicture(video: video, pixels: Int(side * 5)) }
            .clipShape(.rect(cornerRadius: corner ?? side * 0.2, style: .continuous))
    }
}

#if !os(tvOS)
/// A mix as Continue Listening shows it: its covers, square, in a song's place, with its name.
struct MixTile: View {
    let mix: MusicMix
    let side: CGFloat

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationLink(value: Route.playlist(mix.playlistId)) {
            VStack(alignment: .leading, spacing: 6) {
                // The covers rise behind the front one within the same square as a song's.
                CoverDrawer(tracks: mix.tracks, side: side * 0.86, rise: side * 0.14)
                    .frame(width: side, height: side)
                    .onScreenItem(playlist: mix.playlistId)
                Text(mix.title).font(.subheadline.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? 2 : 1, reservesSpace: true)
                Text(mix.reason).font(.footnote).foregroundStyle(.muted).lineLimit(1)
            }
            .frame(width: side, alignment: .leading)
            .contentShape(.rect)
            .hoverLift()
        }
        .buttonStyle(.plain)
        .contextMenu {
            NavigationLink(value: Route.playAll(playlistId: mix.playlistId, shuffled: false)) { Label("Play", systemImage: "play.fill") }
            NavigationLink(value: Route.playAll(playlistId: mix.playlistId, shuffled: true)) { Label("Shuffle", systemImage: "shuffle") }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(mix.title), \(mix.reason)")
        .accessibilityHint("\(mix.shortArtists), \(counted(mix.tracks.count, "song"))")
    }
}
#endif

/// The mix: its songs, to play from the top, shuffled, or from any of them, and to keep.
///
/// iPhone: everything centred under the covers. iPad and Mac: the covers with the name and buttons
/// beside them, over the songs. Apple TV: the same on the left, the songs on the right.
struct MusicMixPage: View {
    /// Which of the two (`MusicMix.id`, or `MusicMix.otherId`).
    var mixId = MusicMix.id
    @Environment(\.modelContext) private var context
    @Query(filter: Playlist.inProfile) private var lists: [Playlist]
    private let model = MusicMixModel.shared
    @State private var saves = 0
    @State private var showsWhy = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        Group {
            if let mix = model.mix(for: mixId) {
                page(mix)
            } else {
                EmptyPage("No Mix Yet", symbol: "music.note", "It's made as you listen to music.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .feels(.done, trigger: saves)
        .sheet(isPresented: $showsWhy.clearOfVideo()) { if let mix = model.mix(for: mixId) { MixWhySheet(mix: mix) } }
        #if DEBUG
        // `--demo-mix-why`: with the mix's page open, why it was chosen.
        .task { if CommandLine.arguments.contains("--demo-mix-why") { try? await Task.sleep(for: .seconds(3)); showsWhy = true } }
        #endif
        .onPageShowing { showing in
            // (It isn't made again under your eyes.)
            model.isOpen = showing
            if showing, let mix = model.mix(for: mixId) {
                PlayQueue.shared.browse(playlistId: mixId, name: mix.title, videos: mix.tracks)
                model.describe(mixId)
            } else if !showing {
                PlayQueue.shared.stopBrowsing(mixId)
            }
        }
        .onChange(of: model.mix(for: mixId)?.tracks) {
            if let mix = model.mix(for: mixId) { PlayQueue.shared.browsedPlaylistChanged(playlistId: mixId, name: mix.title, videos: mix.tracks) }
        }
    }

    // MARK: Each screen's arrangement

    #if os(tvOS)
    private func page(_ mix: MusicMix) -> some View {
        TVSidePage {
            if let first = mix.tracks.first {
                TVSideArt(side: 400) { RecordSleeve(cover: first, side: $0, isPlaying: isPlaying) }.padding(.bottom, 22)
            }
            TVSideTitle(title: mix.title, detail: [counted(mix.tracks.count, "song"), length(mix)].compactMap { $0 }.joined(separator: " · "), about: mix.description)
            Text(mix.artists).font(.body.weight(.semibold)).lineLimit(2)
            TVButtonRow {
                playButtons(fill: false)
                Group {
                    saveButton(mix)
                    whyButton(mix)
                }
                .buttonStyle(TVActionButtonStyle(round: true))
            }
            .padding(.top, 14)
        } list: { songs(mix) }
        .houseLights(.video(mix.tracks.first?.id))
    }
    #endif

    /// The mix is what's on, playing or paused, in whichever player has it.
    private var playing: (any VideoTransport)? {
        guard PlayQueue.shared.list?.playlistId == mixId, let playing = NowPlaying.shared.playing, !playing.isOver, !playing.hasEnded else { return nil }
        return playing
    }
    private var isPlaying: Bool { playing?.isPlayingOn == true }

    #if !os(tvOS)
    private func page(_ mix: MusicMix) -> some View {
        GeometryReader { space in
            // (Two columns only where the songs' names have room beside the sleeve.)
            if isCompact || space.size.width < 1000 {
                ScrollView {
                    VStack(spacing: isCompact ? 24 : 36) {
                        VStack(spacing: 24) {
                            if let first = mix.tracks.first { RecordSleeve(cover: first, side: 236, isPlaying: isPlaying, rises: true).padding(.top, 74) }
                            titles(mix, .center)
                            buttons(mix, fills: isCompact)
                        }
                        songs(mix)
                    }
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Layout.sidePadding)
                    .padding(.bottom, 32)
                }
            } else {
                // The sleeve stays put while the songs scroll beside it.
                HStack(alignment: .top, spacing: 44) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) {
                            if let first = mix.tracks.first { RecordSleeve(cover: first, side: 320, isPlaying: isPlaying) }
                            titles(mix, .leading)
                            buttons(mix, fills: false)
                        }
                        .frame(width: 506, alignment: .leading)
                        .frame(minHeight: space.size.height - 60)
                        .padding(.vertical, 24)
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                    .frame(width: 506)
                    ScrollView { songs(mix).padding(.vertical, 20) }
                }
                .padding(.horizontal, Layout.sidePadding)
            }
        }
        .houseLights(.video(mix.tracks.first?.id))
        .navigationTitle(mix.title)
        .toolbar { ToolbarItem(placement: .primaryAction) { whyButton(mix) } }
        .namesItself()
    }

    private func buttons(_ mix: MusicMix, fills: Bool) -> some View {
        ListButtons {
            if let playing {
                // (Paused, it goes on from there. Pressed with something else on, the mix starts.)
                Button { playing.togglePlayPause() } label: {
                    Label(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill").lineLimit(1).fixedSize().frame(maxWidth: fills ? .infinity : nil)
                }
            } else {
                NavigationLink(value: Route.playAll(playlistId: mixId, shuffled: false)) {
                    Label("Play", systemImage: "play.fill").lineLimit(1).fixedSize().frame(maxWidth: fills ? .infinity : nil)
                }
            }
        } more: {
            NavigationLink(value: Route.playAll(playlistId: mixId, shuffled: true)) { Label("Shuffle", systemImage: "shuffle") }
            saveButton(mix)
        }
    }
    #endif

    // MARK: Its parts

    private func titles(_ mix: MusicMix, _ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            Text(mix.title)
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(alignment == .center ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(mix.artists)
                .font(.headline)
                .multilineTextAlignment(alignment == .center ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text([counted(mix.tracks.count, "song"), length(mix)].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.muted)
            DescriptionText(text: mix.description, alignment: alignment)
                .padding(.top, 6)
                .frame(maxWidth: 560, alignment: alignment == .center ? .center : .leading)
                .id(mix.description)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
        .animation(.soft, value: mix.description)
    }

    private func length(_ mix: MusicMix) -> String? {
        let lengths = mix.tracks.compactMap { $0.duration.flatMap(parseDuration) }
        guard lengths.count > mix.tracks.count * 3 / 4 else { return nil }
        // (What isn't known is taken as the rest are.)
        let minutes = lengths.reduce(0, +) / lengths.count * mix.tracks.count / 60
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) hr \(minutes % 60) min"
    }

    #if os(tvOS)
    @ViewBuilder private func playButtons(fill: Bool) -> some View {
        NavigationLink(value: Route.playAll(playlistId: mixId, shuffled: false)) {
            Label("Play", systemImage: "play.fill").lineLimit(1).fixedSize().frame(maxWidth: fill ? .infinity : nil)
        }
        .actionButtonStyle(prominent: .metubeRed)
        .startsHere()
        NavigationLink(value: Route.playAll(playlistId: mixId, shuffled: true)) {
            Label("Shuffle", systemImage: "shuffle").lineLimit(1).fixedSize().frame(maxWidth: fill ? .infinity : nil)
        }
        .actionButtonStyle()
    }
    #endif

    @ViewBuilder private func whyButton(_ mix: MusicMix) -> some View {
        if mix.why?.isEmpty == false {
            Button { showsWhy = true } label: { Label("Why This Mix?", systemImage: "info.circle") }
                #if os(macOS)
                .help("Why This Mix?")
                #endif
        }
    }

    /// Kept already: leads to it.
    @ViewBuilder private func saveButton(_ mix: MusicMix) -> some View {
        Group {
            if let list = lists.first(where: { $0.playlistId == mix.savedAs }) {
                NavigationLink(value: Route.playlist(list.playlistId)) { Label("Saved", systemImage: "checkmark") }
                    .accessibilityHint("Opens the playlist")
            } else {
                Button { save(mix) } label: { Label("Save", systemImage: "plus") }
                    .accessibilityHint("Keeps it as a playlist in your library")
                    #if os(macOS)
                    .help("Keep as a Playlist")
                    #endif
            }
        }
    }

    private func songs(_ mix: MusicMix) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(mix.tracks) { track in
                NavigationLink(value: Route.video(track)) { MixSongRow(track: track) }
                    #if os(tvOS)
                    .buttonStyle(.tvRow)
                    .lightsRoom(.video(track.id))
                    #else
                    .buttonStyle(.plain)
                    #endif
                    .videoMenu(track) {
                        Button("Remove from Mix", systemImage: "minus.circle") { model.remove(track.id, from: mixId) }
                        Divider()
                    }
                #if !os(tvOS)
                if track.id != mix.tracks.last?.id { Divider().padding(.leading, MixSongRow.coverSide + 14) }
                #endif
            }
        }
    }

    private func save(_ mix: MusicMix) {
        let list = Playlist(name: mix.title, details: mix.description)
        context.insert(list)
        let start = Date.now
        for (index, track) in mix.tracks.enumerated() {
            context.insert(PlaylistItem(playlistId: list.playlistId, video: track, addedAt: start.addingTimeInterval(-Double(index))))
        }
        context.saveOrLog()
        withAnimation(.soft) { model.saved(mix.playlistId, as: list.playlistId) }
        saves += 1
    }
}

/// Why the mix was chosen, and each of its songs.
private struct MixWhySheet: View {
    let mix: MusicMix
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                Text("Why This Mix?").sectionTitle()
                VStack(alignment: .leading, spacing: 24) { ForEach(mix.why ?? []) { reason($0) } }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(mix.tracks) { track in
                        // (Focusable, so the remote moves down the list.)
                        Button {} label: { song(track) }.buttonStyle(.tvRow)
                    }
                }
            }
            .padding(70)
        }
        .frame(width: 1100, height: 900)
        #else
        NavigationStack {
            Form {
                Section { ForEach(mix.why ?? []) { reason($0) } }
                Section("Songs") { ForEach(mix.tracks) { song($0) } }
            }
            .formStyle(.grouped)
            .navigationTitle("Why This Mix?")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 460, height: 560)
        #else
        .presentationDetents([.medium, .large])
        #endif
        #endif
    }

    private func reason(_ reason: WhyThis.Reason) -> some View {
        Label {
            Text(reason.text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: reason.symbol).foregroundStyle(Color.metubeRed).frame(width: 26)
        }
    }

    private func song(_ track: VideoSummary) -> some View {
        HStack(spacing: 14) {
            SquareCover(video: track, side: MixSongRow.coverSide * 0.88)
            VStack(alignment: .leading, spacing: 2) {
                Text(MusicMix.credit(track).name).font(.body.weight(.medium)).lineLimit(1)
                Text(mix.songWhy?[track.id] ?? MusicMix.credit(track).artist).font(.subheadline).foregroundStyle(.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MixSongRow: View {
    let track: VideoSummary
    @Environment(\.dynamicTypeSize) private var typeSize

    #if os(tvOS)
    static let coverSide: CGFloat = 98
    #else
    static let coverSide: CGFloat = 50
    #endif

    #if os(tvOS)
    private static let small = Font.caption
    #else
    private static let small = Font.subheadline
    #endif

    private var isPlaying: Bool {
        #if os(tvOS)
        false
        #else
        NowPlaying.shared.model?.summary.id == track.id
        #endif
    }

    var body: some View {
        let song = MusicMix.credit(track)
        let lines = typeSize.isAccessibilitySize ? 3 : 1
        #if os(tvOS)
        let gap: CGFloat = 28
        #else
        let gap: CGFloat = 14
        #endif
        HStack(spacing: gap) {
            SquareCover(video: track, side: Self.coverSide)
                .overlay {
                    if isPlaying {
                        SquareCover.shape(Self.coverSide).fill(.black.opacity(0.5))
                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(.white).font(.footnote.weight(.semibold))
                    }
                }
                .overlay { SquareCover.shape(Self.coverSide).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
            VStack(alignment: .leading, spacing: 2) {
                Text(song.name).font(.body.weight(.medium)).lineLimit(lines)
                    .foregroundStyle(isPlaying ? AnyShapeStyle(.accentWords) : AnyShapeStyle(.primary))
                if !song.artist.isEmpty { Text(song.artist).font(Self.small).foregroundStyle(.muted).lineLimit(lines) }
            }
            Spacer(minLength: 8)
            if let duration = track.duration { Text(duration).font(Self.small.monospacedDigit()).foregroundStyle(.muted) }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(song.name), \(song.artist)")
        .accessibilityValue([isPlaying ? "Now playing" : nil, track.duration].compactMap { $0 }.joined(separator: ", "))
    }
}
