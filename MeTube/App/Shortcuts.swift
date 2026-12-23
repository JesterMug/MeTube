import AppIntents
import SwiftData
import SwiftUI

// Siri, Spotlight and the Shortcuts app: KoTube's actions. Each one opens the app and hands the request to
// the root view through `DeepLinkRouter`, the same path the widgets' links take.

/// A video from your library (history, Watch Later, Liked, your playlists), for "Play Video".
struct VideoEntity: AppEntity {
    let id: String
    let title: String
    let author: String?

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Video"
    static let defaultQuery = VideoEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: author.map { "\($0)" },
                              image: URL(string: thumbnailURL(for: id)).map { .init(url: $0) })
    }

    init(_ summary: VideoSummary) {
        id = summary.id
        title = summary.title
        author = summary.author
    }
}

struct VideoEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [VideoEntity] {
        // (From the feed or a search too, not only what's kept in the library.)
        var found: [VideoEntity] = []
        for id in identifiers { if let video = await SiriSearch.video(id) { found.append(VideoEntity(video)) } }
        return found
    }

    /// Titles and channels across history and every playlist.
    @MainActor
    func entities(matching string: String) async throws -> [VideoEntity] {
        let context = LibraryStore.shared.mainContext
        let profile = Profiles.currentId
        var history = FetchDescriptor<WatchRecord>(
            predicate: #Predicate { $0.profileId == profile && $0.title.localizedStandardContains(string) },
            sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        history.fetchLimit = 30
        var listed = FetchDescriptor<PlaylistItem>(
            predicate: #Predicate { $0.profileId == profile && $0.title.localizedStandardContains(string) },
            sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        listed.fetchLimit = 30
        let summaries = ((try? context.fetch(history)) ?? []).map(\.summary) + ((try? context.fetch(listed)) ?? []).map(\.summary)
        var seen = Set<String>()
        return summaries.filter { seen.insert($0.id).inserted }.map(VideoEntity.init)
    }

    /// Offered before you type: what you're part-way through, then Watch Later.
    @MainActor
    func suggestedEntities() async throws -> [VideoEntity] {
        let context = LibraryStore.shared.mainContext
        let summaries = context.inProgressRecords(limit: 8).map(\.summary)
            + context.items(in: Playlist.watchLaterId, limit: 12).map(\.summary)
        var seen = Set<String>()
        return summaries.filter { seen.insert($0.id).inserted }.map(VideoEntity.init)
    }
}

enum ShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case notAVideoLink
    case nothingPlaying
    case profileGone

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notAVideoLink: "That isn't a link to a YouTube video."
        case .nothingPlaying: "Nothing is playing in KoTube."
        case .profileGone: "That profile isn't in KoTube any more."
        }
    }
}

struct ContinueWatchingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Watching"
    static let description = IntentDescription("Resumes the video you were watching most recently.")
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(.continueWatching)
        return .result()
    }
}

struct PlayWatchLaterIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Watch Later"
    static let description = IntentDescription("Plays Watch Later from the newest video.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Shuffle", description: "True to play in a random order, false to play from the newest.", default: false)
    var shuffle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play Watch Later") { \.$shuffle }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(.watchLater(shuffled: shuffle))
        return .result()
    }
}

struct PickForMeIntent: AppIntent {
    static let title: LocalizedStringResource = "Pick for Me"
    static let description = IntentDescription("Chooses something from Watch Later that fits the time you have.")
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(.pickForMe)
        return .result()
    }
}

struct PlayLikedIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Liked Videos"
    static let description = IntentDescription("Plays the videos you've liked.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Shuffle", description: "True to play in a random order, false to play from the newest.", default: false)
    var shuffle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play Liked Videos") { \.$shuffle }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(.liked(shuffled: shuffle))
        return .result()
    }
}

struct SearchVideosIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Videos"
    static let description = IntentDescription("Searches YouTube in KoTube.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Search For", description: "The words to search YouTube for.", requestValueDialog: "What do you want to watch?")
    var query: String

    static var parameterSummary: some ParameterSummary {
        Summary("Search for \(\.$query)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(.search(query))
        return .result()
    }
}

struct PlayVideoIntent: OpenIntent {
    static let title: LocalizedStringResource = "Play Video"
    static let description = IntentDescription("Plays a video from your history or playlists.")

    @Parameter(title: "Video", description: "A video from your history or playlists.")
    var target: VideoEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(.video(id: target.id, title: target.title))
        return .result()
    }
}

struct OpenYouTubeLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Open YouTube Link"
    static let description = IntentDescription("Plays a YouTube video link in KoTube instead of the browser.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Link", description: "A link to a YouTube video, such as one from youtube.com or youtu.be.")
    var link: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$link) in KoTube")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let id = DeepLink.youTubeVideoId(in: link.absoluteString) else { throw ShortcutError.notAVideoLink }
        DeepLinkRouter.shared.open(.video(id: id, title: nil, at: DeepLink.startTime(in: link.absoluteString)))
        return .result()
    }
}

struct SetSleepTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Sleep Timer"
    static let description = IntentDescription("Stops playback in KoTube after a number of minutes.")

    @Parameter(title: "Minutes", description: "How many minutes from now playing should stop.", default: 30, inclusiveRange: (1, 240), requestValueDialog: "For how many minutes?")
    var minutes: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Stop playing after \(\.$minutes) minutes")
    }

    @MainActor private var said: IntentDialog {
        // Set either way (a shortcut may set it and then start a playlist), and said as it is.
        NowPlaying.shared.playing == nil ? "Nothing is playing yet. Whatever plays will stop \(minutes) minutes from now."
            : "KoTube will stop playing in \(minutes) minutes."
    }

    #if os(tvOS)
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        SleepTimer.shared.set(.minutes(minutes))
        return .result(dialog: said)
    }
    #else
    /// With a card that counts down, and can add time or turn it off.
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        SleepTimer.shared.set(.minutes(minutes))
        return .result(dialog: said, snippetIntent: SleepTimerCardIntent())
    }
    #endif
}

// MARK: - Things Siri can name

/// One of your playlists (Watch Later and Liked Videos included).
struct PlaylistEntity: AppEntity {
    let id: String
    let name: String
    let count: Int

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static let defaultQuery = PlaylistEntityQuery()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(videoCount(count))") }
}

struct PlaylistEntityQuery: EntityStringQuery {
    @MainActor private func all() -> [PlaylistEntity] {
        let context = LibraryStore.shared.mainContext
        let profile = Profiles.currentId
        let lists = (try? context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.profileId == profile }, sortBy: [SortDescriptor(\.name)]))) ?? []
        let builtIn = [Playlist.watchLaterId, Playlist.likedId].filter { id in !lists.contains { $0.playlistId == id } }
        // Names and counts only: a playlist's videos aren't loaded to say how many there are.
        func count(_ id: String) -> Int {
            (try? context.fetchCount(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == id && $0.profileId == profile }))) ?? 0
        }
        let named = lists.map { PlaylistEntity(id: $0.playlistId, name: $0.isBuiltIn ? ($0.playlistId == Playlist.watchLaterId ? "Watch Later" : "Liked Videos") : $0.name, count: count($0.playlistId)) }
        // Playlists shared with other people, for this profile: they play and open by name as well.
        let shared = SharedPlaylists.shared.shown.map { PlaylistEntity(id: $0.id, name: $0.name, count: $0.items.count) }
        return named + builtIn.map { PlaylistEntity(id: $0, name: $0 == Playlist.watchLaterId ? "Watch Later" : "Liked Videos", count: count($0)) } + shared
    }

    @MainActor func entities(for identifiers: [String]) async throws -> [PlaylistEntity] { all().filter { identifiers.contains($0.id) } }
    @MainActor func entities(matching string: String) async throws -> [PlaylistEntity] { all().filter { $0.name.localizedStandardContains(string) } }
    @MainActor func suggestedEntities() async throws -> [PlaylistEntity] { all() }
}

/// A playlist shared with other people says so, so the system can ask before a change that they would see.
extension PlaylistEntity: OwnershipProvidingEntity {
    var ownership: EntityOwnership { id.hasPrefix(SharedPlaylist.idPrefix) ? .shared : [] }
}

// A video's, a playlist's and a channel's ID is the same on every device of yours (YouTube's own, or
// one iCloud carries), so something named on one device means the same thing on another.
extension VideoEntity: SyncableEntity {}
extension PlaylistEntity: SyncableEntity {}
extension ChannelEntity: SyncableEntity {}

/// A channel you're subscribed to.
struct ChannelEntity: AppEntity {
    let id: String
    let name: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Channel"
    static let defaultQuery = ChannelEntityQuery()
    /// Channel names are often run together ("PixelHarbor"): the way it's said ("Pixel Harbor") is
    /// offered too, so Siri can match what it hears.
    var displayRepresentation: DisplayRepresentation {
        let spoken = name.replacing(/([a-z0-9])([A-Z])/) { "\($0.1) \($0.2)" }
        return spoken == name ? DisplayRepresentation(title: "\(name)")
            : DisplayRepresentation(title: "\(name)", synonyms: ["\(spoken)"])
    }
}

struct ChannelEntityQuery: EntityStringQuery {
    @MainActor private func all() -> [ChannelEntity] {
        let profile = Profiles.currentId
        let subscriptions = (try? LibraryStore.shared.mainContext.fetch(
            FetchDescriptor<Subscription>(predicate: #Predicate { $0.profileId == profile }, sortBy: [SortDescriptor(\.name)]))) ?? []
        return subscriptions.map { ChannelEntity(id: $0.channelId, name: $0.name) }
    }

    @MainActor func entities(for identifiers: [String]) async throws -> [ChannelEntity] { all().filter { identifiers.contains($0.id) } }
    @MainActor func entities(matching string: String) async throws -> [ChannelEntity] {
        // Heard with spaces, written without (or the other way round): compared with neither.
        let heard = string.filter { !$0.isWhitespace }
        return all().filter { $0.name.localizedStandardContains(string) || $0.name.filter { !$0.isWhitespace }.localizedStandardContains(heard) }
    }
    @MainActor func suggestedEntities() async throws -> [ChannelEntity] { Array(all().prefix(30)) }
}

/// One of the app's profiles.
struct ProfileEntity: AppEntity {
    let id: String
    let name: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Profile"
    static let defaultQuery = ProfileEntityQuery()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ProfileEntityQuery: EntityStringQuery {
    /// The main profile's ID is empty, which an entity's can't be.
    static let mainKey = "main"
    @MainActor private func all() -> [ProfileEntity] {
        LibraryStore.shared.mainContext.profiles().map { ProfileEntity(id: $0.profileId.isEmpty ? Self.mainKey : $0.profileId, name: $0.name) }
    }

    @MainActor func entities(for identifiers: [String]) async throws -> [ProfileEntity] { all().filter { identifiers.contains($0.id) } }
    @MainActor func entities(matching string: String) async throws -> [ProfileEntity] { all().filter { $0.name.localizedStandardContains(string) } }
    @MainActor func suggestedEntities() async throws -> [ProfileEntity] { all() }
}

/// A stretch of time to ask about.
enum WatchPeriod: String, AppEnum {
    case today, thisWeek, thisMonth, thisYear

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Period"
    static let caseDisplayRepresentations: [WatchPeriod: DisplayRepresentation] = [
        .today: "Today", .thisWeek: "This Week", .thisMonth: "This Month", .thisYear: "This Year",
    ]

    var start: Date {
        let calendar = Calendar.current
        let component: Calendar.Component = switch self {
        case .today: .day
        case .thisWeek: .weekOfYear
        case .thisMonth: .month
        case .thisYear: .year
        }
        return calendar.dateInterval(of: component, for: .now)?.start ?? calendar.startOfDay(for: .now)
    }

    var phrase: String {
        switch self {
        case .today: "today"
        case .thisWeek: "this week"
        case .thisMonth: "this month"
        case .thisYear: "this year"
        }
    }
}

// MARK: - More actions

struct PlayPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Playlist"
    static let description = IntentDescription("Plays one of your playlists from the top.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Playlist", description: "One of your playlists. Watch Later and Liked Videos are playlists too.") var playlist: PlaylistEntity
    @Parameter(title: "Shuffle", description: "True to play in a random order, false to play from the top.", default: false) var shuffle: Bool

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$playlist)") { \.$shuffle } }

    @MainActor func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(.playlist(id: playlist.id, shuffled: shuffle))
        return .result()
    }
}

/// Opens a channel's page: by name from Siri and Shortcuts, and when a channel found in Spotlight is tapped
/// (which is what makes it the system's "open" intent, with its parameter named `target`).
struct OpenChannelIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Channel"
    static let description = IntentDescription("Opens one of the channels you follow.")

    @Parameter(title: "Channel", description: "One of the channels you follow.") var target: ChannelEntity

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

    @MainActor func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(.channel(id: target.id, name: target.name))
        return .result()
    }
}

struct OpenRecapIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Recap"
    static let description = IntentDescription("Opens your Recap: what you watched, looked back on.")
    static let supportedModes: IntentModes = .foreground

    @MainActor func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(.recap)
        return .result()
    }
}

/// The video that's playing, in KoTube's player or YouTube's, for the actions about "this video".
@MainActor func playingVideo() throws -> (player: any VideoTransport, summary: VideoSummary) {
    guard let player = NowPlaying.shared.playing else { throw ShortcutError.nothingPlaying }
    if let known = LibraryStore.shared.mainContext.knownSummary(for: player.videoId) { return (player, known) }
    if let model = NowPlaying.shared.model, model.summary.id == player.videoId { return (player, model.shareSummary) }
    let details = (player as? PlaybackSession)?.details
    return (player, VideoSummary(id: player.videoId, title: details?.title ?? "", author: details?.author, channelId: details?.channelId, duration: nil,
                                 thumbnail: thumbnailURL(for: player.videoId), views: nil, published: nil))
}

struct WhatIsPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "What's Playing"
    /// Says or changes something of the library: not from a locked device.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let description = IntentDescription("Says which video is playing in KoTube.")

    #if os(tvOS)
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let playing = try playingVideo()
        let by = playing.summary.author.map { " by \($0)" } ?? ""
        let place = playing.player.duration.map { "\(formatDuration(Int(playing.player.currentPosition))) of \(formatDuration(Int($0)))" }
        return .result(dialog: "\(playing.summary.title)\(by).",
                       view: SiriCard(symbol: "play.tv.fill", headline: playing.summary.title, detail: playing.summary.author, footnote: place))
    }
    #else
    /// With a card that has Play, Next and Like on it, and shows the change after each.
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        let playing = try playingVideo()
        let by = playing.summary.author.map { " by \($0)" } ?? ""
        return .result(dialog: "\(playing.summary.title)\(by).", snippetIntent: NowPlayingCardIntent())
    }
    #endif
}

struct SaveCurrentVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Playing Video to Watch Later"
    /// Says or changes something of the library: not from a locked device.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let description = IntentDescription("Saves the video that's playing to Watch Later.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let playing = try playingVideo()
        let context = LibraryStore.shared.mainContext
        if !context.contains(playing.summary.id, in: Playlist.watchLaterId) { context.toggleWatchLater(playing.summary) }
        return .result(dialog: "Added to Watch Later.")
    }
}

struct LikeCurrentVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Like Playing Video"
    /// Says or changes something of the library: not from a locked device.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let description = IntentDescription("Adds the video that's playing to your Liked Videos.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let playing = try playingVideo()
        let context = LibraryStore.shared.mainContext
        if !context.isLiked(playing.summary.id) { context.toggleLike(playing.summary) }
        return .result(dialog: "Liked.")
    }
}

struct PlayPauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Pauses the video in KoTube, or carries on playing it.")

    @MainActor func perform() async throws -> some IntentResult {
        try playingVideo().player.togglePlayPause()
        return .result()
    }
}

struct SkipIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip Forward or Back"
    static let description = IntentDescription("Moves the playing video forward (or, with a negative number, back) by some seconds.")

    @Parameter(title: "Seconds", description: "How far to move, in seconds. A positive number goes forward and a negative number goes back.", default: 30, inclusiveRange: (-3600, 3600)) var seconds: Int

    static var parameterSummary: some ParameterSummary { Summary("Skip \(\.$seconds) seconds") }

    @MainActor func perform() async throws -> some IntentResult {
        try playingVideo().player.skip(by: Double(seconds))
        return .result()
    }
}

struct SetSpeedIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Playback Speed"
    static let description = IntentDescription("Changes how fast the playing video plays.")

    @Parameter(title: "Speed", description: "How fast to play. 1 is normal speed, 2 is twice as fast and 0.5 is half speed.", default: 1, inclusiveRange: (0.25, 3)) var speed: Double

    static var parameterSummary: some ParameterSummary { Summary("Play at \(\.$speed)×") }

    @MainActor func perform() async throws -> some IntentResult {
        try playingVideo().player.setSpeed(speed)
        return .result()
    }
}

struct WatchTimeIntent: AppIntent {
    static let title: LocalizedStringResource = "How Much Have I Watched"
    /// Says or changes something of the library: not from a locked device.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let description = IntentDescription("Says how long you've watched in KoTube today, this week, this month or this year.")

    @Parameter(title: "Period", description: "The stretch of time to add up.", default: .today) var period: WatchPeriod

    static var parameterSummary: some ParameterSummary { Summary("How much I watched \(\.$period)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Double> & ShowsSnippetView {
        // Read on the background worker: a year's viewings is thousands of rows.
        let worker = await LibraryMaintenance.background()
        let (seconds, videos) = await worker.watchTime(profile: Profiles.currentId, since: period.start)
        let days = await worker.watchDays(profile: Profiles.currentId)
        let time = seconds >= 60 ? RecapFormat.duration(seconds) : "under a minute"
        let dialog: IntentDialog = videos == 0 ? "Nothing yet \(period.phrase)." : "\(time) \(period.phrase), across \(videoCount(videos))."
        return .result(value: seconds / 60, dialog: dialog,
                       view: WatchTimeCard(headline: videos == 0 ? "Nothing yet" : time, detail: "Watched \(period.phrase)",
                                           footnote: videos == 0 ? nil : videoCount(videos), days: days))
    }
}

struct SwitchProfileIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Profile"
    static let description = IntentDescription("Changes whose library KoTube is showing.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Profile", description: "One of the profiles set up in KoTube.") var profile: ProfileEntity

    static var parameterSummary: some ParameterSummary { Summary("Switch to \(\.$profile)") }

    @MainActor func perform() async throws -> some IntentResult {
        let id = profile.id == ProfileEntityQuery.mainKey ? Profiles.mainId : profile.id
        // A saved shortcut can outlive the profile it names.
        guard LibraryStore.shared.mainContext.profiles().contains(where: { $0.profileId == id }) else { throw ShortcutError.profileGone }
        ProfileState.shared.switchTo(id)
        return .result()
    }
}

/// The phrases Siri knows without any setup, and the actions shown for KoTube in Shortcuts and Spotlight.
struct KoTubeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueWatchingIntent(),
                    phrases: ["Continue watching in \(.applicationName)", "Resume \(.applicationName)", "Continue watching on \(.applicationName)"],
                    shortTitle: "Continue Watching", systemImageName: "play.circle")
        AppShortcut(intent: PlayWatchLaterIntent(),
                    phrases: ["Play Watch Later in \(.applicationName)", "Play my Watch Later in \(.applicationName)", "Play Watch Later on \(.applicationName)", "Play my Watch Later on \(.applicationName)"],
                    shortTitle: "Play Watch Later", systemImageName: "clock")
        AppShortcut(intent: PlayLikedIntent(),
                    phrases: ["Play my liked videos in \(.applicationName)", "Play liked videos in \(.applicationName)", "Play my liked videos on \(.applicationName)", "Play liked videos on \(.applicationName)"],
                    shortTitle: "Play Liked Videos", systemImageName: "hand.thumbsup")
        AppShortcut(intent: SearchVideosIntent(),
                    phrases: ["Search \(.applicationName)", "Search for videos in \(.applicationName)", "Search for videos on \(.applicationName)"],
                    shortTitle: "Search", systemImageName: "magnifyingglass")
        AppShortcut(intent: PlayPlaylistIntent(),
                    phrases: ["Play \(\.$playlist) in \(.applicationName)", "Play my \(\.$playlist) playlist in \(.applicationName)", "Play \(\.$playlist) on \(.applicationName)", "Play my \(\.$playlist) playlist on \(.applicationName)"],
                    shortTitle: "Play Playlist", systemImageName: "list.and.film")
        AppShortcut(intent: OpenChannelIntent(),
                    phrases: ["Show \(\.$target) in \(.applicationName)", "Go to \(\.$target) in \(.applicationName)",
                              "\(\.$target) channel in \(.applicationName)", "Open \(\.$target) in \(.applicationName)", "Show \(\.$target) on \(.applicationName)", "Go to \(\.$target) on \(.applicationName)",
                              "\(\.$target) channel on \(.applicationName)", "Open \(\.$target) on \(.applicationName)"],
                    shortTitle: "Open Channel", systemImageName: "person.crop.rectangle")
        AppShortcut(intent: WatchTimeIntent(),
                    phrases: ["How much have I watched in \(.applicationName)", "How much did I watch \(\.$period) in \(.applicationName)", "How much have I watched on \(.applicationName)", "How much did I watch \(\.$period) on \(.applicationName)"],
                    shortTitle: "Watch Time", systemImageName: "clock.arrow.circlepath")
        AppShortcut(intent: WhatIsPlayingIntent(),
                    phrases: ["What's playing in \(.applicationName)", "What am I watching in \(.applicationName)", "What's playing on \(.applicationName)", "What am I watching on \(.applicationName)"],
                    shortTitle: "What's Playing", systemImageName: "play.tv")
        AppShortcut(intent: SaveCurrentVideoIntent(),
                    phrases: ["Add this to Watch Later in \(.applicationName)", "Save this video in \(.applicationName)", "Add this to Watch Later on \(.applicationName)", "Save this video on \(.applicationName)"],
                    shortTitle: "Save to Watch Later", systemImageName: "clock.badge.checkmark")
        AppShortcut(intent: SetSleepTimerIntent(),
                    phrases: ["Set a sleep timer in \(.applicationName)", "Start a \(.applicationName) sleep timer", "Set a sleep timer on \(.applicationName)"],
                    shortTitle: "Sleep Timer", systemImageName: "moon.zzz")
    }

    static let shortcutTileColor: ShortcutTileColor = .red

    /// Siri learns the names it can be asked for (playlists, channels) when told they've changed:
    /// at launch, and at most every half minute after the library saves.
    @MainActor private static var namesUpdated: ContinuousClock.Instant?
    @MainActor static func namesMayHaveChanged() {
        guard SiriContext.talksToSystem else { return }
        if let last = namesUpdated, ContinuousClock.now - last < .seconds(30) { return }
        namesUpdated = .now
        updateAppShortcutParameters()
    }
}

extension LibraryMaintenance {
    /// Time watched since a date, and how many different videos that was.
    func watchTime(profile: String, since start: Date) -> (seconds: Double, videos: Int) {
        var descriptor = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile && $0.startedAt >= start })
        descriptor.propertiesToFetch = [\.sessionId, \.videoId, \.seconds, \.kind]
        let unique = LibraryMaintenance.counted((try? modelContext.fetch(descriptor)) ?? [])
        return (unique.reduce(0) { $0 + max(0, $1.seconds) }, Set(unique.map(\.videoId)).count)
    }
}

extension LibraryMaintenance {
    /// Time watched on each of the last seven days, oldest first, today last.
    func watchDays(profile: String, now: Date = .now) -> [(day: Date, seconds: Double)] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -6, to: today) else { return [] }
        var descriptor = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile && $0.startedAt >= start })
        descriptor.propertiesToFetch = [\.sessionId, \.videoId, \.seconds, \.kind, \.startedAt]
        var totals: [Date: Double] = [:]
        for session in LibraryMaintenance.counted((try? modelContext.fetch(descriptor)) ?? []) {
            totals[calendar.startOfDay(for: session.startedAt), default: 0] += max(0, session.seconds)
        }
        return (0..<7).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: start).map(calendar.startOfDay(for:)).map { (day: $0, seconds: totals[$0] ?? 0) }
        }
    }
}

/// The watch time answer's card: the total, and a bar for each of the last seven days.
struct WatchTimeCard: View {
    let headline: String
    let detail: String
    var footnote: String? = nil
    let days: [(day: Date, seconds: Double)]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SiriCard(symbol: "clock.arrow.circlepath", headline: headline, detail: detail, footnote: footnote)
            let most = days.map(\.seconds).max() ?? 0
            if most >= 60 {
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(days, id: \.day) { day in
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(Color(red: 1.0, green: 0.27, blue: 0.23).opacity(day.seconds > 0 ? 1 : 0.2))
                                .frame(height: max(3, 44 * day.seconds / most))
                            Text(day.day, format: .dateTime.weekday(.narrow)).font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(day.day, format: .dateTime.weekday(.wide)))
                        .accessibilityValue(day.seconds >= 60 ? RecapFormat.duration(day.seconds) : "Nothing")
                    }
                }
                .frame(height: 64, alignment: .bottom)
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("The last seven days")
            }
        }
    }
}

/// The card Siri and Shortcuts show with an answer: a symbol, the answer large, and a line or two
/// beneath. Plain system styling, so it sits right in whatever is showing it.
struct SiriCard: View {
    let symbol: String
    let headline: String
    var detail: String? = nil
    var footnote: String? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(Color(red: 1.0, green: 0.27, blue: 0.23), in: .rect(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(headline).font(.headline).lineLimit(2)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                if let footnote { Text(footnote).font(.footnote.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
    }
}
