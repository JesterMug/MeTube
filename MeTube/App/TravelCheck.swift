#if DEBUG && os(macOS)
import AVFoundation
import SwiftUI

/// `--demo-travel` (with a video playing): its page is left and come back to, the sidebar opened and closed and
/// theatre switched, quickly and part way through. The video must play on through all of it, in step with the clock.
@MainActor enum TravelCheck {
    static func run(appState: AppState, sidebar: @escaping () -> Void) {
        Task {
            try? await Task.sleep(for: .seconds(8))
            guard let session = NowPlaying.shared.model?.playback, session.player.rate != 0 else { print("travel: ✗ nothing playing"); exit(1) }
            let player = session.player
            var stops = 0, worstSlip = 0.0, slowest = 0.0, done = false
            let began = Date.now, from = player.currentTime().seconds
            let watch = Task {
                var last = Date.now
                while !done {
                    try? await Task.sleep(for: .milliseconds(20))
                    let now = Date.now
                    slowest = max(slowest, now.timeIntervalSince(last) - 0.02)
                    last = now
                    if player.rate == 0 || player.timeControlStatus != .playing { stops += 1 }
                    worstSlip = max(worstSlip, abs(player.currentTime().seconds - from - now.timeIntervalSince(began)))
                }
            }
            func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            func report(_ name: String) {
                print(String(format: "travel: %@ %@ (stopped %d times, %.2f s out of step, longest pause of the app %.2f s)",
                             stops == 0 && worstSlip < 0.2 ? "✓" : "✗", name, stops, worstSlip, slowest))
                (stops, worstSlip, slowest) = (0, 0, 0)
            }
            var away: [Double] = [], back: [Double] = []
            for _ in 0..<3 {
                var before = slowest
                slowest = 0
                DeepLinkRouter.shared.open(.channel(id: "UCsample", name: "Sample"))
                await pause(1.1)
                away.append(slowest)
                before = max(before, slowest)
                slowest = 0
                WindowHistory.current?.go(-1)
                await pause(1.1)
                back.append(slowest)
                slowest = max(before, slowest)
            }
            func list(_ pauses: [Double]) -> String { pauses.map { String(format: "%.2f", $0) }.joined(separator: ", ") }
            print("travel: longest pause leaving for a channel: \(list(away)); coming back: \(list(back))")
            report("down to the small player and back, three times")
            for _ in 0..<8 {
                DeepLinkRouter.shared.open(.channel(id: "UCsample", name: "Sample"))
                await pause(0.25)
                WindowHistory.current?.go(-1)
                await pause(0.25)
            }
            await pause(1)
            report("turned round part way, eight times")
            for _ in 0..<6 { sidebar(); await pause(0.35) }
            report("the sidebar opened and closed")
            for _ in 0..<4 { appState.theatreMode.toggle(); await pause(0.5) }
            report("theatre on and off")
            // From Home into five different videos: how long each opening holds the app up.
            WindowHistory.current?.go(-1)
            await pause(1)
            var openings: [Double] = []
            for index in 1...5 {
                slowest = 0
                DeepLinkRouter.shared.open(.video(id: "sample0000\(index)", title: "Sample \(index)"))
                await pause(1.2)
                openings.append(slowest)
                WindowHistory.current?.go(-1)
                await pause(0.8)
            }
            print("travel: opening a video, longest pause each time: " + list(openings))
            done = true
            _ = await watch.value
            let dropped = player.currentItem?.accessLog()?.events.reduce(0) { $0 + max(0, $1.numberOfStalls) } ?? 0
            print("travel: \(dropped == 0 ? "✓" : "✗") the player itself counted \(dropped) stalls")
            print("travel: \(VideoFlight.current?.trip == nil ? "✓" : "✗") nothing left in the air")
            exit(0)
        }
    }
}
#endif
