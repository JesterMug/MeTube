#if DEBUG
import Foundation

extension EngineCheck {
    /// `--music-check <id> <id> …`: for each video, the names worked out for its song, what's found on
    /// Apple Music, and the radio Autoplay would play after it.
    static func musicCheckAndExit() -> Never {
        let args = CommandLine.arguments
        let ids = args.drop { $0 != "--music-check" }.dropFirst().prefix { !$0.hasPrefix("-") }
        Task { @MainActor in
            for id in ids {
                guard let details = try? await YouTubeEngine.shared.video(id, avoid: [], route: nil) else { print("\(id): no details"); continue }
                let extras = try? await YouTubeEngine.shared.watchExtras(id)
                let radio = extras?.category == "Music" ? try? await YouTubeEngine.shared.musicRadio(id) : nil
                let credits = [extras?.song, radio?.song].compactMap { $0 }
                let names = AppleMusic.names(title: details.title, channel: details.author, credits: credits)
                print("## \(details.title) | \(details.author ?? "?") | \(details.lengthSeconds ?? 0)s | \(extras?.category ?? "?")")
                print("   names: \(names.songs) by \(names.artists)")
                if extras?.category == "Music" {
                    let found = await AppleMusic.shared.song(videoId: id + UUID().uuidString, title: details.title, channel: details.author, length: details.lengthSeconds, credits: credits)
                    print("   apple: \(found.map { "\($0.title) — \($0.artist) \($0.url.absoluteString)" } ?? "NOT FOUND")")
                }
                if let radio {
                    let current = VideoSummary(id: id, title: details.title, author: details.author, channelId: details.channelId, duration: nil, thumbnail: nil, views: nil, published: nil)
                    let lineup = Autoplay.radioLineup(after: current, radio: radio.tracks, played: [], library: Autoplay.Library())
                    print("   radio: \(radio.tracks.count) → \(lineup.count): " + lineup.prefix(6).map { "\($0.title) (\($0.author ?? "?"))" }.joined(separator: " · "))
                }
            }
            exit(0)
        }
        dispatchMain()
    }
}
#endif
