#if DEBUG
import Foundation

extension EngineCheck {
    /// `MeTube --route-check [videoId]`: each playback route on its own, in this app: can it play past
    /// the first minute?
    /// HLS: the segment at 90%. Direct streams: bytes at 90% of the MP4 video stream, asked for both ways
    /// AVPlayer and downloads ask. Prints each; exits 1 if the HLS route fails (the direct routes
    /// are information: YouTube wants a token for most videos' direct streams now).
    static func routeCheckAndExit() -> Never {
        Task {
            let args = CommandLine.arguments
            let given = args.firstIndex(of: "--route-check").flatMap { args.indices.contains($0 + 1) && !args[$0 + 1].hasPrefix("-") ? args[$0 + 1] : nil }
            let engine = YouTubeEngine.shared
            var id = given ?? ""
            if id.isEmpty, let first = try? await engine.search("blender donut tutorial").videos.first { id = first.id }
            guard !id.isEmpty else { print("✗ no video to try"); exit(1) }
            print("video \(id)")
            var failures = 0
            // The token route needs the app's window (BotGuard runs in a web view on screen), which
            // checks run before; it's tried in the running app with `--demo-route pot --demo-seek 0.9`.
            print("· pot: not tried here (needs the app's window); use --demo-route pot --demo-seek 0.9")
            for route in ["hls", "ios", "tv"] {
                let began = Date.now
                do {
                    let details = try await engine.video(id, route: route)
                    let detail: String
                    if route == "hls" {
                        guard let manifest = details.hlsManifestUrl.flatMap(URL.init(string:)) else { throw URLError(.resourceUnavailable) }
                        let master = String(decoding: try await PrivateNetwork.session.data(from: manifest).0, as: UTF8.self)
                        guard let media = master.split(separator: "\n").last(where: { $0.hasPrefix("https://") }).flatMap({ URL(string: String($0)) })
                        else { throw URLError(.badURL) }
                        let playlist = String(decoding: try await PrivateNetwork.session.data(from: media).0, as: UTF8.self)
                        let segments = playlist.split(separator: "\n").filter { $0.hasPrefix("https://") }
                        guard let late = URL(string: String(segments[segments.count * 9 / 10])) else { throw URLError(.badURL) }
                        let status = try await statusOf(URLRequest(url: late))
                        guard status == 200 else { throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "segment at 90% returned \(status)"]) }
                        detail = "\(segments.count) segments, 90% segment 200"
                    } else {
                        guard details.route == route else { throw URLError(.unknown, userInfo: [NSLocalizedDescriptionKey: "got route \(details.route ?? "none")"]) }
                        guard let format = details.formats.first(where: { $0.hasVideo && !$0.hasAudio && $0.mimeType.contains("mp4") && $0.contentLength != nil }),
                              let length = format.contentLength else { throw URLError(.resourceUnavailable, userInfo: [NSLocalizedDescriptionKey: "no MP4 video stream"]) }
                        let start = length * 9 / 10
                        guard let ranged = URL(string: "\(format.url)&range=\(start)-\(start + 20_000)"), let plain = URL(string: format.url) else { throw URLError(.badURL) }
                        let byParameter = try await statusOf(URLRequest(url: ranged))
                        var headerRequest = URLRequest(url: plain)
                        headerRequest.setValue("bytes=\(start)-\(start + 20_000)", forHTTPHeaderField: "Range")
                        let byHeader = try await statusOf(headerRequest)
                        guard byParameter == 200, byHeader == 206 || byHeader == 200 else {
                            throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "bytes at 90%: \(byParameter) (range parameter), \(byHeader) (Range header)"])
                        }
                        detail = "\(details.formats.count) streams, bytes at 90% \(byParameter)/\(byHeader)"
                    }
                    print("✓ \(route) (\(Int(Date.now.timeIntervalSince(began) * 1000)) ms) \(detail)")
                } catch {
                    if route == "hls" { failures += 1 }
                    print("✗ \(route): \(error.localizedDescription)")
                }
            }
            print(failures == 0 ? "The HLS route plays." : "The HLS route failed.")
            exit(failures == 0 ? 0 : 1)
        }
        dispatchMain()
    }

    private static func statusOf(_ request: URLRequest) async throws -> Int {
        let (_, response) = try await PrivateNetwork.session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
}
#endif
