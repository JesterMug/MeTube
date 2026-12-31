#if DEBUG && !os(tvOS)
import Foundation
import SwiftData
import SwiftUI

extension EngineCheck {
    /// Part of `--library-check`: places where something was lost, stuck or said wrongly.
    @MainActor
    static func keepsChecks(in root: URL) async throws -> [(name: String, found: String, wanted: String)] {
        var checks: [(name: String, found: String, wanted: String)] = []
        // (Words on both sides, and nothing for the compiler to puzzle over.)
        func expect(_ name: String, _ found: String, _ wanted: String) { checks.append((name, found, wanted)) }
        func said(_ values: [Bool]) -> String { values.map { $0 ? "yes" : "no" }.joined(separator: " ") }
        func said(_ values: [Int]) -> String { values.map(String.init).joined(separator: " ") }
        func video(_ id: String, _ channel: String? = nil) -> VideoSummary {
            VideoSummary(id: id, title: id, author: nil, channelId: channel, duration: nil, thumbnail: nil, views: nil, published: nil)
        }

        // The next video of a playlist, queued as well, isn't the end of the playlist.
        func after(_ steps: (PlayQueue) -> Void, repeats: Bool = false) -> String {
            let queue = PlayQueue()
            queue.play(list: "m", name: "Mix", videos: ["a", "b", "c"].map { video($0) })
            queue.repeatsList = repeats
            steps(queue)
            return queue.next(after: "b", related: [])?.id ?? "-"
        }
        func queued(_ queue: PlayQueue) { queue.opening("a"); queue.playNext(video("b")); queue.opening("b"); queue.started("b") }
        expect("playlist: its next video played from the queue, it goes on to the one after", after(queued), "c")
        let last = PlayQueue()
        last.play(list: "m", name: "Mix", videos: ["a", "b"].map { video($0) })
        last.repeatsList = true
        queued(last)
        expect("playlist: and back to its start with Repeat, when that was the last", last.next(after: "b", related: [])?.id ?? "-", "a")
        let one = PlayQueue()
        one.play(list: "m", name: "Mix", videos: [video("a")])
        one.repeatsList = true
        one.opening("a")
        expect("playlist: one video on repeat follows itself", one.next(after: "a", related: [])?.id ?? "-", "a")

        // Questions nobody waits for are spread out, what's on the screen first.
        // A new Short is saved to the settings, and pages that follow those draw themselves again before that returns, asking
        // which are Shorts. (With the list locked meanwhile, the app stopped there.)
        let asker = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in _ = ShortVideos.contains("keepsShort01") }
        ShortVideos.note(["keepsShort01", "keepsShort02"])
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(50))
        NotificationCenter.default.removeObserver(asker)
        expect("shorts: a new one is known, and saved, with pages asking as it's saved",
               said([ShortVideos.contains("keepsShort02"), UserDefaults.standard.stringArray(forKey: "shorts.known")?.contains("keepsShort02") == true]), "yes yes")
        #if os(iOS)
        // What a page asks waits for the video page over it to go, and isn't lost.
        var asked = true
        let question = Binding(get: { asked }, set: { asked = $0 }).clearOfVideo()
        let wasShown = NowPlaying.shared.playerCoverShown
        NowPlaying.shared.playerCoverShown = true
        let under = question.wrappedValue
        NowPlaying.shared.playerCoverShown = false
        let clear = question.wrappedValue
        question.wrappedValue = false
        NowPlaying.shared.playerCoverShown = wasShown
        expect("pages: a question waits for the video page to go, then is asked and answered", said([under, clear, asked]), "no yes no")
        #endif

        let pace = EnginePace(), now = Date(timeIntervalSince1970: 1_700_000_000)
        var shown: [Int] = [], unseen: [Int] = []
        for _ in 0..<14 { shown.append(Int(pace.wait(shown: true, now: now))) }
        for _ in 0..<8 { unseen.append(Int(pace.wait(shown: false, now: now))) }
        let asking = URL(string: "https://www.youtube.com/watch_videos?video_ids=a,b")!
        func sent(to place: String) -> Bool {
            EngineRest.isTurnedAway(HTTPURLResponse(url: asking, statusCode: 303, httpVersion: nil, headerFields: ["Location": place]), asked: asking)
        }
        expect("engine: sent to a video is an answer, and anywhere else is a refusal",
               said([sent(to: "https://www.youtube.com/watch?v=a&list=TLGGx"), sent(to: "/watch?v=a"), sent(to: "https://www.google.com/sorry/index?continue=x")]), "no no yes")
        expect("engine: a dozen for the screen at once, then one a second", said(shown), "0 0 0 0 0 0 0 0 0 0 0 0 1 2")
        expect("engine: half a dozen nobody sees, then one every ten seconds", said(unseen), "0 0 0 0 0 0 10 20")
        expect("engine: after a while there's room again", said([Int(pace.wait(shown: false, now: now + 200))]), "0")
        // The website's question being refused, or the iPhone app's, says nothing of the player's.
        let web = Data(#"{"context":{"client":{"clientName":"WEB"}}}"#.utf8), player = Data(#"{"context":{"client":{"clientName":"VISIONOS"}}}"#.utf8)
        expect("engine: the website's question is told from the player's",
               said([EngineRest.isAside(path: "/youtubei/v1/player", request: web), EngineRest.isAside(path: "/youtubei/v1/player", request: player),
                     EngineRest.isAside(path: "/youtubei/v1/next", request: web)]), "yes no no")

        // History cleared with a video open: what's watched after that is kept, in an entry of its own.
        let container = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(url: root.appending(path: "keeps.store"), cloudKitDatabase: .none))
        let context = ModelContext(container)
        let held = WatchRecord(videoId: "keepcheck01", title: "Held", author: nil, channelId: "UCkeep", lengthSeconds: 600, position: 100)
        context.insert(held)
        let sitting = WatchTimeTracker(videoId: "keepcheck01", title: "Held", channelId: "UCkeep", channelName: nil, lengthSeconds: 600)
        sitting.pretend(watched: 40)
        sitting.write(into: context, now: true)
        try context.save()
        let before = context.stillStored(held) === held
        try context.delete(model: WatchRecord.self, where: WatchRecord.inProfile)
        try context.delete(model: WatchSession.self)
        try context.save()
        let gone = context.stillStored(held) == nil
        sitting.pretend(watched: 90)
        sitting.write(into: context, now: true)
        try context.save()
        let afresh: [Double] = try context.fetch(FetchDescriptor<WatchSession>()).map(\.seconds)
        expect("history: cleared with a video open, its old entry isn't written to, and its watching is logged afresh",
               said([before, gone]) + " \(afresh)", "yes yes [90.0]")
        // Merged away on the background queue, the copy left is the one to write to.
        let first = WatchRecord(videoId: "keepcheck02", title: "Two", author: nil, channelId: nil, lengthSeconds: 600, position: 10)
        let second = WatchRecord(videoId: "keepcheck02", title: "Two", author: nil, channelId: nil, lengthSeconds: 600, position: 20)
        context.insert(first)
        context.insert(second)
        try context.save()
        let other = ModelContext(container), id = first.persistentModelID
        try other.delete(model: WatchRecord.self, where: #Predicate { $0.persistentModelID == id })
        try other.save()
        expect("history: one of two copies merged away, the player goes on in the other", said([Int(context.stillStored(first)?.position ?? -1)]), "20")

        // A channel whose videos have all been one thing says what the next is, without asking.
        for number in 0..<5 {
            let session = WatchSession(videoId: "kind\(number)", title: "Song", channelId: "UCsongs", channelName: nil, startedAt: now + Double(number), lengthSeconds: 200)
            session.kind = WatchKind.music
            context.insert(session)
        }
        try context.save()
        let library = LibraryMaintenance(modelContainer: container)
        let profile = Profiles.currentId
        let agreed = await library.loggedKind(of: "kind9", channelId: "UCsongs", profile: profile) ?? "-"
        let unknown = await library.loggedKind(of: "kind9", channelId: "UCother", profile: profile) ?? "-"
        let mixed = WatchSession(videoId: "kind6", title: "Talk", channelId: "UCsongs", channelName: nil, startedAt: now + 100, lengthSeconds: 200)
        mixed.kind = "yt:Education"
        context.insert(mixed)
        try context.save()
        let split = await library.loggedKind(of: "kind9", channelId: "UCsongs", profile: profile) ?? "-"
        expect("kinds: known from the channel's last five when they agree, and not when they don't", "\(agreed) \(unknown) \(split)", "music - -")

        // Two copies of a group from before its channels had records of their own: every channel of both stays.
        let one1 = ChannelGroup(groupId: "g1", name: "Films", channelIds: ["UCa", "UCb"]), two2 = ChannelGroup(groupId: "g1", name: "Films", channelIds: ["UCb", "UCc"])
        context.insert(one1)
        context.insert(two2)
        try context.save()
        await library.mergeDuplicates()
        let groups: [ChannelGroup] = try ModelContext(container).fetch(FetchDescriptor<ChannelGroup>())
        var lists: [String] = []
        for group in groups { lists.append(group.channelIds.sorted().joined(separator: " ")) }
        expect("groups: two copies with different channels keep them all", lists.joined(separator: ", "), "UCa UCb UCc")

        // A channel that answers with nothing to show is empty, not out of reach.
        let old = [video("short", "UC1"), video("kept", "UC2")]
        expect("feed: a channel that answered with nothing has nothing, and one that didn't answer keeps what it had",
               FeedModel.merged(fetched: [], old: old, asked: ["UC1", "UC2"], answered: ["UC1"], retrying: false).map(\.id).joined(separator: " "), "kept")

        // Watch Later's dial goes by what's left of each, in its words too.
        let later = LaterFit()
        let saved: [LaterFit.Video] = [LaterFit.Video(id: "long", title: "Long", seconds: 3_600), LaterFit.Video(id: "seen", title: "Seen", seconds: 120), LaterFit.Video(id: "film", title: "Film", seconds: 7_200)]
        later.load(saved, progress: ["long": 0.8, "seen": 1])
        later.turn(to: 15)
        let fits = later.line(whole: "-")
        later.turn(to: 5)
        expect("watch later: what fits is told by what's left of it, and nothing finished is the shortest",
               fits + " | " + later.line(whole: "-") + " | " + said([later.plays("seen")]), "1 video fits, 12 min in all | The shortest is 12 min | no")

        // Links in descriptions and comments.
        func links(_ text: String) -> String {
            var found: [String] = []
            for run in RichText.attributed(text, timestamps: false).runs { if let link = run.link { found.append(link.absoluteString) } }
            return found.joined(separator: " ")
        }
        expect("links: a bracket of the address's own stays, and one round it goes",
               links("(see https://en.wikipedia.org/wiki/Mercury_(planet)) and https://example.com/a)."), "https://en.wikipedia.org/wiki/Mercury_(planet) https://example.com/a")
        expect("links: a name begins with a letter", links("@...haha"), "")

        expect("siri: a title is looked for as it was said",
               ["play The Last of Us", "New York", "watch last christmas please"].map(SiriSearch.asSaid).joined(separator: ", "), "The Last of Us, New York, last christmas")
        expect("lookups: a count is read from the words for it", said(["1.8B views", "23M views", "1,234 views", "No views"].map { VideoLookup.count($0) ?? -1 }), "1800000000 23000000 1234 -1")
        expect("words: one is one", [compactViews(1), compactCount(1, of: "like"), compactCount(2, of: "like")].joined(separator: ", "), "1 view, 1 like, 2 likes")
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let wrapped = NSError(domain: "AVFoundation", code: 1, userInfo: [NSUnderlyingErrorKey: full])
        expect("downloads: a full disk is said to be one", said([DownloadManager.isOutOfSpace(wrapped)]), "yes")
        return checks
    }
}
#endif
