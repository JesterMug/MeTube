import Foundation

/// What a viewing was: a song, a podcast episode, or (nil) an ordinary video. Recap tells them apart
/// so music gets its own card instead of crowding the top videos, and podcasts get theirs.
///
/// A viewing brought in from YouTube Music's history is marked as music when it's imported
/// (`WatchSession.kind`). Everything else is worked out here from what the log already has: the
/// title, the channel's name, the length, and the songs saved in the Music Library. YouTube's own
/// category isn't available to the app, so each rule needs a plain sign, and anything unclear stays
/// an ordinary video: a recap that says "no podcasts" is right far more often than one that guesses.
enum WatchKind {
    static let music = "music"
    static let podcast = "podcast"

    /// The parts of a viewing the rules look at.
    struct Viewing: Sendable, Hashable {
        var videoId: String
        var title: String
        var channelId: String?
        var channelName: String?
        var length: Int?
        /// The kind recorded with the viewing, if any.
        var tagged: String?
    }

    /// Classifies a period's viewings together, so a channel that is plainly an artist (or a podcast)
    /// carries its less obviously titled videos with it.
    struct Classifier: Sendable {
        private let songs: Set<String>
        private let artistChannels: Set<String>
        private let podcastChannels: Set<String>

        /// - Parameter knownSongs: video IDs saved in the Music Library.
        init(viewings: [Viewing], knownSongs: Set<String> = []) {
            var songs = knownSongs
            for viewing in viewings where viewing.tagged == WatchKind.music { songs.insert(viewing.videoId) }
            self.songs = songs

            // One vote per video, so a song played fifty times doesn't decide its channel alone.
            var votes: [String: (videos: Set<String>, music: Set<String>, podcasts: Set<String>)] = [:]
            for viewing in viewings {
                guard let channel = viewing.channelId, !channel.isEmpty else { continue }
                var entry = votes[channel] ?? ([], [], [])
                entry.videos.insert(viewing.videoId)
                if WatchKind.looksLikePodcast(viewing) {
                    entry.podcasts.insert(viewing.videoId)
                } else if songs.contains(viewing.videoId) || WatchKind.looksLikeSong(viewing) {
                    entry.music.insert(viewing.videoId)
                }
                votes[channel] = entry
            }
            func mostly(_ part: Set<String>, of all: Set<String>) -> Bool {
                all.count >= 2 && Double(part.count) >= Double(all.count) * 0.6
            }
            artistChannels = Set(votes.filter { mostly($0.value.music, of: $0.value.videos) }.keys)
            podcastChannels = Set(votes.filter { mostly($0.value.podcasts, of: $0.value.videos) }.keys)
        }

        func kind(of viewing: Viewing) -> String? {
            if viewing.tagged == WatchKind.music || songs.contains(viewing.videoId) { return WatchKind.music }
            if viewing.tagged == WatchKind.podcast || WatchKind.looksLikePodcast(viewing) { return WatchKind.podcast }
            if WatchKind.looksLikeSong(viewing) { return WatchKind.music }
            guard let channel = viewing.channelId else { return nil }
            // An episode is long; a song is short. Unknown lengths (imported history) go with the channel.
            if podcastChannels.contains(channel), (viewing.length ?? .max) >= 20 * 60 { return WatchKind.podcast }
            if artistChannels.contains(channel), (viewing.length ?? 0) <= 12 * 60 { return WatchKind.music }
            return nil
        }
    }

    // MARK: Rules

    private static let songMarkers = [
        "official video", "official music video", "official audio", "official lyric video", "lyric video", "lyrics video",
        "(lyrics)", "[lyrics]", "(audio)", "[audio]", "official visualizer", "official visualiser", "music video",
        "(official hd video)", "[official video]", "(mv)", "[mv]", " m/v", "official mv", "(visualizer)", "(visualiser)",
    ]

    /// A song by its own signs: an auto-generated "Topic" or VEVO channel, a title that says so, or
    /// "Artist - Song" on the artist's own channel. Long videos (concerts, mixes, albums) aren't songs.
    static func looksLikeSong(_ viewing: Viewing) -> Bool {
        let length = viewing.length
        guard (length ?? 0) <= 15 * 60 else { return false }
        let channel = (viewing.channelName ?? "").lowercased()
        if channel.hasSuffix(" - topic") || channel.hasSuffix("vevo") { return true }
        let title = viewing.title.lowercased()
        if songMarkers.contains(where: title.contains) { return true }
        guard (length ?? 0) <= 10 * 60 else { return false }
        // "ft." and "feat." belong to song credits (a talk show's "feat." runs far longer).
        if length != nil, title.contains(" ft. ") || title.contains(" feat. ") || title.contains("(feat. ") || title.contains("(ft. ") {
            return true
        }
        // "Queen – Bohemian Rhapsody" on "Queen Official": only at a song's length, which must be known
        // (plenty of channels put their own name before a dash on ordinary videos).
        let artist = artistName(fromChannel: viewing.channelName ?? "").lowercased()
        guard artist.count >= 2, let length, length <= 7 * 60 else { return false }
        return [" - ", " – ", " — "].contains { title.hasPrefix(artist + $0) }
    }

    /// A podcast episode only when it says it is one: the show's own channel is named a podcast, or a
    /// long video's title is. An episode number proves nothing (a gaming series has those too), and a
    /// short video that mentions a podcast is a clip or a reaction, not an episode.
    static func looksLikePodcast(_ viewing: Viewing) -> Bool {
        func saysPodcast(_ text: String) -> Bool {
            text.range(of: #"\bpodcasts?\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if saysPodcast(viewing.channelName ?? "") { return (viewing.length ?? .max) >= 10 * 60 }
        guard saysPodcast(viewing.title) else { return false }
        if let length = viewing.length { return length >= 20 * 60 }
        // No length to go by (imported history): the title must also number the episode.
        return viewing.title.range(of: #"(\bep(isode)?\.?\s*#?\d+)|#\d{1,4}\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The artist a music channel belongs to: "Queen - Topic", "QueenVEVO" and "Queen Official" are Queen.
    static func artistName(fromChannel name: String) -> String {
        var artist = name.trimmingCharacters(in: .whitespaces)
        for suffix in [" - Topic", "VEVO", "Vevo", " Official", " official", " Music", " TV"] where artist.hasSuffix(suffix) && artist.count > suffix.count {
            artist = String(artist.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        for prefix in ["official", "Official"] where artist.hasPrefix(prefix) && artist.count > prefix.count + 1 {
            artist = String(artist.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return artist
    }

    /// A song's title without its credits and labels: "Queen – Bohemian Rhapsody (Official Video Remastered)"
    /// on Queen's channel is "Bohemian Rhapsody".
    static func songTitle(_ title: String, artist: String) -> String {
        var song = title
        // Bracketed labels: "(Official Video)", "[Lyrics]", "(4K Remaster)".
        song = song.replacingOccurrences(
            of: #"\s*[\(\[][^\)\]]*(official|video|audio|lyric|visuali[sz]er|remaster|hd|4k|mv|m/v)[^\)\]]*[\)\]]"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        for separator in [" - ", " – ", " — "] {
            if !artist.isEmpty, song.lowercased().hasPrefix(artist.lowercased() + separator) {
                song = String(song.dropFirst(artist.count + separator.count))
                break
            }
        }
        let trimmed = song.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? title : trimmed
    }
}

extension WatchSession {
    /// This sitting as the classifier sees it.
    var viewing: WatchKind.Viewing {
        WatchKind.Viewing(videoId: videoId, title: title, channelId: channelId, channelName: channelName,
                          length: lengthSeconds, tagged: kind)
    }
}
