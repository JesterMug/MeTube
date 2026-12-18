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

    static func shape(_ side: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: side * 0.2, style: .continuous) }

    var body: some View {
        Color.clear
            .frame(width: side, height: side)
            // (A song's picture has its cover in the middle.)
            .overlay { CoverPicture(video: video, pixels: Int(side * 5)) }
            .clipShape(Self.shape(side))
    }
}

#if !os(tvOS)
/// A mix as Continue Listening shows it: its covers, square, in a song's place, with its name.
struct MixTile: View {
    let mix: MusicMix
    let side: CGFloat

    var body: some View {
        NavigationLink(value: Route.playlist(mix.playlistId)) {
            VStack(alignment: .leading, spacing: 6) {
                // The covers rise behind the front one within the same square as a song's.
                CoverDrawer(tracks: mix.tracks, side: side * 0.86, rise: side * 0.14)
                    .frame(width: side, height: side)
                    .onScreenItem(playlist: mix.playlistId)
                Text(mix.title).font(.subheadline.weight(.semibold)).lineLimit(1)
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

/// Top Picks' second card on Apple TV: the music mix.
struct MusicMixCard: View {
    let mix: MusicMix
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(mix.reason).font(.caption.weight(.semibold)).foregroundStyle(.muted).lineLimit(1).minimumScaleFactor(0.8)
            #if os(tvOS)
            NavigationLink(value: Route.playlist(mix.playlistId)) { drawer }.buttonStyle(MixDrawerStyle())
            captions
            #else
            NavigationLink(value: Route.playlist(mix.playlistId)) {
                VStack(alignment: .leading, spacing: 10) {
                    drawer.hoverLift()
                    captions.frame(height: TopPicksRow.captionHeight, alignment: .top)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                NavigationLink(value: Route.playAll(playlistId: mix.playlistId, shuffled: false)) { Label("Play", systemImage: "play.fill") }
                NavigationLink(value: Route.playAll(playlistId: mix.playlistId, shuffled: true)) { Label("Shuffle", systemImage: "shuffle") }
            }
            #endif
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("\(mix.reason), \(counted(mix.tracks.count, "song"))")
    }

    /// Exactly as tall as the other cards' pictures, covers behind and all, and as wide as its card.
    private var drawer: some View {
        Color.clear
            .aspectRatio(TopPicksRow.mixFront, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                GeometryReader { geo in CoverDrawer(tracks: mix.tracks, side: geo.size.width, rise: max(0, geo.size.height - geo.size.width)) }
            }
    }

    private var captions: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(mix.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.leading)
            Text(mix.shortArtists).font(.subheadline).foregroundStyle(.muted).lineLimit(1).minimumScaleFactor(0.8)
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
    /// The name shows in the bar once the page's own has scrolled away.
    @State private var barTitleShown = false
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
                ContentUnavailableView("No Mix Yet", systemImage: "music.note", description: Text("It's made as you listen to music."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sensoryFeedback(.success, trigger: saves)
        .sheet(isPresented: $showsWhy) { if let mix = model.mix(for: mixId) { MixWhySheet(mix: mix) } }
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
        HStack(alignment: .top, spacing: 100) {
            VStack(spacing: 34) {
                CoverDrawer(tracks: mix.tracks, side: 420, rise: 84)
                titles(mix, .center)
                HStack(spacing: 24) { playButtons(fill: false) }
                HStack(spacing: 24) {
                    saveButton(mix)
                    whyButton(mix).labelStyle(.iconOnly).actionButtonStyle()
                }
            }
            .frame(width: 620)
            .frame(maxHeight: .infinity)
            .focusSection()
            ScrollView {
                songs(mix).padding(.vertical, 60).padding(.horizontal, 30)
            }
            .scrollIndicators(.hidden)
            .focusSection()
        }
        .padding(.horizontal, Layout.pagePadding)
        .background(alignment: .top) { glow(mix) }
        .toolbar(.hidden, for: .navigationBar)
    }
    #else
    private func page(_ mix: MusicMix) -> some View {
        ScrollView {
            VStack(spacing: isCompact ? 24 : 36) {
                header(mix)
                songs(mix)
            }
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Layout.pagePadding)
            .padding(.top, isCompact ? 4 : 24)
            .padding(.bottom, 32)
        }
        .background(alignment: .top) { glow(mix) }
        #if os(iOS)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 300 } action: { _, shown in
            withAnimation(.smooth(duration: 0.2)) { barTitleShown = shown }
        }
        .navigationTitle(barTitleShown ? mix.title : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { whyButton(mix) }
            if isCompact {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) { saveButton(mix).labelStyle(.iconOnly) }
            }
        }
        #else
        .navigationTitle(mix.title)
        // (Its own large title is right there.)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItem { whyButton(mix) }
        }
        #endif
    }

    @ViewBuilder private func header(_ mix: MusicMix) -> some View {
        if isCompact {
            VStack(spacing: 20) {
                CoverDrawer(tracks: mix.tracks, side: 220, rise: 40)
                titles(mix, .center)
                // Labels stay on one line. When even that doesn't fit (half a narrow screen), icons alone.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { playButtons(fill: true) }.labelStyle(.titleAndIcon)
                    HStack(spacing: 12) { playButtons(fill: true) }.labelStyle(.iconOnly)
                }
                .controlSize(.large)
            }
        } else {
            HStack(alignment: .center, spacing: 36) {
                CoverDrawer(tracks: mix.tracks, side: 200, rise: 38)
                VStack(alignment: .leading, spacing: 20) {
                    titles(mix, .leading)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { playButtons(fill: false); saveButton(mix).actionButtonStyle() }
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) { playButtons(fill: false) }
                            saveButton(mix).actionButtonStyle()
                        }
                    }
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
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
        .animation(.smooth(duration: 0.35), value: mix.description)
    }

    private func length(_ mix: MusicMix) -> String? {
        let lengths = mix.tracks.compactMap { $0.duration.flatMap(parseDuration) }
        guard lengths.count > mix.tracks.count * 3 / 4 else { return nil }
        // (What isn't known is taken as the rest are.)
        let minutes = lengths.reduce(0, +) / lengths.count * mix.tracks.count / 60
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) hr \(minutes % 60) min"
    }

    @ViewBuilder private func playButtons(fill: Bool) -> some View {
        NavigationLink(value: Route.playAll(playlistId: mixId, shuffled: false)) {
            Label("Play", systemImage: "play.fill").lineLimit(1).fixedSize().frame(maxWidth: fill ? .infinity : nil)
        }
        .actionButtonStyle(prominent: .metubeRed)
        NavigationLink(value: Route.playAll(playlistId: mixId, shuffled: true)) {
            Label("Shuffle", systemImage: "shuffle").lineLimit(1).fixedSize().frame(maxWidth: fill ? .infinity : nil)
        }
        .actionButtonStyle()
    }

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
        #if os(tvOS)
        .actionButtonStyle()
        #endif
    }

    /// The front cover's colours, behind the top of the page.
    private func glow(_ mix: MusicMix) -> some View {
        RemoteImage(url: mix.tracks.first.flatMap { URL(string: "https://i.ytimg.com/vi/\($0.id)/hqdefault.jpg") }, maxPixels: 160) { Color.clear }
            .frame(height: 640)
            .frame(maxWidth: .infinity)
            .blur(radius: 120)
            .opacity(0.35)
            .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
            // Drawn once and kept, as the watch page's is.
            .drawingGroup()
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func songs(_ mix: MusicMix) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(mix.tracks) { track in
                NavigationLink(value: Route.video(track)) { MixSongRow(track: track) }
                    #if os(tvOS)
                    .buttonStyle(.tvRow)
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
        withAnimation(.smooth) { model.saved(mix.playlistId, as: list.playlistId) }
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
                Text("Why This Mix?").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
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
    static let coverSide: CGFloat = 84
    #else
    static let coverSide: CGFloat = 50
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
        HStack(spacing: 14) {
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
                    .foregroundStyle(isPlaying ? AnyShapeStyle(Color.metubeRed) : AnyShapeStyle(.primary))
                if !song.artist.isEmpty { Text(song.artist).font(.subheadline).foregroundStyle(.muted).lineLimit(lines) }
            }
            Spacer(minLength: 8)
            if let duration = track.duration { Text(duration).font(.subheadline.monospacedDigit()).foregroundStyle(.muted) }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(song.name), \(song.artist)")
        .accessibilityValue([isPlaying ? "Now playing" : nil, track.duration].compactMap { $0 }.joined(separator: ", "))
    }
}
