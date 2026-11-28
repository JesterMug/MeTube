#if DEBUG && !os(tvOS)
import Foundation
import SwiftData

extension EngineCheck {
    /// `MeTube --search-check`: shows what Apple Intelligence makes of a sample of watched titles (the
    /// topics behind Search's browse tiles) and of a set of library requests, after the checks that
    /// hold it to the titles and words it was given. Uses nothing from the real library.
    static func searchCheckAndExit() -> Never {
        Task { @MainActor in
            func video(_ id: Int, _ title: String, _ channel: String) -> VideoSummary {
                VideoSummary(id: "v\(id)", title: title, author: channel, channelId: "UC" + channel.replacingOccurrences(of: " ", with: ""),
                             duration: nil, thumbnail: nil, views: nil, published: nil)
            }
            let titles: [(String, String)] = [
                ("World Chess Championship 2026 Game 3 Recap", "ChessCorner"), ("The Sicilian Defense explained in 12 minutes", "ChessCorner"),
                ("Magnus Carlsen blunders a rook?!", "ChessCorner"), ("10 chess opening traps you must know", "Chess Talk"),
                ("I built a silent gaming PC for $900", "Circuit Lab"), ("RTX 6070 review: is the GPU worth it?", "Hardware Unboxed"),
                ("We water-cooled a laptop", "Circuit Lab"), ("Best budget GPU for 1440p gaming", "Hardware Unboxed"),
                ("AMD vs Intel: the CPU nobody expected", "Circuit Lab"), ("Why physicists still argue about time", "Veritasium"),
                ("Is dark matter a mistake?", "Veritasium"), ("The black hole information paradox, finally explained", "PBS Space Time"),
                ("What happens inside a neutron star", "PBS Space Time"), ("Perfect sourdough bread at home", "Joshua Weissman"),
                ("The only pasta sauce you need", "Joshua Weissman"), ("I tried making croissants for a week", "Joshua Weissman"),
                ("Queen – Bohemian Rhapsody (Official Video)", "Queen Official"), ("My desk setup tour 2026", "Circuit Lab"),
                ("Chess endgames every beginner gets wrong", "Chess Talk"), ("James Webb found something strange", "PBS Space Time"),
                ("How to season a cast iron pan", "Joshua Weissman"), ("Apple pie from scratch", "Joshua Weissman"),
                ("Apple's new MacBook is weird", "Circuit Lab"), ("Me at the zoo", "jawed"),
                // Channels that cover all sorts: they must not be filed whole under one title's subject.
                ("He Should Stop Going to Restaurants", "frostbyte9"), ("He Might be Having the Saddest Thanksgiving", "frostbyte9"),
                ("GTA 6 Got Delayed Again", "frostbyte9"), ("This Airline is a Scam", "frostbyte9"), ("Worst Movie of the Year", "frostbyte9"),
                ("Why Is Everyone Smiling At Work...", "BrambleBox"), ("I Became A Millionaire In GTA 5 RP", "BrambleBox"),
                ("GTA 5 But Every Car Explodes", "BrambleBox"), ("This Horror Game Made Me Quit", "BrambleBox"),
                ("The Hardest Level In Geometry Dash", "BrambleBox"), ("I Robbed A Bank In GTA RP", "BrambleBox"),
                ("Quantum gravity might be testable after all", "Veritasium"), ("The trouble with string theory", "Veritasium"),
                ("How far away is the edge of the universe?", "PBS Space Time"), ("The $200 GPU that beats last year's flagship", "Hardware Unboxed"),
                ("Is 8GB of VRAM enough in 2026?", "Hardware Unboxed"),
            ]
            let videos = titles.enumerated().map { video($0.offset, $0.element.0, $0.element.1) }
            print("WITHOUT APPLE INTELLIGENCE")
            for interest in Interests.rules(from: videos.map(\.title)) { print("  \(interest.name): \(interest.keywords)") }
            guard AppleIntelligence.isReady else { print("\nApple Intelligence isn't available here: \(AppleIntelligence.status)"); exit(0) }
            print("\nTOPICS")
            let began = Date.now
            let interests = await Interests.written(from: videos).interests ?? []
            print("  (took \(String(format: "%.1f", Date.now.timeIntervalSince(began))) s)")
            for interest in interests {
                let members = videos.filter(interest.fits).map(\.title)
                print("  \(interest.name) → search “\(interest.searchQuery)”; words \(interest.keywords); channels \(interest.channels.map { $0.dropFirst(2) })")
                for title in members { print("      \(title)") }
            }
            let known = ["ChessCorner", "Circuit Lab", "Veritasium", "PBS Space Time", "Joshua Weissman", "Hardware Unboxed"]
            print("\nREQUESTS")
            for text in ["chess", "the long chess video I didn't finish last week", "something from Circuit Lab I saved for later",
                         "a short video about black holes", "that pasta recipe I liked", "physics videos from this year",
                         "veritasium video about electricity", "sourdough", "videos I watched yesterday", "gpu review"] {
                guard LibrarySearch.isRequest(text) else { print("  “\(text)” → plain words \(LibrarySearch.Filter.words(of: text).keywords)"); continue }
                let filter = await LibrarySearch.understandForCheck(text, knownChannels: known)
                print("  “\(text)” → \(filter.map { "words \($0.keywords), channel \($0.channel ?? "–"), \($0.place), \($0.when), \($0.unfinished ? "unfinished, " : "")\($0.length)" } ?? "not understood")")
            }
            exit(0)
        }
        dispatchMain()
    }
}
extension EngineCheck {
    /// `MeTube --autoplay-check <video id> [steps]`: what Autoplay would play after a video, and after
    /// that, and so on, from YouTube's real related lists (nothing is played, nothing is saved, and
    /// the library isn't read: this is the choice with no history to lean on). Prints each step's
    /// candidates and the one chosen. With `--with-library`, this profile's library, topics and saved
    /// feed are leant on as in the app, and the first video's whole Up Next is listed.
    static func autoplayCheckAndExit() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        let args = CommandLine.arguments
        guard let at = args.firstIndex(of: "--autoplay-check"), at + 1 < args.count else { print("usage: --autoplay-check <video id> [steps]"); exit(2) }
        let steps = at + 2 < args.count ? Int(args[at + 2]) ?? 8 : 8
        // (Optional: the starting video's title and channel, as the app would know them.)
        let startTitle = at + 3 < args.count ? args[at + 3] : "", startChannel = at + 4 < args.count ? args[at + 4] : nil
        Task { @MainActor in
            // ("search:<words>" in place of an ID: the first video YouTube finds for them.)
            var library = Autoplay.Library()
            if args.contains("--with-library") {
                let profile = Profiles.currentId
                library = await LibraryMaintenance.background().autoplayLibrary(profile: profile)
                library.interests = Interests.saved(profile: profile)
                library.feed = FeedModel().videos
                print("library: \(library.taste.channels.count) channels, \(library.taste.watched.count) watched, \(library.unfinished.count) unfinished, "
                      + "topics \(library.interests.map(\.name)), feed \(library.feed.count)")
            }
            if args[at + 1].hasPrefix("search:"), let found = try? await YouTubeEngine.shared.search(String(args[at + 1].dropFirst(7))).videos.first(where: { $0.isShort != true }) {
                await chain(from: found, steps: steps, library: library)
                exit(0)
            }
            await chain(from: VideoSummary(id: args[at + 1], title: startTitle, author: startChannel, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil), steps: steps, library: library)
            exit(0)
        }
        dispatchMain()
    }

    @MainActor
    private static func chain(from start: VideoSummary, steps: Int, library: Autoplay.Library) async {
        do {
            var current = VideoSummary(id: start.id, title: start.title, author: start.author, channelId: start.channelId, duration: start.duration, thumbnail: nil, views: nil, published: nil)
            var played: [Autoplay.Played] = []
            var reserve: [VideoSummary] = []
            for step in 1...steps {
                guard let extras = try? await YouTubeEngine.shared.watchExtras(current.id) else { print("no related list for \(current.id)"); break }
                let music = extras.category == "Music"
                if step == 1 { print("START \(current.id)  \(current.title.prefix(60))  [\(extras.category ?? "?"), \(current.duration ?? "?")]") }
                let old = extras.related.first { $0.id != current.id }
                guard let next = Autoplay.pick(after: current, isMusic: music, length: current.duration.flatMap(parseDuration), related: extras.related, played: played, library: library, reserve: reserve) else { print("nothing to play"); break }
                let lined = Autoplay.lineup(after: current, isMusic: music, length: nil, related: extras.related, played: played, library: library)
                if step == 1 {
                    let fromYouTube = Set(extras.related.map(\.id))
                    print("UP NEXT (YouTube's order → KoTube's):")
                    for (index, video) in lined.prefix(12).enumerated() {
                        let was = extras.related.firstIndex { $0.id == video.id }.map { "#\($0 + 1)" } ?? "feed"
                        print("  \(index + 1). [\(was)\(fromYouTube.contains(video.id) ? "" : ", new from your channels")] \(video.title.prefix(60)) — \(video.author ?? "?")")
                    }
                }
                if music, lined.count >= 3, lined.allSatisfy(Autoplay.isSong) { reserve = lined }
                print("\(step). \(next.title.prefix(70))  —  \(next.author ?? "?")  [\(next.duration ?? "?")]"
                      + (old?.id == next.id ? "" : "\n      (before: \((old?.title ?? "-").prefix(60)) — \(old?.author ?? "?"))"))
                played.append(Autoplay.Played(id: current.id, words: Autoplay.words(of: current.title, channel: current.author), channel: current.channelId, music: music))
                current = next
            }
        }
    }
}
#endif
