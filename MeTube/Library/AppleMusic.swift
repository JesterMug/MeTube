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
        /// When it was listened to (see `SongFinder`) and Shazam couldn't name it either.
        var unnamed: Date?
    }
    private static let notFoundLasts: TimeInterval = 30 * 86_400
    private static let unnamedLasts: TimeInterval = 60 * 86_400
    private var known: [String: Entry]?
    /// Lookups under way. Their value is nil when the request failed, and `.some(nil)` when Apple
    /// answered and nothing matched.
    private var looking: [String: Task<AppleMusicSong??, Never>] = [:]
    private static let limit = 600

    private static var file: URL { URL.cachesDirectory.appending(path: "MeTube/apple-music-5.json") }

    private func loadIfNeeded() {
        guard known == nil else { return }
        // The file the earlier matching kept: its "not there" answers no longer hold.
        try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "MeTube/apple-music.json"))
        known = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: Self.file)))
        guard known == nil else { return }
        // The last matching's answers: what it found stands, what it didn't is looked for again.
        let last = URL.cachesDirectory.appending(path: "MeTube/apple-music-4.json")
        known = ((try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: last))) ?? [:]).filter { $0.value.song != nil }
        try? FileManager.default.removeItem(at: last)
        save()
    }

    /// Forgets every lookup (with Clear History: the file is, in effect, a list of songs watched).
    func forgetAll() {
        known = [:]
        try? FileManager.default.removeItem(at: Self.file)
    }

    /// The song for a video, or nil. `title` and `channel` are the video's; `length` its seconds.
    func song(videoId: String, title: String, channel: String?, length: Int?, credits: [SongCredit] = []) async -> AppleMusicSong? {
        guard Self.isEnabled, !videoId.isEmpty else { return nil }
        loadIfNeeded()
        if let entry = known?[videoId], entry.song != nil || Date.now.timeIntervalSince(entry.date) < Self.notFoundLasts { return entry.song }
        if let task = looking[videoId] { return await task.value ?? nil }
        let task = Task { await Self.lookUp(title: title, channel: channel, length: length, credits: credits) }
        looking[videoId] = task
        let answer = await task.value
        looking[videoId] = nil
        // A failed request (offline) isn't remembered; "looked for and not there" is.
        guard let result = answer else { return nil }
        // (Read before the write: an optional-chained write starts before its right side is worked out,
        // so reading `known` inside it is an overlapping access, which stops the app.)
        let unnamed = known?[videoId]?.unnamed
        known?[videoId] = Entry(song: result, unnamed: unnamed)
        save()
        return result
    }

    /// Named another way (by its sound): kept as any other answer is.
    func remember(_ song: AppleMusicSong, for videoId: String) {
        loadIfNeeded()
        known?[videoId] = Entry(song: song)
        save()
    }

    /// Listened to, and nothing recognised it: not listened to again for a while, in this launch or the next.
    func couldNotName(_ videoId: String, now: Date = .now) {
        loadIfNeeded()
        // (Not an answer from Apple Music: where that failed, it's asked again.)
        known?[videoId, default: Entry(date: .distantPast)].unnamed = now
        save()
    }

    func wasUnnamed(_ videoId: String, now: Date = .now) -> Bool {
        loadIfNeeded()
        return known?[videoId]?.unnamed.map { now.timeIntervalSince($0) < Self.unnamedLasts } ?? false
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
            let trackId: Int?
            let artistId: Int?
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

    /// What a video's song may be called: YouTube's own names for it (its description's song, and
    /// YouTube Music's, in one script or both) and the one in the video's title.
    struct Names: Sendable {
        var songs: [String] = []
        var artists: [String] = []
        /// YouTube named the song itself.
        var named = false
    }

    nonisolated static func names(title: String, channel: String?, credits: [SongCredit]) -> Names {
        let artist = WatchKind.artistName(fromChannel: channel ?? "")
        var songs: [String] = [], artists: [String] = []
        func add(_ value: String?, to list: inout [String]) {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                  !list.contains(where: { plain($0) == plain(value) }) else { return }
            list.append(value)
        }
        // Several artists in the song's place ("缶缶 × yowanecity × さくしゃ2"): who, not what.
        func artistList(_ name: String, among artists: [String?]) -> [String]? {
            let parts = name.components(separatedBy: CharacterSet(charactersIn: "×✕✖&＆")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return parts.count >= 2 && parts.contains { part in artists.contains { plain($0 ?? "") == plain(part) } } ? parts : nil
        }
        for credit in credits {
            add(credit.artist, to: &artists)
            (credit.artists ?? []).forEach { add($0, to: &artists) }
        }
        add(artist, to: &artists)
        for credit in credits {
            if let name = credit.title, let list = artistList(name, among: artists) {
                list.forEach { add($0, to: &artists) }
                continue
            }
            // Both scripts at once ("うっせぇわ - Usseewa"): either may be how the store has it.
            if let name = credit.title {
                let parts = name.components(separatedBy: " - ")
                if parts.count == 2, script(of: parts[0]) != script(of: parts[1]) { parts.forEach { add($0, to: &songs) } }
                // YouTube sometimes gives the video's whole title as the song's: cleaned as one.
                add(songName(inTitle: name, artists: [credit.artist ?? artist] + artists), to: &songs)
            }
        }
        // "米津玄師  Kenshi Yonezu": each script on its own as well.
        for name in artists {
            let words = name.components(separatedBy: CharacterSet(charactersIn: " 　()（）/")).filter { !$0.isEmpty }
            let latin = words.filter { script(of: $0) == nil }.joined(separator: " ")
            let native = words.filter { script(of: $0) != nil }.joined(separator: " ")
            if !latin.isEmpty, !native.isEmpty { add(latin, to: &artists); add(native, to: &artists) }
        }
        add(songName(inTitle: title, artists: artists), to: &songs)
        return Names(songs: songs, artists: artists, named: credits.contains { $0.title.map { artistList($0, among: artists) == nil } ?? false && $0.artist != nil })
    }

    /// The song in a video's title: what Japanese quotation marks hold (YOASOBI「アイドル」), the side
    /// of a "/" or dash that isn't the artist ("怪獣の花唄 / Vaundy ： MUSIC VIDEO"), or what's left
    /// without the artist's name and the labels.
    nonisolated static func songName(inTitle title: String, artists: [String]) -> String {
        for (open, close) in [("「", "」"), ("『", "』")] {
            if let start = title.range(of: open), let end = title.range(of: close, range: start.upperBound..<title.endIndex) {
                let inside = String(title[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !inside.isEmpty { return inside }
            }
        }
        var bare = title.replacingOccurrences(of: #"【[^】]*】"#, with: " ", options: .regularExpression)
        bare = bare.replacingOccurrences(of: #"\s*[：:|｜]?\s*(official\s+)?(music\s+video|lyric(s)?\s+video|official\s+(video|audio|mv)|m/v|mv)\s*$"#,
                                         with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
        let parts = bare.components(separatedBy: CharacterSet(charactersIn: "/／")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count == 2, let song = parts.first(where: { part in !artists.contains { sameArtist($0, part) } }),
           parts.contains(where: { part in artists.contains { sameArtist($0, part) } }) { return song }
        // "米津玄師  Kenshi Yonezu  - Lemon": what stands before the dash is the artist, however it's written.
        for separator in [" - ", " – ", " — "] {
            guard let range = bare.range(of: separator) else { continue }
            let before = String(bare[..<range.lowerBound]), after = String(bare[range.upperBound...])
            if artists.contains(where: { sameArtist($0, before) }) { return WatchKind.songTitle(after.trimmingCharacters(in: .whitespaces), artist: "") }
            // The other way about: "AIYOU - Eve Music Video".
            if artists.contains(where: { plain($0) == plain(after) }) { return WatchKind.songTitle(before.trimmingCharacters(in: .whitespaces), artist: "") }
        }
        let artist = artists.first { name in bare.lowercased().hasPrefix(name.lowercased()) } ?? artists.first ?? ""
        return WatchKind.songTitle(bare.isEmpty ? title : bare, artist: artist)
    }

    /// The store country a piece of text is written for, by its script: nil for Latin.
    nonisolated static func script(of text: String) -> String? {
        var han = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0xFF66...0xFF9F: return "JP"
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: return "KR"
            case 0x0400...0x04FF: return "RU"
            case 0x0E00...0x0E7F: return "TH"
            case 0x0600...0x06FF: return "SA"
            case 0x0590...0x05FF: return "IL"
            case 0x0900...0x0DFF: return "IN"
            case 0x4E00...0x9FFF: han = true
            default: break
            }
        }
        return han ? "JP" : nil
    }

    /// The stores to ask, in order: the device's, then the ones the song and artist are written for
    /// (Han characters alone may be Japanese or Chinese).
    private static func stores(for names: Names) -> [String] {
        var stores = [storefront]
        for text in names.songs + names.artists {
            guard let home = script(of: text) else { continue }
            stores.append(home)
            let hanOnly = text.unicodeScalars.allSatisfy { !(0x3040...0x30FF).contains($0.value) }
            if home == "JP", hanOnly { stores.append("TW") }
        }
        var seen = Set<String>()
        return Array(stores.filter { seen.insert($0).inserted }.prefix(3))
    }

    /// nil: a request failed. `.some(nil)`: they answered and nothing matched.
    #if DEBUG
    /// For the checks, which never go online: answers in place of Apple's search, by title.
    nonisolated(unsafe) static var answersForChecks: [String: AppleMusicSong?]?
    #endif

    private static func lookUp(title: String, channel: String?, length: Int?, credits: [SongCredit]) async -> AppleMusicSong?? {
        #if DEBUG
        if let answers = answersForChecks { return answers[title] }
        #endif
        return await find(title: title, channel: channel, length: length, credits: credits)
    }

    private static func find(title: String, channel: String?, length: Int?, credits: [SongCredit]) async -> AppleMusicSong?? {
        let names = names(title: title, channel: channel, credits: credits)
        // Without an artist to check a result against, or a length to compare, no result could be
        // trusted: nothing is asked.
        guard !names.songs.isEmpty, let artist = names.artists.first, length != nil else { return .some(nil) }
        var failed = false
        var sameArtists: [Int: Bool] = [:]
        for store in stores(for: names) {
            // In its own store a name is written its own way: the songs and artists in that script first.
            let home = store != storefront
            let songs = home ? names.songs.filter { script(of: $0) != nil } + names.songs.filter { script(of: $0) == nil } : names.songs
            let by = (home ? names.artists.first { script(of: $0) != nil } : nil) ?? artist
            for song in songs.prefix(2) {
                guard let tracks = await search(["term": "\(song) \(by)", "entity": "song", "limit": "12"], store: store) else { failed = true; continue }
                var found = best(among: tracks, names: names, length: length)
                if found == nil {
                    // Right song, right length, and an artist written another way (米津玄師, Kenshi
                    // Yonezu): the same one if Apple's own entry for them, elsewhere, has the name.
                    let near = tracks.filter { fits($0, names: names, length: length, anyArtist: true) }
                    for id in Set(near.compactMap(\.artistId)).prefix(2) {
                        if sameArtists[id] == nil { sameArtists[id] = await isArtist(id, among: names.artists, stores: stores(for: names) + ["JP"]) }
                        if sameArtists[id] == true { found = best(among: near.filter { $0.artistId == id }, names: names, length: length, anyArtist: true) }
                    }
                }
                guard let found else { continue }
                // Found in another country's store: the same track, where it's sold here.
                if home {
                    guard let id = found.trackId else { continue }
                    guard let here = await lookup(["id": "\(id)"], store: storefront) else { failed = true; continue }
                    guard let track = here.first(where: { $0.trackId == id }) else { continue }
                    return .some(Self.song(track))
                }
                return .some(Self.song(found))
            }
        }
        // Named otherwise there ("088 // Hanami - 1 Hour …" is `OSF (088 "Hanami")`): by the artist and its telling
        // words, taken only when one track alone has them.
        if !failed, let term = tellingWords(inTitle: title, artists: names.artists) {
            guard let tracks = await search(["term": "\(artist) \(term)", "entity": "song", "limit": "25"], store: storefront) else { return nil }
            let alike = tracks.filter { track in
                guard let name = track.trackName, let by = track.artistName, track.trackViewUrl != nil else { return false }
                return names.artists.contains { wordedAlike(track: name, by: by, seconds: track.trackTimeMillis.map { $0 / 1000 }, title: title, artist: $0, length: length) }
            }
            if Set(alike.map { plain($0.trackName ?? "") }).count == 1, let found = alike.first { return .some(Self.song(found)) }
        }
        return failed ? nil : .some(nil)
    }

    private static let labels: Set<String> = ["hour", "hours", "hr", "min", "minutes", "ambient", "soundfield", "soundscape", "music", "mix", "official", "video", "audio", "lyric", "lyrics",
                                              "visualizer", "visualiser", "relaxing", "focus", "sleep", "study", "loop", "extended", "full", "album", "ost", "soundtrack", "mv", "hd", "4k", "hq"]

    nonisolated private static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// A title's own words, up to where it starts describing itself: "088 hanami". Nil when that says too little.
    nonisolated static func tellingWords(inTitle title: String, artists: [String]) -> String? {
        let known = Set(artists.flatMap(words))
        var kept: [String] = []
        for piece in title.components(separatedBy: CharacterSet(charactersIn: "/|-–—:•·()[]")) {
            let own = words(piece).filter { !known.contains($0) }
            if own.contains(where: labels.contains) { if kept.contains(where: { $0.count >= 4 }) { break } else { continue } }
            kept += own
            if kept.count >= 4 { break }
        }
        kept = Array(kept.prefix(5))
        return kept.count >= 2 && kept.contains { $0.count >= 4 } ? kept.joined(separator: " ") : nil
    }

    /// The same track under another wording: exactly the same artist and length, and every word of the
    /// track's name (the artist's initials aside) in the video's title, one of them its number.
    nonisolated static func wordedAlike(track: String, by: String, seconds: Int?, title: String, artist: String, length: Int?) -> Bool {
        guard plain(by) == plain(artist), let seconds, let length, abs(seconds - length) <= 5, versions(in: track) == versions(in: title) else { return false }
        let initials = words(by).compactMap(\.first).map(String.init).joined()
        let mine = words(track).filter { word in !(word.count >= 2 && word.count <= 4 && word.first == initials.first && word.allSatisfy(\.isLetter) && !words(title).contains(word)) }
        let theirs = Set(words(title))
        return mine.count >= 2 && mine.contains { $0.count >= 4 } && mine.contains { $0.allSatisfy(\.isNumber) } && mine.allSatisfy(theirs.contains)
    }

    private static func isArtist(_ id: Int, among names: [String], stores: [String]) async -> Bool {
        var asked = Set<String>()
        for store in stores where asked.insert(store).inserted {
            guard let found = await lookup(["id": "\(id)"], store: store) else { continue }
            if found.contains(where: { entry in names.contains { sameArtist($0, entry.artistName ?? "") } }) { return true }
        }
        return false
    }

    private static func search(_ items: [String: String], store: String) async -> [Response.Track]? { await ask("search", items, store: store) }
    private static func lookup(_ items: [String: String], store: String) async -> [Response.Track]? { await ask("lookup", items, store: store) }

    /// nil when the request failed; an empty list when it was refused as asked (a country without a store).
    private static func ask(_ path: String, _ items: [String: String], store: String) async -> [Response.Track]? {
        var components = URLComponents(string: "https://itunes.apple.com/\(path)")!
        components.queryItems = items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } + [URLQueryItem(name: "country", value: store)]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        // A session of its own that keeps nothing: no cookies sent or stored.
        guard let (data, response) = try? await session.data(for: request), let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
        // Too many requests (403, 429) is a failure to try again; any other refusal is an answer.
        if (400..<500).contains(status), status != 403, status != 429 { return [] }
        guard status == 200, let decoded = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        return decoded.results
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
    nonisolated private static let versionWords = ["instrumental", "karaoke", "acapella", "a cappella", "sped up", "slowed", "remix", "live", "cover",
                                       "acoustic", "demo", "8d", "nightcore", "tribute", "tour", "concert", "inst", "replica"]

    nonisolated private static func versions(in title: String) -> Set<String> {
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
        // (A name in Japanese, Chinese or Korean says as much in two characters.)
        guard !short.isEmpty, short.joined().count >= (script(of: short.joined()) == nil ? 4 : 2), long.count >= short.count else { return false }
        return (0...(long.count - short.count)).contains { Array(long[$0..<($0 + short.count)]) == short }
    }

    /// Whether a catalogue track is the video's song: the same artist, the same title (one may carry
    /// more, such as "ft. Daddy Yankee" or "- Remastered"), and about the same length.
    nonisolated static func agrees(track: String, by trackArtist: String, seconds: Int?, song: String, artist: String, length: Int?, named: Bool = false) -> Bool {
        let (t, s) = (core(track), core(song))
        guard sameArtist(trackArtist, artist) else { return false }
        guard !t.isEmpty, t == s, versions(in: track) == versions(in: song) else { return false }
        // A music video runs a little longer or shorter than the record (an intro, an outro).
        // Where YouTube itself names the song, its video can have a story around it ("Despacito").
        if let seconds, let length, length - seconds > (named ? 90 : 25) || seconds - length > 25 { return false }
        return true
    }

    private static func fits(_ track: Response.Track, names: Names, length: Int?, anyArtist: Bool = false) -> Bool {
        guard let name = track.trackName, let by = track.artistName, track.trackViewUrl != nil else { return false }
        let seconds = track.trackTimeMillis.map { $0 / 1000 }
        return names.songs.contains { song in
            (anyArtist ? [by] : names.artists).contains {
                agrees(track: name, by: by, seconds: seconds, song: song, artist: $0, length: length, named: names.named)
            }
        }
    }

    private static func best(among tracks: [Response.Track], names: Names, length: Int?, anyArtist: Bool = false) -> Response.Track? {
        // The plainest title first (not "(… Dome Tour)" of it), then the closest length.
        func extra(_ track: Response.Track) -> Int {
            names.songs.contains { plain($0) == plain(track.trackName ?? "") } ? 0 : 1
        }
        func gap(_ track: Response.Track) -> Int {
            track.trackTimeMillis.flatMap { millis in length.map { abs(millis / 1000 - $0) } } ?? 0
        }
        return tracks.filter { fits($0, names: names, length: length, anyArtist: anyArtist) }
            .min { (extra($0), gap($0)) < (extra($1), gap($1)) }
    }

    private static func song(_ track: Response.Track) -> AppleMusicSong? {
        guard let name = track.trackName, let by = track.artistName, let link = track.trackViewUrl.flatMap(URL.init(string:)) else { return nil }
        // Sharper artwork than the 100 px the search returns.
        let artwork = track.artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100", with: "300x300")) }
        return AppleMusicSong(title: name, artist: by, url: link, artwork: artwork)
    }
}

#if !os(tvOS)
/// The row under the player: artwork, the song and artist, and that it opens in Apple Music.
struct AppleMusicRow: View {
    let song: AppleMusicSong
    @Environment(\.openURL) private var openURL

    var body: some View {
        // A button rather than a link: every way of opening the song goes through `open`, so what's
        // playing carries on as sound with no picture floating over Apple Music.
        Button(action: open) {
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
        .accessibilityAddTraits(.isLink)
    }

    private func open() {
        #if os(iOS)
        PictureInPictureOwner.leavingForMusic()
        #endif
        openURL(song.url)
    }
}
#endif
