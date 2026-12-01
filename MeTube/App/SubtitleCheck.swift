#if DEBUG && !os(tvOS)
import Foundation

extension EngineCheck {
    /// `MeTube --subtitle-check [videoId] [from seconds]`: captions made on this device for a video, the
    /// way the player makes them (`DeviceCaptions`), from a point in it: how long until the first lines
    /// and until the whole video is done, how many lines, and the lines around the starting point.
    /// Forgets any kept for the video first.
    static func subtitleCheckAndExit() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        Task {
            let args = CommandLine.arguments
            let index = args.firstIndex(of: "--subtitle-check") ?? 0
            let rest = args.dropFirst(index + 1).prefix { !$0.hasPrefix("-") }
            let id = rest.first ?? "dQw4w9WgXcQ"
            let from = rest.dropFirst().first.flatMap(Double.init) ?? 0
            try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "MeTube/Captions/\(id).json"))
            do {
                let details = try await YouTubeEngine.shared.video(id)
                print("\(details.title) (\(details.lengthSeconds ?? 0) s, \(details.captions.count) YouTube caption tracks), from \(Int(from)) s")
                // `--hear`: only a few short stretches, as when working out what a video is about.
                if args.contains("--hear") {
                    let start = Date.now
                    guard let manifest = details.hlsManifestUrl.flatMap(URL.init(string:)) else { print("✗ no stream"); exit(1) }
                    let heard = try await DeviceCaptions.samples(manifest: manifest, count: VideoInside.sections, seconds: 20)
                    print(String(format: "  %d lines in %.1f s", heard.count, Date.now.timeIntervalSince(start)))
                    let said = VideoInside.said(heard, length: Double(details.lengthSeconds ?? 0), replayed: nil)
                    for line in said?.lines ?? [] { print("  “\(line)”") }
                    print("  outline: \(said?.outline.map { $0.joined(separator: " ") }.joined(separator: " | ") ?? "-")")
                    exit(0)
                }
                let began = Date.now
                var firstAt: Double?, latest: [HLSSource.Cue] = []
                for try await event in DeviceCaptions.make(videoId: id, manifest: details.hlsManifestUrl.flatMap(URL.init(string:)), from: from) {
                    switch event {
                    case .preparing: print("  getting the speech model…")
                    case .cues(let cues):
                        if firstAt == nil, !cues.isEmpty { firstAt = Date.now.timeIntervalSince(began); print(String(format: "  first lines after %.2f s", firstAt!)) }
                        latest = cues
                    case .finished: print(String(format: "  finished after %.2f s: %d lines", Date.now.timeIntervalSince(began), latest.count))
                    }
                }
                let around = latest.filter { $0.start >= Int(from * 1000) }.prefix(10)
                for cue in around { print(String(format: "  [%7.2f–%7.2f] %@", Double(cue.start) / 1000, Double(cue.end) / 1000, cue.text as NSString)) }
                let longest = latest.map(\.text.count).max() ?? 0
                let overlaps = zip(latest, latest.dropFirst()).filter { $0.end > $1.start }.count
                print("  longest line \(longest) characters, \(overlaps) overlapping, kept: \(DeviceCaptions.saved(id) != nil)")
                exit(0)
            } catch {
                print("✗ \(error.localizedDescription)")
                exit(1)
            }
        }
        dispatchMain()
    }
}
#endif
