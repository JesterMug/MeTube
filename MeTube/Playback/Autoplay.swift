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

    /// Whose song a title says it is: what stands before the dash in "The Animals - It's My Life".
    static func artist(of title: String) -> String? {
        for separator in [" - ", " – ", " — "] {
            if let range = title.range(of: separator) {
                let name = tokens(String(title[..<range.lowerBound])).filter { $0 != "the" }.joined(separator: " ")
                return name.isEmpty ? nil : name
            }
        }
        return nil
    }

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

    /// What plays next: the head of the lineup. With nothing left in it (a long evening of one genre,
    /// everything related already played) still something new if there is any, and failing that
    /// YouTube's first, so Autoplay never just stops.
    static func pick(after current: VideoSummary, isMusic: Bool, length: Int?, related: [VideoSummary],
                     played: [Played], library: Library, reserve: [VideoSummary] = []) -> VideoSummary? {
        let playedIds = Set(played.map(\.id)).union([current.id])
        return lineup(after: current, isMusic: isMusic, length: length, related: related, played: played, library: library, reserve: reserve).first
            ?? related.first { !playedIds.contains($0.id) && $0.isShort != true }
            ?? related.first { $0.id != current.id }
    }

    /// Whether a related video is a song, by its own signs: the app's song test, or "Artist - Title"
    /// at a song's length. (YouTube doesn't say what kind each related video is.)
    static func isSong(_ video: VideoSummary) -> Bool {
        let seconds = video.duration.flatMap(parseDuration)
        if WatchKind.looksLikeSong(WatchKind.Viewing(videoId: video.id, title: video.title, channelId: video.channelId,
                                                     channelName: video.author, length: seconds, tagged: nil)) { return true }
        guard let seconds, seconds >= 60, seconds <= 8 * 60 else { return false }
        return [" - ", " – ", " — "].contains { video.title.contains($0) }
    }

    /// Up Next, in the order Autoplay would play it: what YouTube relates to the video, without
    /// anything that has played (or is another upload of it), best first. After a song, only songs:
    /// interviews, reactions and talent shows that YouTube relates to a music video are left out.
    /// After any other video, no songs. (Unless nothing else is on offer.)
    ///
    /// `reserve`: the songs lined up after the song before. Some music videos are related only to
    /// talk about music; then the evening carries on from that earlier lineup instead of leaving music.
    static func lineup(after current: VideoSummary, isMusic: Bool, length: Int?, related: [VideoSummary],
                       played: [Played], library: Library, reserve: [VideoSummary] = []) -> [VideoSummary] {
        let playedIds = Set(played.map(\.id)).union([current.id])
        let playedWords = played.map(\.words) + [words(of: current.title, channel: current.author)]
        let lately = played.suffix(3).compactMap(\.channel)
        // The last few things played, by their words: a run of one artist shows as names shared.
        let recentWords = (played.suffix(2).map(\.words) + [words(of: current.title, channel: current.author)])
        let currentArtist = artist(of: current.title)
        // An evening of music stays one when a clip in the middle wasn't filed as music: after a
        // song, or with songs before it, what looks like a song comes first.
        let listening = isMusic || played.suffix(3).filter(\.music).count >= 2
        // Long-form music (an hour of rain and piano, a mix, an album) is followed by more of its
        // own kind, not by three-minute singles.
        let longForm = isMusic && (length ?? 0) >= 20 * 60
        let currentWords = words(of: current.title, channel: nil)
        var scored: [(video: VideoSummary, score: Double, index: Int, song: Bool)] = []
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
            let song = isSong(video)
            if song, listening { score += 0.3 }
            if longForm {
                // What it shares with the one playing ("sleep", "rain", "piano") is what makes it next.
                score += min(0.6, 0.15 * Double(currentWords.intersection(identity).count))
                if let seconds, seconds < 10 * 60 { score -= 0.4 }
                if let channel = video.channelId { score -= 0.2 * Double(lately.filter { $0 == channel }.count) }
            } else if isMusic {
                if let seconds, seconds > 12 * 60 { score -= 0.6 }
                if collections.contains(where: title.contains) { score -= 0.5 }
                // One artist after another, not one artist all evening: whoever's name has been in
                // the last few titles (whichever channels they came from) gives way to someone else.
                if let channel = video.channelId, channel == current.channelId { score -= 0.15 }
                if let channel = video.channelId { score -= 0.2 * Double(lately.filter { $0 == channel }.count) }
                let sharing = recentWords.filter { $0.intersection(identity).count >= 2 }.count
                if sharing >= 2 { score -= 0.2 * Double(sharing) }
                // The artist just heard, named before the dash: a second song of theirs can wait.
                if let currentArtist, artist(of: video.title) == currentArtist { score -= 0.35 }
            } else {
                if let seconds, seconds < 90 { score -= 0.5 }
                if let seconds, let length, length > 0, Double(seconds) < Double(length) * 0.2 { score -= 0.2 }
                // A two-hour compilation after a ten-minute video is a different kind of evening.
                if let seconds, seconds > max((length ?? 600) * 4, 40 * 60) { score -= 0.5 }
                score -= Clickbait.score(video.title) * 0.25
                // The creator you're on has no head start (YouTube's list already leans their way),
                // and one that has just had two in a row gives way to someone else. What you watch
                // of other creators (above) is what decides between the rest.
                if let channel = video.channelId, channel == current.channelId {
                    score -= 0.1 + 0.35 * Double(lately.filter { $0 == channel }.count)
                } else if let channel = video.channelId {
                    score -= 0.15 * Double(lately.filter { $0 == channel }.count)
                }
            }
            scored.append((video, score, index, song))
        }
        // After a song, songs alone; after anything else, no songs. Only when that would leave
        // nothing at all is the other kind let through.
        let wanted = longForm
            ? scored.filter { ($0.video.duration.flatMap(parseDuration) ?? 0) >= 15 * 60 }
            : scored.filter { $0.song == listening }
        if listening, !longForm, wanted.isEmpty, !reserve.isEmpty {
            let earlier = lineup(after: current, isMusic: isMusic, length: length, related: reserve, played: played, library: library)
            if earlier.contains(where: isSong) { return earlier.filter(isSong) }
        }
        var left = (wanted.isEmpty ? scored : wanted).sorted { ($0.score, $1.index) > ($1.score, $0.index) }
        // Spread across creators: each further video from a channel already in the lineup counts for
        // less, so Up Next isn't one creator from top to bottom.
        var lineup: [VideoSummary] = []
        var placed: [String: Int] = current.channelId.map { [$0: 1] } ?? [:]
        while !left.isEmpty {
            func worth(_ entry: (video: VideoSummary, score: Double, index: Int, song: Bool)) -> Double {
                entry.score - 0.25 * Double(placed[entry.video.channelId ?? entry.video.author ?? entry.video.id] ?? 0)
            }
            let best = left.indices.max { (worth(left[$0]), left[$1].index) < (worth(left[$1]), left[$0].index) } ?? 0
            let entry = left.remove(at: best)
            placed[entry.video.channelId ?? entry.video.author ?? entry.video.id, default: 0] += 1
            lineup.append(entry.video)
        }
        return lineup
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
    private var last: (key: String, lineup: [VideoSummary], video: VideoSummary?)?
    /// The songs lined up after the last song that had any (see `Autoplay.lineup`'s `reserve`).
    private var reserve: [VideoSummary] = []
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
        return choice(after: current, isMusic: isMusic, length: length, related: related).video
    }

    /// Up Next as the watch page lists it: the order Autoplay would play it in.
    func lineup(after current: VideoSummary, isMusic: Bool, length: Int?, related: [VideoSummary]) -> [VideoSummary] {
        guard !related.isEmpty else { return [] }
        let lineup = choice(after: current, isMusic: isMusic, length: length, related: related).lineup
        // (Never an empty list where YouTube had one: everything played already, say.)
        return lineup.isEmpty ? related.filter { $0.id != current.id } : lineup
    }

    private func choice(after current: VideoSummary, isMusic: Bool, length: Int?, related: [VideoSummary]) -> (lineup: [VideoSummary], video: VideoSummary?) {
        let key = "\(current.id)|\(isMusic)|\(related.count)|\(related.first?.id ?? "")|\(stamp)"
        if let last, last.key == key { return (last.lineup, last.video) }
        // Another profile's history says nothing about this one.
        let known = libraryFor?.profile == Profiles.currentId ? library : Autoplay.Library()
        let heard = played.filter { $0.id != current.id }
        let lineup = Autoplay.lineup(after: current, isMusic: isMusic, length: length, related: related, played: heard, library: known, reserve: reserve)
        let video = lineup.first ?? Autoplay.pick(after: current, isMusic: isMusic, length: length, related: related, played: heard, library: known)
        if isMusic, lineup.count >= 3, lineup.allSatisfy(Autoplay.isSong) { reserve = lineup }
        last = (key, lineup, video)
        return (lineup, video)
    }

    /// Another profile is watching now: what played before isn't theirs.
    func forget() {
        played = []
        reserve = []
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
