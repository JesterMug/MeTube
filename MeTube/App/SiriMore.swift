// More of what Siri can do with KoTube (iOS, iPadOS and macOS):
//
// - Cards that stay live: what's playing, what's up next and the sleep timer, each with buttons that act
//   and a card that redraws afterwards.
// - "Undo that" after a change to the library.
// - A whole playlist downloaded in the background, with its progress shown by the system.
// - What the camera or a screenshot shows, looked up among your videos.
// - What's playing offered to the system as something to play again.
#if os(iOS) || os(macOS)
import AppIntents
import Foundation
import SwiftData
import SwiftUI
#if canImport(VisualIntelligence)
import VisualIntelligence
#endif

// MARK: - Undo

/// Holds what "undo that" takes back. The system keeps the undo manager, and this is what it calls.
@MainActor
final class SiriUndo {
    static let shared = SiriUndo()

    /// (The manager is only asked for when Siri is really there: not while the app checks itself.)
    func register(with manager: @autoclosure () -> UndoManager?, named name: String, _ undo: @escaping @MainActor () -> Void) {
        guard SiriContext.talksToSystem, let manager = manager() else { return }
        // Taken back only in the profile it was done in: another profile's library is never touched.
        let profile = Profiles.currentId
        manager.registerUndo(withTarget: self) { _ in
            // (Undo is asked for by the system: on the main thread as a rule, but not promised.)
            if Thread.isMainThread {
                MainActor.assumeIsolated { if profile == Profiles.currentId { undo() } }
            } else {
                Task { @MainActor in if profile == Profiles.currentId { undo() } }
            }
        }
        manager.setActionName(name)
    }
}

// MARK: - Live cards

/// What the Now Playing card shows, read at the moment it is drawn.
struct SiriNowPlaying {
    let videoId: String
    let title: String
    let author: String?
    let isPlaying: Bool
    let position: Double
    let duration: Double?
    let isLiked: Bool
    let next: String?

    @MainActor static func read() -> SiriNowPlaying? {
        guard let playing = try? playingVideo() else { return nil }
        let id = playing.summary.id
        return SiriNowPlaying(videoId: id, title: playing.summary.title, author: playing.summary.author, isPlaying: playing.player.isPlaying,
                              position: playing.player.currentPosition, duration: playing.player.duration,
                              isLiked: LibraryStore.shared.mainContext.isLiked(id), next: SiriUpNext.read(after: id).first?.title)
    }
}

/// What plays after the video that's on. The first is what Next plays (the queue, then the playlist,
/// then with Autoplay the top of Up Next). After it come the rest of the queue and of the playlist.
enum SiriUpNext {
    @MainActor static func read(after current: String) -> [VideoSummary] {
        let queue = PlayQueue.shared
        var coming: [VideoSummary] = []
        if let model = NowPlaying.shared.model, model.summary.id == current, let next = model.upNext { coming.append(next) }
        coming += queue.items
        // The playlist carries on from its own place, also while a video queued on top of it plays.
        if let list = queue.list, let place = queue.position(of: current) {
            coming += list.videos[min(place.index + 1, list.videos.count)...]
            if queue.repeatsList { coming += list.videos[..<min(place.index, list.videos.count)] }
        }
        var seen: Set<String> = [current]
        return coming.filter { seen.insert($0.id).inserted }
    }
}

private let cardRed = Color(red: 1.0, green: 0.27, blue: 0.23)

private struct NowPlayingCard: View {
    let state: SiriNowPlaying?

    var body: some View {
        if let state {
            VStack(alignment: .leading, spacing: 12) {
                SiriCardHeader(symbol: state.isPlaying ? "play.tv.fill" : "pause.fill", headline: state.title, detail: state.author)
                if let duration = state.duration, duration > 0 {
                    ProgressView(value: min(max(state.position / duration, 0), 1))
                        .tint(cardRed)
                        .accessibilityLabel("Progress")
                        .accessibilityValue("\(formatDuration(Int(state.position))) of \(formatDuration(Int(duration)))")
                    Text("\(formatDuration(Int(state.position))) of \(formatDuration(Int(duration)))")
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                if let next = state.next {
                    Text("Next: \(next)").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 10) {
                    Button(intent: PlayPauseIntent()) {
                        Label(state.isPlaying ? "Pause" : "Play", systemImage: state.isPlaying ? "pause.fill" : "play.fill")
                    }
                    .tint(cardRed)
                    if state.next != nil {
                        Button(intent: NextVideoIntent()) { Label("Next", systemImage: "forward.end.fill") }
                    }
                    Button(intent: SiriCardIntents.like(!state.isLiked)) {
                        Label(state.isLiked ? "Liked" : "Like", systemImage: state.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    }
                }
                .buttonStyle(.bordered)
                .labelStyle(.titleAndIcon)
            }
            .padding(16)
        } else {
            SiriCard(symbol: "play.slash.fill", headline: "Nothing is playing")
        }
    }
}

/// The top of a card: a symbol on KoTube's red, a name and a line beneath.
private struct SiriCardHeader: View {
    let symbol: String
    let headline: String
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(cardRed, in: .rect(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.headline).lineLimit(2)
                if let detail, !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
        }
    }
}

/// The card for what's playing. The system draws it again after one of its buttons is used, so it only
/// reads: every change is made by the button's own action.
struct NowPlayingCardIntent: SnippetIntent {
    static let title: LocalizedStringResource = "Now Playing Card"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetView {
        .result(view: NowPlayingCard(state: SiriNowPlaying.read()))
    }
}

private struct UpNextCard: View {
    let playing: String?
    let coming: [VideoSummary]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SiriCardHeader(symbol: "list.bullet", headline: coming.isEmpty ? "Nothing is waiting" : "Up Next",
                           detail: playing.map { "After “\($0)”" })
            if !coming.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(coming.prefix(5).enumerated()), id: \.element.id) { place, video in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(place + 1)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 14, alignment: .trailing)
                            Text(video.title).font(.subheadline).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if coming.count > 5 { Text("and \(coming.count - 5) more").font(.footnote).foregroundStyle(.secondary) }
                }
                Button(intent: NextVideoIntent()) { Label("Play Next Now", systemImage: "forward.end.fill") }
                    .buttonStyle(.bordered)
                    .tint(cardRed)
            }
        }
        .padding(16)
    }
}

struct UpNextCardIntent: SnippetIntent {
    static let title: LocalizedStringResource = "Up Next Card"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetView {
        let playing = try? playingVideo().summary
        return .result(view: UpNextCard(playing: playing?.title, coming: playing.map { SiriUpNext.read(after: $0.id) } ?? []))
    }
}

struct UpNextIntent: AppIntent {
    static let title: LocalizedStringResource = "What’s Up Next"
    static let description = IntentDescription("Says which videos play after the one playing in KoTube: the queue, then the rest of the playlist.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        let playing = try playingVideo().summary
        let coming = SiriUpNext.read(after: playing.id)
        guard let first = coming.first else {
            let dialog: IntentDialog = PlayQueue.shared.autoplays ? "Nothing is queued. Autoplay picks what comes next." : "Nothing is queued."
            return .result(dialog: dialog, snippetIntent: UpNextCardIntent())
        }
        let dialog: IntentDialog = coming.count == 1 ? "Next is “\(first.title)”." : "Next is “\(first.title)”, then \(coming.count - 1) more."
        return .result(dialog: dialog, snippetIntent: UpNextCardIntent())
    }
}

struct NextVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Play the Next Video"
    static let description = IntentDescription("Skips to the next video in KoTube: the queue first, then the playlist, then Up Next.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = try playingVideo()
        guard let next = NowPlaying.shared.model?.upNext else { return .result(dialog: "Nothing comes after this video.") }
        NowPlaying.shared.playNext()
        return .result(dialog: "Playing “\(next.title)”.")
    }
}

private struct SleepTimerCard: View {
    let mode: SleepTimer.Mode
    let endsAt: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch mode {
            case .off:
                SiriCardHeader(symbol: "moon.zzz.fill", headline: "No sleep timer")
            case .endOfVideo:
                SiriCardHeader(symbol: "moon.zzz.fill", headline: "Stops when this video ends")
            case .minutes:
                HStack(alignment: .center, spacing: 12) {
                    SiriCardHeader(symbol: "moon.zzz.fill", headline: "Sleep timer", detail: "KoTube stops when it runs out")
                    // (One reading of the time: read twice, the timer could run out between them, and a
                    // range that ends before it begins stops the app.)
                    let now = Date.now
                    if let endsAt, endsAt > now {
                        // Counts down by itself: the card is a picture, and this is the part that moves.
                        Text(timerInterval: now...endsAt, countsDown: true)
                            .font(.title2.monospacedDigit().weight(.semibold))
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Time left")
                    }
                }
            }
            if mode != .off {
                HStack(spacing: 10) {
                    if case .minutes = mode {
                        Button(intent: AddSleepTimeIntent(minutes: 15)) { Label("15 More Minutes", systemImage: "plus") }
                    }
                    Button(intent: CancelSleepTimerIntent()) { Label("Turn Off", systemImage: "xmark") }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
    }
}

struct SleepTimerCardIntent: SnippetIntent {
    static let title: LocalizedStringResource = "Sleep Timer Card"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetView {
        let timer = SleepTimer.shared
        return .result(view: SleepTimerCard(mode: timer.mode, endsAt: timer.left().map { Date.now.addingTimeInterval($0.seconds) }))
    }
}

/// The sleep timer card's "15 More Minutes".
struct AddSleepTimeIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Time to the Sleep Timer"
    static let description = IntentDescription("Makes KoTube’s sleep timer run for some minutes longer.")
    static let isDiscoverable = false

    @Parameter(title: "Minutes", description: "How many minutes to add.", default: 15, inclusiveRange: (1, 120)) var minutes: Int

    init() {}
    init(minutes: Int) { self.minutes = minutes }

    @MainActor func perform() async throws -> some IntentResult {
        SleepTimer.shared.extend(by: TimeInterval(minutes * 60))
        return .result()
    }
}

extension SiriCardIntents {
    /// Like or unlike the video that's playing.
    static func like(_ liked: Bool) -> SetLikedIntent {
        let intent = SetLikedIntent()
        intent.isLiked = liked
        return intent
    }
}

// MARK: - A whole playlist, downloaded

struct DownloadPlaylistIntent: AppIntent, LongRunningIntent {
    static let title: LocalizedStringResource = "Download a Playlist"
    static let description = IntentDescription("Downloads every video in one of your playlists in KoTube to watch without a connection. It asks first, then carries on in the background and shows how far it is.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Playlist", description: "The playlist to download, such as Watch Later.") var playlist: PlaylistEntity

    static var parameterSummary: some ParameterSummary { Summary("Download \(\.$playlist)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let videos = LibraryStore.shared.mainContext.playable(playlist.id).videos
        guard !videos.isEmpty else { return .result(dialog: "\(playlist.name) is empty.") }
        let wanted = SiriDownloads.missing(among: videos)
        guard !wanted.isEmpty else { return .result(dialog: "Everything in \(playlist.name) is downloaded or on its way.") }
        guard Connection.isUp else { return .result(dialog: "There’s no connection to download with.") }
        try await requestConfirmation(dialog: "Download \(videoCount(wanted.count)) from \(playlist.name)?")
        DownloadManager.shared.download(all: wanted, height: SiriDownloads.height, group: playlist.id)
        let ids = wanted.map(\.id)
        progress.totalUnitCount = Int64(ids.count)
        progress.localizedDescription = "Downloading \(playlist.name)"
        let progress = progress
        // The system keeps KoTube running for this, and shows the progress itself.
        let outcome = try await performBackgroundTask {
            await SiriDownloads.wait(for: ids) { settled in
                progress.completedUnitCount = Int64(settled)
                progress.localizedAdditionalDescription = "\(settled) of \(ids.count)"
            }
        }
        if outcome.finished == ids.count { return .result(dialog: "Downloaded \(videoCount(outcome.finished)) from \(playlist.name).") }
        if outcome.failed > 0 {
            return .result(dialog: "Downloaded \(outcome.finished) of \(ids.count) from \(playlist.name). \(outcome.failed) couldn’t be downloaded.")
        }
        return .result(dialog: "Downloaded \(outcome.finished) of \(ids.count) from \(playlist.name). The rest are on the Downloads page.")
    }
}

extension SiriDownloads {
    /// The videos not downloaded and not on their way.
    @MainActor static func missing(among videos: [VideoSummary]) -> [VideoSummary] {
        var seen = Set<String>()
        return videos.filter { video in
            guard seen.insert(video.id).inserted else { return false }
            guard let item = DownloadManager.shared.item(video.id) else { return true }
            return item.state == .failed || item.state == .paused
        }
    }

    /// Waits until each of these downloads has finished, failed, been paused or been removed. Gives up
    /// waiting (the downloads carry on) when nothing has moved for ten minutes.
    @MainActor static func wait(for ids: [String], report: @MainActor @Sendable (Int) -> Void) async -> (finished: Int, failed: Int) {
        var lastMoved = ContinuousClock.now
        var lastSum = -1.0
        while !Task.isCancelled {
            let items = ids.map { DownloadManager.shared.item($0) }
            let finished = items.count(where: { $0?.state == .finished })
            let failed = items.count(where: { $0?.state == .failed })
            let stopped = items.count(where: { $0 == nil || $0?.state == .paused })
            report(finished + failed + stopped)
            if finished + failed + stopped >= ids.count { return (finished, failed) }
            // Anything downloading counts as moving: these may be waiting their turn behind another download.
            let sum = DownloadManager.shared.items.reduce(Double(finished)) { $0 + ($1.state == .downloading ? $1.progress : 0) }
            if sum != lastSum { lastSum = sum; lastMoved = .now }
            if ContinuousClock.now - lastMoved > .seconds(600) { return (finished, failed) }
            try? await Task.sleep(for: .seconds(2))
        }
        let items = ids.map { DownloadManager.shared.item($0) }
        return (items.count(where: { $0?.state == .finished }), items.count(where: { $0?.state == .failed }))
    }
}

// MARK: - What the camera sees

#if canImport(VisualIntelligence)
/// Visual Intelligence hands over what it sees in the camera or a screenshot, as words. KoTube answers
/// with the videos of yours those words fit. Your library only: YouTube isn't asked.
struct SeenVideosQuery: IntentValueQuery {
    @MainActor func values(for seen: SemanticContentDescriptor) async throws -> [VideoEntity] {
        await SiriSeen.videos(for: seen.labels).map(VideoEntity.init)
    }
}
#endif

enum SiriSeen {
    /// A few videos for each word, taken in turn so one common word doesn't fill the list.
    @MainActor static func videos(for labels: [String], limit: Int = 12) async -> [VideoSummary] {
        var seenWords = Set<String>()
        let words = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 && seenWords.insert($0.lowercased()).inserted }
            .prefix(6)
        var found: [[VideoSummary]] = []
        for word in words { found.append(Array(await SiriSearch.library(matching: word).prefix(6))) }
        var taken = Set<String>()
        var result: [VideoSummary] = []
        for turn in 0..<6 {
            for list in found where turn < list.count && taken.insert(list[turn].id).inserted { result.append(list[turn]) }
        }
        return Array(result.prefix(limit))
    }
}

// MARK: - Offered again by the system

/// Tells the system what is playing from KoTube and what was played lately, as things it can offer to
/// play (Now Playing, suggestions). Replaced whole each time, and taken away when the profile changes
/// or history is cleared.
@MainActor
enum SiriRelevance {
    private static var told: String?

    static func playing(playlist: PlaylistEntity) {
        guard SiriContext.talksToSystem, told != playlist.id else { return }
        told = playlist.id
        let profile = Profiles.currentId
        Task {
            let songs = await SiriAudioSearch.recentSongs(limit: 10).map(SiriSong.init)
            // A playlist is offered as something to listen to only when it is mostly music.
            let videos = LibraryStore.shared.mainContext.playable(playlist.id).videos
            let musical = await SiriSearch.songs(among: Array(videos.prefix(40))).count * 2 >= min(videos.count, 40)
            let entities: [any AppEntity] = (musical && !videos.isEmpty ? [SiriPlaylist(playlist)] : []) + songs
            // The profile changed while this was read: its music isn't offered under the next one.
            guard profile == Profiles.currentId, told == playlist.id else { return }
            do { try await RelevantEntities.shared.updateEntities(entities, for: .audio(.nowPlaying)) }
            catch { Log.intelligence.error("relevant: \(error.logged, privacy: .public)") }
        }
    }

    static func forget() {
        guard SiriContext.talksToSystem else { return }
        told = nil
        Task { try? await RelevantEntities.shared.removeAllEntities() }
    }
}
#endif
