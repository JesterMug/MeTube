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
    nonisolated static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// What's been looked up: the song, or (an empty entry) that there wasn't one.
    private struct Entry: Codable { var song: AppleMusicSong? }
    private var known: [String: Entry]?
    /// Lookups under way. Their value is nil when the request failed, and `.some(nil)` when Apple
    /// answered and nothing matched.
    private var looking: [String: Task<AppleMusicSong??, Never>] = [:]
    private static let limit = 600

    private static var file: URL { URL.cachesDirectory.appending(path: "MeTube/apple-music.json") }

    /// The song for a video, or nil. `title` and `channel` are the video's; `length` its seconds.
    func song(videoId: String, title: String, channel: String?, length: Int?) async -> AppleMusicSong? {
        guard Self.isEnabled, !videoId.isEmpty else { return nil }
        if known == nil { known = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: Self.file))) ?? [:] }
        if let entry = known?[videoId] { return entry.song }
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
        if known.count > Self.limit { for key in known.keys.prefix(known.count - Self.limit) { known[key] = nil } }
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

    /// nil: the request failed. `.some(nil)`: it answered and nothing matched.
    private static func find(title: String, channel: String?, length: Int?) async -> AppleMusicSong?? {
        let artist = WatchKind.artistName(fromChannel: channel ?? "")
        let song = WatchKind.songTitle(title, artist: artist)
        guard !song.isEmpty else { return .some(nil) }
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: artist.isEmpty ? song : "\(song) \(artist)"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US"),
        ]
        guard let url = components.url else { return .some(nil) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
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

    /// Whether a catalogue track is the video's song: the same artist, the same title (one may carry
    /// more, such as "ft. Daddy Yankee" or "- Remastered"), and about the same length.
    nonisolated static func agrees(track: String, by trackArtist: String, seconds: Int?, song: String, artist: String, length: Int?) -> Bool {
        let (a, b) = (plain(trackArtist), plain(artist))
        let (t, s) = (core(track), core(song))
        guard a.count >= 2, b.count >= 2, a.contains(b) || b.contains(a) else { return false }
        guard !t.isEmpty, t == s else { return false }
        // A music video runs a little longer or shorter than the record (an intro, an outro).
        if let seconds, let length, abs(seconds - length) > 25 { return false }
        return true
    }

    private static func best(among tracks: [Response.Track], song: String, artist: String, length: Int?) -> AppleMusicSong? {
        // Without an artist to check against, a title alone could be anyone's song.
        guard !artist.isEmpty else { return nil }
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
