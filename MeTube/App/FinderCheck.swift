#if DEBUG && !os(tvOS)
import Foundation
import SwiftData

/// The checks of the search on every page (`--library-check`).
@MainActor enum FinderCheck {
    struct Result {
        let name: String, actual: [String], wanted: [String]
    }

    private static func video(_ id: String, _ title: String, by author: String? = nil) -> VideoSummary {
        VideoSummary(id: id, title: title, author: author, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)
    }

    private static func place(_ name: String, _ kind: Finder.Place.Kind) -> Finder.Place {
        Finder.Place(id: "\(kind.rawValue)-\(name)", name: name, kind: kind, action: .search(name))
    }

    static func results() -> [Result] {
        var all: [Result] = []
        func expect(_ name: String, _ actual: [String], _ wanted: [String]) { all.append(Result(name: name, actual: actual, wanted: wanted)) }
        func said(_ rank: Int?) -> String { rank.map(String.init) ?? "-" }

        expect("search: the name, its start, a word's start, inside a word, not there",
               ["recap", "rec", "later", "ist", "zebra"].enumerated().map { said(Finder.rank(["Recap", "Recap", "Watch Later", "History", "Home"][$0.offset], for: $0.element)) }, ["0", "1", "2", "3", "-"])
        expect("search: capitals and accents don't matter, and a later word counts", [said(Finder.rank("Café Müller", for: "cafe")), said(Finder.rank("Unlike a like", for: "like"))], ["1", "2"])

        let places = [place("Home", .page), place("Watch Later", .page), place("History", .page), place("Cooking", .playlist), place("Cooking With Fire", .channel), place("Slow Cooking", .channel)]
        let have = [Finder.Have(video: video("a", "Cooking rice", by: "Kitchen"), place: "History"), Finder.Have(video: video("b", "Knives", by: "Cooking Tools"), place: "Watch Later")]
        func titles(_ typed: String, suggestions: [String] = [], recents: [String] = [], unfinished: [Finder.Have] = []) -> [String] {
            Finder.items(for: typed, places: places, have: have, recents: recents, unfinished: unfinished, suggestions: suggestions).map { ($0.heading.map { "[\($0)] " } ?? "") + $0.title }
        }
        expect("search: Return asks YouTube, then come places, your videos and suggestions", titles("cook", suggestions: ["cook", "cook eggs"]),
               ["Search YouTube for “cook”", "[Go To] Cooking", "Cooking With Fire", "Slow Cooking", "[In Your Library] Cooking rice", "Knives", "[On YouTube] cook eggs"])
        expect("search: the very name of something goes there first, and is listed once", Array(titles("cooking").prefix(3)), ["Cooking", "Search YouTube for “cooking”", "[Go To] Cooking With Fire"])
        expect("search: nothing typed, what you searched for and left off", titles("", recents: ["tea", "maps"], unfinished: [have[0]]), ["[Recent] tea", "maps", "[Pick Up Where You Left Off] Cooking rice"])
        expect("search: nothing typed and nothing yet, the pages", titles("  "), ["[Go To] Home", "Watch Later", "History"])

        let mixed = [Finder.Have(video: video("1", "Unboxing teapots"), place: "x"), Finder.Have(video: video("2", "Something", by: "Tea House"), place: "x"),
                     Finder.Have(video: video("3", "Tea in Kyoto"), place: "x"), Finder.Have(video: video("3", "Tea in Kyoto"), place: "y"), Finder.Have(video: video("4", "Steam trains"), place: "x")]
        expect("search: titles before channels, the starts of words first, each video once", Finder.matching("tea", in: mixed).map(\.video.id), ["3", "1", "4", "2"])

        // A pointer at rest picks nothing, wherever the list opens. Moved, it does.
        let finder = FinderModel()
        ["finder one", "finder two"].forEach(RecentSearches.shared.add)
        finder.text = "zzz"
        finder.text = ""
        let last = finder.items.last?.id ?? "none"
        finder.point(at: last, from: CGPoint(x: 10, y: 10))
        finder.point(at: last, from: CGPoint(x: 10, y: 10))
        let resting = finder.selection
        finder.point(at: last, from: CGPoint(x: 10, y: 14))
        expect("search: only a pointer that moves picks a row", ["\(finder.items.count > 1)", "\(resting)", "\(finder.picked?.id == last)"], ["true", "0", "true"])
        ["finder one", "finder two"].forEach(RecentSearches.shared.remove)

        #if os(macOS)
        // The Mac's field: a page's tag, and what typing does with and without it.
        let search = WindowSearch(), page = UUID()
        var asked = "-"
        search.showing(nil)
        search.entered(.init(id: page, name: "History") { asked = $0 }, searching: "")
        search.began()
        search.typed("tea")
        expect("search: on a page with its own search, typing narrows the page", ["\(search.isNarrowed)", asked, "\(search.isOpen)"], ["true", "tea", "false"])
        search.widen()
        expect("search: the tag taken off, the page is whole and everything is searched", ["\(search.isNarrowed)", asked, search.text, "\(search.isOpen)"], ["false", "", "tea", "true"])
        search.ended()
        expect("search: left, the tag is back and nothing is half typed", ["\(search.isNarrowed)", search.text, "\(search.isOpen)"], ["true", "", "false"])
        search.began(); search.typed("tea")
        search.ended()
        expect("search: left while narrowed, the page stays narrowed", [asked, search.text], ["tea", "tea"])
        search.began()
        let first = search.escape(), second = search.escape()
        expect("search: Escape clears what's typed, then leaves", ["\(first)", asked, "\(second)"], ["false", "", "true"])
        search.ended()
        search.focus(everywhere: true)
        expect("search: Go To looks everywhere", ["\(search.isNarrowed)"], ["false"])
        search.ended()
        search.left(page)
        search.showing(.search("maps"))
        expect("search: a page of results has its words in the field", [search.text, "\(search.isNarrowed)"], ["maps", "false"])
        search.began(); search.typed("ma")
        search.ended()
        expect("search: and has them back when something else was half typed", [search.text], ["maps"])
        search.showing(nil)
        expect("search: gone with the page", [search.text], [""])
        search.began(); search.typed("tr"); search.showing(.search("trains"))
        search.left(page)
        expect("search: going somewhere puts the panel away, and only typing brings it back", ["\(search.isOpen)", search.text], ["false", "trains"])
        // Asked for from outside before there's a window: the first one to open has the cursor, and no other.
        let front = WindowSearch.current
        WindowSearch.current = nil
        WindowSearch.focusFront()
        let opened = WindowSearch(), later = WindowSearch()
        opened.isFront(); later.isFront()
        WindowSearch.current = front
        expect("search: asked for before a window opens, it's ready in the first one", ["\(opened.isWanted)", "\(later.isWanted)"], ["true", "false"])

        search.typed("train")
        expect("search: typing opens it", ["\(search.isOpen)"], ["true"])
        search.ended()
        #endif
        return all
    }

    /// Found in the library itself, off the main thread, in another profile's not at all.
    static func library(_ context: ModelContext, expect: (String, [String], [String]) -> Void) async {
        let profile = Profiles.currentId
        let watched = WatchRecord(videoId: "finder00001", title: "Quokka island walk", author: "Far Enough", channelId: nil, lengthSeconds: 600)
        let saved = PlaylistItem(playlistId: Playlist.watchLaterId, video: video("finder00002", "Feeding a quokka", by: "Wild Things"))
        let other = WatchRecord(videoId: "finder00003", title: "Quokka in another profile", author: nil, channelId: nil, lengthSeconds: 600)
        other.profileId = "someone-else"
        [watched, other].forEach(context.insert)
        context.insert(saved)
        try? context.save()
        let library = LibraryMaintenance(modelContainer: context.container)
        let byTitle = await library.have("quok", profile: profile), byChannel = await library.have("wild th", profile: profile)
        expect("search: the library's videos, by title and by channel, this profile's only",
               [byTitle.map(\.video.id).sorted().joined(separator: " "), byChannel.map(\.video.id).joined(), byChannel.map(\.place).joined()],
               ["finder00001 finder00002", "finder00002", "Watch Later"])
        context.delete(watched); context.delete(other); context.delete(saved)
        try? context.save()
    }
}
#endif
