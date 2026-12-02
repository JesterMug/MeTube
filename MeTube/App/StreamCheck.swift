#if DEBUG && os(macOS)
import AVFoundation
import AppKit
import Foundation

extension EngineCheck {
    /// `--stream-check <url> [good url]`: plays it and says when it's noticed to have gone wrong, then
    /// carries on with the good one, as the app does. Nothing here asks YouTube for anything.
    static func streamCheckAndExit() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        let args = CommandLine.arguments
        let at = args.firstIndex(of: "--stream-check") ?? 0
        let what = args[at + 1]
        Task { @MainActor in
            guard let url = URL(string: what) else { exit(2) }
            let good = args.indices.contains(at + 2) ? URL(string: args[at + 2]) : nil
            func item(_ url: URL) -> AVPlayerItem {
                let item = AVPlayerItem(url: url)
                item.preferredForwardBufferDuration = 8
                return item
            }
            let first = item(url)
            let player = AVPlayer(playerItem: first)
            player.isMuted = true
            let layer = AVPlayerLayer(player: player)
            layer.frame = CGRect(x: 0, y: 0, width: 640, height: 360)
            let window = NSWindow(contentRect: layer.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView?.wantsLayer = true
            window.contentView?.layer?.addSublayer(layer)
            window.orderBack(nil)
            let watch = StreamWatch(player: player)
            watch.length = 60
            let began = Date.now
            func say(_ text: String) { print(String(format: "%5.1f s  at %4.1f  %@", Date.now.timeIntervalSince(began), player.currentTime().seconds, text)) }
            let status = first.observe(\.status, options: [.new]) { item, _ in
                if item.status == .failed { Task { @MainActor in say("player says failed: \(String(describing: item.error))"); watch.report(.of(item.error)) } }
            }
            var waits = false
            watch.onWaiting = { if $0 != waits { waits = $0; say($0 ? "waiting" : "not waiting") } }
            watch.onTrouble = { trouble in
                say("TROUBLE \(trouble.rawValue)")
                guard let good else { return }
                let time = player.currentTime()
                let next = item(good)
                watch.follow(next)
                player.replaceCurrentItem(with: next)
                player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
                player.play()
            }
            watch.follow(first)
            player.play()
            var last = ""
            for _ in 0..<(Int(ProcessInfo.processInfo.environment["STREAM_SECONDS"] ?? "") ?? 45) {
                try? await Task.sleep(for: .seconds(1))
                let item = player.currentItem
                let state = "control \(player.timeControlStatus.rawValue) rate \(player.rate) reason \(player.reasonForWaitingToPlay?.rawValue ?? "-") empty \(item?.isPlaybackBufferEmpty ?? true) length \(item?.duration.seconds.isFinite == true ? Int(item!.duration.seconds) : 0) status \(item?.status.rawValue ?? -1)"
                if state != last { last = state; say(state) }
            }
            say("end: \(player.timeControlStatus == .playing ? "playing" : "not playing")")
            status.invalidate()
            exit(0)
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.run()
        exit(0)
    }
}
#endif
