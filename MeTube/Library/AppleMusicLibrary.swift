import Foundation
#if !os(tvOS)
import MusicKit
#endif

/// The artists in the Apple Music library, where that's been allowed (Settings; off until then): a
/// strong sign of whose music someone likes. Only the names and how many songs of each, kept on this
/// device with the taste record; nothing is added to the library or changed in it.
enum AppleMusicLibrary {
    static let enabledKey = "personalisation.appleMusic"
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    private static func file(_ profile: String) -> URL { TasteProfile.folder.appending(path: "artists-\(profile.isEmpty ? "main" : profile).json") }

    /// Artist → weight, as last read.
    static func artists(_ profile: String) -> [String: Double] {
        guard isEnabled else { return [:] }
        return (try? Data(contentsOf: file(profile))).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
    }

    static func forget(_ profile: String) { try? FileManager.default.removeItem(at: file(profile)) }

    #if os(tvOS)
    static func refresh(_ profile: String) async {}
    #else
    /// Asks, once; true when the library may be read.
    static func requestAccess() async -> Bool { await MusicAuthorization.request() == .authorized }

    static func refresh(_ profile: String) async {
        guard isEnabled, TasteProfile.isEnabled, MusicAuthorization.currentStatus == .authorized else { return }
        var request = MusicLibraryRequest<Song>()
        request.limit = 2_000
        request.sort(by: \.libraryAddedDate, ascending: false)
        guard let songs = try? await request.response().items, !Task.isCancelled else { return }
        var counts: [String: Double] = [:]
        for song in songs where !song.artistName.isEmpty { counts[song.artistName, default: 0] += 1 }
        // A few dozen at most, each a modest share: what's played here still says more.
        let kept = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(80)
        let weights = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, min(2, 0.3 * $0.value.squareRoot())) })
        if let data = try? JSONEncoder().encode(weights) { TasteProfile.write(data, to: file(profile)) }
    }
    #endif
}
