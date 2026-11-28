#if DEBUG && !os(tvOS)
import SwiftUI
import WidgetKit

extension EngineCheck {
    /// `MeTube --widget-render <folder>`: draws every widget at every size it comes in, light and dark,
    /// into PNGs in the folder, with sample videos and real artwork. The widget extension draws these
    /// same views, so this is how their layout is looked at without adding each to a Home Screen.
    static func widgetRenderAndExit() -> Never {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--widget-render"), index + 1 < args.count else {
            print("usage: --widget-render <folder>"); exit(2)
        }
        let folder = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        Task { @MainActor in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let samples: [(id: String, title: String, author: String, duration: String)] = [
                ("aqz-KE-bpKQ", "Big Buck Bunny, the whole film in 4K at sixty frames a second", "Blender", "10:35"),
                ("dQw4w9WgXcQ", "Never Gonna Give You Up", "Rick Astley", "3:33"),
                ("9bZkp7q19f0", "GANGNAM STYLE", "officialpsy", "4:13"),
                ("kJQP7kiw5Fk", "Despacito ft. Daddy Yankee", "Luis Fonsi", "4:42"),
            ]
            var thumbnails: [String: PlatformImage] = [:]
            for sample in samples {
                guard let url = URL(string: "https://i.ytimg.com/vi/\(sample.id)/mqdefault.jpg"),
                      let (data, _) = try? await PrivateNetwork.session.data(from: url) else { continue }
                thumbnails[sample.id] = PlatformImage(data: data)
            }
            func content(_ list: WidgetList, count: Int) -> ShelfContent {
                let videos = samples.prefix(count).enumerated().map { offset, sample in
                    WidgetShelf.Video(id: sample.id, title: sample.title, author: sample.author,
                                      progress: list == .continueWatching && offset == 0 ? 0.4 : nil, duration: sample.duration,
                                      note: list == .topPicks ? (offset == 2 ? "More music, beyond your channels" : "Because you watch \(sample.author)") : nil)
                }
                return ShelfContent(list: list, videos: videos, total: list == .watchLater ? 37 : videos.count, thumbnails: thumbnails)
            }
            let sizes: [(WidgetFamily, String, CGSize)] = [(.systemSmall, "small", CGSize(width: 170, height: 170)),
                                                            (.systemMedium, "medium", CGSize(width: 364, height: 170)),
                                                            (.systemLarge, "large", CGSize(width: 364, height: 382))]
            var written = 0
            @MainActor func save(_ view: some View, _ name: String, scheme: ColorScheme) {
                let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme).environment(\.widgetIsPicture, true))
                renderer.scale = 2
                guard let image = renderer.cgImage else { print("✗ \(name)"); return }
                let url = folder.appending(path: "\(name)-\(scheme == .dark ? "dark" : "light").png")
                guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
                CGImageDestinationAddImage(destination, image, nil)
                if CGImageDestinationFinalize(destination) { written += 1 }
            }
            /// A widget as the system frames it: its backdrop to the edges, its content inside the margins.
            @MainActor func framed(_ body: some View, backdrop: some View, size: CGSize, scheme: ColorScheme) -> some View {
                ZStack {
                    backdrop.frame(width: size.width, height: size.height).clipped()
                    body.padding(16)
                }
                .frame(width: size.width, height: size.height)
                .background(scheme == .dark ? Color(white: 0.11) : .white)
                .clipShape(.rect(cornerRadius: 24, style: .continuous))
                .padding(10)
                .background(scheme == .dark ? Color.black : Color(white: 0.9))
            }
            for scheme in [ColorScheme.dark, .light] {
                for list in WidgetList.allCases {
                    for (family, name, size) in sizes {
                        let shelf = content(list, count: family.videoCount)
                        save(framed(ShelfWidgetBody(content: shelf, family: family), backdrop: ShelfWidgetBackdrop(content: shelf, family: family),
                                    size: size, scheme: scheme), "\(list.rawValue)-\(name)", scheme: scheme)
                    }
                }
                let empty = ShelfContent(list: .watchLater, videos: [], total: 0, thumbnails: [:])
                save(framed(ShelfWidgetBody(content: empty, family: .systemSmall), backdrop: ShelfWidgetBackdrop(content: empty, family: .systemSmall),
                            size: sizes[0].2, scheme: scheme), "empty-small", scheme: scheme)
                for (family, name, size) in sizes.prefix(2) {
                    save(framed(RecapWidgetBody(recap: RecapWidgetBody.sample, family: family), backdrop: RecapWidgetBackdrop(), size: size, scheme: scheme),
                         "recap-\(name)", scheme: scheme)
                }
            }
            #if os(iOS)
            // The downloads Live Activity on the Lock Screen, in each state it can be in, on the dark
            // and light glass the Lock Screen gives it.
            typealias State = DownloadActivityAttributes.ContentState
            let title = "Big Buck Bunny 60fps 4K - Official Blender Foundation Short Film"
            let activityStates: [(String, State, Bool)] = [
                ("one", State(phase: .downloading, title: title, finished: 0, failed: 0, total: 1, progress: 0.37), false),
                ("three", State(phase: .downloading, title: title, finished: 0, failed: 0, total: 3, progress: 0.22), false),
                ("some-done", State(phase: .downloading, title: "Sintel", finished: 2, failed: 0, total: 5, progress: 0.58), false),
                ("stale", State(phase: .downloading, title: "Sintel", finished: 2, failed: 0, total: 5, progress: 0.58), true),
                ("paused", State(phase: .paused, title: "Sintel", finished: 1, failed: 0, total: 3, progress: 0.53), false),
                ("done-one", State(phase: .finished, title: title, finished: 1, failed: 0, total: 1, progress: 1), false),
                ("done-many", State(phase: .finished, title: "Sintel", finished: 5, failed: 0, total: 5, progress: 1), false),
                ("done-failed", State(phase: .finished, title: "Sintel", finished: 2, failed: 1, total: 3, progress: 1), false),
                ("failed", State(phase: .finished, title: title, finished: 0, failed: 1, total: 1, progress: 0), false),
            ]
            for scheme in [ColorScheme.dark, .light] {
                for (name, state, stale) in activityStates {
                    let card = DownloadActivityLockScreen(state: state, isStale: stale)
                        .frame(width: 370)
                        .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.93))
                        .clipShape(.rect(cornerRadius: 24, style: .continuous))
                        .padding(12)
                        .background(scheme == .dark ? Color.black : Color(white: 0.75))
                    save(card, "activity-\(name)", scheme: scheme)
                }
            }
            #endif
            print("wrote \(written) pictures to \(folder.path)")
            exit(0)
        }
        // The main run loop, not dispatchMain(): drawing SwiftUI needs the main thread itself, which
        // dispatchMain() parks.
        while true { RunLoop.main.run(until: .distantFuture) }
    }
}
#endif
