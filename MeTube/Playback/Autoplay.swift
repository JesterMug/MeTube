import Foundation
import SwiftData

/// What plays when a video ends and nothing is queued: chosen from the videos YouTube relates to the
/// one that just played, the way a person would choose from that list. Never the same thing again
/// (the same song comes back from a lyrics channel, a re-upload, a "remastered" copy), and of what's
/// left, the one that is most yours: channels you watch and like, videos you've saved, things you
/// haven't seen.
///
/// Rules over a list of about twenty titles, worked out when the list arrives. No model, no request
/// of its own to YouTube (the list is the one the watch page already has), nothing in the background.
enum Autoplay {
    /// A video that has played in this run of the app: what it was, in the words that identify it.
    struct Played: Sendable, Hashable {
        let id: String
        let words: Set<String>
        let channel: String?
        /// It was a song.
        var music = false
    }

    /// What the library says about a candidate, read once and kept a while (`AutoplayMemory`).
    struct Library: Sendable {
        var taste = Taste()
        /// Every video in a playlist, Watch Later or Liked.
        var saved: Set<String> = []
    }

    // MARK: The same thing again?

    /// The words that say which song or video a title is, without what merely describes the upload:
    /// "Queen – Bohemian Rhapsody (Official Video Remastered)" and "Bohemian Rhapsody - Queen [Lyrics]"
    /// are both {queen, bohemian, rhapsody}.
    static func words(of title: String, channel: String?) -> Set<String> {
        // Bracketed asides say what kind of upload it is, not what it is of.
        let bare = title.replacingOccurrences(of: #"[\(\[\{（【][^\)\]\}）】]*[\)\]\}）】]"#, with: " ", options: .regularExpression)
        var found = Set(tokens(bare)).subtracting(noise)
        // A title that is the song's name alone ("Hello", on "Adele - Topic") is told apart by its artist.
        // Only then, and only from an artist's own channel: any other channel's name ("King's Trust
        // Music", a lyrics channel) would make two uploads of one song look like different things.
        if let channel, found.count < 2 || channel.hasSuffix(" - Topic") || channel.lowercased().hasSuffix("vevo") {
            found.formUnion(Set(tokens(WatchKind.artistName(fromChannel: channel))).subtracting(noise))
        }
        return found
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Words that describe an upload of a song, or join its credits.
    private static let noise: Set<String> = [
        "official", "video", "music", "lyrics", "lyric", "audio", "hd", "hq", "4k", "8k", "mv", "remastered", "remaster", "version",
        "full", "ft", "feat", "featuring", "visualizer", "visualiser", "original", "song", "live", "cover", "extended", "edit", "radio",
        "clean", "explicit", "slowed", "reverb", "sped", "up", "nightcore", "topic", "vevo", "the", "a", "an", "and", "of", "with", "by",
        "x", "vs", "prod", "performance", "session", "acoustic", "instrumental", "karaoke", "hour", "hours", "loop", "1", "10",
    ]

    /// Whether two sets of identifying words name the same thing. Songs are matched loosely (one
    /// upload names the artist, another doesn't); anything else must be the same words exactly, or
    /// part two of a series would count as part one again.
    static func isSame(_ one: Set<String>, _ other: Set<String>, music: Bool) -> Bool {
        guard !one.isEmpty, !other.isEmpty else { return false }
        if one == other { return true }
        guard music else { return false }
        let (small, large) = one.count <= other.count ? (one, other) : (other, one)
        // Artist and title both inside the longer one. Three words or more can only be the same song
        // ("… on The Tonight Show 1985" is still it); two are trusted only with little else around.
        guard small.isSubset(of: large) else { return false }
        return small.count >= 3 || (small.count == 2 && large.count - small.count <= 2)
    }

    // MARK: Choosing

    /// A single song followed by an hour-long mix is a change of plan, not the next song.
    private static let collections = ["mix", "playlist", "compilation", "full album", "greatest hits", "best of", "top 10", "top 20", "top 50", "top 100", "nonstop", "non-stop"]

    static func pick(after current: VideoSummary, isMusic: Bool, length: Int?, related: [VideoSummary],
                     played: [Played], library: Library) -> VideoSummary? {
        let playedIds = Set(played.map(\.id)).union([current.id])
        let playedWords = played.map(\.words) + [words(of: current.title, channel: current.author)]
        let lately = played.suffix(3).compactMap(\.channel)
        // The last few things played, by their words: a run of one artist shows as names shared.
        let recentWords = (played.suffix(2).map(\.words) + [words(of: current.title, channel: current.author)])
        // An evening of music stays one when a clip in the middle wasn't filed as music: after a
        // song, or with songs before it, what looks like a song comes first.
        let listening = isMusic || played.suffix(3).filter(\.music).count >= 2
        var best: (video: VideoSummary, score: Double)?
        for (index, video) in related.enumerated() {
            guard video.isShort != true, !playedIds.contains(video.id) else { continue }
            let identity = words(of: video.title, channel: video.author)
            guard !playedWords.contains(where: { isSame($0, identity, music: listening) }) else { continue }

            // YouTube's own order is how close it is to what just played.
            var score = 1 - Double(index) * 0.035
            score += library.taste.affinity(video.channelId) * 0.45
            if library.saved.contains(video.id) { score += 0.2 }
            // Seen before: a song is welcome again now and then, a video much less so.
            if library.taste.watched.contains(video.id) { score -= isMusic ? 0.1 : 0.45 }
            let seconds = video.duration.flatMap(parseDuration)
            let title = video.title.lowercased()
            if listening {
                let song = WatchKind.looksLikeSong(WatchKind.Viewing(videoId: video.id, title: video.title, channelId: video.channelId,
                                                                     channelName: video.author, length: seconds, tagged: nil))
                if song { score += 0.3 }
            }
            if isMusic {
                if let seconds, seconds > 12 * 60 { score -= 0.6 }
                if collections.contains(where: title.contains) { score -= 0.5 }
                // One artist after another, not one artist all evening: whoever's name has been in
                // the last few titles (whichever channels they came from) gives way to someone else.
                if let channel = video.channelId, channel == current.channelId { score -= 0.15 }
                let sharing = recentWords.filter { $0.intersection(identity).count >= 2 }.count
                if sharing >= 2 { score -= 0.2 * Double(sharing) }
            } else {
                if let seconds, seconds < 90 { score -= 0.5 }
                if let seconds, let length, length > 0, Double(seconds) < Double(length) * 0.2 { score -= 0.2 }
                // A two-hour compilation after a ten-minute video is a different kind of evening.
                if let seconds, seconds > max((length ?? 600) * 4, 40 * 60) { score -= 0.5 }
                score -= Clickbait.score(video.title) * 0.25
                // More from the channel you're on is natural once; after that it gives way.
                if let channel = video.channelId, channel == current.channelId {
                    score += 0.1 - 0.2 * Double(lately.filter { $0 == channel }.count)
                }
            }
            if score > (best?.score ?? -.infinity) { best = (video, score) }
        }
        // Everything related has played already (a long evening of one genre): still something new
        // if there is any, and failing that YouTube's first, so Autoplay never just stops.
        return best?.video
            ?? related.first { !playedIds.contains($0.id) && $0.isShort != true }
            ?? related.first { $0.id != current.id }
    }
}

/// What has played in this run of the app, and what the library says, for `Autoplay` to choose by.
@MainActor
final class AutoplayMemory {
    static let shared = AutoplayMemory()

    private(set) var played: [Autoplay.Played] = []
    private var library = Autoplay.Library()
    private var libraryFor: (profile: String, at: Date)?
    private var reading: Task<Void, Never>?
    /// The last choice, kept while nothing it was made from has changed (the watch page asks often).
    private var last: (key: String, video: VideoSummary?)?
    private var stamp = 0

    /// A video has opened: it won't be chosen again, nor will another upload of it.
    func note(_ video: VideoSummary, music: Bool = false) {
        guard !video.title.isEmpty else { return }
        let entry = Autoplay.Played(id: video.id, words: Autoplay.words(of: video.title, channel: video.author), channel: video.channelId, music: music)
        played.removeAll { $0.id == video.id }
        played.append(entry)
        // An evening's worth: older than that may come round again.
        if played.count > 60 { played.removeFirst(played.count - 60) }
        stamp += 1
    }

    /// Reads what the library says, off the main thread, at most every ten minutes (and for another profile).
    func refreshLibrary() {
        let profile = Profiles.currentId
        if let libraryFor, libraryFor.profile == profile, Date.now.timeIntervalSince(libraryFor.at) < 600 { return }
        guard reading == nil else { return }
        reading = Task {
            let found = await LibraryMaintenance.background().autoplayLibrary(profile: profile)
            reading = nil
            guard profile == Profiles.currentId else { return }
            library = found
            libraryFor = (profile, .now)
            stamp += 1
        }
    }

    func next(after current: VideoSummary, isMusic: Bool, length: Int?, related: [VideoSummary]) -> VideoSummary? {
        guard !related.isEmpty else { return nil }
        let key = "\(current.id)|\(isMusic)|\(related.count)|\(related.first?.id ?? "")|\(stamp)"
        if let last, last.key == key { return last.video }
        // Another profile's history says nothing about this one.
        let known = libraryFor?.profile == Profiles.currentId ? library : Autoplay.Library()
        let video = Autoplay.pick(after: current, isMusic: isMusic, length: length, related: related,
                                  played: played.filter { $0.id != current.id }, library: known)
        last = (key, video)
        return video
    }

    /// Another profile is watching now: what played before isn't theirs.
    func forget() {
        played = []
        library = Autoplay.Library()
        libraryFor = nil
        last = nil
        stamp += 1
    }
}

extension LibraryMaintenance {
    func autoplayLibrary(profile: String) -> Autoplay.Library {
        var saved = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.profileId == profile })
        saved.propertiesToFetch = [\.videoId]
        return Autoplay.Library(taste: taste(profile: profile), saved: Set(((try? modelContext.fetch(saved)) ?? []).map(\.videoId)))
    }
}
