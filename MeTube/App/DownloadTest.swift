#if DEBUG && !os(tvOS)
import AVFoundation
import Foundation

/// `--download-test <id> [height]`: downloads a video with AVAssetDownloadTask and reports what landed.
final class DownloadTest: NSObject, AVAssetDownloadDelegate {
    static func run() -> Never {
        let args = CommandLine.arguments
        if let at = args.firstIndex(of: "--shrink-test"), args.indices.contains(at + 1) {
            let package = URL(filePath: args[at + 1])
            Task {
                let start = Date.now
                do {
                    let file = try await DownloadConverter.convert(package, into: URL.temporaryDirectory.appending(path: "shrink-test")) { true }
                    let size = (try? file?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    print("shrunk to \(size / 1024) KB in \(Int(Date.now.timeIntervalSince(start))) s: \(file?.path ?? "not H.264")")
                } catch { print("kept: \(error.localizedDescription)") }
                exit(0)
            }
            dispatchMain()
        }
        let i = args.firstIndex(of: "--download-test")!
        let id = args.indices.contains(i + 1) ? args[i + 1] : "jNQXAC9IVRw"
        let height = args.indices.contains(i + 2) ? Int(args[i + 2]) ?? 720 : 720
        let test = DownloadTest()
        Task { await test.start(id: id, height: height) }
        while !test.done { RunLoop.main.run(until: .now + 0.2) }
        exit(0)
    }

    var done = false
    var session: AVAssetDownloadURLSession!
    var location: URL?

    func start(id: String, height: Int) async {
        do {
            let details = try await YouTubeEngine.shared.video(id, fresh: true)  // (as the app does)
            guard let master = details.hlsManifestUrl.flatMap(URL.init(string:)) else { print("no HLS (route \(details.route ?? "none"))"); done = true; return }
            let config = URLSessionConfiguration.background(withIdentifier: "dev.metube.downloadtest.\(UUID().uuidString)")
            session = AVAssetDownloadURLSession(configuration: config, assetDownloadDelegate: self, delegateQueue: .main)
            let configuration: AVAssetDownloadConfiguration
            if height == 0 {
                // `0`: the sound alone, as the app's Audio Only download fetches it.
                let text = String(decoding: try await PrivateNetwork.session.data(from: master).0, as: UTF8.self)
                guard let best = HLSSource.bestAudio(in: HLSSource.preferOriginalAudio(text), relativeTo: master) else { print("no audio"); done = true; return }
                print("audio group \(best.group), codec \(best.codec)")
                configuration = AVAssetDownloadConfiguration(asset: AVURLAsset(url: best.url), title: details.title)
            } else {
                let asset = AVURLAsset(url: master)
                let text = String(decoding: try await PrivateNetwork.session.data(from: master).0, as: UTF8.self)
                let chosen = CommandLine.arguments.contains("--plain") ? nil : await DownloadCodec.qualifier(of: asset, master: text, height: height)
                print("chosen:", chosen.map { "\($0)" } ?? "none")
                let qualifier = chosen ?? AVAssetVariantQualifier(predicate: AVAssetVariantQualifier.predicate(forPresentationHeight: CGFloat(height), operatorType: .lessThanOrEqualTo))
                configuration = AVAssetDownloadConfiguration(asset: asset, title: details.title)
                configuration.primaryContentConfiguration.variantQualifiers = [qualifier]
            }
            let task = session.makeAssetDownloadTask(downloadConfiguration: configuration)
            print("starting \(details.title) up to \(height)p")
            task.resume()
        } catch { print("error \(error)"); done = true }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        self.location = location
        print("will download to \(location.path)")
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange,
                    totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        let loaded = loadedTimeRanges.map { $0.timeRangeValue.duration.seconds }.reduce(0, +)
        print(String(format: "progress %.0f%%", loaded / timeRangeExpectedToLoad.duration.seconds * 100))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { print("failed: \(error)") }
        if let location {
            let size = (FileManager.default.enumerator(at: location, includingPropertiesForKeys: [.fileSizeKey])?
                .compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } }.reduce(0, +)) ?? 0
            print("done: \(size / 1024) KB at \(location.path)")
            Task {
                let asset = AVURLAsset(url: location)
                let playable = (try? await asset.load(.isPlayable)) ?? false
                let duration = (try? await asset.load(.duration))?.seconds ?? 0
                let tracks = (try? await asset.load(.tracks))?.map(\.mediaType.rawValue) ?? []
                print("offline asset playable=\(playable) duration=\(duration) tracks=\(tracks)")
                self.done = true
            }
        } else { done = true }
    }
}
#endif
