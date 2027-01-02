#if DEBUG && os(macOS)
import SwiftUI

/// `--demo-beside` (with `--demo-sample`): pages opened from a video, gone back to, and the sidebar opened and closed
/// before, after and part way through. Every page must come to rest beside the sidebar, and at the window's edge without it.
/// `--demo-beside-up-next` as well: only a video left, the sidebar closed and opened meanwhile, and gone back to, to look at.
@MainActor enum BesideCheck {
    static let isOn = CommandLine.arguments.contains("--demo-beside")
    /// Where each page starts and ends in the window, as drawn.
    private static var places: [Route?: [CGFloat]] = [:]

    /// Notes where a page is.
    struct Placed: ViewModifier {
        let route: Route?
        func body(content: Content) -> some View {
            if isOn { content.onGeometryChange(for: [CGFloat].self) { [$0.frame(in: .global).minX, $0.frame(in: .global).maxX] } action: { places[route] = $0 } } else { content }
        }
    }

    static func run(appState: AppState, panel: FloatingSidebar) {
        guard isOn else { return }
        Task {
            var wrong = 0
            func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            @MainActor func open(_ link: DeepLink) { DeepLinkRouter.shared.open(link) }
            @MainActor func back() { WindowHistory.current?.go(-1) }
            let channel = DeepLink.channel(id: "UCsample", name: "Sample")
            func video(_ number: Int) -> DeepLink { .video(id: "sample0000\(number)", title: "Sample \(number)") }
            @MainActor func look(_ name: String, sidebar: Bool) async {
                await pause(1.1)
                let place = places[WindowHistory.current?.front] ?? [-1, -1], room = panel.isBeside(appState) ? panel.pageRoom : 0
                let width = NSApp.windows.first { $0.isVisible && $0.frame.width > 400 }?.frame.width ?? 0
                let good = abs(place[0] - room) < 1 && abs(place[1] - width) < 1 && (room > 0) == sidebar
                if !good { wrong += 1 }
                print("beside: \(good ? "✓" : "✗") \(name): the page is at \(Int(place[0])) to \(Int(place[1])) of \(Int(width)), the sidebar takes \(Int(room))")
                fflush(stdout)
            }
            await pause(4)
            if CommandLine.arguments.contains("--demo-beside-up-next") {
                open(video(1)); await pause(1.5)
                open(channel); await pause(1.5)
                panel.toggle(); await pause(1)
                panel.toggle(); await pause(1)
                return back()
            }
            await look("Home", sidebar: true)
            for round in 1...3 {
                open(video(round)); await look("a video from Home, \(round)", sidebar: false)
                open(channel); await look("its channel, \(round)", sidebar: true)
                back(); await look("back to the video, \(round)", sidebar: false)
                back(); await look("back on Home, \(round)", sidebar: true)
            }
            open(video(4)); await pause(1.5)
            panel.toggle(); await look("the sidebar opened on a video", sidebar: true)
            open(channel); await look("the channel from there", sidebar: true)
            panel.toggle(); await look("the sidebar closed on the channel", sidebar: false)
            back(); await look("the video again", sidebar: false)
            back(); await look("Home, with the sidebar closed on the channel", sidebar: false)
            panel.toggle(); await look("the sidebar opened on Home", sidebar: true)
            for wait in [0.05, 0.15, 0.3] {
                open(video(5)); await pause(wait)
                open(channel); await pause(wait)
                back(); await pause(wait)
                back(); await look("there and back with \(wait) s on each", sidebar: true)
                open(video(6)); await pause(1.2)
                open(channel); await pause(wait)
                panel.toggle(); await look("closed \(wait) s into the channel", sidebar: false)
                panel.toggle(); await pause(wait)
                back(); await pause(1.2)
                back(); await look("Home, after opening it \(wait) s before leaving", sidebar: true)
            }
            appState.theatreMode = true
            open(video(7)); await look("a video in theatre", sidebar: false)
            open(channel); await look("its channel, from theatre", sidebar: true)
            back(); await pause(1.2)
            back(); await look("Home, from theatre", sidebar: true)
            print(wrong == 0 ? "beside: every page in its place" : "beside: \(wrong) out of place")
            exit(wrong == 0 ? 0 : 1)
        }
    }
}
#endif
