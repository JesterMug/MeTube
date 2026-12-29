import SwiftUI

/// Where a browse tile on the Search page leads.
enum BrowseDestination: Hashable {
    /// The best new uploads from your channels (`ForYou`).
    case forYou
    /// One of your interests: new uploads about it from your channels, then more from YouTube.
    case topic(Interest)
}

/// The Search page before you search: big tiles to browse, picked from what you watch. Apple
/// Intelligence names the interests when it can.
@MainActor @Observable
final class BrowseModel {
    static let shared = BrowseModel()

    struct Tile: Identifiable, Hashable {
        let destination: BrowseDestination
        let title: String
        /// Its artwork: a video that fits the tile.
        let artwork: VideoSummary?
        let color: Color
        /// For You's: the first few, fanned out.
        var fan: [VideoSummary] = []
        var id: String { title }
    }

    private(set) var tiles: [Tile] = []
    private(set) var isLoaded = false
    /// Apple Intelligence is working out the topics.
    private(set) var isFinding = false
    private var builtFor: (profile: String, feed: Int)?
    private var builtAt = Date.distantPast
    /// Interests are found again every few days; a few hours' old tiles are rebuilt so they follow.
    private static let maxAge: TimeInterval = 4 * 3600
    private var profileShown: String?
    /// Bumped per refresh, so a slower earlier one never replaces a newer result.
    private var generation = 0

    /// The profile showing was emptied: its tiles go.
    func forget() {
        generation += 1
        builtFor = nil
        tiles = []
        isLoaded = false
        isFinding = false
    }

    /// Rebuilds when the profile or the feed has changed since the last time.
    func refresh(feed: [VideoSummary], progress: [String: Double]) async {
        let key = (Profiles.currentId, feed.map(\.id).hashValue)
        if let builtFor, builtFor == key, Date.now.timeIntervalSince(builtAt) < Self.maxAge { return }
        // Another profile: its tiles must never show the previous profile's.
        if profileShown != key.0 {
            tiles = []
            isLoaded = false
            isFinding = false
            profileShown = key.0
        }
        generation += 1
        let mine = generation
        let taste = await LibraryMaintenance.background().taste(profile: key.0)
        // The topics last found show at once, or plain ones the first time; finding them afresh takes its time
        // (deliberately), and the tiles follow if they come out different.
        guard mine == generation, key.0 == Profiles.currentId else { return }
        let last = Interests.quick(for: taste, profile: key.0)
        if !last.isEmpty { await build(with: last, taste: taste, feed: feed, progress: progress) }
        let finding = Interests.takesFinding(for: taste, profile: key.0)
        if finding != isFinding { withAnimation(.soft) { isFinding = finding } }
        let interests = await Interests.current(for: taste, profile: key.0)
        guard mine == generation, key.0 == Profiles.currentId else { return }
        if isFinding { withAnimation(.soft) { isFinding = false } }
        builtFor = key
        builtAt = .now
        if interests != last || !isLoaded { await build(with: interests, taste: taste, feed: feed, progress: progress) }
    }

    private func build(with interests: [Interest], taste: Taste, feed: [VideoSummary], progress: [String: Double]) async {
        let mine = generation
        let picks = await Task.detached(priority: .userInitiated) { ForYou.rank(feed, taste: taste, interests: interests, limit: 40) }.value
            .filter { !Watched.isFinished(progress: progress[$0.id], length: nil) }
        guard mine == generation else { return }

        var tiles: [Tile] = []
        if picks.count >= 3 {
            tiles.append(Tile(destination: .forYou, title: "For You", artwork: picks.first, color: Self.palette[0], fan: Array(picks.prefix(3))))
        }
        var usedArt = Set(tiles.compactMap(\.artwork?.id))
        var usedNames = Set(tiles.map { $0.title.lowercased() })
        for interest in interests where usedNames.insert(interest.name.lowercased()).inserted {
            guard tiles.count < 10 else { break }
            // Artwork: something new about it, else something you watched about it.
            let art = feed.first { interest.fits($0) && !usedArt.contains($0.id) }
                ?? taste.recentVideos.first { interest.fits($0) && !usedArt.contains($0.id) }
            if let art { usedArt.insert(art.id) }
            tiles.append(Tile(destination: .topic(interest),
                              title: interest.name, artwork: art, color: Self.palette[(tiles.count) % Self.palette.count]))
        }
        withAnimation(.soft) {
            self.tiles = tiles
            isLoaded = true
        }
    }

    /// Bright, distinct colours, tinting each tile's artwork.
    static let palette: [Color] = [
        Color(red: 0.98, green: 0.2, blue: 0.3), Color(red: 0.9, green: 0.62, blue: 0.05),
        Color(red: 0.95, green: 0.38, blue: 0.22), Color(red: 0.72, green: 0.72, blue: 0.05),
        Color(red: 0.55, green: 0.32, blue: 0.95), Color(red: 0.05, green: 0.62, blue: 0.7),
        Color(red: 0.92, green: 0.3, blue: 0.62), Color(red: 0.2, green: 0.62, blue: 0.35),
        Color(red: 0.25, green: 0.45, blue: 0.95), Color(red: 0.6, green: 0.55, blue: 0.1),
    ]
}

#if os(tvOS)
/// The grid of browse tiles.
struct BrowseGrid: View {
    private let model = BrowseModel.shared

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.minimum), spacing: Self.spacing)], spacing: Self.spacing) {
            ForEach(model.tiles) { tile in
                NavigationLink(value: Route.browse(tile.destination)) { BrowseTileView(tile: tile) }
                    .buttonStyle(.tvTile)
                    .lightsRoom(.video(tile.artwork?.id))
            }
            if model.isFinding { FindingTopicsTile().transition(.opacity.combined(with: .scale(scale: 0.94))) }
        }
    }

    private static let minimum: CGFloat = 390
    private static let spacing: CGFloat = 40
}

/// A tile: a picture of the topic, its name over the bottom.
struct BrowseTileView: View {
    let tile: BrowseModel.Tile
    private static let shape = RoundedRectangle(cornerRadius: 33, style: .continuous)

    var body: some View {
        // The shape sets the size. The artwork fills it without ever widening the tile.
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                ZStack {
                    Rectangle().fill(tile.color.mix(with: .black, by: 0.22).gradient)
                    if let artwork = tile.artwork {
                        RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(artwork.id)/hq720.jpg"), maxPixels: 900,
                                    fallback: URL(string: thumbnailURL(for: artwork.id)), trimsBars: true) { Color.clear }
                            .scaledToFill()
                    }
                    LinearGradient(stops: [.init(color: .clear, location: 0.25), .init(color: .black.opacity(0.76), location: 1)], startPoint: .top, endPoint: .bottom)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(tile.title)
                    .tvFont(35, weight: .bold, like: .headline, most: 1.4)
                    .tracking(-0.6)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .shadow(color: .black.opacity(0.5), radius: 8, y: 1)
                    .padding(26)
            }
            .clipShape(Self.shape)
            .contentShape(Self.shape)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tile.title)
            .accessibilityAddTraits(.isButton)
    }
}
#endif

/// In a tile's place while Apple Intelligence works out the topics.
struct FindingTopicsTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let colors: [Color] = [
        Color(red: 1, green: 0.55, blue: 0.25), Color(red: 0.98, green: 0.35, blue: 0.5), Color(red: 0.85, green: 0.4, blue: 0.85),
        Color(red: 0.6, green: 0.4, blue: 0.95), Color(red: 0.35, green: 0.5, blue: 0.98), Color(red: 0.4, green: 0.75, blue: 0.98),
    ]

    var body: some View {
        Color.clear
            #if os(tvOS)
            .aspectRatio(1.6, contentMode: .fit)
            #endif
            .overlay {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                    let time = context.date.timeIntervalSinceReferenceDate
                    Self.gradient(at: reduceMotion ? 0 : time)
                        // Slow breaths.
                        .opacity(reduceMotion ? 0.85 : 0.78 + 0.18 * sin(time * 2.2))
                }
            }
            .overlay {
                Image(systemName: "apple.intelligence")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white)
                    .symbolEffect(.breathe, options: .repeat(.continuous), isActive: !reduceMotion)
                    .shadow(color: .black.opacity(0.2), radius: 6)
            }
            .background(.quaternary)
            .clipShape(.rect(cornerRadius: Corner.panel, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Finding your topics")
    }

    /// The colours drifting through one another.
    private static func gradient(at time: Double) -> MeshGradient {
        func drift(_ x: Float, _ y: Float, _ phase: Double) -> SIMD2<Float> {
            SIMD2(x + Float(sin(time * 0.9 + phase)) * 0.14, y + Float(cos(time * 0.7 + phase * 1.3)) * 0.16)
        }
        let points: [SIMD2<Float>] = [[0, 0], [0.5 + Float(sin(time * 0.8)) * 0.18, 0], [1, 0],
                                      [0, 0.5 + Float(cos(time * 0.6)) * 0.18], drift(0.5, 0.5, 0.4), [1, 0.5 + Float(sin(time * 0.7)) * 0.18],
                                      [0, 1], [0.5 + Float(cos(time * 0.75)) * 0.18, 1], [1, 1]]
        // Each corner takes the next colour in turn, a little at a time.
        let turn = time * 0.35
        let shades = (0..<9).map { index -> Color in
            let place = turn + Double([0, 1, 2, 5, 3, 3, 4, 5, 0][index])
            let from = Int(place.rounded(.down)) % colors.count
            return colors[from].mix(with: colors[(from + 1) % colors.count], by: place - place.rounded(.down))
        }
        return MeshGradient(width: 3, height: 3, points: points, colors: shades)
    }
}

/// A browse tile's page.
struct BrowsePage: View {
    let destination: BrowseDestination
    @Environment(FeedModel.self) private var feed
    @Environment(\.watchProgress) private var progress
    @State private var fromChannels: [VideoSummary]?
    @State private var fromYouTube: [VideoSummary] = []
    @State private var youTubeFailed = false

    private var title: String {
        switch destination {
        case .forYou: "For You"
        case .topic(let interest): interest.name
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                #if os(tvOS)
                Text(subtitle).foregroundStyle(.muted)
                #else
                TopicHead(title: title, subtitle: subtitle, picture: isCompact ? fromChannels?.first ?? fromYouTube.first : nil)
                #endif
                if let fromChannels {
                    if !fromChannels.isEmpty {
                        #if os(tvOS)
                        VideoSection(title: sectionTitle, videos: fromChannels)
                        #else
                        TopicShelf(title: sectionTitle, videos: fromChannels, isCompact: isCompact)
                        #endif
                    }
                    if !fromYouTube.isEmpty {
                        VideoSection(title: "More on YouTube", videos: fromYouTube)
                    }
                    if fromChannels.isEmpty && fromYouTube.isEmpty {
                        if youTubeFailed {
                            EmptyPage("Couldn't Load Videos", symbol: "wifi.exclamationmark", "Check your connection and try again.") {
                                Button("Try Again") { again() }.actionButtonStyle(prominent: .metubeRed)
                            }
                        } else {
                            EmptyPage("Nothing New Yet", symbol: "sparkles", "Check back once your channels have posted something new.")
                        }
                    } else if youTubeFailed {
                        // (Said rather than left out: there's more to this page than your own channels.)
                        HStack(spacing: 12) {
                            Label("Couldn't load more from YouTube.", systemImage: "wifi.exclamationmark").font(.callout).foregroundStyle(.muted)
                            Button("Try Again") { again() }.actionButtonStyle()
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(.horizontal, Layout.sidePadding).padding(.vertical, Layout.pagePadding)
        }
        .navigationTitle(title)
        .houseLights(.video(fromChannels?.first?.id ?? fromYouTube.first?.id))
        #if !os(tvOS)
        .namesItself()
        #endif
        .task { await load() }
        .reloadsOnRequest { await load(force: true) }
    }

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isCompact: Bool { sizeClass == .compact }
    #else
    private let isCompact = false
    #endif

    private var isForYou: Bool { if case .forYou = destination { true } else { false } }

    private var sectionTitle: String { isForYou ? "New from Your Channels" : "From Your Channels" }

    private var subtitle: String {
        switch destination {
        case .forYou: "New uploads picked by what you watch most"
        case .topic(let interest):
            interest.isWritten ? "Picked by what you watch, with Apple Intelligence" : "Picked by what you watch"
        }
    }

    /// Afresh, with the page saying so meanwhile.
    private func again() {
        fromChannels = nil
        youTubeFailed = false
        Task { await load(force: true) }
    }

    /// Both sections appear together, so the page never flashes "Nothing New" while YouTube answers.
    private func load(force: Bool = false) async {
        guard fromChannels == nil || force else { return }
        let watched = { (id: String) in Watched.isFinished(progress: progress[id], length: nil) }
        switch destination {
        case .forYou:
            fromChannels = await ForYou.picks(for: feed.videos, progress: progress, limit: 40)
        case .topic(let interest):
            let channels = Array(feed.videos.filter { interest.fits($0) && !watched($0.id) && $0.isShort != true }
                .sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
                .prefix(12))
            let shown = Set(channels.map(\.id))
            var more: [VideoSummary] = []
            var failed = false
            do {
                more = try await YouTubeEngine.shared.search(interest.searchQuery).videos
                    .filter { !shown.contains($0.id) && !watched($0.id) && $0.isShort != true }
            } catch {
                failed = true
            }
            guard !Task.isCancelled else { return }
            fromYouTube = more
            youTubeFailed = failed
            fromChannels = channels
        }
    }
}

#if !os(tvOS)
/// The head of a topic's page: its name, over its first picture on iPhone.
private struct TopicHead: View {
    let title: String
    let subtitle: String
    let picture: VideoSummary?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                #if os(macOS)
                .font(.system(size: 44, weight: .bold)).tracking(-1.2)
                #else
                .font(.system(.largeTitle, weight: .bold)).tracking(-0.8)
                #endif
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.subheadline).foregroundStyle(.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, picture == nil ? 0 : 150)
        .background(alignment: .top) {
            if let picture {
                Color.clear
                    .frame(height: 380)
                    .overlay {
                        RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(picture.id)/hq720.jpg"), maxPixels: 1200, fallback: URL(string: thumbnailURL(for: picture.id)), trimsBars: true) { Color.clear }
                            .scaledToFill()
                    }
                    .clipped()
                    .mask { LinearGradient(stops: [.init(color: .black.opacity(0.9), location: 0.35), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
                    .padding(.horizontal, -Layout.sidePadding)
                    .offset(y: -150)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// What a topic has from your own channels: a shelf to slide along on iPhone, larger pictures than the rest elsewhere.
private struct TopicShelf: View {
    let title: String
    let videos: [VideoSummary]
    let isCompact: Bool
    @Environment(\.watchProgress) private var progress

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).sectionTitle()
            if isCompact {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(videos) { VideoCard(video: $0, progress: progress[$0.id]).frame(width: 272) }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .shelfScrolling()
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: Layout.gridSpacing, alignment: .top)], alignment: .leading, spacing: 26) {
                    ForEach(videos) { VideoCard(video: $0, progress: progress[$0.id]) }
                }
            }
        }
    }
}
#endif

#if os(macOS)
/// The Mac's Browse page, from the sidebar (the Mac searches from the toolbar, so it has no empty
/// Search page to hold the tiles).
struct BrowseHome: View {
    @Environment(FeedModel.self) private var feed
    @Environment(\.watchProgress) private var progress
    private let model = BrowseModel.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if model.tiles.isEmpty, !model.isFinding {
                    if model.isLoaded {
                        EmptyPage("Nothing to Browse Yet", symbol: "square.grid.2x2", "Tiles appear here as you watch: new uploads for you, and the topics you like.")
                            .frame(maxWidth: .infinity, minHeight: 300)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                    }
                } else {
                    HStack(alignment: .lastTextBaseline, spacing: 18) {
                        Text("Browse").font(.system(size: 44, weight: .bold)).tracking(-1.2).accessibilityAddTraits(.isHeader)
                        Text("Your topics, from what you watch").font(.subheadline).foregroundStyle(.muted)
                    }
                    BrowseGrid()
                    PickForMeCard()
                }
            }
            .padding(.horizontal, Layout.sidePadding).padding(.top, 14).padding(.bottom, Layout.pagePadding)
        }
        .navigationTitle("Browse")
        .houseLights(.video(model.tiles.first?.artwork?.id))
        .namesItself(!model.tiles.isEmpty)
        .task(id: feed.contents) { await model.refresh(feed: feed.videos, progress: progress) }
    }
}
#endif
