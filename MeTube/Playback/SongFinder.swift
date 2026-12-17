#if !os(tvOS)
import AVFoundation
import Foundation
import ShazamKit

/// Names a song by its sound, with Shazam, for a music video that names it nowhere: a few seconds of
/// its audio stream become a fingerprint on this device, and only that fingerprint is sent to Apple.
/// Asked at most once per video.
///
/// One match can be wrong (an hour of ambient sound was named a New Order song): two parts of the
/// video have to be the same song, and as far apart in it as they are in the video.
enum SongFinder {
    @MainActor private static var asked: Set<String> = []

    @MainActor static func song(videoId: String, manifest: URL?, length: Int) async -> AppleMusicSong? {
        guard let manifest, length > 60, asked.insert(videoId).inserted else { return nil }
        // (Listened to before, in an earlier launch, and not recognised.)
        guard await !AppleMusic.shared.wasUnnamed(videoId) else { return nil }
        let answer = await Task.detached(priority: .utility) { await find(manifest, length: Double(length)) }.value
        switch answer {
        case .song(let song): return song
        case .none:
            await AppleMusic.shared.couldNotName(videoId)
            return nil
        // Not answered: asked again in a while (`isUnanswered`), or another time.
        case .unanswered: asked.remove(videoId); return nil
        }
    }

    @MainActor static func isUnanswered(_ videoId: String) -> Bool { !asked.contains(videoId) }

    private enum Answer { case song(AppleMusicSong), none, unanswered }

    struct Heard: Sendable {
        var id: String
        var offset: TimeInterval
        var at: Double
    }

    /// The same song, and the two parts about as far apart in it as in the video (a stream's pieces and a match's start are each a few seconds loose).
    static func agree(_ first: Heard, _ second: Heard) -> Bool {
        first.id == second.id && abs((second.offset - first.offset) - (second.at - first.at)) < 8
    }

    private static func find(_ manifest: URL, length: Double) async -> Answer {
        // Close enough together that both fall inside a song with an intro or an ending of its own.
        let places = [length * 0.35, min(length * 0.6, length * 0.35 + 45)]
        var found: (song: AppleMusicSong, heard: Heard)?
        for place in places {
            switch await hear(manifest, at: place) {
            case .unanswered: return .unanswered
            case .none: return .none
            case .match(let song, let heard):
                guard let first = found else { found = (song, heard); continue }
                return agree(first.heard, heard) ? .song(first.song) : .none
            }
        }
        return .none
    }

    private enum Part { case match(AppleMusicSong, Heard), none, unanswered }

    private static func hear(_ manifest: URL, at position: Double) async -> Part {
        guard let sample = try? await DeviceCaptions.sample(manifest: manifest, at: position, seconds: 12) else { return .unanswered }
        let generator = SHSignatureGenerator()
        guard (try? generator.append(sample.sound, at: nil)) != nil else { return .unanswered }
        for attempt in 0..<3 {
            let result = await SHSession().result(from: generator.signature())
            #if DEBUG
            if case .match(let match) = result { print("[shazam] at \(sample.start): \(match.mediaItems.map { "\($0.title ?? "") by \($0.artist ?? "") id \($0.shazamID ?? "-") offset \($0.matchOffset) skew \($0.frequencySkew) confidence \($0.confidence)" })") } else { print("[shazam] at \(Int(sample.start)): \(result)") }
            #endif
            switch result {
            case .match(let match):
                guard let item = match.mediaItems.first, let title = item.title, let artist = item.artist, let url = item.appleMusicURL else { return .none }
                // Off-key by more than a trace: something like it, not it.
                guard abs(item.frequencySkew) < 0.01 else { return .none }
                let id = item.shazamID ?? item.appleMusicID ?? "\(title)|\(artist)"
                return .match(AppleMusicSong(title: title, artist: artist, url: url, artwork: item.artworkURL), Heard(id: id, offset: item.matchOffset, at: sample.start))
            case .noMatch: return .none
            case .error(let error, _):
                Log.playback.notice("shazam: \(error.logged, privacy: .public)")
                if attempt < 2 { try? await Task.sleep(for: .seconds(4)) }
            }
        }
        return .unanswered
    }
}
#endif
