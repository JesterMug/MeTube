import Foundation
import SwiftUI

/// "Found on Apple Music": for a video that's a song, the same song in Apple Music's catalogue, to
/// open there. Found by name: the song and artist the app already works out from the video
/// (`WatchKind`) are looked up in Apple's public catalogue search, and a result is only used when
/// the artist agrees, the title agrees and the length is close. Nothing is shown for a doubtful
/// match: a wrong song is worse than no row. One small request per song, remembered on the device
/// (including "not found"), and never in the way of playback.
struct AppleMusicSong: Codable, Hashable, Sendable {
    let title: String
    let artist: String
    let url: URL
    let artwork: URL?
}

actor AppleMusic {
    static let shared = AppleMusic()

    static let enabledKey = "content.appleMusic"
    /// Settings › Found on Apple Music (on unless turned off).
    /// Never on Apple TV: there's no row to show it in there, and no switch to turn it off.
    nonisolated static var isEnabled: Bool {
        #if os(tvOS)
        false
        #else
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
        #endif
    }

    /// What's been looked up: the song, or (an empty entry) that there wasn't one.
    private struct Entry: Codable {
        var song: AppleMusicSong?
        /// When it was looked up: the oldest go first when the file is full, and "not there" is asked
        /// again after a while (songs do arrive on Apple Music).
        var date = Date.now
    }
    private static let notFoundLasts: TimeInterval = 30 * 86_400
    private var known: [String: Entry]?
    /// Lookups under way. Their value is nil when the request failed, and `.some(nil)` when Apple
    /// answered and nothing matched.
    private var looking: [String: Task<AppleMusicSong??, Never>] = [:]
    private static let limit = 600

    private static var file: URL { URL.cachesDirectory.appending(path: "MeTube/apple-music.json") }

    /// The song for a video, or nil. `title` and `channel` are the video's; `length` its seconds.
    /// Forgets every lookup (with Clear History: the file is, in effect, a list of songs watched).
    func forgetAll() {
        known = [:]
        try? FileManager.default.removeItem(at: Self.file)
    }

    func song(videoId: String, title: String, channel: String?, length: Int?) async -> AppleMusicSong? {
        guard Self.isEnabled, !videoId.isEmpty else { return nil }
        if known == nil { known = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: Self.file))) ?? [:] }
        if let entry = known?[videoId], entry.song != nil || Date.now.timeIntervalSince(entry.date) < Self.notFoundLasts { return entry.song }
        if let task = looking[videoId] { return await task.value ?? nil }
        let task = Task { await Self.find(title: title, channel: channel, length: length) }
        looking[videoId] = task
        let answer = await task.value
        looking[videoId] = nil
        // A failed request (offline) isn't remembered; "looked for and not there" is.
        guard let result = answer else { return nil }
        known?[videoId] = Entry(song: result)
        save()
        return result
    }

    private func save() {
        guard var known else { return }
        if known.count > Self.limit {
            for (key, _) in known.sorted(by: { $0.value.date < $1.value.date }).prefix(known.count - Self.limit) { known[key] = nil }
        }
        self.known = known
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(known).write(to: Self.file, options: .atomic)
    }

    // MARK: Finding

    private struct Response: Decodable {
        struct Track: Decodable {
            let trackName: String?
            let artistName: String?
            let trackTimeMillis: Int?
            let trackViewUrl: String?
            let artworkUrl100: String?
        }
        let results: [Track]
    }

    private static let session = URLSession(configuration: .ephemeral)

    /// The store to search: the device's country when it is one (a region can also be "419" or "001").
    private static var storefront: String {
        let region = Locale.current.region?.identifier ?? ""
        return region.count == 2 && region.allSatisfy { $0.isASCII && $0.isLetter } ? region.uppercased() : "US"
    }

    /// nil: the request failed. `.some(nil)`: it answered and nothing matched.
    private static func find(title: String, channel: String?, length: Int?) async -> AppleMusicSong?? {
        let artist = WatchKind.artistName(fromChannel: channel ?? "")
        let song = WatchKind.songTitle(title, artist: artist)
        // Without an artist to check a result against, or a length to compare, no result could be
        // trusted: nothing is asked.
        guard !song.isEmpty, !artist.isEmpty, length != nil else { return .some(nil) }
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: artist.isEmpty ? song : "\(song) \(artist)"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "country", value: storefront),
        ]
        guard let url = components.url else { return .some(nil) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        // A session of its own that keeps nothing: no cookies sent or stored.
        guard let (data, response) = try? await session.data(for: request), let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
        // Refused as asked (a country without a store): an answer, not a failure to try again.
        if (400..<500).contains(status) { return .some(nil) }
        guard status == 200, let decoded = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        return .some(best(among: decoded.results, song: song, artist: artist, length: length))
    }

    /// Letters and digits only, lower case, without accents: "Beyoncé" and "beyonce" agree.
    nonisolated static func plain(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// A title down to the song's own name: without who it features and without bracketed notes
    /// ("Despacito ft. Daddy Yankee" and "Despacito (feat. Daddy Yankee)" are both "despacito").
    nonisolated static func core(_ title: String) -> String {
        var core = title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        core = core.replacingOccurrences(of: #"\s+(ft\.?|feat\.?|featuring)\s.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        let plainCore = plain(core)
        return plainCore.isEmpty ? plain(title) : plainCore
    }

    /// Words that make a recording a different one: a title carrying one of these that the other
    /// doesn't is a remix, a live take, a karaoke backing, not the same song.
    private static let versionWords = ["instrumental", "karaoke", "acapella", "a cappella", "sped up", "slowed", "remix", "live", "cover",
                                       "acoustic", "demo", "8d", "nightcore", "tribute"]

    private static func versions(in title: String) -> Set<String> {
        let lowered = title.lowercased()
        return Set(versionWords.filter { lowered.range(of: "\\b\(NSRegularExpression.escapedPattern(for: $0))\\b", options: .regularExpression) != nil })
    }

    /// The same artist: the same name, or one name holding the other as whole words ("Luis Fonsi" in
    /// "Luis Fonsi & Daddy Yankee"), never a short name found inside a longer word.
    nonisolated static func sameArtist(_ a: String, _ b: String) -> Bool {
        let (pa, pb) = (plain(a), plain(b))
        guard pa.count >= 2, pb.count >= 2 else { return false }
        if pa == pb { return true }
        func words(_ text: String) -> [String] {
            text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let (wa, wb) = (words(a), words(b))
        let (short, long) = wa.count <= wb.count ? (wa, wb) : (wb, wa)
        guard !short.isEmpty, short.joined().count >= 4, long.count >= short.count else { return false }
        return (0...(long.count - short.count)).contains { Array(long[$0..<($0 + short.count)]) == short }
    }

    /// Whether a catalogue track is the video's song: the same artist, the same title (one may carry
    /// more, such as "ft. Daddy Yankee" or "- Remastered"), and about the same length.
    nonisolated static func agrees(track: String, by trackArtist: String, seconds: Int?, song: String, artist: String, length: Int?) -> Bool {
        let (t, s) = (core(track), core(song))
        guard sameArtist(trackArtist, artist) else { return false }
        guard !t.isEmpty, t == s, versions(in: track) == versions(in: song) else { return false }
        // A music video runs a little longer or shorter than the record (an intro, an outro).
        if let seconds, let length, abs(seconds - length) > 25 { return false }
        return true
    }

    private static func best(among tracks: [Response.Track], song: String, artist: String, length: Int?) -> AppleMusicSong? {
        let matches = tracks.compactMap { track -> (AppleMusicSong, Int)? in
            guard let name = track.trackName, let by = track.artistName, let link = track.trackViewUrl.flatMap(URL.init(string:)),
                  agrees(track: name, by: by, seconds: track.trackTimeMillis.map { $0 / 1000 }, song: song, artist: artist, length: length)
            else { return nil }
            let gap = track.trackTimeMillis.flatMap { millis in length.map { abs(millis / 1000 - $0) } } ?? 0
            // Sharper artwork than the 100 px the search returns.
            let artwork = track.artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100", with: "300x300")) }
            return (AppleMusicSong(title: name, artist: by, url: link, artwork: artwork), gap)
        }
        return matches.min { $0.1 < $1.1 }?.0
    }
}

#if !os(tvOS)
/// The row under the player: artwork, the song and artist, and that it opens in Apple Music.
struct AppleMusicRow: View {
    let song: AppleMusicSong

    var body: some View {
        Link(destination: song.url) {
            HStack(spacing: 12) {
                RemoteImage(url: song.artwork, maxPixels: 200) { Rectangle().fill(.quaternary) }
                    .frame(width: 52, height: 52)
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
                // The label above, so the song and artist have the row's width to themselves.
                VStack(alignment: .leading, spacing: 2) {
                    Label("Found on Apple Music", systemImage: "music.note")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.muted)
                        .lineLimit(1)
                    Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(song.artist).font(.footnote).foregroundStyle(.muted).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
            }
            .padding(10)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverLift()
        .accessibilityLabel("\(song.title) by \(song.artist), found on Apple Music")
        .accessibilityHint("Opens the song in Apple Music")
    }
}
#endif
