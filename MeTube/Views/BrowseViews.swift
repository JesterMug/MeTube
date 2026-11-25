import SwiftUI

/// Where a browse tile on the Search page leads.
enum BrowseDestination: Hashable {
    /// The best new uploads from your channels (`ForYou`).
    case forYou
    /// One of your interests: new uploads about it from your channels, then more from YouTube.
    case topic(name: String, keywords: [String], isWritten: Bool)
}

/// The Search page before you search, as in Apple Music: big tiles to browse, picked from what you
/// watch. Worked out on the device; Apple Intelligence names the interests when it can.
@MainActor @Observable
final class BrowseModel {
    static let shared = BrowseModel()

    struct Tile: Identifiable, Hashable {
        let destination: BrowseDestination
        let title: String
        /// Its artwork: a video that fits the tile.
        let artwork: VideoSummary?
        let color: Color
        var id: String { title }
    }

    private(set) var tiles: [Tile] = []
    private(set) var isLoaded = false
    private var builtFor: (profile: String, feed: Int)?
    private var builtAt = Date.distantPast
    /// Interests are found again every few days; a few hours' old tiles are rebuilt so they follow.
    private static let maxAge: TimeInterval = 4 * 3600
    private var profileShown: String?
    /// Bumped per refresh, so a slower earlier one never replaces a newer result.
    private var generation = 0

    /// Rebuilds when the profile or the feed has changed since the last time.
    func refresh(feed: [VideoSummary], progress: [String: Double]) async {
        let key = (Profiles.currentId, feed.count)
        if let builtFor, builtFor == key, Date.now.timeIntervalSince(builtAt) < Self.maxAge { return }
        // Another profile: its tiles must never show the previous profile's.
        if profileShown != key.0 {
            tiles = []
            isLoaded = false
            profileShown = key.0
        }
        generation += 1
        let mine = generation
        let taste = await LibraryMaintenance(modelContainer: LibraryStore.shared).taste(profile: key.0)
        let interests = await Interests.current(for: taste)
        guard mine == generation, key.0 == Profiles.currentId else { return }
        let picks = ForYou.rank(feed, taste: taste, interests: interests, limit: 40).filter { (progress[$0.video.id] ?? 0) < 0.9 }

        var tiles: [Tile] = []
        if picks.count >= 3 {
            tiles.append(Tile(destination: .forYou, title: "For You", artwork: picks.first?.video, color: Self.palette[0]))
        }
        var usedArt = Set(tiles.compactMap(\.artwork?.id))
        var usedNames = Set(tiles.map { $0.title.lowercased() })
        for interest in interests where usedNames.insert(interest.name.lowercased()).inserted {
            guard tiles.count < 10 else { break }
            let fits = { (video: VideoSummary) in !Set(TitleWords.of(video.title)).isDisjoint(with: interest.keywords) }
            // Artwork: something new about it, else something you watched about it.
            let art = feed.first { fits($0) && !usedArt.contains($0.id) } ?? taste.recentVideos.first { fits($0) && !usedArt.contains($0.id) }
            if let art { usedArt.insert(art.id) }
            tiles.append(Tile(destination: .topic(name: interest.name, keywords: interest.keywords, isWritten: interest.isWritten),
                              title: interest.name, artwork: art, color: Self.palette[(tiles.count) % Self.palette.count]))
        }
        builtFor = key
        builtAt = .now
        withAnimation(.smooth(duration: 0.35)) {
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

/// The grid of browse tiles.
struct BrowseGrid: View {
    private let model = BrowseModel.shared

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.minimum), spacing: Self.spacing)], spacing: Self.spacing) {
            ForEach(model.tiles) { tile in
                NavigationLink(value: Route.browse(tile.destination)) { BrowseTileView(tile: tile) }
                    #if os(tvOS)
                    .buttonStyle(.card)
                    #else
                    .buttonStyle(.plain)
                    .hoverLift()
                    #endif
            }
        }
    }

    #if os(tvOS)
    private static let minimum: CGFloat = 400
    private static let spacing: CGFloat = 48
    #elseif os(macOS)
    private static let minimum: CGFloat = 230
    private static let spacing: CGFloat = 18
    #else
    private static let minimum: CGFloat = 160
    private static let spacing: CGFloat = 14
    #endif
}

/// A tile: the artwork in one colour (Apple Music's duotone), its name over the bottom.
struct BrowseTileView: View {
    let tile: BrowseModel.Tile

    var body: some View {
        // The shape sets the size; the artwork fills it without ever widening the tile.
        Color.clear
            .aspectRatio(1.6, contentMode: .fit)
            .overlay {
                ZStack {
                    tile.color
                    if let artwork = tile.artwork {
                        // The picture's light and shade, in the tile's colour.
                        RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(artwork.id)/hq720.jpg"), maxPixels: 640,
                                    fallback: URL(string: thumbnailURL(for: artwork.id))) { Color.clear }
                            .blendMode(.luminosity)
                            .opacity(0.9)
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
                }
                .compositingGroup()
            }
            .overlay(alignment: .bottomLeading) {
                Text(tile.title)
                    .font(Self.titleFont)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                    .padding(Self.padding)
            }
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .contentShape(.rect(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tile.title)
            .accessibilityAddTraits(.isButton)
    }

    #if os(tvOS)
    private static let titleFont = Font.title2.weight(.bold)
    private static let padding: CGFloat = 22
    #else
    private static let titleFont = Font.system(size: 20, weight: .bold)
    private static let padding: CGFloat = 14
    #endif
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
        case .topic(let name, _, _): name
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                #if os(macOS)
                MacPageHeader(title: title, subtitle: subtitle)
                #else
                Text(subtitle).foregroundStyle(.muted)
                #endif
                if let fromChannels {
                    if !fromChannels.isEmpty {
                        VideoSection(title: sectionTitle, videos: fromChannels)
                    }
                    if !fromYouTube.isEmpty {
                        VideoSection(title: "More on YouTube", videos: fromYouTube)
                    }
                    if fromChannels.isEmpty && fromYouTube.isEmpty {
                        if youTubeFailed {
                            ContentUnavailableView {
                                Label("Couldn't Load Videos", systemImage: "wifi.exclamationmark")
                            } description: {
                                Text("Check your connection and try again.")
                            } actions: {
                                Button("Try Again") { Task { await load(force: true) } }
                            }
                        } else {
                            ContentUnavailableView("Nothing New Yet", systemImage: "sparkles",
                                                   description: Text("Check back once your channels have posted something new."))
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(Layout.pagePadding)
        }
        #if os(macOS)
        .scrollAwayTitle()
        #endif
        .navigationTitle(title)
        .task { await load() }
    }

    private var isForYou: Bool { if case .forYou = destination { true } else { false } }

    private var sectionTitle: String { isForYou ? "New from Your Channels" : "From Your Channels" }

    private var subtitle: String {
        switch destination {
        case .forYou: "New uploads picked by what you watch most"
        case .topic(_, _, let isWritten):
            isWritten ? "Picked by what you watch, with Apple Intelligence" : "Picked by what you watch"
        }
    }

    /// Both sections appear together, so the page never flashes "Nothing New" while YouTube answers.
    private func load(force: Bool = false) async {
        guard fromChannels == nil || force else { return }
        let watched = { (id: String) in (progress[id] ?? 0) >= 0.9 }
        switch destination {
        case .forYou:
            fromChannels = await ForYou.picks(for: feed.videos, progress: progress, limit: 40).map(\.video)
        case .topic(let name, let keywords, _):
            let fits = { (video: VideoSummary) in !Set(TitleWords.of(video.title)).isDisjoint(with: keywords) }
            let channels = Array(feed.videos.filter { fits($0) && !watched($0.id) && $0.isShort != true }
                .sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
                .prefix(12))
            let shown = Set(channels.map(\.id))
            var more: [VideoSummary] = []
            var failed = false
            do {
                more = try await YouTubeEngine.shared.search(name).videos.filter { !shown.contains($0.id) && !watched($0.id) }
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
                MacPageHeader(title: "Browse", subtitle: "Picked by what you watch")
                if model.tiles.isEmpty {
                    if model.isLoaded {
                        ContentUnavailableView("Nothing to Browse Yet", systemImage: "square.grid.2x2",
                                               description: Text("Tiles appear here as you watch: new uploads for you, and the topics you like."))
                            .frame(maxWidth: .infinity, minHeight: 300)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                    }
                } else {
                    BrowseGrid()
                }
            }
            .padding(Layout.pagePadding)
        }
        .scrollAwayTitle()
        .navigationTitle("Browse")
        .task(id: feed.videos.count) { await model.refresh(feed: feed.videos, progress: progress) }
    }
}
#endif
