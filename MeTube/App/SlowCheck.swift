#if DEBUG && os(macOS)
import AppKit
import AVFoundation
import Foundation

extension EngineCheck {
    /// `--slow-check <id> [seconds] --slow-proxy <port>`: plays a video (silently, up to 1080p) and says
    /// how long it took to start, how often and how long it stopped to load, and what it played.
    static func slowCheckAndExit() -> Never {
        let args = CommandLine.arguments
        let at = args.firstIndex(of: "--slow-check")!
        let id = args[at + 1], seconds = args.indices.contains(at + 2) ? Double(args[at + 2]) ?? 45 : 45
        Task { @MainActor in
            do {
                let began = Date.now
                let details = try await YouTubeEngine.shared.video(id)
                let found = Date.now
                // `--known <kbps>`: as if a video had just played on this connection.
                if let k = args.firstIndex(of: "--known"), let kbps = Double(args[k + 1]) { SpeedMeter.shared.noteStream(bits: kbps * 1000) }
                let source = try HLSSource(details: details, startHeight: 1080, adaptsStart: !args.contains("--as-before"))
                print("estimate \(Int((SpeedMeter.shared.estimate ?? 0) / 1000)) kbps")
                let item = source.makePlayerItem()
                item.preferredMaximumResolution = CGSize(width: 1920, height: 1080)
                let player = AVPlayer(playerItem: item)
                player.isMuted = true
                // A picture to play into, as in the app: without one the player doesn't adapt as it does there.
                let layer = AVPlayerLayer(player: player)
                layer.frame = CGRect(x: 0, y: 0, width: 1280, height: 720)
                let window = NSWindow(contentRect: layer.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView?.wantsLayer = true
                window.contentView?.layer?.addSublayer(layer)
                window.orderBack(nil)
                defer { window.close() }
                player.play()
                var started: Date?, stalls = 0, stalled = 0.0, stallBegan: Date?, heights: [Int] = [], last = -1.0
                let until = Date.now.addingTimeInterval(seconds)
                while Date.now < until {
                    try await Task.sleep(for: .milliseconds(100))
                    let time = player.currentTime().seconds
                    let moving = player.timeControlStatus == .playing && time > last
                    last = time
                    if started == nil, moving, time > 0.1 { started = .now }
                    guard started != nil else { continue }
                    if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                        if stallBegan == nil { stallBegan = .now; stalls += 1 }
                    } else if let since = stallBegan {
                        stalled += Date.now.timeIntervalSince(since)
                        stallBegan = nil
                    }
                    let height = Int(item.presentationSize.height)
                    if height > 0, heights.last != height { heights.append(height) }
                }
                if let since = stallBegan { stalled += Date.now.timeIntervalSince(since) }
                print(String(format: "found %.1f s, started %.1f s after that, %d stalls (%.1f s), played %.0f of %.0f s, heights %@", found.timeIntervalSince(began),
                             started.map { $0.timeIntervalSince(found) } ?? -1, stalls, stalled, player.currentTime().seconds, seconds, "\(heights)"))
                if let error = item.error { print("error \(error)") }
            } catch { print("failed: \(error)") }
            exit(0)
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.run()
        exit(0)
    }
}
#endif
