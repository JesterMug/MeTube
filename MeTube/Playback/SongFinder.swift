#if !os(tvOS)
import AVFoundation
import Foundation
import ShazamKit

/// Names a song by its sound, with Shazam, for a music video that names it nowhere: twelve seconds of
/// its audio stream become a fingerprint on this device, and only that fingerprint is sent to Apple.
/// Asked at most once per video.
enum SongFinder {
    @MainActor private static var asked: Set<String> = []

    @MainActor static func song(videoId: String, manifest: URL?, length: Int) async -> AppleMusicSong? {
        guard let manifest, length > 40, asked.insert(videoId).inserted else { return nil }
        return await Task.detached(priority: .utility) { try? await find(manifest, at: Double(length) * 0.35) }.value
    }

    private static func find(_ manifest: URL, at position: Double) async throws -> AppleMusicSong? {
        guard let sound = try await DeviceCaptions.sample(manifest: manifest, at: position, seconds: 12) else { return nil }
        let generator = SHSignatureGenerator()
        try generator.append(sound, at: nil)
        let result = await SHSession().result(from: generator.signature())
        if case .error(let error, _) = result { Log.playback.notice("shazam: \(String(describing: error), privacy: .public)") }
        #if DEBUG
        print("[shazam] \(sound.frameLength) frames at \(sound.format.sampleRate): \(result)")
        #endif
        guard case .match(let match) = result, let item = match.mediaItems.first,
              let title = item.title, let artist = item.artist, let url = item.appleMusicURL else { return nil }
        return AppleMusicSong(title: title, artist: artist, url: url, artwork: item.artworkURL)
    }
}
#endif
