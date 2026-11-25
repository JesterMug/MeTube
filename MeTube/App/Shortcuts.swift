import AppIntents
import SwiftData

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
        let context = LibraryStore.shared.mainContext
        return identifiers.compactMap { context.knownSummary(for: $0).map(VideoEntity.init) }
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
            + context.items(in: Playlist.watchLaterId).prefix(12).map(\.summary)
        var seen = Set<String>()
        return summaries.filter { seen.insert($0.id).inserted }.map(VideoEntity.init)
    }
}

enum ShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case notAVideoLink

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notAVideoLink: "That isn't a link to a YouTube video."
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

    @Parameter(title: "Shuffle", default: false)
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

struct PlayLikedIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Liked Videos"
    static let description = IntentDescription("Plays the videos you've liked.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Shuffle", default: false)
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

    @Parameter(title: "Search For", requestValueDialog: "What do you want to watch?")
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

    @Parameter(title: "Video")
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

    @Parameter(title: "Link")
    var link: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$link) in KoTube")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let id = DeepLink.youTubeVideoId(in: link.absoluteString) else { throw ShortcutError.notAVideoLink }
        DeepLinkRouter.shared.open(.video(id: id, title: nil))
        return .result()
    }
}

struct SetSleepTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Sleep Timer"
    static let description = IntentDescription("Stops playback in KoTube after a number of minutes.")

    @Parameter(title: "Minutes", default: 30, inclusiveRange: (1, 240), requestValueDialog: "For how many minutes?")
    var minutes: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Stop playing after \(\.$minutes) minutes")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        SleepTimer.shared.set(.minutes(minutes))
        return .result(dialog: "KoTube will stop playing in \(minutes) minutes.")
    }
}

/// The phrases Siri knows without any setup, and the actions shown for KoTube in Shortcuts and Spotlight.
struct KoTubeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueWatchingIntent(),
                    phrases: ["Continue watching in \(.applicationName)", "Resume \(.applicationName)"],
                    shortTitle: "Continue Watching", systemImageName: "play.circle")
        AppShortcut(intent: PlayWatchLaterIntent(),
                    phrases: ["Play Watch Later in \(.applicationName)", "Play my Watch Later in \(.applicationName)"],
                    shortTitle: "Play Watch Later", systemImageName: "clock")
        AppShortcut(intent: PlayLikedIntent(),
                    phrases: ["Play my liked videos in \(.applicationName)", "Play liked videos in \(.applicationName)"],
                    shortTitle: "Play Liked Videos", systemImageName: "hand.thumbsup")
        AppShortcut(intent: SearchVideosIntent(),
                    phrases: ["Search \(.applicationName)", "Search for videos in \(.applicationName)"],
                    shortTitle: "Search", systemImageName: "magnifyingglass")
        AppShortcut(intent: SetSleepTimerIntent(),
                    phrases: ["Set a sleep timer in \(.applicationName)", "Start a \(.applicationName) sleep timer"],
                    shortTitle: "Sleep Timer", systemImageName: "moon.zzz")
    }

    static let shortcutTileColor: ShortcutTileColor = .red
}
