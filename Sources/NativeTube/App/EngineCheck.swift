import Foundation

/// `NativeTube --engine-check`: exercises the JavaScriptCore engine end to end (search, streams,
/// HLS index, related, comments, channel) and exits. Used after engine updates and in CI-style runs.
enum EngineCheck {
    static var isRequested: Bool { CommandLine.arguments.contains("--engine-check") }

    static func runAndExit() -> Never {
        let done = DispatchSemaphore(value: 0)
        var failures = 0
        Task.detached {
            func check(_ name: String, _ body: () async throws -> String) async {
                let start = Date()
                do {
                    let detail = try await body()
                    print("✓ \(name) (\(Int(Date().timeIntervalSince(start) * 1000)) ms) \(detail)")
                } catch {
                    failures += 1
                    print("✗ \(name): \(error.localizedDescription)")
                }
            }
            let engine = YouTubeEngine.shared
            var first: VideoSummary?
            await check("search") {
                let results = try await engine.search("blender donut tutorial")
                first = results.first
                guard results.count > 5, first?.channelId != nil else { throw URLError(.cannotParseResponse) }
                return "\(results.count) videos"
            }
            guard let video = first else { done.signal(); return }
            await check("video + HLS index") {
                let details = try await engine.video(video.id)
                let source = try HLSSource(details: details)
                let playlist = try await source.debugMediaPlaylist(for: source.videoFormats[0])
                let segments = playlist.components(separatedBy: "#EXTINF").count - 1
                return "\(source.videoFormats.count) video variants, top \(source.videoFormats[0].height ?? 0)p, \(segments) segments"
            }
            await check("watch extras") {
                let extras = try await engine.watchExtras(video.id)
                return "\(extras.related.count) related"
            }
            await check("comments") {
                let page = try await engine.comments(video.id)
                return "\(page.comments.count) comments, more: \(page.next != nil)"
            }
            await check("channel") {
                let page = try await engine.channel(video.channelId!)
                var moreCount = 0
                if let token = page.next { moreCount = try await engine.channelVideos(continuation: token).videos.count }
                return "\(page.name): \(page.videos.count) + \(moreCount) videos"
            }
            done.signal()
        }
        done.wait()
        exit(failures == 0 ? 0 : 1)
    }
}
