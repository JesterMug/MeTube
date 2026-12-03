import Foundation
#if !os(tvOS)
import MusicKit
#endif

/// The Apple Music library, where that's been allowed (Settings; off until then): whose music someone
/// loves, from what they play there (how often and how lately) more than from what they've added, and
/// their favourite songs, for mixes to bring in ones not yet played in KoTube. Only names, titles and
/// these weights, kept on this device with the taste record; nothing is added to the library or
/// changed in it.
enum AppleMusicLibrary {
    static let enabledKey = "personalisation.appleMusic"
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    private static func file(_ profile: String) -> URL { TasteProfile.folder.appending(path: "artists-\(profile.isEmpty ? "main" : profile).json") }

    /// Artist → weight, as last read.
    static func artists(_ profile: String) -> [String: Double] {
        guard isEnabled else { return [:] }
        return (try? Data(contentsOf: file(profile))).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
    }

    /// A song from the library, as mixes see it.
    struct Favourite: Codable, Sendable, Equatable {
        var title: String
        var artist: String
        var seconds: Int?
        /// How much it's loved: played often, and lately.
        var score: Double
    }

    private static func favouritesFile(_ profile: String) -> URL { TasteProfile.folder.appending(path: "library-songs-\(profile.isEmpty ? "main" : profile).json") }

    /// The library's most loved songs, best first (empty unless allowed).
    static func favourites(_ profile: String) -> [Favourite] {
        guard isEnabled else { return [] }
        return (try? Data(contentsOf: favouritesFile(profile))).flatMap { try? JSONDecoder().decode([Favourite].self, from: $0) } ?? []
    }

    /// How much a song in the library says: kept at all (a little), played (by the square root of how
    /// often, so a few hundred plays don't drown the rest), lately more than long ago (half as much
    /// every four months), and newly added (a fresh find).
    static func love(plays: Int, lastPlayed: Date?, added: Date?, now: Date = .now) -> Double {
        let lately = lastPlayed.map { pow(0.5, max(0, now.timeIntervalSince($0)) / (120 * 86_400)) } ?? 0.3
        let fresh = added.map { now.timeIntervalSince($0) < 30 * 86_400 } ?? false
        return 0.25 + Double(max(0, plays)).squareRoot() * lately + (fresh ? 0.5 : 0)
    }

    /// An artist's weight from their songs' love: like a few full viewings at most.
    static func weight(of love: Double) -> Double { min(2, 0.3 * love.squareRoot()) }

    static func forget(_ profile: String) {
        try? FileManager.default.removeItem(at: file(profile))
        try? FileManager.default.removeItem(at: favouritesFile(profile))
        LibraryFinds.forget(profile)
    }

    #if os(tvOS)
    static func refresh(_ profile: String) async {}
    #else
    /// Asks, once; true when the library may be read.
    static func requestAccess() async -> Bool { await MusicAuthorization.request() == .authorized }

    static func refresh(_ profile: String) async {
        guard isEnabled, TasteProfile.isEnabled, MusicAuthorization.currentStatus == .authorized else { return }
        var request = MusicLibraryRequest<Song>()
        request.limit = 5_000
        request.sort(by: \.libraryAddedDate, ascending: false)
        guard let songs = try? await request.response().items, !Task.isCancelled else { return }
        let now = Date.now
        var loved: [String: Double] = [:]
        var favourites: [Favourite] = []
        for song in songs where !song.artistName.isEmpty {
            let love = love(plays: song.playCount ?? 0, lastPlayed: song.lastPlayedDate, added: song.libraryAddedDate, now: now)
            loved[song.artistName, default: 0] += love
            // Played, or just added: a song someone wants to hear.
            if (song.playCount ?? 0) > 0 || love > 0.7 {
                favourites.append(Favourite(title: song.title, artist: song.artistName, seconds: song.duration.map { Int($0.rounded()) }, score: love))
            }
        }
        // A few dozen artists at most, each a modest share: what's played here still says more.
        let kept = loved.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(80)
        let weights = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, weight(of: $0.value)) })
        if let data = try? JSONEncoder().encode(weights) { TasteProfile.write(data, to: file(profile)) }
        let best = favourites.sorted { ($0.score, $1.title) > ($1.score, $0.title) }.prefix(150)
        if let data = try? JSONEncoder().encode(Array(best)) { TasteProfile.write(data, to: favouritesFile(profile)) }
    }
    #endif
}
