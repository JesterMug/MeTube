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
#endif
