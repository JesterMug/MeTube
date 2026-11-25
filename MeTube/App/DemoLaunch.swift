#if DEBUG
import AVFoundation
import Foundation
import SwiftData

/// Debug-only launch arguments for driving the app from the command line (simulators, screenshots):
///   --demo-seed            add a few sample subscriptions if the library is empty
///   --demo-tab <name>      feed | history | channels | search
///   --demo-search <query>  open Search and run the query
///   --demo-video <id>      open the watch page for a video
///   --demo-palette <query> open the ⌘K palette with a query typed in
///   --demo-seek <fraction> after a few seconds, seek to that fraction of the video and log progress
///   --demo-at <seconds>    after a few seconds, seek there and log the playhead for 16s (SponsorBlock checks)
enum DemoLaunch {
    static func value(_ key: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static var wantsSeed: Bool { CommandLine.arguments.contains("--demo-seed") }

    /// Seeks (twice, far apart) and prints the playhead every 2s, so a stall shows up in the log.
    @MainActor
    static func exerciseSeeking(_ player: AVPlayer) {
        let fraction = value("--demo-seek").flatMap(Double.init)
        let at = value("--demo-at").flatMap(Double.init)
        guard fraction != nil || at != nil else { return }
        Task { @MainActor in
            func log(_ label: String) {
                let item = player.currentItem
                let size = item?.presentationSize ?? .zero
                print("[seek] \(label) t=\(Int(player.currentTime().seconds)) rate=\(player.rate) status=\(item?.status.rawValue ?? -1) " +
                      "stalled=\(player.timeControlStatus == .waitingToPlayAtSpecifiedRate) size=\(Int(size.width))x\(Int(size.height)) " +
                      "err=\(item?.error?.localizedDescription ?? "-")")
                fflush(stdout)
            }
            try? await Task.sleep(for: .seconds(6))
            log("start")
            if let at {
                await player.seek(to: CMTime(seconds: at, preferredTimescale: 600))
                log("seeked to \(Int(at))")
                for i in 1...8 { try? await Task.sleep(for: .seconds(2)); log("+\(i * 2)s") }
                return
            }
            guard let fraction else { return }
            for target in [fraction, fraction / 3] {
                let duration = player.currentItem?.duration.seconds ?? 0
                guard duration.isFinite, duration > 0 else { log("no duration"); return }
                await player.seek(to: CMTime(seconds: duration * target, preferredTimescale: 600))
                log("seeked to \(Int(duration * target))")
                for i in 1...5 { try? await Task.sleep(for: .seconds(2)); log("+\(i * 2)s") }
            }
        }
    }

    /// `--demo-watch-later N`: fills Watch Later with N videos (real thumbnails, distinct ids), to test
    /// a big library's layout and speed. Only when Watch Later is empty.
    @MainActor
    static func seedWatchLater(_ context: ModelContext) {
        guard let count = value("--demo-watch-later").flatMap(Int.init), count > 0 else { return }
        let list = context.watchLater()
        guard context.items(in: list.playlistId).isEmpty else { return }
        let real = ["dQw4w9WgXcQ", "jNQXAC9IVRw", "9bZkp7q19f0", "kJQP7kiw5Fk", "w6uX9jamcwQ", "fJ9rUzIMcZQ"]
        for i in 0..<count {
            let source = real[i % real.count]
            let video = VideoSummary(id: "seed\(i)_\(source)", title: i % 7 == 0 ? "An unusually long video title that goes on and on to check wrapping across several lines \(i)" : "Seeded video \(i)",
                                     author: "Seed Channel", channelId: nil, duration: "\(3 + i % 40):\(String(format: "%02d", i % 60))",
                                     thumbnail: "https://i.ytimg.com/vi/\(source)/hqdefault.jpg", views: "\(i)K views", published: "1 day ago")
            context.insert(PlaylistItem(playlistId: list.playlistId, video: video, lengthSeconds: 180 + i * 7,
                                        addedAt: Date.now.addingTimeInterval(-Double(i))))
        }
        try? context.save()
    }

    @MainActor
    static func seedIfNeeded(_ context: ModelContext) {
        seedWatchLater(context)
        guard wantsSeed, ((try? context.fetchCount(FetchDescriptor<Subscription>())) ?? 0) == 0 else { return }
        let samples = [
            ("UC6nSFpj9HTCZ5t-N3Rm3-HA", "Vsauce"),
            ("UCdemoCircuitLab000000000", "Circuit Lab"),
            ("UCdemoChessCorner00000000", "ChessCorner"),
            ("UC2C_jShtL725hvbm1arSV9w", "CGP Grey"),
            ("UCHnyfMqiRRG1u-2MsSQLbXA", "Veritasium"),
            ("UCsXVk37bltHxD1rDPwtNM8Q", "Kurzgesagt – In a Nutshell"),
        ]
        for (id, name) in samples { context.insert(Subscription(channelId: id, name: name)) }
        try? context.save()
    }
}
#endif
