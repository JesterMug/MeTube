#if DEBUG && !os(tvOS)
import Combine
import CoreGraphics
import AVFoundation
import Foundation
import KoTubeUnderstanding
import SwiftData

extension EngineCheck {
    /// `MeTube --library-check <scratch folder>`: imports two made-up Takeout exports in a row into a
    /// throwaway in-memory library (never the real one), checking what the second adds, updates and
    /// removes, then backs the library up and restores it into another, checking nothing is lost or
    /// doubled. Prints each check and exits 1 if any failed.
    static func libraryCheckAndExit() -> Never {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--library-check"), index + 1 < args.count else {
            print("usage: --library-check <scratch folder>"); exit(2)
        }
        let root = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        Task { @MainActor in
            let failed = await libraryCheck(in: root)
            print(failed.isEmpty ? "All library checks passed." : "\(failed.count) library check(s) failed.")
            exit(failed.isEmpty ? 0 : 1)
        }
        while true { RunLoop.main.run(until: .now + 0.1) }
    }

    /// Where a video opening starts, in either player.
    @MainActor
    private static func startingPlaces(in context: ModelContext) -> [(name: String, found: String, wanted: String)] {
        func place(_ id: String, _ title: String, _ author: String, length: Int?, left: Double) -> Double {
            PlaybackSession.startingPlace(id: id, title: title, channelId: nil, author: author, length: length, left: left, in: context)
        }
        var checks: [(name: String, found: String, wanted: String)] = []
        checks.append(("starts: a song at its beginning, a video where it was left, or at its beginning once it's nearly over",
                       "\([place("startsong01", "Hotel California", "Eagles - Topic", length: 391, left: 120), place("startvideo1", "How I built a shed", "Shed Talk", length: 900, left: 120), place("startvideo1", "How I built a shed", "Shed Talk", length: 900, left: 890), place("startvideo1", "How I built a shed", "Shed Talk", length: 900, left: 3)])",
                       "\([0.0, 120, 0, 0])"))
        // Nothing in its title says so: YouTube did, on a day before this one.
        let before = place("startlogged", "Slow evening", "Someone", length: 240, left: 100)
        for (id, length) in [("startlogged", 240), ("startlongmx", 3600)] {
            let session = WatchSession(videoId: id, title: "Slow evening", channelId: nil, channelName: "Someone", seconds: 100, lengthSeconds: length)
            session.kind = WatchKind.music
            context.insert(session)
        }
        try? context.save()
        checks.append(("starts: a song known from the log too, and an hour's mix where it was left",
                       "\([before, place("startlogged", "Slow evening", "Someone", length: 240, left: 100), place("startlongmx", "Slow evening", "Someone", length: 3600, left: 1800)])",
                       "\([100.0, 0, 1800])"))
        // A moment asked for (a link, another device, a stream fetched again), for that video alone.
        PlaybackSession.nextStart = ("startsong01", 95, .now)
        checks.append(("starts: a song where it was asked to, and no other",
                       "\([place("startsong01", "Hotel California", "Eagles - Topic", length: 391, left: 20), place("startsong02", "Take It Easy", "Eagles - Topic", length: 211, left: 20)])",
                       "\([95.0, 0])"))
        PlaybackSession.nextStart = nil
        for session in (try? context.fetch(FetchDescriptor<WatchSession>())) ?? [] where ["startlogged", "startlongmx"].contains(session.videoId) { context.delete(session) }
        try? context.save()
        return checks
    }

    /// The picture the sharing sheet and an invitation show for a shared playlist.
    private static func sharingPicture() async -> [(name: String, found: String, wanted: String)] {
        /// One plain colour, twice as wide as it's high.
        func plain(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGImage? {
            let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            context?.setFillColor(red: red, green: green, blue: blue, alpha: 1)
            context?.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
            return context?.makeImage()
        }
        /// The colour in the middle of each quarter, in reading order, as letters.
        func quarters(_ data: Data?) -> String {
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return "none" }
            var bytes = [UInt8](repeating: 0, count: 16)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: 0, width: 2, height: 2))
            }
            let letters = (0..<4).map { place in
                let on = bytes[(place * 4)..<(place * 4 + 3)].map { $0 > 128 }
                return on == [true, false, false] ? "R" : on == [false, true, false] ? "G" : on == [false, false, true] ? "B" : on == [true, true, true] ? "W" : "?"
            }
            return "\(image.width)x\(image.height) " + letters.joined()
        }
        let four = [plain(1, 0, 0), plain(0, 1, 0), plain(0, 0, 1), plain(1, 1, 1)].compactMap { $0 }
        var list = SharedPlaylist(zoneName: "check", ownerName: "check", name: "Check", isOwner: true, canEdit: true)
        let empty = await SharingPicture.data(for: list)
        list.cover = SharingPicture.jpeg([four[1]])
        let chosen = await SharingPicture.data(for: list)
        return [("sharing picture: four videos' pictures in reading order", quarters(SharingPicture.jpeg(four)), "320x320 RGBW"),
                ("sharing picture: one picture fills it", quarters(SharingPicture.jpeg([four[2]])), "320x320 BBBB"),
                ("sharing picture: a chosen cover is the one shown", quarters(chosen), "320x320 GGGG"),
                ("sharing picture: an empty playlist has one too, and a small one", "\((1_000...200_000).contains(empty?.count ?? 0))", "true")]
    }

    /// What each video was last played in: said of it, kept, and played in again, whatever else plays.
    @MainActor
    private static func playedLists(in root: URL) async -> [(name: String, found: String, wanted: String)] {
        var checks: [(name: String, found: String, wanted: String)] = []
        func expect(_ name: String, _ found: [String], _ wanted: [String]) { checks.append(("played in: " + name, "\(found)", "\(wanted)")) }
        func video(_ id: String) -> VideoSummary { VideoSummary(id: id, title: id, author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil) }
        let mix = ["a", "b", "c"].map(video), other = ["x", "y", "a"].map(video)
        func playable(_ id: String) -> (name: String, videos: [VideoSummary]) { id == "m" ? ("Mix", mix) : id == "o" ? ("Other", other) : ("Playlist", []) }
        func said(_ queue: PlayQueue, _ ids: String...) -> [String] { ids.map { queue.listNote(for: $0) ?? "-" } }
        func resume(_ id: String, in queue: PlayQueue) { queue.opening(id, asPlayed: true, playable: playable) }
        func playing(_ queue: PlayQueue) -> String { queue.list.map { "\($0.playlistId):\($0.videos.map(\.id).joined())" } ?? "-" }
        /// "a" and then "b" played in the mix.
        func started() -> PlayQueue {
            let queue = PlayQueue()
            queue.browse(playlistId: "m", name: "Mix", videos: mix)
            queue.opening("a"); queue.opening("b")
            // (Well away from its page, which counts as open for a second after.)
            queue.browse(playlistId: "", name: "", videos: [])
            return queue
        }

        var queue = started()
        expect("only the ones played in it say so, with their places while it plays", said(queue, "a", "b", "c", "z"), ["Mix · 1 of 3", "Mix · 2 of 3", "-", "-"])
        queue.opening("z")
        expect("something else played by itself changes nothing for them", said(queue, "a", "b", "z") + [playing(queue)], ["Mix", "Mix", "-", "-"])
        queue.opening("b")
        expect("one of them played by itself: only that one stops saying so", said(queue, "a", "b"), ["Mix", "-"])
        resume("a", in: queue)
        expect("opened where it says so, it plays in its playlist again", [playing(queue), queue.next(after: "a", related: [])?.id ?? "-"] + said(queue, "a", "b"), ["m:abc", "b", "Mix · 1 of 3", "-"])
        resume("b", in: queue)
        expect("opened where nothing's said, it plays by itself, and the others keep theirs", [playing(queue)] + said(queue, "a", "b"), ["-", "Mix", "-"])

        queue = started()
        queue.browse(playlistId: "o", name: "Other", videos: other)
        queue.opening("x")
        queue.browse(playlistId: "", name: "", videos: [])
        expect("two playlists: each video says its own", said(queue, "a", "b", "x"), ["Mix", "Mix", "Other · 1 of 3"])
        resume("b", in: queue)
        expect("two playlists: opening one goes to its own", [playing(queue)] + said(queue, "b", "x"), ["m:abc", "Mix · 2 of 3", "Other"])
        // "a" is in both: it says, and plays in, the one it was played in last.
        queue.play(list: "o", name: "Other", videos: other)
        queue.opening("a")
        queue.leaveList()
        resume("a", in: queue)
        expect("in two playlists: the last one it was played in", [playing(queue)], ["o:xya"])

        queue = started()
        queue.leaveList(playing: "b")
        expect("left: the one that plays on is by itself, the others aren't", [playing(queue)] + said(queue, "a", "b"), ["-", "Mix", "-"])
        queue = started()
        queue.openAlone("a", playing: "b")
        queue.opening("a", asPlayed: true, playable: playable)
        expect("play just this: by itself, from where it says a playlist too", [playing(queue)] + said(queue, "a", "b"), ["-", "-", "Mix"])

        queue = started()
        queue.playNext(video("q"))
        queue.opening("q"); queue.started("q")
        expect("queued on top: the playlist goes on, and the one queued says nothing", [playing(queue)] + said(queue, "b", "q"), ["m:abc", "Mix · 2 of 3", "-"])
        queue.play(list: "m", name: "Mix", videos: Array(mix.reversed()))
        queue.opening("c")
        queue.opening("a")
        resume("c", in: queue)
        expect("playing already: it moves there, in the order it's in", [playing(queue), "\(queue.list?.isAsked == true)"], ["m:cba", "true"])
        queue = started()
        queue.opening("z")
        queue.openAsPlayed("b")
        queue.opening("b", playable: playable)
        expect("opened by its name alone (the Mac's History)", [playing(queue)], ["m:abc"])

        // The library changes.
        queue = started()
        queue.opening("z")
        queue.played.follow(holding: ["m|a"]) { _ in "Renamed" }
        let renamed = said(queue, "a", "b")
        resume("b", in: queue)
        expect("renamed, it says the new name, and one taken out says nothing and plays by itself", renamed + [playing(queue)], ["Renamed", "-", "-"])
        queue.played.follow(holding: []) { _ in "Playlist" }
        let emptied = said(queue, "a")
        queue.played.follow(holding: ["m|a"]) { _ in "Mix" }
        expect("a playlist gone says nothing, and back again (iCloud still filling the library) it does", emptied + said(queue, "a"), ["-", "Mix"])

        // A mix is another one the next day: the one it was played in is kept.
        queue = PlayQueue()
        queue.play(list: MusicMix.id, name: "Your Evening", videos: mix)
        queue.opening("a")
        queue.play(list: MusicMix.id, name: "Your Morning", videos: other.filter { $0.id != "a" })
        queue.opening("x")
        expect("a made mix: yesterday's and today's", said(queue, "a", "x"), ["Your Evening", "Your Morning · 1 of 2"])
        resume("a", in: queue)
        expect("a made mix: yesterday's plays as it was", [playing(queue)], ["\(MusicMix.id):abc"])

        // Kept when the app closes, for each profile.
        let folder = root.appending(path: "played-lists")
        let kept = PlayQueue(played: PlayedLists(folder: folder, profile: "one"))
        kept.play(list: "m", name: "Mix", videos: mix)
        kept.opening("a"); kept.opening("b"); kept.opening("z")
        await kept.played.written()
        let again = PlayQueue(played: PlayedLists(folder: folder, profile: "one"))
        let atLaunch = said(again, "a", "b", "z")
        resume("a", in: again)
        let resumed = playing(again)
        again.played.open(profile: "two")
        let another = said(again, "a")
        again.played.open(profile: "one")
        expect("still said after the app closes, and played in, and each profile has its own", atLaunch + [resumed] + another + said(again, "a"), ["Mix", "Mix", "-", "m:abc", "-", "Mix · 1 of 3"])
        await again.played.written()
        kept.played.forget(["a"])
        let one = said(kept, "a", "b")
        kept.played.forgetAll()
        await kept.played.written()
        expect("taken out of History, and all of it cleared", one + said(kept, "b") + said(PlayQueue(played: PlayedLists(folder: folder, profile: "one")), "b"), ["-", "Mix", "-", "-"])
        let many = (0..<(PlayedLists.most + 5)).map { video("n\($0)") }
        queue = PlayQueue()
        queue.play(list: "m", name: "Mix", videos: many)
        for each in many { queue.opening(each.id) }
        expect("only so many are kept, the latest", ["\(queue.played.names.count)", "\(queue.listNote(for: "n0") == nil)", "\(queue.listNote(for: "n5") != nil)"], ["\(PlayedLists.most)", "true", "true"])
        return checks
    }

    /// Autoplay with a playlist playing, the way out of one, and a song taken out of Continue Listening.
    @MainActor
    private static func playlistsAndAutoplay() -> [(name: String, found: String, wanted: String)] {
        var checks: [(name: String, found: String, wanted: String)] = []
        func expect<Value>(_ name: String, _ found: [Value], _ wanted: [Value]) { checks.append((name, "\(found)", "\(wanted)")) }
        func video(_ id: String) -> VideoSummary { VideoSummary(id: id, title: id, author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil) }
        let queue = PlayQueue.shared, videos = ["a", "b", "c"].map(video), related = [video("r")]
        let (wasOn, wasHeld) = (queue.autoplay, queue.heldByFocus)
        defer { queue.reset(); (queue.autoplay, queue.heldByFocus) = (wasOn, wasHeld) }
        func follows(_ id: String) -> String { queue.follows(after: id, related: related)?.id ?? "-" }
        func next(_ id: String) -> String { queue.next(after: id, related: related)?.id ?? "-" }
        queue.reset()
        (queue.autoplay, queue.heldByFocus) = (false, false)

        queue.browse(playlistId: "p", name: "Mix", videos: videos)
        queue.opening("a")
        let off = [follows("a"), next("a"), "\(queue.playsOn)"]
        queue.toggleAutoplay()
        let on = follows("a")
        queue.opening("c")
        expect("autoplay: off, a playlist come to by one of its videos stops after it, and Next still goes on",
               off + [on, follows("c"), "\(queue.autoplay)"], ["-", "b", "false", "b", "r", "true"])
        queue.autoplay = false
        queue.playNext(video("x"))
        expect("autoplay: off, what's queued still plays", [follows("a")], ["x"])
        queue.clear()

        queue.play(list: "p", name: "Mix", videos: videos)
        queue.opening("a")
        let first = follows("a")
        queue.opening("c")
        let asked = [first, follows("c"), "\(queue.playsOn)", "\(queue.autoplay)"]
        queue.opening("a")
        queue.toggleAutoplay()
        expect("autoplay: off, a playlist asked for plays to its end, until the button is pressed",
               asked + [follows("a"), "\(queue.playsOn)", "\(queue.autoplay)"], ["b", "-", "true", "false", "-", "false", "false"])
        queue.play(list: "p", name: "Mix", videos: videos)
        (queue.autoplay, queue.heldByFocus) = (true, true)
        queue.toggleAutoplay()
        let held = ["\(queue.playsOn)", "\(queue.autoplay)"]
        queue.toggleAutoplay()
        expect("autoplay: held off by a Focus, the button stops the playlist, then lets go of the Focus, and the setting stays on",
               held + ["\(queue.playsOn)", "\(queue.autoplay)", "\(queue.heldByFocus)"], ["false", "true", "true", "true", "false"])

        func record(_ length: Int?, _ position: Double) -> WatchRecord {
            WatchRecord(videoId: "listencheck", title: "Song", author: nil, channelId: nil, lengthSeconds: length, position: position)
        }
        expect("continue listening: a song put back to its start is out of the row, one from YouTube's history isn't",
               [record(211, 0).isTakenOut, record(211, 90).isTakenOut, record(211, 211).isTakenOut, record(nil, 0).isTakenOut], [true, false, false, false])
        return checks
    }

    /// History's names for its days, what a download is judged to be, and how far a zip is unzipped.
    @MainActor
    private static func namesKindsAndZips(in root: URL) async throws -> [(name: String, found: String, wanted: String)] {
        var checks: [(name: String, found: String, wanted: String)] = []
        func expect<Value>(_ name: String, _ found: [Value], _ wanted: [Value]) { checks.append((name, "\(found)", "\(wanted)")) }
        // Its days' names, kept, and written again once the day changes.
        let midday = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12)) ?? .now
        func daysFrom(_ count: Int) -> Date { Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: count, to: midday) ?? midday) }
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: midday) ?? midday
        func longName(_ day: Date, year: Bool) -> String {
            let style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
            return day.formatted(year ? style.year() : style)
        }
        expect("history: days are named, and named again the day after",
               [0, 0, -1, -2, -100].map { DayNames.name(of: daysFrom($0), now: midday) } + [0, -1].map { DayNames.name(of: daysFrom($0), now: tomorrow) },
               ["Today", "Today", "Yesterday", longName(daysFrom(-2), year: false), longName(daysFrom(-100), year: true), "Yesterday", longName(daysFrom(-1), year: false)])
        // Library's few playlists: the ones added to last, or just made. All of them go under their letters.
        func made(_ name: String, _ age: Double) -> Playlist { Playlist(playlistId: name, name: name, createdAt: midday.addingTimeInterval(-age * 86_400)) }
        func added(_ age: Double) -> PlaylistStats { var stats = PlaylistStats(); stats.newestAt = midday.addingTimeInterval(-age * 86_400); return stats }
        let lists = [made("Alps", 90), made("Élan", 80), made("2026", 70), made("echo", 1), made("Boats", 60)]
        expect("playlists: the few added to last", PlaylistFacts.latest(3, of: lists, stats: ["Alps": added(50), "Boats": added(0), "2026": added(5)]).map(\.name), ["Boats", "echo", "2026"])
        expect("playlists: under their letters", Letters.sections(lists, by: \.name).map { "\($0.letter): \($0.items.map(\.name).joined(separator: " "))" }, ["A: Alps", "B: Boats", "E: Élan echo", "#: 2026"])
        // A download is judged again once more is known of it.
        func download(_ title: String, by channel: String, _ duration: String?) -> DownloadManager.Item {
            DownloadManager.Item(summary: VideoSummary(id: "judged", title: title, author: channel, channelId: nil, duration: duration, thumbnail: nil, views: nil, published: nil),
                                 height: 720, state: .finished)
        }
        expect("downloads: a song or a video, kept until what it's judged by changes",
               [download("Queen - Under Pressure", by: "Queen Official", nil), download("Queen - Under Pressure", by: "Queen Official", "4:00"),
                download("Queen - Under Pressure", by: "Queen Official", "4:00"), download("Queen - Under Pressure", by: "Queen Official", "40:00"),
                download("How it was made", by: "Queen Official", "4:00")].map(\.isMusic),
               [false, true, true, false, false])
        #if os(macOS)
        // A zip that unzips to more than it should is stopped, and leaves nothing behind.
        let zips = root.appending(path: "zips"), inside = zips.appending(path: "Takeout"), packed = zips.appending(path: "takeout.zip")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try Data(count: 40_000_000).write(to: inside.appending(path: "subscriptions.csv"))
        let packing = Process()
        packing.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        packing.arguments = ["-c", "-k", "--keepParent", inside.path, packed.path]
        try packing.run()
        packing.waitUntilExit()
        try Data("not a zip".utf8).write(to: zips.appending(path: "broken.zip"))
        func unzipped(_ name: String, limit: Int64?) async -> String {
            do {
                guard let folder = try await TakeoutImporter.unzipIfNeeded(zips.appending(path: name), limit: limit) else { return "not a zip" }
                defer { try? FileManager.default.removeItem(at: folder) }
                return FileManager.default.fileExists(atPath: folder.appending(path: "Takeout/subscriptions.csv").path) ? "unzipped" : "empty"
            } catch TakeoutImporter.ImportError.tooLarge { return "too large" } catch { return "broken" }
        }
        func leftBehind() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: URL.temporaryDirectory.path)) ?? []).count { $0.hasPrefix("KoTube-Takeout-") } }
        let leftBefore = leftBehind()
        expect("takeout: a zip is unzipped up to a limit",
               [await unzipped("takeout.zip", limit: nil), await unzipped("takeout.zip", limit: 5_000_000), await unzipped("broken.zip", limit: nil), await unzipped("folder", limit: nil), "\(leftBehind() - leftBefore)"],
               ["unzipped", "too large", "broken", "not a zip", "0"])
        #endif
        return checks
    }

    /// The same checks, for the tests (`Tests/`): what failed, in words.
    @MainActor
    static func libraryCheck(in root: URL) async -> [String] {
        var failed: [String] = []
        func expect(_ name: String, _ actual: some Equatable, _ wanted: some Equatable) {
            let passed = "\(actual)" == "\(wanted)"
            if !passed { failed.append("\(name): \(actual) (wanted \(wanted))") }
            print("\(passed ? "✓" : "✗") \(name): \(actual)\(passed ? "" : " (wanted \(wanted))")")
        }

        let checks = Task { @MainActor in
            do {
                // Shared, a video is its link first, and has itself ready for SharePlay (which the system offers on every share sheet).
                let sharedVideo = NSItemProvider()
                sharedVideo.register(SharedVideo(video: VideoSummary(id: "vid1aaaaaaa", title: "One", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)))
                expect("a shared video is its link, and SharePlay's", sharedVideo.registeredTypeIdentifiers, ["public.url", "com.apple.group-activities.activity"])

                let profile = Profiles.currentId
                let day: TimeInterval = 86_400
                let t1 = Date(timeIntervalSince1970: 1_700_000_000), t2 = t1 + day, t3 = t2 + day, t4 = t3 + day

                // The first export.
                let first = root.appending(path: "first/Takeout/YouTube and YouTube Music")
                try write(first, "subscriptions/subscriptions.csv", "Channel Id,Channel Url,Channel Title\nUCaaaaaaaaaaaaaaaaaaaaaa,u,Alpha\nUCbbbbbbbbbbbbbbbbbbbbbb,u,Beta\n")
                try write(first, "playlists/playlists.csv", "Playlist ID,Add new videos to top,Playlist description (original),Playlist description (original) language,Playlist title (original)\nPL1,False,Songs for the drive,en,Mix\nPL2,False,,,Old\n")
                try write(first, "playlists/Mix-videos.csv", "Video ID,Playlist video creation timestamp\nvid1aaaaaaa,2024-01-01T00:00:00+00:00\nvid2aaaaaaa,2024-01-02T00:00:00+00:00\n")
                try write(first, "playlists/Old-videos.csv", "Video ID,Playlist video creation timestamp\noldaaaaaaaa,2024-01-01T00:00:00+00:00\n")
                try write(first, "playlists/Watch later-videos.csv", "Video ID,Playlist video creation timestamp\nwl1aaaaaaaa,2024-01-01T00:00:00+00:00\nwl2aaaaaaaa,2024-01-02T00:00:00+00:00\n")
                try write(first, "history/watch-history.json", history([("hist1aaaaaa", t3), ("hist2aaaaaa", t2), ("hist1aaaaaa", t1)]))
                try write(first, "music (library and uploads)/music library songs.csv",
                          "Video ID,Song Title,Album Title,Artist Name 1,Artist Name 2\nmus1aaaaaaa,\"Song, One\",Album,Artist A,Artist B\nmus2aaaaaaa,Song Two,Album,Artist C,\n")

                // The second: Beta unsubscribed, Old deleted, Mix changed, a Watch Later video watched
                // and removed, one viewing deleted, one new viewing.
                let second = root.appending(path: "second/Takeout/YouTube and YouTube Music")
                try write(second, "subscriptions/subscriptions.csv", "Channel Id,Channel Url,Channel Title\nUCaaaaaaaaaaaaaaaaaaaaaa,u,Alpha\n")
                try write(second, "playlists/playlists.csv", "Playlist ID,Add new videos to top,Playlist title (original)\nPL1,False,Mix\n")
                try write(second, "playlists/Mix-videos.csv", "Video ID,Playlist video creation timestamp\nvid1aaaaaaa,2024-01-01T00:00:00+00:00\nvid3aaaaaaa,2024-01-03T00:00:00+00:00\n")
                try write(second, "playlists/Watch later-videos.csv", "Video ID,Playlist video creation timestamp\nwl1aaaaaaaa,2024-01-01T00:00:00+00:00\n")
                try write(second, "history/watch-history.json", history([("hist1aaaaaa", t4), ("hist1aaaaaa", t3), ("hist1aaaaaa", t1)]))
                try write(second, "music (library and uploads)/music library songs.csv",
                          "Video ID,Song Title,Album Title,Artist Name 1,Artist Name 2\nmus3aaaaaaa,Song Three,Album,Artist D,\nmus1aaaaaaa,\"Song, One\",Album,Artist A,Artist B\n")

                // A third with only subscriptions: what it leaves out (the music library) stays.
                let third = root.appending(path: "third/Takeout/YouTube and YouTube Music")
                try write(third, "subscriptions/subscriptions.csv", "Channel Id,Channel Url,Channel Title\nUCaaaaaaaaaaaaaaaaaaaaaa,u,Alpha\n")

                let container = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let library = LibraryMaintenance(modelContainer: container)
                let context = container.mainContext

                let (one, snapshot) = try await library.importTakeout(from: first, profile: profile, previous: nil)
                expect("first: subscriptions added", one.subscriptionsAdded, 2)
                expect("first: new playlists", one.playlistsAdded, 2)
                expect("first: playlist videos added", one.playlistVideosAdded, 5)
                expect("first: history added", one.historyAdded, 2)
                expect("first: songs added", one.songsAdded, 2)
                let song = context.items(in: Playlist.musicLibraryId).first { $0.videoId == "mus1aaaaaaa" }
                expect("first: song credited", "\(song?.title ?? "") – \(song?.author ?? "")", "Song, One – Artist A, Artist B")
                expect("first: Music Library in the export's order", context.items(in: Playlist.musicLibraryId).map(\.videoId), ["mus1aaaaaaa", "mus2aaaaaaa"])
                expect("first: viewings logged", try context.fetchCount(FetchDescriptor<WatchSession>()), 3)
                let mixList = try context.fetch(FetchDescriptor<Playlist>()).first { $0.playlistId == "takeout:Mix" }
                expect("first: a playlist's YouTube description comes with it", mixList?.about ?? "-", "Songs for the drive")
                expect("first: no description where YouTube had none", try context.fetch(FetchDescriptor<Playlist>()).first { $0.playlistId == "takeout:Old" }?.about ?? "-", "-")
                mixList?.about = nil
                let takesAgain: Bool = mixList?.takesSourceAbout ?? true
                let labelIsAbout: Bool = Playlist(name: "x", details: "From YouTube · Someone").about != nil
                expect("description: removed stays removed, and older labels aren't one", [takesAgain, labelIsAbout], [false, false])
                mixList?.about = "Songs for the drive"

                // Added in KoTube after the import: must survive the next one.
                context.insert(Subscription(channelId: "UCcccccccccccccccccccccc", name: "Gamma"))
                context.add(VideoSummary(id: "wl3aaaaaaaa", title: "Mine", author: nil, channelId: nil, duration: nil,
                                         thumbnail: nil, views: nil, published: nil), to: context.watchLater())
                try context.save()

                let (two, snapshot2) = try await library.importTakeout(from: second, profile: profile, previous: snapshot)
                print(two.summary.replacingOccurrences(of: "\n\n", with: " / "))
                expect("second: subscriptions removed", two.subscriptionsRemoved, 1)
                expect("second: playlists removed", two.playlistsRemoved, 1)
                expect("second: playlist videos added", two.playlistVideosAdded, 1)
                expect("second: playlist videos removed", two.playlistVideosRemoved, 3)
                expect("second: songs added", two.songsAdded, 1)
                expect("second: songs removed", two.songsRemoved, 1)
                expect("second: history updated", two.historyUpdated, 1)
                expect("second: history removed", two.historyRemoved, 1)
                expect("subscriptions now", try context.fetch(FetchDescriptor<Subscription>()).map(\.name).sorted(), ["Alpha", "Gamma"])
                expect("Watch Later now", context.items(in: Playlist.watchLaterId).map(\.videoId).sorted(), ["wl1aaaaaaaa", "wl3aaaaaaaa"])
                expect("Mix now", context.items(in: "takeout:Mix").map(\.videoId).sorted(), ["vid1aaaaaaa", "vid3aaaaaaa"])
                expect("Music Library now", context.items(in: Playlist.musicLibraryId).map(\.videoId).sorted(), ["mus1aaaaaaa", "mus3aaaaaaa"])
                expect("Old gone", context.playlist("takeout:Old") == nil, true)
                expect("history now", try context.fetch(FetchDescriptor<WatchRecord>()).map(\.videoId), ["hist1aaaaaa"])
                expect("last watched moved on", context.watchRecord(for: "hist1aaaaaa")?.lastWatched == t4, true)
                expect("viewings now", try context.fetchCount(FetchDescriptor<WatchSession>()), 3)

                let (three, snapshot3) = try await library.importTakeout(from: second, profile: profile, previous: snapshot2)
                expect("same export again changes nothing",
                       [three.subscriptionsAdded, three.subscriptionsRemoved, three.playlistVideosAdded, three.playlistVideosRemoved,
                        three.songsAdded, three.songsRemoved, three.historyAdded, three.historyUpdated, three.historyRemoved],
                       [0, 0, 0, 0, 0, 0, 0, 0, 0])

                let (four, _) = try await library.importTakeout(from: third, profile: profile, previous: snapshot3)
                expect("left out of the export: songs stay", [four.songsRemoved, context.items(in: Playlist.musicLibraryId).count], [0, 2])

                // Recap: what was watched in KoTube is told apart from imported YouTube history.
                let watchedHere = WatchSession(videoId: "app1aaaaaaa", title: "Here", channelId: "UCcccccccccccccccccccccc",
                                               channelName: "Gamma", startedAt: .now, seconds: 900, lengthSeconds: 1200)
                watchedHere.profileId = profile
                context.insert(watchedHere)
                // From History, before the log began: played here (it has progress), so it's KoTube's.
                let fromHistory = WatchSession(sessionId: "history:\(profile)/old1aaaaaaa", videoId: "old1aaaaaaa", title: "Before",
                                               channelId: nil, channelName: nil, startedAt: .now.addingTimeInterval(-3600),
                                               seconds: 20, lengthSeconds: 600, source: WatchSession.fromHistory)
                fromHistory.profileId = profile
                context.insert(fromHistory)
                try context.save()
                let thisYear = await library.recap(for: .year(of: .now), profile: profile)
                expect("recap: viewings in KoTube", thisYear.appViewings, 2)
                expect("recap: ads only for KoTube viewing", thisYear.estimatedAds, 2)
                expect("recap: imported subscriptions aren't new finds", thisYear.newChannels.map(\.name), ["Gamma"])
                expect("recap: saved in KoTube only", thisYear.watchLaterAdded, 1)
                let historyYear = await library.recap(for: .year(of: t1), profile: profile)
                expect("recap: imported history is imported", [historyYear.importedViewings, historyYear.appViewings], [3, 0])
                expect("recap: no ads counted for YouTube history", historyYear.estimatedAds, 0)
                expect("recap: no KoTube card for YouTube history", RecapCard.cards(for: historyYear).contains(.koTube), false)

                // Shorts: kept in History, left out of Continue Watching, Recap and taste.
                expect("shorts: told by shape and length",
                       [ShortVideos.fits(width: 1080, height: 1920, length: 40), ShortVideos.fits(width: 1080, height: 1920, length: 181),
                        ShortVideos.fits(width: 1920, height: 1080, length: 40), ShortVideos.fits(width: 1080, height: 1920, length: nil)],
                       [true, false, false, false])
                expect("shorts: YouTube's answer recorded as a Short", WatchKind.tag(for: VideoKind(category: "Music", isShort: true)), Optional("short"))
                let shortsDay = Calendar.current.date(from: DateComponents(year: 2019, month: 6, day: 1, hour: 12)) ?? .now
                func logged(_ id: String, seconds: Double, length: Int, kind: String?) {
                    let session = WatchSession(videoId: id, title: id, channelId: "UCshortsshortsshortsshor", channelName: "Short Maker",
                                               startedAt: shortsDay, seconds: seconds, lengthSeconds: length)
                    session.profileId = profile
                    session.kind = kind
                    context.insert(session)
                }
                logged("long1aaaaaa", seconds: 600, length: 900, kind: "yt:Education")
                logged("shrt1aaaaaa", seconds: 50, length: 55, kind: WatchKind.short)
                logged("shrt2aaaaaa", seconds: 30, length: 40, kind: "yt:Comedy")
                logged("song1aaaaaa", seconds: 160, length: 170, kind: "music")
                ShortVideos.note(["shrt2aaaaaa"])
                for (id, length, position) in [("long1aaaaaa", 900, 300.0), ("shrt1aaaaaa", 55, 20.0), ("shrt2aaaaaa", 40, 25.0)] {
                    let record = WatchRecord(videoId: id, title: id, author: "Short Maker", channelId: nil, lengthSeconds: length,
                                             position: position, lastWatched: .now.addingTimeInterval(60))
                    record.profileId = profile
                    context.insert(record)
                }
                try context.save()
                ShortVideos.note(await library.shortVideoIds())
                expect("shorts: the log's mark is known", ShortVideos.contains("shrt1aaaaaa"), true)
                expect("shorts: left out of Continue Watching",
                       context.inProgressRecords(limit: 8).map(\.videoId).filter { ["long1aaaaaa", "shrt1aaaaaa", "shrt2aaaaaa"].contains($0) }, ["long1aaaaaa"])
                expect("shorts: left out of the widgets", await library.widgetLists(profile: profile).continuing.map(\.summary.id).contains { $0.hasPrefix("shrt") }, false)
                let shortsYear = await library.recap(for: .year(2019), profile: profile)
                expect("shorts: not counted in Recap", [shortsYear.appViewings, Int(shortsYear.totalSeconds)], [2, 760])
                expect("shorts: not counted in the year list", await library.recapAvailability(profile: profile).first { $0.period == .year(2019) }?.viewings, Optional(2))
                await library.setKinds(["long1aaaaaa": "music", "shrt2aaaaaa": WatchKind.short])
                let kinds = Dictionary(try context.fetch(FetchDescriptor<WatchSession>(predicate: #Predicate { $0.startedAt == shortsDay })).map { ($0.videoId, $0.kind ?? "") },
                                       uniquingKeysWith: { first, _ in first })
                expect("shorts: a Short's mark replaces a kind, nothing else does", [kinds["long1aaaaaa"], kinds["shrt2aaaaaa"]], [Optional("yt:Education"), Optional("short")])
                expect("shorts: older ones to check are three minutes or less, not yet marked",
                       await library.possibleShorts(limit: 10, skipping: [], before: .distantFuture).ids.filter { ["long1aaaaaa", "shrt1aaaaaa", "shrt2aaaaaa", "song1aaaaaa"].contains($0) }, ["song1aaaaaa"])
                expect("shorts: the log is gone through once", await library.possibleShorts(limit: 10, skipping: [], before: shortsDay).ids.contains("song1aaaaaa"), false)

                // Music and podcasts are told apart from ordinary videos.
                func viewing(_ title: String, by channel: String?, length: Int?, tagged: String? = nil, id: String = UUID().uuidString) -> WatchKind.Viewing {
                    WatchKind.Viewing(videoId: id, title: title, channelId: channel.map { "UC" + $0 }, channelName: channel, length: length, tagged: tagged)
                }
                let alone = WatchKind.Classifier(viewings: [])
                expect("kind: a Topic channel is music", alone.kind(of: viewing("Bohemian Rhapsody", by: "Queen - Topic", length: 355)), "Optional(\"music\")")
                expect("kind: Artist – Song on the artist's channel", alone.kind(of: viewing("Queen – Bohemian Rhapsody", by: "Queen Official", length: 359)), "Optional(\"music\")")
                expect("kind: an official video", alone.kind(of: viewing("Never Gonna Give You Up (Official Video)", by: "Rick Astley", length: 213)), "Optional(\"music\")")
                expect("kind: a two-hour concert isn't a song", alone.kind(of: viewing("Queen – Live at Wembley (Official Video)", by: "Queen Official", length: 7200)), "nil")
                expect("kind: a podcast says so", alone.kind(of: viewing("The Deep Dive Podcast #42", by: "Deep Dive", length: 5000)), "Optional(\"podcast\")")
                expect("kind: a numbered episode of a gaming series isn't a podcast",
                       [alone.kind(of: viewing("PixelHarbor Grand Theft Auto V in 3 Hours Ep-6", by: "PixelHarbor Editor", length: 10_800)),
                        alone.kind(of: viewing("Prop Hunt Best Funny Moments Ep.4 Full", by: "PixelHarbor Editor", length: 8_340)),
                        alone.kind(of: viewing("Ep. 12: Sleep", by: "Night Talks", length: 3600))].map { $0 ?? "-" }, ["-", "-", "-"])
                expect("kind: a long video that says it's a podcast", alone.kind(of: viewing("Sleep, explained | Night Talks Podcast", by: "Night Talks", length: 3600)), "Optional(\"podcast\")")
                expect("kind: an imported podcast title needs its episode number",
                       [alone.kind(of: viewing("Reacting to the worst podcast ever", by: "Clips", length: nil)),
                        alone.kind(of: viewing("Night Talks Podcast #12", by: "Night Talks", length: nil))].map { $0 ?? "-" }, ["-", "podcast"])
                expect("kind: a channel's name before a dash isn't a song", alone.kind(of: viewing("Corner - Why I lost this game", by: "Corner", length: 1500)), "nil")
                expect("kind: a short podcast clip isn't an episode", alone.kind(of: viewing("Podcast clip: the best bit", by: "Deep Dive", length: 120)), "nil")
                expect("kind: an ordinary video", alone.kind(of: viewing("Building a Desk, Part 3", by: "Slow Workshop", length: 1300)), "nil")
                // YouTube's own answer, in any language, and the signs that don't need English.
                expect("kind: what YouTube's answer is recorded as",
                       [WatchKind.tag(for: VideoKind(category: "Music")), WatchKind.tag(for: VideoKind(category: "Gaming")),
                        WatchKind.tag(for: VideoKind(category: "Entertainment", isPodcast: true)), WatchKind.tag(for: VideoKind())],
                       ["music", "yt:Gaming", "podcast", nil])
                expect("kind: the category behind a recorded answer",
                       [WatchKind.category(ofTag: "music"), WatchKind.category(ofTag: "yt:Gaming"), WatchKind.category(ofTag: "podcast"), WatchKind.category(ofTag: nil)],
                       ["Music", "Gaming", nil, nil])
                var filed = viewing("カーテンコール / 缶缶", by: "缶缶 - KANKAN", length: 201)
                expect("kind: a song with no sign in its title isn't guessed", alone.kind(of: filed), "nil")
                filed.tagged = WatchKind.music
                expect("kind: the same song once YouTube has said Music", alone.kind(of: filed), "Optional(\"music\")")
                var ambient = viewing("088 // Hanami - 1 Hour Sakura Ambient Soundfield", by: "OBSIDIAN SOUNDFIELDS", length: 3600)
                ambient.tagged = WatchKind.music
                expect("kind: an hour of ambient music YouTube files as Music", alone.kind(of: ambient), "Optional(\"music\")")
                var cover = viewing("サラマンダー - DECO*27（Cover） / いゔどっと", by: "いゔどっと", length: 156)
                cover.tagged = "yt:Entertainment"
                expect("kind: a cover in full-width brackets, filed under Entertainment", alone.kind(of: cover), "Optional(\"music\")")
                expect("kind: covers and originals in other languages",
                       [alone.kind(of: viewing("【歌ってみた】ヴァンパイア", by: "Someone", length: 190)), alone.kind(of: viewing("Shape of You (cover by J.Fla)", by: "JFla", length: 170)),
                        alone.kind(of: viewing("Despacito (Video Oficial)", by: "Luis Fonsi", length: 280)), alone.kind(of: viewing("아이유 '밤편지' 뮤직비디오", by: "1theK", length: 260))],
                       ["music", "music", "music", "music"] as [String?])
                expect("kind: a bracket that isn't about a cover song", alone.kind(of: viewing("My New Book (Cover Reveal)", by: "An Author", length: 300)), "nil")
                var episode = viewing("Captain Cook: To the Ends of the Earth", by: "The Rest Is History", length: 4785)
                expect("kind: an episode with nothing in its title", alone.kind(of: episode), "nil")
                episode.tagged = WatchKind.podcast
                expect("kind: the same episode once YouTube lists it as a podcast", alone.kind(of: episode), "Optional(\"podcast\")")
                expect("kind: a title that only mentions a number", alone.kind(of: viewing("Top 10 Chess Openings", by: "Chess Talk", length: 1800)), "nil")
                let artistVideos = [viewing("Queen – Somebody to Love", by: "Queen Official", length: 300), viewing("Queen – Radio Ga Ga", by: "Queen Official", length: 340),
                                    viewing("A Kind of Magic", by: "Queen Official", length: 260)]
                expect("kind: an artist's channel carries its plainly titled songs",
                       WatchKind.Classifier(viewings: artistVideos).kind(of: artistVideos[2]), "Optional(\"music\")")
                expect("song title without its labels", WatchKind.songTitle("Queen – Bohemian Rhapsody (Official Video Remastered)", artist: "Queen"), "Bohemian Rhapsody")
                expect("artist from a channel name", [WatchKind.artistName(fromChannel: "Queen - Topic"), WatchKind.artistName(fromChannel: "QueenVEVO"),
                                                      WatchKind.artistName(fromChannel: "officialpsy")], ["Queen", "Queen", "psy"])

                // Recap: music gets its own figures and stays out of the top videos and channels.
                let musicBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let musicLibrary = LibraryMaintenance(modelContainer: musicBox)
                let start = Calendar.current.date(from: DateComponents(year: 2023, month: 5, day: 6, hour: 12)) ?? t1
                @MainActor func log(_ id: String, _ title: String, _ channel: String, at offset: TimeInterval, seconds: Double, length: Int?, kind: String? = nil, source: String = WatchSession.measured) {
                    let session = WatchSession(videoId: id, title: title, channelId: "UC" + channel, channelName: channel,
                                               startedAt: start + offset, seconds: seconds, lengthSeconds: length, source: source)
                    session.profileId = profile
                    session.kind = kind
                    musicBox.mainContext.insert(session)
                }
                for play in 0..<4 { log("song1aaaaaa", "Bohemian Rhapsody", "Queen - Topic", at: Double(play) * day, seconds: 0, length: nil, kind: WatchKind.music, source: "takeout") }
                log("song2aaaaaa", "Radio Ga Ga", "Queen - Topic", at: 5 * day, seconds: 0, length: nil, kind: WatchKind.music, source: "takeout")
                log("song3aaaaaa", "Rick Astley - Never Gonna Give You Up (Official Video)", "Rick Astley", at: 6 * day, seconds: 200, length: 213)
                log("pod1aaaaaaa", "The Deep Dive Podcast #41", "The Deep Dive Podcast", at: 7 * day, seconds: 3000, length: 4900)
                log("pod2aaaaaaa", "The Deep Dive Podcast #42", "The Deep Dive Podcast", at: 8 * day, seconds: 4000, length: 5300)
                for part in 0..<4 { log("desk\(part)aaaaaa", "Building a Desk, Part \(part + 1)", "Slow Workshop", at: 10 * day + Double(part) * 1500, seconds: 1200, length: 1320) }
                // The year before: three songs played once each (one YouTube files as Music, an hour of
                // ambient music, a cover it files elsewhere) among ordinary videos.
                log("jsong1aaaaa", "カーテンコール / 缶缶", "缶缶 - KANKAN", at: -365 * day, seconds: 201, length: 201, kind: WatchKind.music)
                log("jsong2aaaaa", "088 // Hanami - 1 Hour Sakura Ambient Soundfield", "OBSIDIAN SOUNDFIELDS", at: -365 * day + 300, seconds: 1800, length: 3600, kind: WatchKind.music)
                log("jsong3aaaaa", "サラマンダー - DECO*27（Cover） / いゔどっと", "いゔどっと", at: -365 * day + 4000, seconds: 156, length: 156, kind: "yt:Entertainment")
                log("gta1aaaaaaa", "Breaking Heisenberg out of GTA Online", "Pathfinder Plays", at: -365 * day + 5000, seconds: 700, length: 716, kind: "yt:Gaming")
                // Two years before: one video finished over three sittings then watched again (one rewatch
                // in four viewings), and another only ever resumed (none).
                for (part, seconds) in ([400, 500, 290, 1100] as [Double]).enumerated() { log("rew1aaaaaaa", "A Long Build", "Slow Workshop", at: -730 * day + Double(part) * 4000, seconds: seconds, length: 1200) }
                for part in 0..<3 { log("res1aaaaaaa", "Never Finished", "Slow Workshop", at: -729 * day + Double(part) * 4000, seconds: 200, length: 3600) }
                try musicBox.mainContext.save()
                let fewSongs = await musicLibrary.recap(for: .year(2022), profile: profile)
                expect("recap music: three songs played once are still the year's music",
                       [fewSongs.music?.plays ?? 0, fewSongs.music?.songs ?? 0, Int(fewSongs.music?.seconds ?? 0)], [3, 3, 2157])
                expect("recap music: a few songs get the music card, not the none card",
                       [RecapCard.cards(for: fewSongs).contains(.music), RecapCard.cards(for: fewSongs).contains(.noListening)], [true, false])
                expect("recap music: the ordinary video is the top video", fewSongs.topVideos.map(\.id), ["gta1aaaaaaa"])
                let rewatchYear = await musicLibrary.recap(for: .year(2021), profile: profile)
                expect("recap: coming back to finish isn't a rewatch; watching again after finishing is",
                       [rewatchYear.sittings, Int((rewatchYear.repeatShare * 7).rounded())], [7, 1])
                let musicYear = await musicLibrary.recap(for: .year(2023), profile: profile)
                expect("recap music: plays and songs", [musicYear.music?.plays ?? 0, musicYear.music?.songs ?? 0], [6, 3])
                expect("recap music: top artist", musicYear.music?.topArtists.first?.name ?? "", "Queen")
                expect("recap music: on repeat", [musicYear.music?.onRepeat?.id ?? "", "\(musicYear.music?.onRepeat?.sittings ?? 0)"], ["song1aaaaaa", "4"])
                expect("recap music: songs stay out of the top videos", musicYear.topVideos.contains { $0.id.hasPrefix("song") }, false)
                expect("recap music: artists stay out of the top channels", musicYear.topChannels.map(\.name).contains("Queen - Topic"), false)
                expect("recap: every video and channel still counted", [musicYear.videoCount, musicYear.channelCount], [9, 4])
                expect("recap podcasts: episodes and top show", "\(musicYear.podcasts?.episodes ?? 0) \(musicYear.podcasts?.topShows.first?.name ?? "")", "2 The Deep Dive Podcast")
                expect("recap podcasts: longest listen", musicYear.podcasts?.longest?.id ?? "", "pod2aaaaaaa")
                expect("recap binge: the one-channel day", "\(musicYear.binge?.videos ?? 0) \(musicYear.binge?.channel.name ?? "")", "4 Slow Workshop")
                let musicCards = RecapCard.cards(for: musicYear)
                expect("recap: music, podcast and binge cards", [musicCards.contains(.music), musicCards.contains(.podcasts), musicCards.contains(.binge)], [true, true, true])
                let musicCaptions = RecapCaptions.rules(for: musicYear)
                expect("recap: captions for the new cards", [musicCaptions.music.isEmpty, musicCaptions.podcasts.isEmpty, musicCaptions.binge.isEmpty], [false, false, false])
                expect("recap soundtrack: each card plays what it's about",
                       [RecapCard.intro, .topChannel, .music, .podcasts, .binge, .clock].map { RecapSoundtrack.pick(for: $0, in: musicYear)?.videoId ?? "-" },
                       ["song1aaaaaa", musicYear.topChannels.first?.topVideo?.id ?? "?", "song1aaaaaa", "pod2aaaaaaa", musicYear.binge?.channel.topVideo?.id ?? "?", "-"])
                expect("recap: a channel's most-watched video is one of its own", musicYear.binge?.channel.topVideo?.id.hasPrefix("desk") ?? false, true)
                expect("recap: with music or podcasts there's no 'none' card", musicCards.contains(.noListening), false)
                expect("recap: with neither, a card says so", [RecapCard.cards(for: thisYear).contains(.noListening), RecapCaptions.rules(for: thisYear).listening.isEmpty], [true, false])
                // Personalities: the strongest trait named, the second describing it.
                let binger = RecapTraits(clock: [Int](repeating: 0, count: 168), videoCount: 40, channelCount: 6, averageLength: 600, topChannelShare: 0.2,
                                         finishRate: 0.5, longestStreak: 12, biggestDaySeconds: 6 * 3600, bingeVideos: 14).ranked()
                expect("personality: a day of fourteen videos outranks a twelve-day streak", binger.prefix(2).map(\.rawValue), ["binger", "marathoner"])
                let saver = RecapTraits(clock: [Int](repeating: 0, count: 168), videoCount: 40, channelCount: 6, averageLength: 600, topChannelShare: 0.2,
                                        finishRate: 0.5, longestStreak: 2, backlog: 200).ranked()
                expect("personality: more saved than watched", saver.first?.rawValue ?? "", "collector")
                let quiet = RecapTraits(clock: [Int](repeating: 0, count: 168), videoCount: 12, channelCount: 4, averageLength: 600, topChannelShare: 0.2,
                                        finishRate: 0.5, longestStreak: 2).ranked()
                expect("personality: nothing past its threshold is The Regular", quiet.map(\.rawValue), ["regular"])
                // What you watch leads, how you watch describes it.
                var late = [Int](repeating: 0, count: 168)
                for day in 0..<7 { late[day * 24 + 23] = 10 }
                let lateGamer = RecapTraits(clock: late, videoCount: 40, channelCount: 6, averageLength: 600, topChannelShare: 0.2, finishRate: 0.5,
                                            longestStreak: 30, categories: ["Gaming": 0.5, "Education": 0.3, "Comedy": 0.2]).ranked()
                expect("personality: a subject leads and a habit describes it", lateGamer.prefix(2).map(\.rawValue), ["gamer", "nightOwl"])
                let curious = RecapTraits(clock: [Int](repeating: 0, count: 168), videoCount: 40, channelCount: 6, averageLength: 600, topChannelShare: 0.2,
                                          finishRate: 0.5, longestStreak: 2,
                                          categories: ["Gaming": 0.2, "Education": 0.2, "Comedy": 0.2, "Sports": 0.2, "Howto & Style": 0.2]).ranked()
                expect("personality: five subjects and no favourite", curious.map(\.rawValue), ["omnivore"])
                expect("personality: every one has a name, a describing word and a symbol",
                       RecapPersonality.allCases.filter { $0.noun.isEmpty || $0.adjective.isEmpty || $0.symbol.isEmpty || $0.trait.isEmpty }.count, 0)
                expect("personality: no two share a name", Set(RecapPersonality.allCases.map(\.noun)).count, RecapPersonality.allCases.count)
                expect("reading: a channel's topic comes from that channel",
                       [RecapWriter.topic("pc building", maxWords: 3, in: "- Number one channel: The Deep Dive Podcast, with videos such as 'Why Everything Takes Longer'") ?? "-",
                        RecapWriter.topic("chess", maxWords: 3, in: "- Number one channel: ChessCorner") ?? "-"], ["-", "chess"])
                expect("personality: every trait has its words",
                       RecapPersonality.allCases.allSatisfy { !$0.noun.isEmpty && !$0.adjective.isEmpty && !$0.trait.isEmpty && !$0.symbol.isEmpty }, true)
                expect("recap: a few songs don't make a music card", RecapCard.cards(for: thisYear).contains(.music), false)

                // YouTube Music plays in an export: kept for Recap, not put in History.
                let fifth = root.appending(path: "fifth/Takeout/YouTube and YouTube Music")
                try write(fifth, "history/watch-history.json", """
                    [{"header":"YouTube Music","title":"Watched Radio Ga Ga","titleUrl":"https://music.youtube.com/watch?v=song2aaaaaa",\
                    "subtitles":[{"name":"Queen - Topic","url":"https://www.youtube.com/channel/UCqqqqqqqqqqqqqqqqqqqqqq"}],"time":"\(t2.formatted(.iso8601))"},\
                    {"header":"YouTube","title":"Watched A Video","titleUrl":"https://www.youtube.com/watch?v=vid9aaaaaaa",\
                    "subtitles":[{"name":"Alpha","url":"https://www.youtube.com/channel/UCaaaaaaaaaaaaaaaaaaaaaa"}],"time":"\(t1.formatted(.iso8601))"}]
                    """)
                let playsBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let (plays, _) = try await LibraryMaintenance(modelContainer: playsBox).importTakeout(from: fifth, profile: profile, previous: nil)
                let playSessions = try playsBox.mainContext.fetch(FetchDescriptor<WatchSession>(sortBy: [SortDescriptor(\.videoId)]))
                expect("YouTube Music: plays kept for Recap", [plays.musicPlaysAdded, plays.historyAdded], [1, 1])
                expect("YouTube Music: marked as music", playSessions.map { $0.kind ?? "-" }, ["music", "-"])
                expect("YouTube Music: not in History", try playsBox.mainContext.fetch(FetchDescriptor<WatchRecord>()).map(\.videoId), ["vid9aaaaaaa"])

                // Search: what Apple Intelligence returns is held to the titles and words it was given.
                func watched(_ id: String, _ title: String, _ channel: String) -> VideoSummary {
                    VideoSummary(id: id, title: title, author: channel, channelId: "UC" + channel, duration: nil, thumbnail: nil, views: nil, published: nil)
                }
                let recent = [watched("a", "Chess opening traps", "ChessTalk"), watched("b", "Chess endgames explained", "ChessTalk"),
                              watched("c", "World Chess Championship", "Corner"), watched("d", "Sourdough bread at home", "Kitchen"),
                              watched("e", "Pasta sauce in ten minutes", "Kitchen"), watched("f", "Apple pie from scratch", "Kitchen")]
                let topics = Interests.interests(from: [("Chess", [0, 1, 2, 99]), ("Videos", [3, 4]), ("Cooking", [3, 4, 5, 0])], videos: recent)
                expect("topics: only real, unclaimed titles, and no formats", topics.map(\.name), ["Chess", "Cooking"])
                expect("topics: words that set the topic apart", topics.first?.keywords ?? [], ["chess"])
                expect("topics: a channel that is mostly the topic", topics.last?.channels ?? [], ["UCKitchen"])
                expect("topics: a cooking video fits Cooking, not Chess",
                       [topics[1].fits(watched("g", "Apple crumble", "Kitchen")), topics[0].fits(watched("g", "Apple crumble", "Kitchen"))], [true, false])
                // A channel that covers all sorts lends a topic the titles that say so, never itself.
                let mixed = [watched("a", "He Should Stop Going to Restaurants", "Commentary"), watched("b", "GTA 6 Got Delayed Again", "Commentary"),
                             watched("c", "I Robbed A Bank In GTA RP", "Commentary"), watched("d", "This Airline is a Scam", "Commentary"),
                             watched("e", "Chess opening traps", "ChessTalk"), watched("f", "Sicilian Defense explained", "ChessTalk")]
                let careful = Interests.interests(from: [("GTA", [1, 2]), ("Chess", [4, 5])], videos: mixed, whole: ["UCChessTalk"])
                expect("topics: a mixed channel isn't filed under one of its subjects", careful.first { $0.name == "GTA" }?.channels ?? ["-"], [String]())
                expect("topics: its other videos stay out, the ones that say so are in",
                       mixed.prefix(4).map { video in careful.first { $0.name == "GTA" }?.fits(video) ?? true }, [false, true, true, false])
                expect("topics: a channel about one subject is filed whole", careful.first { $0.name == "Chess" }?.channels ?? [], ["UCChessTalk"])
                expect("topics: two answers agree", [Interests.agreed("Chess", "chess"), Interests.agreed("PC Hardware", "Hardware"), Interests.agreed("GTA", "Gaming")].map { $0 ?? "-" },
                       ["Chess", "Hardware", "-"])
                // Descriptions: links, @channels, #hashtags and times found, and nothing else.
                let written = "New video! https://youtu.be/dQw4w9WgXcQ. Follow @Some.Channel and mail me@example.com #cooking #1 at 2:15 or https://example.com/a/very/long/path/that/goes/on/and/on/for/ever"
                let rich = RichText.attributed(written, timestamps: true)
                let links = rich.runs.compactMap { run in run.link.map { "\(String(rich[run.range].characters)) → \($0.scheme ?? "")://\($0.host() ?? "")" } }
                expect("description: what's tappable",
                       links, ["youtu.be/dQw4w9WgXcQ → kotube://watch", "@Some.Channel → kotube-text://handle", "me@example.com → mailto://", "#cooking → kotube-text://tag",
                               "2:15 → kotube-text://time", "example.com/a/very/long/path/that/goes/on/… → https://example.com"])
                expect("description: times aren't links where there's no video", RichText.attributed("at 2:15", timestamps: false).runs.contains { $0.link != nil }, false)
                expect("description: its hashtags, without rankings", RichText.hashtags(in: written), ["cooking"])
                let more = RichText.attributed("write to contact@example.org or see www.example.org/blog.", timestamps: false)
                expect("description: email addresses and bare www links",
                       more.runs.compactMap { run in run.link.map { "\(String(more[run.range].characters)) → \($0.absoluteString)" } },
                       ["contact@example.org → mailto:contact@example.org", "example.org/blog → https://www.example.org/blog"])
                // Audio Only takes the full-quality sound, not the low-bitrate stream YouTube lists first.
                let twoAudio = ["#EXTM3U",
                                "#EXT-X-MEDIA:URI=\"https://a/low\",TYPE=AUDIO,GROUP-ID=\"233\",NAME=\"Default\",DEFAULT=YES",
                                "#EXT-X-MEDIA:URI=\"https://a/full\",TYPE=AUDIO,GROUP-ID=\"234\",NAME=\"Default\",DEFAULT=YES",
                                "#EXT-X-STREAM-INF:BANDWIDTH=1,CODECS=\"avc1.4D400C,mp4a.40.5\",RESOLUTION=256x144,AUDIO=\"233\"", "https://a/144",
                                "#EXT-X-STREAM-INF:BANDWIDTH=2,CODECS=\"avc1.64002A,mp4a.40.2\",RESOLUTION=1920x1080,AUDIO=\"234\"", "https://a/1080"].joined(separator: "\n")
                let audioOnly = HLSSource.audioOnlyMaster(from: twoAudio, relativeTo: URL(string: "https://a/")!) ?? ""
                expect("audio only: the full-quality sound", [audioOnly.contains("https://a/full\n"), audioOnly.contains("GROUP-ID=\"233\""), audioOnly.contains("mp4a.40.2")],
                       [true, false, true])
                // Streams that become encrypted part way (no source details in the link) go, with the variants using them.
                let locking = ["#EXTM3U",
                               "#EXT-X-MEDIA:URI=\"https://a/234/sgoap/x\",TYPE=AUDIO,GROUP-ID=\"234\",NAME=\"Default\",DEFAULT=YES",
                               "#EXT-X-MEDIA:URI=\"https://a/295/playlist_type/DVR\",TYPE=AUDIO,GROUP-ID=\"295\",NAME=\"Default\",DEFAULT=YES",
                               "#EXT-X-STREAM-INF:BANDWIDTH=2,CODECS=\"avc1.4D401F,mp4a.40.2\",RESOLUTION=1280x720,AUDIO=\"234\"", "https://a/232/sgovp/x",
                               "#EXT-X-STREAM-INF:BANDWIDTH=3,CODECS=\"avc1.4D401F,mp4a.40.2\",RESOLUTION=1280x720,AUDIO=\"234\"", "https://a/288/playlist_type/DVR",
                               "#EXT-X-STREAM-INF:BANDWIDTH=4,CODECS=\"vp09.00.31.08,mp4a.40.2\",RESOLUTION=1280x720,AUDIO=\"295\"", "https://a/609/sgovp/y"].joined(separator: "\n")
                let unlocked = HLSSource.withoutLockedStreams(locking)
                expect("streams: ones that lock part way are left out",
                       [unlocked.contains("a/232/"), unlocked.contains("a/288/"), unlocked.contains("a/609/"), unlocked.contains("GROUP-ID=\"295\""),
                        HLSSource.audioOnlyMaster(from: HLSSource.preferOriginalAudio(locking), relativeTo: URL(string: "https://a/")!)?.contains("https://a/234/sgoap/x\n") ?? false,
                        HLSSource.withoutLockedStreams(twoAudio) == twoAudio],
                       [true, false, false, false, true, true])
                #if os(iOS)
                let ladder = ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=1,CODECS=\"avc1.64002A\",RESOLUTION=1920x1080", "https://a/1080h264",
                              "#EXT-X-STREAM-INF:BANDWIDTH=2,CODECS=\"vp09.02.41.10\",RESOLUTION=1920x1080", "https://a/1080hdr",
                              "#EXT-X-STREAM-INF:BANDWIDTH=3,CODECS=\"vp09.00.51.08\",RESOLUTION=3840x2160", "https://a/2160vp9"].joined(separator: "\n")
                expect("streams: H.264 alone where there is one, 4K kept",
                       HLSSource.hardwareFirst(ladder).split(separator: "\n").filter { $0.hasPrefix("https") }.map(String.init), ["https://a/1080h264", "https://a/2160vp9"])
                #endif
                let startLadder = ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=313238,CODECS=\"avc1.4D4015\",RESOLUTION=426x240", "https://a/240",
                                   "#EXT-X-STREAM-INF:BANDWIDTH=172703,CODECS=\"avc1.4D400C\",RESOLUTION=256x144", "https://a/144",
                                   "#EXT-X-STREAM-INF:BANDWIDTH=1990000,CODECS=\"vp09.00.31.08\",RESOLUTION=1280x720", "https://a/720vp9",
                                   "#EXT-X-STREAM-INF:BANDWIDTH=2569938,CODECS=\"avc1.4D401F\",RESOLUTION=1280x720", "https://a/720",
                                   "#EXT-X-STREAM-INF:BANDWIDTH=4688833,CODECS=\"avc1.640028\",RESOLUTION=1920x1080", "https://a/1080"].joined(separator: "\n")
                func starts(_ limit: Double?) -> String {
                    HLSSource.startWithVariant(nearest: 1080, within: limit, in: startLadder).split(separator: "\n").first { $0.hasPrefix("https") }.map(String.init) ?? ""
                }
                expect("streams: starts with what the connection carries, 240p at least",
                       [starts(nil), starts(10_000_000), starts(3_000_000), starts(2_100_000), starts(100_000)],
                       ["https://a/1080", "https://a/1080", "https://a/720", "https://a/240", "https://a/240"])
                func order(_ limit: Double?, atLeast: Int? = nil) -> [String] {
                    HLSSource.startWithVariant(nearest: 1080, within: limit, atLeast: atLeast, in: startLadder).split(separator: "\n")
                        .filter { $0.hasPrefix("https") }.map { String($0.dropFirst("https://a/".count)) }
                }
                expect("streams: 720p first on Wi-Fi, more when there's room",
                       [order(nil, atLeast: 720).first, order(100_000, atLeast: 720).first, order(3_000_000, atLeast: 720).first, order(10_000_000, atLeast: 720).first].compactMap(\.self),
                       ["720", "720", "720", "1080"])
                expect("streams: the next size down follows the first, and none is lost", [order(10_000_000), order(nil, atLeast: 720), order(100_000)],
                       [["1080", "720", "720vp9", "240", "144"], ["720", "720vp9", "240", "144", "1080"], ["240", "144", "720vp9", "720", "1080"]])
                expect("streams: a recent video is believed over the 720p start, small downloads aren't",
                       [HLSSource.opening(estimate: 1_000_000, lastVideo: nil, atLeast: 720), HLSSource.opening(estimate: nil, lastVideo: nil, atLeast: 720),
                        HLSSource.opening(estimate: nil, lastVideo: 1_000_000, atLeast: 720), HLSSource.opening(estimate: 1_000_000, lastVideo: 1_000_000, atLeast: nil),
                        HLSSource.opening(estimate: nil, lastVideo: 1_000_000, atLeast: nil)],
                       [HLSSource.Opening(limit: 900_000, atLeast: 720), HLSSource.Opening(atLeast: 720), HLSSource.Opening(limit: 900_000),
                        HLSSource.Opening(limit: 900_000), HLSSource.Opening()])
                // Pick for Me by mood: only videos whose titles carry the mood's words, and none when none do.
                let savedForLater = mixed.map { PickForMe.Candidate(video: $0, length: 600, addedAt: .now) }
                expect("mood: the videos that say so, most words first",
                       PickForMe.picks(from: savedForLater, for: PickForMe.Ask(words: ["gta", "bank", "heist"], moods: []), note: { _ in nil }).map(\.video.id), ["c", "b"])
                // A mood is answered by what a video is, not by a word in its title.
                let calmAsk = PickForMe.Ask(words: ["nature", "calm", "relaxing"], moods: ["relaxing"])
                func noteVideo(_ id: String, _ title: String) -> VideoSummary {
                    VideoSummary(id: id, title: title, author: id, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)
                }
                let notes: [String: VideoNote] = [
                    "n1": VideoNote(kind: "trueCrime", topics: ["psychopath", "nature"], moods: ["dark", "intense"], energy: 1, seriousness: 2, isDark: true),
                    "n2": VideoNote(kind: "nature", topics: ["forest", "rain"], moods: ["relaxing", "cosy"], energy: 0, seriousness: 0, isDark: false),
                    "n3": VideoNote(kind: "documentary", topics: ["nature", "whale"], moods: ["thoughtful"], energy: 1, seriousness: 1, isDark: false)]
                let moodVideos = [noteVideo("n1", "Analysing the Nature of Psychopaths"), noteVideo("n2", "A Walk in the Woods"), noteVideo("n3", "Nature's Giants"),
                                  noteVideo("n4", "The Calm Nature of Evil")].map { PickForMe.Candidate(video: $0, length: 600, addedAt: .now) }
                expect("mood: calm is never something dark, whatever its title says, nor anything unread",
                       PickForMe.picks(from: moodVideos, for: calmAsk, note: { notes[$0] }).map(\.video.id), ["n2"])
                expect("mood: a subject alone still finds what's about it",
                       PickForMe.picks(from: moodVideos, for: PickForMe.Ask(words: ["psychopath"], moods: []), note: { notes[$0] }).map(\.video.id), ["n1"])

                // The taste profile: newer counts for more, what's removed stays out, music is kept apart.
                let tasteNow = Date(timeIntervalSince1970: 1_800_000_000)
                func viewing(_ id: String, _ days: Double, channel: String = "Chan", music: Bool = false, seconds: Double = 600) -> TasteProfile.Viewing {
                    TasteProfile.Viewing(videoId: id, title: id, channelId: "UC" + channel, channelName: channel, startedAt: tasteNow.addingTimeInterval(-days * 86_400),
                                         seconds: seconds, length: 600, isMusic: music)
                }
                let tasteNotes: [String: VideoNote] = [
                    "chess": VideoNote(kind: "gameplay", topics: ["chess"], moods: ["exciting"], energy: 2, seriousness: 0, isDark: false),
                    "whale": VideoNote(kind: "documentary", topics: ["whale"], moods: ["thoughtful"], energy: 0, seriousness: 1, isDark: false),
                    "song": VideoNote(kind: "music", topics: ["love"], moods: ["romantic"], energy: 1, seriousness: 0, isDark: false, genre: "j-pop")]
                let record = TasteProfile.build(from: [viewing("chess#1", 1), viewing("chess#2", 2), viewing("chess#3", 3), viewing("whale#1", 200), viewing("whale#2", 210),
                                                       viewing("song", 1, channel: "YOASOBI", music: true, seconds: 200)],
                                                now: tasteNow, note: { tasteNotes[$0.split(separator: "#").first.map(String.init) ?? ""] })
                expect("taste: one video watched over and over isn't a topic",
                       TasteProfile.build(from: (0..<6).map { viewing("chess", Double($0)) }, now: tasteNow, note: { tasteNotes[$0] }).topics.count, 0)
                expect("taste: subjects as they're named, nothing general", Topic.tidy(["X-Men", "men", "Philadelphia Eagles", "people", "the world", "The Beatles"]), ["x-men", "philadelphia eagles", "beatles"])
                expect("taste: either spelling is the same subject", [Topic.key("eagles") == Topic.key("eagle"), Topic.fits("x-men", title: ["men", "day"], subjects: [])], [true, false])
                expect("taste: newer counts for more", record.topics.map(\.name), ["chess", "whale"])
                expect("taste: an old interest has faded", (record.topics.last?.weight ?? 1) < 0.5, true)
                expect("taste: what's rising now", record.current.map(\.name), ["chess"])
                expect("taste: music is kept apart", [record.music.artists.map(\.name), record.music.genres.map(\.name)], [["YOASOBI"], ["j-pop"]])
                expect("taste: what was removed stays out",
                       TasteProfile.build(from: [viewing("chess", 1), viewing("chess", 2)], removed: ["chess"], now: tasteNow, note: { tasteNotes[$0] }).topics.count, 0)
                // Checked by the larger model: a game set in a bakery counts towards the game, and a link found not to hold isn't made.
                let bakeryNotes: [String: VideoNote] = [
                    "bakery": VideoNote(kind: "gameplay", topics: ["bakery", "customer service"], area: "food", moods: ["funny"], energy: 1, seriousness: 0, isDark: false),
                    "bots": VideoNote(kind: "commentary", topics: ["chess", "endgames"], area: "gaming", specific: "endgames", moods: ["funny"], energy: 1, seriousness: 0, isDark: false)]
                let bakeryViewings = (1...3).map { viewing("bakery#\($0)", Double($0)) } + (1...3).map { viewing("bots#\($0)", Double($0)) }
                let bakeryNote: (String) -> VideoNote? = { bakeryNotes[$0.split(separator: "#").first.map(String.init) ?? ""] }
                let unchecked = TasteProfile.build(from: bakeryViewings, now: tasteNow, note: bakeryNote, checks: CloudCheck.Kept())
                var bakeryChecks = CloudCheck.Kept()
                for n in 1...3 { bakeryChecks.checked["bakery#\(n)"] = .init(work: "bakery simulator", core: ["bakery simulator"], backdrop: ["bakery"], framing: .plain) }
                let botsLink = CloudCheck.Link(narrower: Topic.key("endgames"), broader: "chess")
                bakeryChecks.verdicts[botsLink] = .init(link: botsLink, holds: false)
                let checkedRecord = TasteProfile.build(from: bakeryViewings, now: tasteNow, note: bakeryNote, checks: bakeryChecks)
                expect("cloud check: unchecked, the bakery is an interest and endgames are part of chess",
                       [unchecked.topics.contains { $0.name == "bakery" } ? "bakery" : "-", unchecked.topics.first { $0.name == "endgames" }?.parent ?? "-"], ["bakery", "chess"])
                expect("cloud check: checked, the game is the interest, not where it's set; a link found not to hold isn't made",
                       [checkedRecord.topics.contains { $0.name == "bakery" } ? "bakery" : "-", checkedRecord.topics.contains { $0.name == "bakery simulator" } ? "game" : "-",
                        checkedRecord.topics.first { $0.name == "endgames" }?.parent ?? "-"], ["-", "game", "-"])
                let lessChess = TasteProfile.build(from: [viewing("whale", 1), viewing("whale", 2)],
                                                   said: [TasteSignals.Said(videoId: "chess", title: "", author: nil, channelId: nil, more: false, at: tasteNow)],
                                                   now: tasteNow, note: { tasteNotes[$0] })
                expect("taste: less like this is avoided", lessChess.fit(noteVideo("x", "Chess openings")) < 0, true)

                let searched = TasteProfile.build(from: [viewing("whale", 1)], signs: [TasteSignals.Sign(act: .searched, videoId: "", text: "Chess", at: tasteNow),
                                                                                         TasteSignals.Sign(act: .downloaded, videoId: "chess", text: "", at: tasteNow)],
                                                  artists: ["Queen": 1], now: tasteNow, note: { tasteNotes[$0] })
                expect("taste: small signs and the Apple Music library count", [searched.topics.map(\.name), searched.music.artists.map(\.name)], [["chess"], ["Queen"]])
                // What went wrong before: a song's words as subjects, single words of a title, one person twice, a channel as its own person, a language misread.
                let askMore = { (id: String, title: String, author: String) in TasteSignals.Said(videoId: id, title: title, author: author, channelId: "UC" + author, more: true, at: tasteNow) }
                let moreSong = TasteProfile.build(from: [viewing("whale", 1)], said: [askMore("song", "Curtain Call", "Kankan")], now: tasteNow, note: { tasteNotes[$0] })
                expect("taste: more like a song is more of its artist, not its words", [moreSong.topics.map(\.name), moreSong.music.artists.map(\.name), moreSong.music.genres.map(\.name)], [[String](), ["Kankan"], ["j-pop"]])
                let unread = TasteProfile.build(from: [viewing("whale", 1)], said: [askMore("unread1", "Gmod Prop Hunt Funny Moments", "Harbor"), askMore("unread2", "Prop Hunt Hunt Prop", "Harbor")], now: tasteNow, note: { tasteNotes[$0] })
                expect("taste: an unread video's title isn't split into subjects", unread.topics.map(\.name), [String]())
                var withPeople = tasteNotes
                for (id, names) in ["p1": ["BrambleBox", "PixelHarbor"], "p2": ["bramblebox"], "p3": ["Bramblebox", "pixelharbor"]] {
                    withPeople[id] = VideoNote(kind: "gameplay", topics: ["chess"], moods: [], energy: 1, seriousness: 0, isDark: false, people: names)
                }
                let people = TasteProfile.build(from: [viewing("p1", 1, channel: "PixelHarbor"), viewing("p2", 2, channel: "PixelHarbor"), viewing("p3", 3, channel: "PixelHarbor")], now: tasteNow, note: { withPeople[$0] })
                expect("taste: one person however it's written, and not the channel itself", people.people.map { "\($0.name.lowercased()) \($0.evidence)" }, ["bramblebox 3"])
                var tongues: [String: VideoNote] = [:]
                for (id, language) in ["l1": "en", "l2": "en", "l3": "en", "l4": "nl", "l5": "ja"] {
                    tongues[id] = VideoNote(kind: "gameplay", topics: ["chess"], moods: [], energy: 1, seriousness: 0, isDark: false, language: language)
                }
                let spoken = TasteProfile.languages(of: [viewing("l1", 1), viewing("l2", 2), viewing("l3", 3), viewing("l4", 4), viewing("l5", 5, channel: "Other")], note: { tongues[$0] })
                expect("taste: the odd one out is in its channel's language", [spoken["l4"] ?? "-", spoken["l5"] ?? "-"], ["en", "ja"])
                var lessons = tasteNotes
                for index in 0..<3 {
                    lessons["t\(index)"] = VideoNote(kind: "tutorial", topics: ["chess", "moves", "map"], moods: [], energy: 1, seriousness: 0, isDark: false, level: 1, style: "narrated")
                    lessons["g\(index)"] = VideoNote(kind: "gameplay", topics: ["minecraft", "map"], moods: [], energy: 1, seriousness: 0, isDark: false, level: 1, style: "narrated")
                }
                let levels = TasteProfile.build(from: (0..<3).flatMap { [viewing("t\($0)", Double($0)), viewing("g\($0)", Double($0))] }, now: tasteNow, note: { lessons[$0] }).habits.levels
                expect("taste: a level only for what's taught, under its main subject", levels.map(\.topic), ["chess"])
                // Fields, what's under them, skills with their parts, the odd one out of a channel, and what stands out.
                var filedNotes: [String: VideoNote] = [:]
                for index in 0..<8 {
                    filedNotes["gm\(index)"] = VideoNote(kind: index == 7 ? "other" : "gameplay", topics: ["garry's mod", index < 4 ? "prop hunt" : "hide and seek"], area: "gaming",
                                                         specific: index < 4 ? "prop hunt" : "hide and seek", moods: ["funny"], energy: 2, seriousness: 0, isDark: false)
                }
                for index in 0..<4 {
                    filedNotes["ch\(index)"] = VideoNote(kind: "tutorial", topics: ["chess", index < 2 ? "openings" : "endgames"], area: "boardGames", specific: index < 2 ? "openings" : "endgames",
                                                         moods: ["educational"], energy: 0, seriousness: 1, isDark: false, level: index < 2 ? 0 : 2, style: "narrated")
                }
                let filedViewings = (0..<8).map { viewing("gm\($0)", Double($0), channel: "Harbor") } + (0..<4).map { viewing("ch\($0)", Double($0), channel: "Corner") }
                let fielded = TasteProfile.build(from: filedViewings, now: tasteNow, note: { filedNotes[$0] })
                expect("taste: fields, the most watched first", fielded.areas.map(\.name), ["gaming", "boardGames"])
                expect("taste: subjects under their field, and what's narrower under each",
                       [fielded.topics(in: "gaming").map(\.name), fielded.topics(under: "garry's mod").map(\.name).sorted(), fielded.topics(in: "boardGames").map(\.name)],
                       [["garry's mod"], ["hide and seek", "prop hunt"], ["chess"]])
                expect("taste: the odd one out is its channel's kind", [fielded.formats.first?.name ?? "-", "\(fielded.formats.first?.evidence ?? 0)"], ["gameplay", "8"])
                let chess = fielded.habits.levels.first
                expect("taste: a skill, with its parts and their levels",
                       [chess?.topic ?? "-", chess?.area ?? "-", chess.map { TasteHabits.Level.name($0.level) } ?? "-"] + (chess?.parts ?? []).map { "\($0.name) \(TasteHabits.Level.name($0.level))" }.sorted(),
                       ["chess", "boardGames", "Intermediate", "endgames Advanced", "openings Beginner"])
                expect("taste: something in a field that's watched fits better than something from nowhere",
                       { () -> Bool in
                           let inField = VideoNote(kind: "review", topics: ["half-life"], area: "gaming", moods: [], energy: 1, seriousness: 0, isDark: false)
                           let elsewhere = VideoNote(kind: "review", topics: ["gardening"], area: "home", moods: [], energy: 1, seriousness: 0, isDark: false)
                           VideoNotes.add(inField, for: "fitcheck-in"); VideoNotes.add(elsewhere, for: "fitcheck-out")
                           return fielded.fit(noteVideo("fitcheck-in", "A")) > fielded.fit(noteVideo("fitcheck-out", "B")) && fielded.matcher().fit(noteVideo("fitcheck-in", "A")) == fielded.fit(noteVideo("fitcheck-in", "A"))
                       }(), true)
                var inPlaylist = viewing("whale#9", 3)
                inPlaylist.liked = true; inPlaylist.seconds = 0; inPlaylist.worth = 0.6
                var forLater = inPlaylist
                forLater.videoId = "chess#9"; forLater.worth = 0.3
                let byChoice = TasteProfile.build(from: [inPlaylist, forLater, viewing("whale#1", 5), viewing("chess#1", 5)], following: [TasteProfile.Followed(channelId: "UCsub", name: "Subscribed", at: tasteNow)],
                                                now: tasteNow, note: { tasteNotes[$0.split(separator: "#").first.map(String.init) ?? ""] })
                expect("taste: kept in a playlist says more than put by for later; a subscription counts", [byChoice.topics.map(\.name), byChoice.channels.map(\.name).filter { $0 == "Subscribed" }], [["whale", "chess"], ["Subscribed"]])
                expect("nearby: only what's new to the record, and not the subject under another name",
                       TasteNearby.accepted(["Chess", "checkers", "chess openings", "people", "Go"], from: "chess", record: fielded).map(\.name), ["checkers", "go"])
                let nearPick = TopPicks.chosen(from: [], interests: [], taste: Taste(), subscribed: [], limit: 3,
                                               nearby: [(noteVideo("near1", "Checkers strategy for beginners"), TasteNearby.Subject(name: "checkers", from: "chess")),
                                                        (noteVideo("near2", "YOU WON'T BELIEVE this insane checkers PRANK!!!"), TasteNearby.Subject(name: "checkers", from: "chess")),
                                                        (noteVideo("near3", "A walk in the park"), TasteNearby.Subject(name: "checkers", from: "chess"))])
                expect("nearby: one pick, plainly about it, never bait", nearPick.map { "\($0.video.id) \($0.reason)" }, ["near1 Close to Chess"])
                var spedSigns: [TasteSignals.Sign] = (0..<3).map { TasteSignals.Sign(act: .sped, videoId: "ch\($0)", text: "x", at: tasteNow, rate: 1.5) }
                spedSigns.append(TasteSignals.Sign(act: .openedAlert, videoId: "gm0", text: "x", at: tasteNow, channelId: "UCHarbor"))
                let withSigns = TasteProfile.build(from: filedViewings, signs: spedSigns, now: tasteNow, note: { filedNotes[$0] })
                expect("signs: the speed a kind is played at stands out, and isn't taken for liking it",
                       [withSigns.insights.contains { $0.title == "Tutorial at 1.5×" }, withSigns.topics.first { $0.name == "chess" }?.evidence == fielded.topics.first { $0.name == "chess" }?.evidence], [true, true])
                expect("signs: one from a newer version, with its speed and channel, is read", (try? JSONDecoder().decode(TasteSignals.Sign.self, from: JSONEncoder().encode(spedSigns[3])))?.channelId ?? "-", "UCHarbor")
                // Taken out, put back, taken out again: the latest word holds, whichever device said it.
                let outEarly = tasteNow.addingTimeInterval(-300), backLate = tasteNow.addingTimeInterval(-100)
                var outHere = TasteSignals.Store(), backThere = TasteSignals.Store()
                outHere.removed = ["chess"]; outHere.ignored = ["vid1"]; outHere.removedAt = ["chess": outEarly, "vid1": outEarly]
                backThere.restoredAt = ["chess": backLate]
                outHere.restoredAt.merge(backThere.restoredAt) { max($0, $1) }
                outHere.settle()
                var outAgain = outHere
                outAgain.removed.insert("chess"); outAgain.removedAt["chess"] = tasteNow
                outAgain.settle()
                expect("taste: put back on one device is back on the other, until it's taken out again",
                       [outHere.removed.sorted(), outHere.ignored.sorted(), outAgain.removed.sorted()], [[], ["vid1"], ["chess"]])
                expect("taste: shown as it's named", [Topic.display("garry's mod"), Topic.display("gaming pc"), Topic.display("formula 1"), Topic.display("lord of the rings")], ["Garry's Mod", "Gaming PC", "Formula 1", "Lord of the Rings"])
                expect("taste: fields the model blurs are settled by what the video names",
                       [VideoNotes.settled(.gameplay, .gaming, subject: "chess", in: "Title: World Chess Championship recap").1.rawValue,
                        VideoNotes.settled(.tutorial, .technology, subject: "ios", in: "Title: SwiftUI Course for Beginners").1.rawValue,
                        VideoNotes.settled(.gameplay, .fitness, subject: "bodyweight", in: "Title: Full body workout\nYouTube category: Sports").0.rawValue,
                        VideoNotes.settled(.gameplay, .gaming, subject: "minecraft", in: "Title: Let's Play").0.rawValue],
                       ["boardGames", "programming", "other", "gameplay"])
                var ignoring = TasteSignals.Store()
                ignoring.ignored = ["gm0"]
                expect("taste: a video told not to count is kept so, for the other devices", (try? JSONDecoder().decode(TasteSignals.Store.self, from: JSONEncoder().encode(ignoring)))?.ignored ?? [], ["gm0"])
                expect("taste: why a video was chosen", record.reasons(for: noteVideo("y", "Chess traps")), ["You've been watching more about chess"])
                let coded = try? JSONDecoder().decode(TasteProfile.self, from: JSONEncoder().encode(record))
                expect("taste: the record survives being saved", coded == record, true)
                // A record kept by an earlier version, and a sign from a newer one.
                if var old = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any], var music = old["music"] as? [String: Any] {
                    for key in ["languages", "places", "milestones", "themes"] { old[key] = nil }
                    music["eras"] = nil
                    old["music"] = music
                    let read = (try? JSONSerialization.data(withJSONObject: old)).flatMap { try? JSONDecoder().decode(TasteProfile.self, from: $0) }
                    expect("taste: an earlier version's record is read", read?.topics.map(\.name) ?? [], record.topics.map(\.name))
                }
                let newerSigns = try? JSONDecoder().decode(TasteSignals.Store.self, from: Data(#"{"signs":[{"act":"unheardOf","videoId":"a","text":"A","at":0},{"act":"shared","videoId":"b","text":"B","at":0}]}"#.utf8))
                expect("taste: an unknown sign is passed over", newerSigns?.signs.map(\.videoId) ?? [], ["b"])
                var eraNotes = tasteNotes
                eraNotes["song"]?.era = 1980
                eraNotes["song"]?.language = "ja"
                let wider = TasteProfile.build(from: (0..<60).map { viewing("song#\($0)", Double($0), channel: "YOASOBI", music: true, seconds: 200) },
                                               signs: [TasteSignals.Sign(act: .skippedThrough, videoId: "whale", text: "", at: tasteNow), TasteSignals.Sign(act: .chapter, videoId: "chess", text: "", at: tasteNow)],
                                               plays: [TasteSignals.Play(videoId: "song", place: "car", at: tasteNow)], now: tasteNow,
                                               note: { eraNotes[$0.split(separator: "#").first.map(String.init) ?? ""] })
                expect("taste: decades, languages, places and milestones",
                       [wider.music.eras.map(\.name), wider.languages.map(\.name), wider.places.map { "\($0.part) \($0.kinds.map(\.name).joined())" }, wider.milestones.map(\.text)],
                       [["1980s"], ["ja"], ["car music"], ["50 plays of YOASOBI"]])
                expect("taste: skipping through one video isn't disliking it", wider.avoid.count, 0)
                // Watched as the sleep timer ran: counts for far less, and leaving it is no sign against it.
                let evenly = (1...3).flatMap { [viewing("chess#\($0)", Double($0)), viewing("whale#\($0)", Double($0) + 0.01)] }
                let dozing = (1...3).flatMap { day in
                    [TasteSignals.Sign(act: .asleep, videoId: "chess#\(day)", text: "t", at: tasteNow.addingTimeInterval(-Double(day) * 86_400)),
                     TasteSignals.Sign(act: .leftAt, videoId: "chess#\(day)", text: "t", at: tasteNow.addingTimeInterval(-Double(day) * 86_400), seconds: 200, length: 600)]
                }
                let slept = TasteProfile.build(from: evenly, signs: dozing, now: tasteNow, note: { tasteNotes[$0.split(separator: "#").first.map(String.init) ?? ""] })
                expect("taste: half asleep counts for less, and leaving then is no sign", [slept.topics.first?.name ?? "", "\(slept.avoid.count)"], ["whale", "0"])
                #if !os(tvOS)
                expect("notes: the decade a song came out", [VideoNotes.decade(in: "℗ 1984 EMI\nReleased on: 1975-10-31"), VideoNotes.decade(in: "© 2011 XL"), VideoNotes.decade(in: "Filmed in 1999")], [1970, 2010, nil])
                expect("notes: the language", ["Comment préparer une bonne soupe à la maison", "夜に駆ける 歌ってみた"].compactMap { VideoNotes.language(of: $0) }, ["fr", "ja"])
                expect("mood: a subject asked for must be what it's about, however it feels",
                       PickForMe.picks(from: moodVideos, for: PickForMe.Ask(words: ["whale"], moods: ["relaxing"], subjects: ["whale"]), note: { notes[$0] }).count, 0)
                expect("mood: and is found by subject",
                       PickForMe.picks(from: moodVideos, for: PickForMe.Ask(words: ["whale"], moods: [], subjects: ["whale"]), note: { notes[$0] }).map(\.video.id), ["n3"])
                let meant = PickForMe.Ask(words: ["space"], moods: [], near: ["galaxy": "space", "planet": "space"])
                let spaceNotes = ["s1": VideoNote(kind: "documentary", topics: ["galaxy", "planet"], moods: [], energy: 1, seriousness: 1, isDark: false),
                                  "s2": VideoNote(kind: "review", topics: ["galaxy", "phone"], moods: [], energy: 1, seriousness: 1, isDark: false)]
                expect("mood: close in meaning counts, one near word alone doesn't",
                       PickForMe.picks(from: [noteVideo("s1", "Beyond"), noteVideo("s2", "Hands On")].map { PickForMe.Candidate(video: $0, length: 600, addedAt: .now) }, for: meant, note: { spaceNotes[$0] }).map(\.video.id), ["s1"])
                #endif
                #if !os(tvOS)
                // Inside a video: a line and the words of each part; what was replayed counts, what was left counts against.
                let talk = (0..<60).map { index -> (at: Double, text: String) in
                    (Double(index) * 10, index < 30 ? "the castle walls were built by the mason and the castle tower" : "then a volcano threw lava and the volcano glowed")
                }
                let inside = VideoInside.said(talk, length: 600, replayed: 0.9)
                expect("inside: each part's own words", [inside?.outline.first?.contains("castle") ?? false, inside?.outline.last?.contains("volcano") ?? false,
                                                         inside?.outline.first?.contains("volcano") ?? true, (inside?.lines.count ?? 0) >= 6], [true, true, false, true])
                expect("inside: the track it's spoken in, not a dub", VideoInside.track(among: ["ar", "en", "es"].map { CaptionTrack(url: $0, language: $0, name: $0, isAuto: true) },
                                                                                       title: "How the castles of England were built")?.language ?? "", "en")
                #endif
                // Captions for a moment after going back: English made by people, then English made automatically, then translated into English.
                let track = { (language: String, auto: Bool) in CaptionTrack(url: "https://www.youtube.com/api/timedtext?v=x&lang=\(language)", language: language, name: language, isAuto: auto) }
                let made = PlaybackSession.englishCaptions(among: [track("ja", false), track("en", true), track("en-GB", false)])
                let automatic = PlaybackSession.englishCaptions(among: [track("ja", false), track("en", true)])
                let translated = PlaybackSession.englishCaptions(among: [track("ja", true), track("ko", false)])
                let isTranslated = translated.map { $0.url.contains("lang=ko") && $0.url.contains("tlang=en") } ?? false
                let brief: [String] = [made?.language ?? "", "\(automatic?.language ?? "") \(automatic?.isAuto ?? false)",
                                       "\(translated?.language ?? "") \(isTranslated)", PlaybackSession.englishCaptions(among: [])?.language ?? "none"]
                expect("brief captions: English", brief, ["en-GB", "en true", "en true", "none"])
                #if !os(tvOS)
                var partNotes = tasteNotes
                for id in ["p1", "p2"] { partNotes[id] = VideoNote(kind: "history", topics: [], moods: [], energy: 1, seriousness: 1, isDark: false, outline: [["castle"], ["volcano"]]) }
                let parts = TasteProfile.build(from: [viewing("p1", 3), viewing("p2", 2)], signs: ["p1", "p2"].flatMap { id in
                    [TasteSignals.Sign(act: .replayedPart, videoId: id, text: "t", at: tasteNow, seconds: 60, length: 600),
                     TasteSignals.Sign(act: .leftAt, videoId: id, text: "t", at: tasteNow, seconds: 500, length: 600)]
                }, now: tasteNow, note: { partNotes[$0] })
                expect("inside: the parts replayed", parts.topics.map(\.name), ["castle"])
                #endif
                // Habits: what's finished, what follows what, how it's come to, level, style and seasons.
                var habitNotes: [String: VideoNote] = [:]
                var habitViewings: [TasteProfile.Viewing] = []
                for index in 0..<8 {
                    habitNotes["talk\(index)"] = VideoNote(kind: "lecture", topics: ["chess"], moods: [], energy: 0, seriousness: 1, isDark: false, level: 2, style: "narrated")
                    habitNotes["joke\(index)"] = VideoNote(kind: "comedy", topics: ["cats"], moods: [], energy: 2, seriousness: 0, isDark: false)
                    habitViewings.append(viewing("talk\(index)", Double(index) + 1, seconds: 590))
                    var joke = viewing("joke\(index)", Double(index) + 1, channel: "Jokes", seconds: 60)
                    joke.startedAt = habitViewings[habitViewings.count - 1].startedAt.addingTimeInterval(650)
                    habitViewings.append(joke)
                }
                let ways = (0..<9).map { TasteSignals.Found(videoId: "talk\($0)", how: $0 < 6 ? "search" : "upNext", at: tasteNow) }
                let habitRecord = TasteProfile.build(from: habitViewings, found: ways, now: tasteNow, note: { habitNotes[$0] })
                let habits = habitRecord.habits
                func finish(_ key: String) -> Double { habits.finishes.first { $0.part == .kind && $0.key == key }?.share ?? -1 }
                expect("habits: finished and left", [finish("lecture") > 0.8, finish("comedy") < 0.2], [true, true])
                expect("habits: what follows what", habits.follows.first { $0.first == "lecture" }?.then.first?.name ?? "", "comedy")
                expect("habits: how they're found", habits.found.map(\.name), ["search", "upNext"])
                expect("habits: level and style", [habits.levels.map { "\($0.topic) \(Int($0.level))" }.joined(), habits.styles.map(\.name).joined()], ["chess 2", "narrated"])
                let lecture = VideoNote(kind: "lecture", topics: ["chess"], moods: [], energy: 0, seriousness: 1, isDark: false, level: 2, style: "narrated")
                var easy = lecture
                easy.level = 0
                expect("habits: suited at its level, less below it",
                       habits.fit(noteVideo("n", "N"), note: lecture, now: tasteNow, after: nil) > habits.fit(noteVideo("n", "N"), note: easy, now: tasteNow, after: nil), true)
                expect("habits: the record survives being saved", (try? JSONDecoder().decode(TasteProfile.self, from: JSONEncoder().encode(habitRecord))) == habitRecord, true)
                let calendar = Calendar.current
                let winters = [2023, 2024, 2025].flatMap { year in (0..<4).compactMap { calendar.date(from: DateComponents(year: year, month: 12, day: 5 + $0)).map { ("UCski", "Ski", $0) } } }
                let steady = (0..<30).compactMap { calendar.date(from: DateComponents(year: 2024, month: 1 + $0 % 12, day: 5)).map { ("UCall", "All Year", $0) } }
                expect("habits: what comes round each year", TasteHabits.seasons(winters + steady).map { "\($0.name) \($0.months.contains(12))" }, ["Ski true"])
                let passer = "passed-check-\(UUID().uuidString)"
                for day in 0..<5 { for _ in 0..<3 { TastePassedOver.note("left", profile: passer, now: tasteNow.addingTimeInterval(Double(day) * 86_400)) } }
                expect("habits: shown for days and left", [TastePassedOver.weariness("left", profile: passer) > 0.2, TastePassedOver.weariness("new", profile: passer) == 0, TastePassedOver.left(passer)["left"] != nil], [true, true, true])
                TastePassedOver.erase(passer)
                let titles = ["Chess openings & traps!", "GTA 6's BEST moments (PART 2)", "Boss glass", "a-b c_d 100%", "", "Ses sees s", "I'm 5's"]
                expect("words: the quick way and the long way agree", titles.map { TitleWords.of($0) }, titles.map { TitleWords.any($0) })
                let fitVideos = ["Chess openings", "A whale of a time", "Nothing much"].map { noteVideo($0, $0) }
                expect("taste: judged many at once as one by one", fitVideos.map { record.matcher(now: tasteNow).fit($0) }, fitVideos.map { record.fit($0, now: tasteNow) })
                expect("taste: and what's avoided", fitVideos.map { lessChess.matcher(now: tasteNow).fit($0) }, fitVideos.map { lessChess.fit($0, now: tasteNow) })
                // The interface and the background worker at the same time, on a real file: nothing lost, nothing on the main thread.
                let pairURL = FileManager.default.temporaryDirectory.appending(path: "pair-\(UUID().uuidString).store")
                let pairBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(url: pairURL, cloudKitDatabase: .none))
                let worker = LibraryMaintenance(modelContainer: pairBox)
                expect("library: the worker is off the main thread", await worker.isOnMainThread, false)
                let pairWork = Task.detached { for _ in 0..<40 { await worker.mergeDuplicates(); _ = await worker.progressByVideo(profile: profile) } }
                var refused = 0
                for index in 0..<300 {
                    // Each twice, as iCloud can bring them: the worker folds the copies while more arrive.
                    for copy in 0..<2 {
                        let record = WatchRecord(videoId: "pair\(index)", title: "T", author: "A", channelId: nil, lengthSeconds: 100, lastWatched: .now.addingTimeInterval(Double(copy)))
                        record.profileId = profile
                        record.position = 50
                        pairBox.mainContext.insert(record)
                    }
                    do { try pairBox.mainContext.save() } catch { refused += 1; pairBox.mainContext.rollback() }
                    if index % 10 == 0 { await Task.yield() }
                }
                await pairWork.value
                await worker.mergeDuplicates()
                let seen = await worker.progressByVideo(profile: profile)
                let left = (try? ModelContext(pairBox).fetchCount(FetchDescriptor<WatchRecord>())) ?? -1
                expect("library: the two at once lose nothing", [refused, seen.count, left], [0, 300, 300])
                for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(fileURLWithPath: pairURL.path + suffix)) }
                // Apple Music answering: found, not there, and offline. (0.44.0 to 0.46.1 stopped here on
                // every new song, from an overlapping access; the checks never reached it offline.)
                // iCloud's failures in words, through Core Data's wrapping and a partial failure's parts.
                let quota = CloudStatus.failure(NSError(domain: "CKErrorDomain", code: 25))
                let partlyRefused = CloudStatus.failure(NSError(domain: "CKErrorDomain", code: 2, userInfo: [
                    "CKPartialErrors": ["record": NSError(domain: "CKErrorDomain", code: 22), "other": NSError(domain: "CKErrorDomain", code: 15)]]))
                let wrapped = CloudStatus.failure(NSError(domain: NSCocoaErrorDomain, code: 134_400, userInfo: [NSUnderlyingErrorKey: NSError(domain: "CKErrorDomain", code: 9)]))
                let signedOut = CloudStatus.failure(NSError(domain: NSCocoaErrorDomain, code: 134_400))
                let putOff = CloudStatus.failure(NSError(domain: NSCocoaErrorDomain, code: 134_419))
                let noConnection = CloudStatus.failure(NSError(domain: "CKErrorDomain", code: 3))
                expect("iCloud: what clears up by itself isn't a problem to show, and what lasts is",
                       [putOff?.lasting ?? true, noConnection?.lasting ?? true, quota?.lasting ?? false, signedOut?.lasting ?? false, partlyRefused?.lasting ?? false,
                        putOff?.words.contains("134419") == false],
                       [false, false, true, true, true, true])
                expect("iCloud: failures said in words, with their numbers kept for the report",
                       [quota?.words.contains("storage is full") ?? false, partlyRefused?.words.contains("refused part") ?? false,
                        partlyRefused?.numbers.contains("partly CKErrorDomain 15 CKErrorDomain 22") ?? false, wrapped?.words.contains("signed in") ?? false,
                        signedOut?.words.contains("signed in") ?? false, CloudStatus.failure(nil) == nil],
                       [true, true, true, true, true, true])
                let checkSong = AppleMusicSong(title: "Check Song", artist: "Check Artist", url: URL(string: "https://music.apple.com/check")!, artwork: nil)
                let answers: [String: AppleMusicSong?] = ["Check Song": checkSong, "Not There": nil]
                AppleMusic.answersForChecks = answers
                let music = AppleMusic.shared
                await music.couldNotName("checkSong01")
                let firstAnswer = await music.song(videoId: "checkSong01", title: "Check Song", channel: "Check Artist", length: 200)
                let notThere = await music.song(videoId: "checkSong02", title: "Not There", channel: "Check Artist", length: 200)
                let offline = await music.song(videoId: "checkSong03", title: "Offline", channel: "Check Artist", length: 200)
                AppleMusic.answersForChecks = [:]
                let remembered = await music.song(videoId: "checkSong01", title: "Check Song", channel: "Check Artist", length: 200)
                let stillUnnamed = await music.wasUnnamed("checkSong01")
                AppleMusic.answersForChecks = nil
                await music.forgetAll()
                expect("Apple Music: a song found, not there, and offline, then the found one remembered with what was known before",
                       [firstAnswer?.title ?? "none", notThere?.title ?? "none", offline?.title ?? "none", remembered?.title ?? "none", "\(stillUnnamed)"],
                       ["Check Song", "none", "none", "Check Song", "true"])
                let hanami = "088 // Hanami - 1 Hour Sakura Ambient Soundfield"
                expect("Apple Music: the words a title is about", [AppleMusic.tellingWords(inTitle: hanami, artists: ["OBSIDIAN SOUNDFIELDS"]) ?? "", AppleMusic.tellingWords(inTitle: "1 Hour Ambient Music", artists: []) ?? ""], ["088 hanami", ""])
                func alike(_ track: String, _ seconds: Int, _ by: String = "OBSIDIAN SOUNDFIELDS") -> Bool {
                    AppleMusic.wordedAlike(track: track, by: by, seconds: seconds, title: hanami, artist: "OBSIDIAN SOUNDFIELDS", length: 3600)
                }
                expect("Apple Music: the same track worded otherwise, and no other",
                       [alike("OSF (088 \"Hanami\")", 3600), alike("OSF (089 \"Hanami\")", 3600), alike("OSF (088 \"Hanami\")", 300), alike("OSF (088 \"Hanami\")", 3600, "Somebody"), alike("Hanami", 3600)],
                       [true, false, false, false, false])
                #if !os(tvOS)
                func heard(_ id: String, _ offset: Double, _ at: Double) -> SongFinder.Heard { SongFinder.Heard(id: id, offset: offset, at: at) }
                expect("Shazam: two parts have to agree", [SongFinder.agree(heard("a", 60, 70), heard("a", 105, 115)), SongFinder.agree(heard("a", 60, 70), heard("b", 105, 115)), SongFinder.agree(heard("a", 60, 70), heard("a", 220, 115))],
                       [true, false, false])
                #endif
                // Captions to learn from: few, well apart, and none for a day after being refused.
                let refusedBefore = UserDefaults.standard.double(forKey: "captions.refusedUntil")
                UserDefaults.standard.removeObject(forKey: "captions.refusedUntil")
                UserDefaults.standard.removeObject(forKey: "captions.caughtUp")
                let reads = [0, 60, 130, 260].map { CaptionReading.mayRead(.catchingUp, now: tasteNow.addingTimeInterval(Double($0))) }
                CaptionReading.refused()
                expect("captions: well apart, and none after being refused", reads + [CaptionReading.mayRead(.watching)], [true, false, true, true, false])
                UserDefaults.standard.set(refusedBefore, forKey: "captions.refusedUntil")
                UserDefaults.standard.removeObject(forKey: "captions.caughtUp")
                let deep = NSError(domain: "a", code: 1, userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -16845)])
                expect("streams: waited for less when its requests keep failing",
                       [StreamWatch.patience(refused: false, faults: 0), StreamWatch.patience(refused: false, faults: 1), StreamWatch.patience(refused: false, faults: 3), StreamWatch.patience(refused: true, faults: 0)], [9.0, 9.0, 3.0, 2.0])
                expect("streams: a dropped request is a fault, a refused one isn't", [-1005, -15628, 503, 403, 0].map(StreamWatch.isFault), [true, true, true, false, false])
                expect("streams: busy, refused and failed are told apart", [StreamWatch.Trouble.of(deep), .of(NSError(domain: "b", code: -12660)), .of(NSError(domain: "c", code: 5))].map(\.rawValue),
                       ["busy", "refused", "failed"])
                // A stream that keeps going wrong: fetched again while that can help, and only then given up on.
                func recover(_ troubles: [(StreamWatch.Trouble, Double)], full: Bool = true, length: Int? = 1000) -> [String] {
                    var recovery = StreamRecovery()
                    return troubles.enumerated().map { index, what in
                        switch recovery.step(for: what.0, at: what.1, length: length, isFull: full, now: t1 + Double(index) * 12) {
                        case .again(let wait, let plain): "again \(Int(wait))" + (plain ? " plain" : "")
                        case .nextRoute: "next"
                        case .finish: "finish"
                        }
                    }
                }
                expect("streams: refused at one place, three more goes and then another way", recover([(.refused, 60), (.refused, 63), (.refused, 65), (.refused, 65)]), ["again 0", "again 2", "again 6", "next"])
                expect("streams: a slow connection isn't taken for a refusal", recover([(.stuck, 60), (.stuck, 60), (.stuck, 61), (.stuck, 61)]), ["again 0", "again 3", "again 8", "next"])
                expect("streams: carrying on further each time is never given up on", recover([(.refused, 60), (.refused, 400), (.refused, 700)]), ["again 0", "again 0", "again 0"])
                expect("streams: a format that won't play, offered in H.264 alone", recover([(.failed, 55), (.failed, 55), (.failed, 55), (.failed, 55)]), ["again 0", "again 2 plain", "again 6 plain", "next"])
                expect("streams: cut off twice near the end is the end", recover([(.cutOff, 950), (.cutOff, 951)]), ["again 0", "finish"])
                expect("streams: too many requests, longer between each", recover([(.busy, 9), (.busy, 9), (.busy, 9), (.busy, 9), (.busy, 9)]), ["again 8", "again 20", "again 45", "again 90", "next"])
                expect("streams: a route that stops part way gets one more go", recover([(.refused, 60), (.refused, 61)], full: false), ["again 0", "next"])
                // The engine's troubles, told apart.
                let dropped = EngineTrouble.marked(URLError(.timedOut))
                expect("engine: a dropped connection is known for one, in any language",
                       [EngineTrouble.connection(in: "Error: " + dropped)?.code == .timedOut, EngineTrouble.connection(in: "[net -1100] no file") == nil, EngineTrouble.connection(in: "no HLS manifest") == nil], [true, true, true])
                expect("engine: asked again after a hiccup, never after a no",
                       ["hls: " + dropped, "hls: no HLS manifest", "hls: Request to x failed with status code 503", "hls: Request to x failed with status code 429",
                        "hls: Sign in to confirm you're not a bot", "hls: This video is not available", "ios: no HLS manifest"].map { EngineTrouble.missedFullStreams([$0]) },
                       [true, true, true, false, false, false, false])
                expect("playback: a connection's trouble is said as that, and never goes to YouTube's player",
                       [PlaybackProblem(URLError(.timedOut), afterStreamFailure: false), PlaybackProblem(URLError(.networkConnectionLost), afterStreamFailure: true)].map(\.triesYouTubePlayer), [false, false])
                RefusalCheck.results().forEach { expect($0.name, $0.actual, $0.wanted) }
                GlowCheck.results().forEach { expect($0.name, $0.actual, $0.wanted) }
                // Asked too much: the background rests, longer each time it's refused again.
                let rest1 = EngineRest.next(after: nil, now: t1), rest2 = EngineRest.next(after: rest1, now: t1 + 60)
                let rest3 = EngineRest.next(after: rest1, now: t1 + 1000), rest4 = EngineRest.next(after: rest3, now: t1 + day)
                expect("engine: rests after a refusal, longer after another", [rest1.length, rest2.length, rest3.length, rest4.length].map { Int($0 / 60) }, [15, 15, 30, 15])
                // What nobody waits for has an hour's allowance, kept between launches, and a new one after it.
                let restStore = UserDefaults(suiteName: "library-check.rest")!
                restStore.removePersistentDomain(forName: "library-check.rest")
                let patience = EngineRest(defaults: restStore, key: "rest")
                let allowed = (0..<EngineRest.hourlyAllowance + 5).count { _ in patience.mayAsk(now: t1) }
                let relaunched = EngineRest(defaults: restStore, key: "rest"), otherRest = EngineRest(defaults: restStore, key: "rest.lists")
                expect("engine: so many background questions an hour, and no more",
                       [allowed == EngineRest.hourlyAllowance, patience.isOn(now: t1 + 60), patience.isRefused(now: t1 + 60), relaunched.mayAsk(now: t1 + 60), otherRest.isOn(now: t1 + 60), relaunched.mayAsk(now: t1 + 3601)],
                       [true, true, false, false, false, true])
                relaunched.refused(now: t1 + 3700)
                expect("engine: refused, it rests whatever is left of the allowance, and lists go on",
                       [relaunched.mayAsk(now: t1 + 3701), relaunched.isRefused(now: t1 + 3701), otherRest.isRefused(now: t1 + 3701)], [false, true, false])
                restStore.removePersistentDomain(forName: "library-check.rest")
                let botCheck = Data(#"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you’re not a bot"}}"#.utf8)
                let fine = Data((#"{"playabilityStatus":{"status":"OK"}}"# + String(repeating: " ", count: 2000) + "not a bot").utf8)
                expect("engine: the bot check is known among answers",
                       [EngineRest.isRefusal(status: 200, path: "/youtubei/v1/player", body: botCheck), EngineRest.isRefusal(status: 200, path: "/youtubei/v1/player", body: fine),
                        EngineRest.isRefusal(status: 200, path: "/youtubei/v1/search", body: botCheck), EngineRest.isRefusal(status: 429, path: "/x", body: Data())], [true, false, false, true])
                expect("streams: H.264 alone, when there is any",
                       [HLSSource.plainOnly("#EXT-X-STREAM-INF:CODECS=\"vp09\"\nhttps://a\n#EXT-X-STREAM-INF:CODECS=\"avc1\"\nhttps://b"), HLSSource.plainOnly("#EXT-X-STREAM-INF:CODECS=\"vp09\"\nhttps://a")],
                       ["#EXT-X-STREAM-INF:CODECS=\"avc1\"\nhttps://b", "#EXT-X-STREAM-INF:CODECS=\"vp09\"\nhttps://a"])
                // Every profile's colour takes white words, and stays itself where it already did.
                let deepShades = Profiles.shades.map { $0.deepened() }
                expect("colours: white reads on every profile's", deepShades.allSatisfy { $0.contrastWithWhite >= 3.4 }, true)
                expect("colours: deepened only where needed", zip(deepShades, Profiles.shades).map { $0 == $1 }, Profiles.shades.map { $0.contrastWithWhite >= 3.4 })
                var taking = TakingUp(place: 42)
                expect("resume: the clock jumping to the piece's start isn't there yet",
                       [(0.0, true), (42, true), (42, false), (36, true), (36.2, true), (36.2, false), (36.4, true)].contains { taking.isThere(at: $0.0, playing: $0.1) }, false)
                expect("resume: there once it plays on from the place",
                       [42.0, 42.25, 42.5].map { taking.isThere(at: $0, playing: true) }, [false, false, true])
                var short = TakingUp(place: 42)
                expect("resume: a stream that plays on short of it is let go on",
                       (0..<8).map { short.isThere(at: 10 + Double($0) * 0.25, playing: true) }.last == true, true)
                var openingAt = TakingUp(place: 42, slack: 12)
                expect("resume: a video opening is there from the start of the piece",
                       [36.0, 36.2, 36.4].map { openingAt.isThere(at: $0, playing: true) }, [false, false, true])
                var quick = TakingUp(place: 42)
                expect("resume: at double speed its longer steps count too",
                       [42.0, 44, 46].contains { quick.isThere(at: $0, playing: true, rate: 2) }, true)
                expect("colours: small words read on a light page and a dark one",
                       Profiles.shades.allSatisfy { $0.deepened(to: 7).contrastWithWhite >= 7 && 21 / $0.lightened(to: 7.4).contrastWithWhite >= 7.4 }, true)
                expect("colours: contrast is worked out as WCAG does", [AccentShade(0, 0, 0), AccentShade(1, 1, 1)].map { Int($0.contrastWithWhite.rounded()) }, [21, 1])
                // Downloads tidied once watched, a library worth backing up, and what a deleted playlist's videos leave.
                let tidyBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let tidyWorker = LibraryMaintenance(modelContainer: tidyBox)
                let emptyKeeps = await tidyWorker.hasAnythingToKeep()
                for (id, position, watched) in [("tidyDone", 595.0, t3), ("tidyBefore", 595.0, t1), ("tidyHalf", 200.0, t3)] {
                    let record = WatchRecord(videoId: id, title: id, author: nil, channelId: nil, lengthSeconds: 600, position: position, lastWatched: watched)
                    record.profileId = profile
                    tidyBox.mainContext.insert(record)
                }
                try tidyBox.mainContext.save()
                let fullKeeps = await tidyWorker.hasAnythingToKeep()
                expect("backup: an empty library isn't one to keep", [emptyKeeps, fullKeeps], [false, true])
                let tidied = await tidyWorker.finished(among: ["tidyDone": t2, "tidyBefore": t2, "tidyHalf": t2, "tidyUnknown": t2], profile: profile)
                expect("downloads: only what was finished after it was downloaded is tidied", tidied.sorted(), ["tidyDone"])
                let stillListed = await tidyWorker.keptVideos(among: ["tidyDone", "gone"], profile: profile)
                expect("playlists: a video still in History keeps its place", stillListed.sorted(), ["tidyDone"])
                // Audio only carries on along what's offered, past a video that isn't music, and ends anywhere else.
                let carry = AudioOnlyCarry()
                carry.began("song1")
                carry.offers([noteVideo("song2", ""), noteVideo("talk", "")], after: "song1", songs: false)
                let toTalk = carry.opening("talk")
                carry.offers([noteVideo("song3", "")], after: "talk", songs: false)
                expect("audio only: carries on along what's offered, and ends elsewhere",
                       [toTalk, carry.opening("song2"), carry.opening("song3"), carry.opening("elsewhere"), carry.opening("song2")], [true, true, true, false, false])
                carry.began("song1")
                carry.ended("song1")
                expect("audio only: a quality picked ends it", carry.opening("song2"), false)
                // Recap's subjects: several videos each, not the same videos twice, nothing dark.
                var subjectVideos: [String: LibraryMaintenance.VideoTally] = [:]
                for number in 0..<18 { subjectVideos["v\(number)"] = LibraryMaintenance.VideoTally(title: "Video \(number)", channel: nil, length: 600, weight: Double(600 - number)) }
                func subjectNote(_ id: String) -> VideoNote? {
                    guard let number = Int(id.dropFirst()) else { return nil }
                    let topics = [["chess", "opening"], ["whale"], ["baking"], ["murder"]][min(number / 5, 3)]
                    return VideoNote(kind: "other", topics: topics, moods: [], energy: 1, seriousness: 1, isDark: topics == ["murder"])
                }
                let subjects = LibraryMaintenance.interests(in: subjectVideos, note: subjectNote)
                expect("recap: what it was about", subjects.map(\.name), ["Chess", "Whale", "Baking"])
                expect("recap: too little known, nothing said", LibraryMaintenance.interests(in: subjectVideos, note: { _ in nil }).count, 0)
                #if !os(tvOS)
                expect("taste: themes hold only the record's own topics",
                       TasteThemes.accepted([("chess", ["chess", "opening", "invented"]), ("One", ["whale"]), ("Chess", ["tactic", "endgame"])],
                                            topics: ["chess", "opening", "whale", "tactic", "endgame"]).map { "\($0.name): \($0.topics.joined(separator: " "))" }, ["Chess: chess opening"])
                #endif
                // Two devices' words, merged: the newest on a video wins, removals add up, and erasing on one erases on both.
                let checkProfile = "taste-check-\(UUID().uuidString)"
                TasteSignals.say(more: true, noteVideo("a", "A"), profile: checkProfile)
                TasteSignals.remove("golf", profile: checkProfile)
                var other = TasteSignals.Store()
                other.said = [TasteSignals.Said(videoId: "a", title: "A", author: nil, channelId: nil, more: false, at: .now.addingTimeInterval(60))]
                other.removed = ["tennis"]
                let mergedWords = TasteSignals.merge(other, profile: checkProfile)
                expect("taste: two devices' words merge", [mergedWords.said.map(\.more).description, mergedWords.removed.sorted().description], ["[false]", "[\"golf\", \"tennis\"]"])
                var wiped = TasteSignals.Store()
                wiped.erased = .now.addingTimeInterval(120)
                let afterErase = TasteSignals.merge(wiped, profile: checkProfile)
                expect("taste: erased on one device is erased on both", [afterErase.said.count, afterErase.removed.count], [0, 0])
                TasteProfile.erase(checkProfile)
                try? FileManager.default.removeItem(at: TasteProfile.folder.appending(path: "signals-\(checkProfile).json"))
                TasteSignals.reread(checkProfile)

                // The same song in another script, or another store's name for it.
                expect("music: a song's name from a title in Japanese quotation marks", AppleMusic.songName(inTitle: "YOASOBI「アイドル」 Official Music Video", artists: ["YOASOBI"]), "アイドル")
                // What one device read is known on the others.
                let synced = (0..<40).map { "sync\($0)" }
                for id in synced { VideoNotes.add(VideoNote(kind: "music", topics: [], area: "music", moods: ["relaxing"], energy: 0, seriousness: 0, isDark: false, read: Date(timeIntervalSince1970: 1_700_000_000), backdrop: []), for: id) }
                let device = TasteSync.Notes(notes: VideoNotes.known(Set(synced)).notes, tried: ["gone": 2])
                expect("notes: packed and unpacked the same", device.packed.flatMap(TasteSync.Notes.unpacked) == device, true)
                var fuller = device.notes["sync1"]!
                fuller.outline = [["sea"]]
                let both = device.merged(with: TasteSync.Notes(notes: ["sync1": fuller, "sync99": fuller]), since: nil)
                expect("notes: the fuller of two, and both devices' together", [both.notes["sync1"]?.outline == [["sea"]], both.notes.count == 41, both.merged(with: device, since: nil) == both], [true, true, true])
                expect("notes: none from before everything was erased", both.merged(with: device, since: Date(timeIntervalSince1970: 1_800_000_000)).notes.count, 0)
                VideoNotes.learn(TasteSync.Notes(notes: ["sync1": fuller, "other": fuller], tried: ["gone": 2]))
                expect("notes: another device's reading counts as done here", [VideoNotes.isDone("other"), VideoNotes.isDone("gone"), VideoNotes.of("sync1")?.outline != nil], [true, true, true])
                // Passed through a device on an earlier version, which drops what it doesn't know: the full one is kept, and a
                // stripped one alone is read again.
                var stripped = fuller
                stripped.backdrop = nil
                expect("notes: a reading stripped by an earlier version is the lesser, and isn't done",
                       [fuller.isFuller(than: stripped), !stripped.isFuller(than: fuller)], [true, true])
                VideoNotes.learn(TasteSync.Notes(notes: ["strippedOnly": stripped]))
                expect("notes: a stripped reading alone is read again", VideoNotes.isDone("strippedOnly"), false)
                expect("notes: spread over every row", Set((0..<600).map { TasteSync.shard("video\($0)") }).count, 12)
                let picked = VideoSummary(id: "why", title: "T", author: "PixelHarbor", channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)
                expect("why this: each thing said once", WhyThis(video: picked, note: "Because you watch PixelHarbor", others: ["You watch PixelHarbor", "You've been watching more about minecraft", "You watch videos about minecraft"]).reasons.map(\.text),
                       ["Because you watch PixelHarbor", "You've been watching more about minecraft"])
                expect("music: a song's name before its artist", AppleMusic.songName(inTitle: "AIYOU - Eve Music Video", artists: ["Eve"]), "AIYOU")
                // The music mix: what's played at this time of day and how that feels, new ones among it.
                let mixNow = Calendar.current.date(bySettingHour: 20, minute: 0, second: 0, of: .now)!
                func heard(_ id: String, _ artist: String, daysAgo: Int, hour: Int, times: Int = 1) -> [TasteProfile.Viewing] {
                    (0..<times).map { time in
                        TasteProfile.Viewing(videoId: id, title: "Song \(id)", channelId: artist, channelName: "\(artist) - Topic",
                                             startedAt: Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: mixNow.addingTimeInterval(-Double(daysAgo + time) * 86_400))!,
                                             seconds: 200, length: 210, isMusic: true, isMeasured: true)
                    }
                }
                let calm = VideoNote(kind: "music", topics: [], moods: ["relaxing"], energy: 0, seriousness: 1, isDark: false), loud = VideoNote(kind: "music", topics: [], moods: ["energetic"], energy: 2, seriousness: 1, isDark: false)
                let evenings = heard("e1", "Ann", daysAgo: 1, hour: 20, times: 4) + heard("e2", "Bo", daysAgo: 2, hour: 21, times: 3) + heard("e3", "Cy", daysAgo: 3, hour: 19, times: 3)
                let mornings = heard("m1", "Di", daysAgo: 1, hour: 8, times: 4) + heard("m2", "Ed", daysAgo: 2, hour: 9, times: 3) + heard("m3", "Flo", daysAgo: 2, hour: 9, times: 3)
                let chosen = MusicMix.choose(from: evenings + mornings, now: mixNow, note: { $0.hasPrefix("e") ? calm : loud })
                expect("mix: the evening's songs first in the evening", chosen.songs.prefix(3).map(\.video.id).sorted(), ["e1", "e2", "e3"])
                expect("mix: how they feel", chosen.mood == .relaxing, true)
                let newOnes = (0..<9).map { VideoSummary(id: "n\($0)", title: "New \($0)", author: $0 < 5 ? "Gil" : "Hal", channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil) }
                // Named for what its songs share: their notes say sad J-Pop in Japanese, so that's what it's called.
                let jpop = VideoNote(kind: "music", topics: [], moods: ["sad"], energy: 0, seriousness: 1, isDark: false, genre: "j-pop", language: "ja")
                let fromSongs = MixNames.Moment(mood: .relaxing, genre: nil, now: mixNow).of(newOnes, note: { _ in jpop })
                expect("mix: named from what its songs share", [fromSongs.mood?.rawValue ?? "-", fromSongs.genre ?? "-", fromSongs.language ?? "-", MixNames.composed(fromSongs, seed: 0)],
                       ["sad", "j-pop", "Japanese", "Blue J-Pop"])
                // Only a few of its songs J-Pop (a piano piece, jazz and the rest beside them): the name doesn't say J-Pop.
                let piano = VideoNote(kind: "music", topics: [], moods: ["relaxing"], energy: 0, seriousness: 1, isDark: false, genre: "classical")
                let jazz = VideoNote(kind: "music", topics: [], moods: ["relaxing"], energy: 0, seriousness: 1, isDark: false, genre: "jazz", language: "en")
                let calmJpop = VideoNote(kind: "music", topics: [], moods: ["relaxing"], energy: 0, seriousness: 1, isDark: false, genre: "j-pop", language: "ja")
                func partlyNote(_ id: String) -> VideoNote? {
                    if ["n0", "n1", "n2", "n3"].contains(id) { return calmJpop }
                    if ["n4", "n5"].contains(id) { return piano }
                    return jazz
                }
                let partly = MixNames.Moment(mood: .relaxing, genre: "j-pop", now: mixNow).of(newOnes, note: partlyNote)
                let partlyName: String = MixNames.composed(partly, seed: 0).replacingOccurrences(of: " Weekend", with: "")
                let partlyFound: [String] = [partly.genre ?? "-", partly.language ?? "-", partlyName]
                expect("mix: a genre only some of its songs are isn't in the name", partlyFound,
                       ["-", "-", "Calm Evening"])
                expect("mix: a few songs with notes say too little to go by", MixNames.Moment(mood: .relaxing, genre: nil, now: mixNow).of(Array(newOnes.prefix(3)), note: { _ in jpop }).genre == nil, true)
                var moment = MixNames.Moment(mood: .relaxing, genre: "j-pop", now: mixNow)
                moment.language = "Japanese"
                var mixNames: [String] = []
                for day in 0..<12 { mixNames.append(MixNames.composed(moment, avoiding: mixNames, seed: day)) }
                let when = (Calendar.current.weekdaySymbols + Calendar.current.monthSymbols)
                let tooLong: Int = mixNames.filter { (name: String) -> Bool in name.count > 24 }.count
                let unsaid: Int = mixNames.filter { (name: String) -> Bool in !name.contains("J-Pop") && !name.contains("Japanese") }.count
                let dated: Int = mixNames.filter { (name: String) -> Bool in when.contains { (day: String) -> Bool in name.contains(day) } }.count
                expect("mix: twelve names, no two the same, none too long, each saying what the songs are and none a weekday or month",
                       [Set(mixNames).count, tooLong, unsaid, dated], [12, 0, 0, 0])
                // A second mix: another mood where there's enough of one, and none of the first's songs.
                let livelySongs = (0..<9).flatMap { heard("x\($0)", "Lou\($0)", daysAgo: 4, hour: 9, times: 2) }
                let bothMoods = MusicMix.choose(from: evenings + livelySongs, now: mixNow, note: { $0.hasPrefix("e") ? calm : loud })
                let secondMix = MusicMix.another(than: bothMoods, taken: ["e1", "e2", "e3"])
                expect("mix: another, of another mood, with none of the first's songs",
                       [secondMix?.angle ?? "-", secondMix?.mood?.rawValue ?? "-", "\(secondMix?.songs.count ?? 0)", "\(secondMix?.songs.contains { $0.video.id.hasPrefix("e") } ?? true)"], ["mood", "energetic", "9", "false"])
                expect("mix: no second one where there's nothing different to offer", MusicMix.another(than: chosen, taken: []) == nil, true)
                expect("mix: the second's name says what it is", [MixNames.composed(.init(mood: nil, genre: nil, angle: "rested", now: mixNow), seed: 0), MixNames.composed(.init(mood: nil, genre: nil, angle: "seasonal", now: mixNow), seed: 0)],
                       ["Back in Rotation", "This Time Last Year"])
                print("   names: \(mixNames.prefix(6).joined(separator: ", "))")
                func credited(_ title: String, _ channel: String) -> String {
                    let credit = MusicMix.credit(VideoSummary(id: "c", title: title, author: channel, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil))
                    return "\(credit.name)|\(credit.artist)"
                }
                expect("mix: songs and artists as a list has them",
                       [credited("PSY - GANGNAM STYLE", "officialpsy"), credited("Supernatural - Carry On Wayward Son (Music Video)", "John DeLaughs"),
                        credited("AIYOU - Eve Music Video", "Eve"), credited("Hotel California - Remastered", "Eagles - Topic"), credited("Take On Me", "a-ha"),
                        credited("米津玄師, 宇多田ヒカル  Kenshi Yonezu, Hikaru Utada - JANE DOE", "Kenshi Yonezu  米津玄師")],
                       ["GANGNAM STYLE|PSY", "Carry On Wayward Son|Supernatural", "AIYOU|Eve", "Hotel California - Remastered|Eagles", "Take On Me|a-ha", "JANE DOE|Kenshi Yonezu"])
                let whyMix = MusicMix.made(chosen, fresh: newOnes, radio: ["n0": "Ann"], now: mixNow)
                expect("mix: why, and why each song", [whyMix?.why?.first?.text ?? "-", whyMix?.songWhy?["e1"] ?? "-", whyMix?.songWhy?["n0"] ?? "-"],
                       ["3 songs you play in the evening", "You play it in the evening", "New, from Ann's radio"])
                let unliked = MusicMix.choose(from: evenings, now: mixNow, said: [TasteSignals.Said(videoId: "e1", title: "", author: "Ann - Topic", channelId: nil, more: false, at: mixNow)], note: { _ in nil })
                expect("mix: less of a song is none of its artist", unliked.songs.map(\.video.id).sorted(), ["e2", "e3"])
                // What comes back with the season, what's been left a while, and what was just watched.
                let lastYear = heard("s1", "Ivy", daysAgo: 364, hour: 9, times: 2), longAgo = heard("o1", "Jo", daysAgo: 200, hour: 9, times: 2), restedSongs = heard("r1", "Kit", daysAgo: 90, hour: 9, times: 5)
                let seasonal = MusicMix.choose(from: evenings + lastYear + longAgo + restedSongs, now: mixNow, note: { _ in nil })
                let place = { (id: String) in seasonal.songs.firstIndex { $0.video.id == id } ?? 99 }
                expect("mix: a song of this time of year before one of another, and each says why",
                       [place("s1") < place("o1"), seasonal.songs.first { $0.video.id == "s1" }?.isSeasonal == true, seasonal.songs.first { $0.video.id == "r1" }?.isRested == true,
                        seasonal.songs.first { $0.video.id == "o1" }?.isSeasonal == false], [true, true, true, true])
                let lively = TasteProfile.Viewing(videoId: "v1", title: "A race", channelId: "c", channelName: "Races", startedAt: mixNow.addingTimeInterval(-1200), seconds: 600, length: 700, isMusic: false, isMeasured: true)
                let afterWatching = MusicMix.choose(from: heard("e1", "Ann", daysAgo: 30, hour: 8, times: 2) + heard("m1", "Di", daysAgo: 30, hour: 8, times: 2) + [lively], now: mixNow,
                                                    note: { $0 == "e1" ? calm : loud })
                expect("mix: after something lively, the lively song first", [afterWatching.songs.first?.video.id ?? "-", afterWatching.followsWatching ? "watched" : "-"], ["m1", "watched"])
                let blended = MusicMix.blend(chosen, fresh: newOnes)
                let mostByOne: Int = Dictionary(grouping: blended, by: { (song: VideoSummary) -> String in song.author ?? "" }).values.map(\.count).max() ?? 0
                let running: Int = zip(blended, blended.dropFirst()).prefix(7).filter { (pair: (VideoSummary, VideoSummary)) -> Bool in pair.0.author == pair.1.author }.count
                expect("mix: no artist more than three times, nor twice running while there's another", [mostByOne, running], [3, 0])
                expect("music: a song's name beside its artist", AppleMusic.songName(inTitle: "怪獣の花唄 / Vaundy ： MUSIC VIDEO", artists: ["Vaundy"]), "怪獣の花唄")
                expect("music: both scripts of an artist", AppleMusic.names(title: "米津玄師  Kenshi Yonezu  - Lemon", channel: "Kenshi Yonezu  米津玄師", credits: []).artists.contains("Kenshi Yonezu"), true)
                let kankan = AppleMusic.names(title: "カーテンコール / 缶缶", channel: "缶缶 - KANKAN", credits: [
                    SongCredit(title: "缶缶 × yowanecity × さくしゃ2", artist: "缶缶"), SongCredit(title: "カーテンコール / 缶缶", artist: "KANKAN", artists: ["KANKAN"])])
                expect("music: several artists aren't the song", kankan.songs, ["カーテンコール"])
                expect("music: a short name among others", AppleMusic.sameArtist("缶缶", "缶缶 & yowanecity"), true)
                expect("music: never inside a longer one", AppleMusic.sameArtist("缶缶", "缶缶堂 & yowanecity"), false)
                expect("music: the song from both scripts", AppleMusic.names(title: "米津玄師  Kenshi Yonezu  - Lemon", channel: "Kenshi Yonezu  米津玄師", credits: []).songs, ["Lemon"])
                func radioSong(_ id: String, _ title: String, _ author: String) -> VideoSummary {
                    VideoSummary(id: id, title: title, author: author, channelId: nil, duration: "3:30", thumbnail: nil, views: nil, published: nil)
                }
                expect("music radio: no live takes, covers or the same song again",
                       Autoplay.radioLineup(after: radioSong("s0", "Lemon", "Kenshi Yonezu"),
                                            radio: [radioSong("s1", "Lemon (Live)", "Kenshi Yonezu"), radioSong("s2", "Idol", "YOASOBI"), radioSong("s3", "Idol (Cover)", "Someone"), radioSong("s4", "Lemon", "Kenshi Yonezu")],
                                            played: [], library: Autoplay.Library()).map(\.id), ["s2"])
                // Autoplay: never the same song again from another upload, and what's yours first.
                func apVideo(_ id: String, _ title: String, _ channel: String, _ length: String = "3:45") -> VideoSummary {
                    VideoSummary(id: id, title: title, author: channel, channelId: "UC" + channel, duration: length, thumbnail: nil, views: nil, published: nil)
                }
                expect("autoplay: uploads of one song are one song",
                       [Autoplay.isSame(Autoplay.words(of: "Queen – Bohemian Rhapsody (Official Video Remastered)", channel: "Queen Official"),
                                        Autoplay.words(of: "Bohemian Rhapsody - Queen [Lyrics]", channel: "LyricsWorld"), music: true),
                        Autoplay.isSame(Autoplay.words(of: "Hello", channel: "Adele - Topic"), Autoplay.words(of: "Adele - Hello (Official Music Video)", channel: "AdeleVEVO"), music: true),
                        Autoplay.isSame(Autoplay.words(of: "Queen - Don't Stop Me Now", channel: "Queen Official"), Autoplay.words(of: "Queen - Bohemian Rhapsody", channel: "Queen Official"), music: true),
                        Autoplay.isSame(Autoplay.words(of: "Chess opening traps", channel: "ChessCorner"), Autoplay.words(of: "Chess opening traps part 2", channel: "ChessCorner"), music: false)],
                       [true, true, false, false])
                let apPlaying = apVideo("q1", "Queen – Bohemian Rhapsody (Official Video Remastered)", "Queen Official")
                let apUpNext = [apVideo("q2", "Bohemian Rhapsody - Queen (Lyrics)", "LyricsWorld"), apVideo("q3", "Queen Bohemian Rhapsody 4K Remaster", "Reuploads"),
                              apVideo("q4", "Queen Greatest Hits Mix", "Mixes", "1:02:00"), apVideo("q5", "David Bowie - Heroes (Official Video)", "David Bowie"),
                              apVideo("q6", "Elton John - Rocket Man (Official Music Video)", "Elton John")]
                expect("autoplay: after a song, a different song (not its lyrics video, a re-upload or an hour's mix)",
                       Autoplay.pick(after: apPlaying, isMusic: true, length: 354, related: apUpNext, played: [], library: Autoplay.Library())?.id ?? "-", "q5")
                expect("autoplay: a channel you watch and a video you saved come first",
                       [Autoplay.pick(after: apPlaying, isMusic: true, length: 354, related: apUpNext, played: [],
                                      library: Autoplay.Library(taste: Taste(channels: ["UCElton John": 1]), saved: []))?.id ?? "-",
                        Autoplay.pick(after: apPlaying, isMusic: true, length: 354, related: apUpNext, played: [],
                                      library: Autoplay.Library(taste: Taste(), saved: ["q6"]))?.id ?? "-"], ["q6", "q6"])
                let apHeard = [Autoplay.Played(id: "q5", words: Autoplay.words(of: "David Bowie - Heroes (Official Video)", channel: "David Bowie"), channel: "UCDavid Bowie")]
                expect("autoplay: nothing that has played this evening, nor another upload of it",
                       Autoplay.pick(after: apPlaying, isMusic: true, length: 354, related: apUpNext + [apVideo("q7", "Heroes - David Bowie [Lyrics]", "LyricsWorld")],
                                     played: apHeard, library: Autoplay.Library())?.id ?? "-", "q6")
                let apTalk = apVideo("t1", "How chess engines think", "Alpha", "24:10")
                let apAfterTalk = [apVideo("t2", "CHESS PRO DESTROYED?! YOU WON'T BELIEVE IT!!!", "Bait", "8:00"), apVideo("t3", "chess in 30 seconds", "Clips", "0:30"),
                                 apVideo("t4", "How chess engines evaluate positions", "Beta", "19:00"), apVideo("t5", "Seen already", "Gamma", "20:00")]
                expect("autoplay: after a talk, a proper video you haven't seen (not bait, not a clip)",
                       Autoplay.pick(after: apTalk, isMusic: false, length: 1450, related: apAfterTalk, played: [],
                                     library: Autoplay.Library(taste: Taste(watched: ["t5"]), saved: []))?.id ?? "-", "t4")
                expect("autoplay: one song under another channel's upload is still that song",
                       Autoplay.isSame(Autoplay.words(of: "Robbie Williams Feel (live at Knebworth) ||HD||", channel: "Vincent Callerisa"),
                                       Autoplay.words(of: "Robbie Williams - Feel (The Prince's Trust Fashion Rocks 2003)", channel: "King's Trust Music"), music: false), true)
                expect("autoplay: a TV performance of the song just played is that song",
                       Autoplay.isSame(Autoplay.words(of: "Robert Palmer - Addicted To Love (Official Music Video)", channel: "Robert Palmer"),
                                       Autoplay.words(of: "Robert Palmer ADDICTED TO LOVE on The Tonight Show Johnny Carson 1985", channel: "peahix"), music: true), true)
                let run = [Autoplay.Played(id: "r1", words: Autoplay.words(of: "Robbie Williams - Angels", channel: "A"), channel: "UCA"),
                           Autoplay.Played(id: "r2", words: Autoplay.words(of: "Robbie Williams - Rock DJ", channel: "B"), channel: "UCB")]
                expect("autoplay: after a run of one artist, someone else",
                       Autoplay.pick(after: apVideo("r3", "Robbie Williams - Feel", "C"), isMusic: true, length: 240,
                                     related: [apVideo("r4", "Robbie Williams - Millennium", "D"), apVideo("r5", "Take That - Back for Good", "E")],
                                     played: run, library: Autoplay.Library())?.id ?? "-", "r5")
                expect("autoplay: after a band's song, another band's before more of theirs",
                       Autoplay.pick(after: apVideo("a1", "The Animals - House Of The Rising Sun", "Timeless Music"), isMusic: true, length: 261,
                                     related: [apVideo("a2", "The Animals - It's My Life", "Reddy"), apVideo("a3", "The Easybeats - Friday On My Mind", "Paulo")],
                                     played: [], library: Autoplay.Library())?.id ?? "-", "a3")
                expect("autoplay: a song related only to talk carries on from the songs lined up before",
                       Autoplay.pick(after: apPlaying, isMusic: true, length: 354,
                                     related: [apVideo("k1", "Vocal coach REACTS to Bohemian Rhapsody", "Coach", "18:02")], played: [], library: Autoplay.Library(),
                                     reserve: [apVideo("k2", "David Bowie - Heroes (Official Video)", "David Bowie")])?.id ?? "-", "k2")
                let afterSong = [apVideo("m1", "Freddie Mercury's Final Interview", "Docs", "14:20"), apVideo("m2", "Vocal coach REACTS to Bohemian Rhapsody", "Coach", "18:02"),
                                 apVideo("m3", "David Bowie - Heroes (Official Video)", "David Bowie"), apVideo("m4", "Elton John - Rocket Man", "Elton John"),
                                 apVideo("m5", "Heroes", "David Bowie - Topic", "3:30"), apVideo("m6", "Under Pressure (Lyrics)", "LyricsWorld", "4:05")]
                expect("autoplay: after a song, Up Next is songs alone (no interviews or reactions), one upload of each",
                       Autoplay.lineup(after: apPlaying, isMusic: true, length: 354, related: afterSong, played: [], library: Autoplay.Library()).map(\.id).sorted(), ["m3", "m4", "m5", "m6"])
                let afterVideo = afterSong + [apVideo("m7", "How stockfish evaluates a position", "Beta", "16:00")]
                expect("autoplay: after a talk, Up Next has no songs in it",
                       Autoplay.lineup(after: apTalk, isMusic: false, length: 1450, related: afterVideo, played: [], library: Autoplay.Library()).map(\.id).sorted(), ["m1", "m2", "m7"])
                let sameCreator = [apVideo("c1", "How chess engines search", "Alpha", "20:00"), apVideo("c2", "How chess engines prune", "Alpha", "22:00"),
                                   apVideo("c3", "Why Stockfish beats humans", "Beta", "18:00"), apVideo("c4", "Engine openings explained", "Alpha", "19:00"),
                                   apVideo("c5", "A history of computer chess", "Gamma", "25:00")]
                expect("autoplay: Up Next is spread across creators, not one from top to bottom",
                       Autoplay.lineup(after: apTalk, isMusic: false, length: 1450, related: sameCreator, played: [], library: Autoplay.Library()).prefix(3).map(\.id), ["c5", "c3", "c1"])
                expect("autoplay: a creator you watch (not the one playing) is chosen over a stranger",
                       Autoplay.pick(after: apTalk, isMusic: false, length: 1450, related: sameCreator, played: [],
                                     library: Autoplay.Library(taste: Taste(channels: ["UCGamma": 0.9]), saved: []))?.id ?? "-", "c5")
                let apAmbient = apVideo("z0", "Relaxing Sleep Music with Rain Sounds - Meditation Music, Deep Sleep Instantly", "The Soul of Wind", "3:00:00")
                let apAfterAmbient = [apVideo("z1", "Culture Club - Karma Chameleon (Official Music Video)", "Culture Club", "3:59"),
                                    apVideo("z2", "Wham! - Wake Me Up Before You Go-Go (Official Video)", "WHAM!", "3:54"),
                                    apVideo("z3", "Deep Sleep Music with Soft Rain - Relaxing Piano for Meditation", "Calm Nights", "2:30:00"),
                                    apVideo("z4", "Lofi beats to study to", "Chill Room", "1:10:00")]
                expect("autoplay: after hours of sleep music, more long-form music like it (no singles)",
                       Autoplay.lineup(after: apAmbient, isMusic: true, length: 10_800, related: apAfterAmbient, played: [], library: Autoplay.Library()).map(\.id), ["z3", "z4"])
                expect("autoplay: with everything played, it still carries on",
                       Autoplay.pick(after: apPlaying, isMusic: true, length: 354, related: [apVideo("q2", "Bohemian Rhapsody - Queen (Lyrics)", "LyricsWorld")], played: [], library: Autoplay.Library())?.id ?? "-", "q2")

                // Recap: an imported viewing (no time of its own) counts for part of its length.
                let importedShort = WatchSession(videoId: "imp1aaaaaaa", title: "A song", channelId: nil, channelName: nil,
                                                 seconds: 0, lengthSeconds: 200, source: "takeout")
                let importedLong = WatchSession(videoId: "imp2aaaaaaa", title: "A talk", channelId: nil, channelName: nil,
                                                seconds: 0, lengthSeconds: 3600, source: "takeout")
                let importedUnknown = WatchSession(videoId: "imp3aaaaaaa", title: "Gone", channelId: nil, channelName: nil,
                                                   seconds: 0, lengthSeconds: nil, source: "takeout")
                let measuredHere = WatchSession(videoId: "imp4aaaaaaa", title: "Here", channelId: nil, channelName: nil,
                                                seconds: 120, lengthSeconds: 600)
                expect("recap: imported time estimated from length, measured time as measured",
                       [importedShort.countedSeconds, importedLong.countedSeconds, importedUnknown.countedSeconds, measuredHere.countedSeconds],
                       [170.0, 1980.0, 0.0, 120.0])

                // Top Picks from outside: about your topics, never bait, never a clip.
                expect("bait: shouting and stock phrases", [Clickbait.score("YOU WON'T BELIEVE WHAT HAPPENED NEXT!!!") >= Clickbait.limit,
                                                           Clickbait.score("I Tried The INSANE 24 Hour Challenge (GONE WRONG) 😱😱😱") >= Clickbait.limit,
                                                           Clickbait.score("The Sicilian Defence, explained move by move") < 0.1,
                                                           Clickbait.score("GTA 6 trailer breakdown: every detail in the PC build") < Clickbait.limit],
                       [true, true, true, true])
                expect("bait: ordinary titles pass", ["初心者向けチェス講座 定跡の考え方", "LEGO Technic challenge", "Here's why the M5 is insanely fast",
                                                    "WWDC reaction: what iOS 27 changes", "Chemical reactions explained", "NASA and ESA plan a Mars return"]
                    .map { Clickbait.score($0) < Clickbait.limit }, [true, true, true, true, true, true])
                let chessTopic = Interest(name: "Chess", keywords: ["chess", "sicilian"])
                func outsider(_ id: String, _ title: String, channel: String, length: String = "12:00") -> VideoSummary {
                    VideoSummary(id: id, title: title, author: channel, channelId: "UC" + channel, duration: length, thumbnail: nil, views: nil, published: nil)
                }
                let found: [(video: VideoSummary, interest: Interest?, source: String?)] = [
                    (outsider("o1", "CHESS PRO DESTROYED?! YOU WON'T BELIEVE IT!!!", channel: "bait"), chessTopic, nil),
                    (outsider("o2", "Sicilian Defence: the main ideas", channel: "calm"), chessTopic, nil),
                    (outsider("o3", "My morning routine", channel: "other"), chessTopic, nil),
                    (outsider("o4", "Chess in sixty seconds", channel: "clip", length: "0:58"), chessTopic, nil),
                    (outsider("o5", "A quiet walk", channel: "known"), nil, "Something"),
                    (outsider("o6", "Chess endgames for club players", channel: "followed"), chessTopic, nil),
                ]
                let outsideTaste = Taste(channels: ["UCknown": 0.6])
                expect("outside picks: on topic or a known channel, no bait, no clips, nothing followed",
                       TopPicks.chosen(from: found, interests: [chessTopic], taste: outsideTaste, subscribed: ["UCfollowed"], limit: 5).map(\.id).sorted(), ["o2", "o5"])
                expect("mood: nothing fits, nothing picked", PickForMe.picks(from: savedForLater, for: PickForMe.Ask(words: ["comedy", "prank"], moods: []), note: { _ in nil }).count, 0)
                let asked = LibrarySearch.grounded(keywords: ["chess", "tournament", "long"], channel: "Magnus Carlsen", place: .liked, when: .thisWeek,
                                                   unfinished: true, length: .long, request: "the long chess video I didn't finish last week",
                                                   knownChannels: ["ChessCorner"])
                expect("request: only words that were typed", asked.keywords, ["chess"])
                expect("request: no channel or place the request didn't name", "\(asked.channel ?? "-") \(asked.place)", "- anywhere")
                expect("request: when, unfinished and length were asked for", "\(asked.when) \(asked.unfinished) \(asked.length)", "thisWeek true long")
                let named = LibrarySearch.grounded(keywords: ["corner"], channel: "chesscorner", place: .watchLater, when: .anytime, unfinished: true,
                                                   length: .any, request: "something from ChessCorner I saved for later", knownChannels: ["ChessCorner"])
                expect("request: a channel the library has, a place that was named, nothing else",
                       "\(named.channel ?? "-") \(named.place) \(named.unfinished) \(named.keywords)", "ChessCorner watchLater false []")
                expect("request: a word or two is just a search", [LibrarySearch.isRequest("chess"), LibrarySearch.isRequest("gpu review"),
                                                                  LibrarySearch.isRequest("videos from yesterday")], [false, false, true])

                // Two devices each made the main profile; one of them set it up. That copy is the one kept.
                let profileBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let blank = Profile(profileId: Profiles.mainId, name: Profiles.mainDefaultName, colorIndex: 0)
                let setUp = Profile(profileId: Profiles.mainId, name: "Sam", colorIndex: 3)
                blank.createdAt = .distantPast
                setUp.createdAt = .distantPast
                profileBox.mainContext.insert(blank)
                profileBox.mainContext.insert(setUp)
                try profileBox.mainContext.save()
                expect("profile: a blank one needs setting up, a named one doesn't", [blank.isSetUp, setUp.isSetUp], [false, true])
                await LibraryMaintenance(modelContainer: profileBox).mergeDuplicates()
                let merged = try ModelContext(profileBox).fetch(FetchDescriptor<Profile>())
                expect("profile: duplicates merge into the one that was set up", merged.map { "\($0.name) \($0.colorIndex) \($0.isSetUp)" }, ["Sam 3 true"])
                // Groups across devices: each channel in a group is a record of its own, so two devices'
                // edits both count however the group's list was last saved.
                let groupBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let groupWorker = LibraryMaintenance(modelContainer: groupBox)
                let gc = groupBox.mainContext
                func groupState() throws -> [String] {
                    let fresh = ModelContext(groupBox)
                    let list = try fresh.fetch(FetchDescriptor<ChannelGroup>()).map { $0.channelIds.joined(separator: ",") }
                    let records = try fresh.fetch(FetchDescriptor<GroupMember>()).map { $0.isMarker ? "·" : $0.channelId }.sorted()
                    return list + [records.joined(separator: ",")]
                }
                // Made by an older version: a list only. Moved into records.
                let oldGroup = ChannelGroup(name: "Tech", channelIds: ["a", "b"])
                gc.insert(oldGroup)
                try gc.save()
                await groupWorker.mergeDuplicates()
                let groupsMoved = try groupState()
                // This device adds c; another added d and saved the list without c (it hadn't heard of it).
                gc.setChannel("c", in: oldGroup, to: true)
                gc.insert(GroupMember(groupId: oldGroup.groupId, channelId: "d", profileId: oldGroup.profileId))
                gc.insert(GroupMember(groupId: oldGroup.groupId, channelId: "d", profileId: oldGroup.profileId))
                oldGroup.channelIds = ["a", "b", "d"]
                try gc.save()
                await groupWorker.mergeDuplicates()
                let groupsAdded = try groupState()
                // This device takes b out; the other saves its older list with b still in.
                gc.setChannel("b", in: oldGroup, to: false)
                try gc.save()
                oldGroup.channelIds = ["a", "b", "c", "d"]
                try gc.save()
                await groupWorker.mergeDuplicates()
                let groupsRemoved = try groupState()
                expect("groups: moved from a list, adds on two devices both kept, a removal stays removed",
                       [groupsMoved, groupsAdded, groupsRemoved],
                       [["a,b", "a,b,·"], ["a,b,c,d", "a,b,c,d,·"], ["a,c,d", "a,c,d,·"]])
                // Recap counts a watch once: a late device's estimate beside a sitting measured elsewhere goes,
                // others stay; and the backfill doesn't estimate a video that has sittings already.
                let logBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let lc = logBox.mainContext
                let t0 = Date(timeIntervalSince1970: 1_800_000_000)
                func sitting(_ id: String, _ video: String, _ at: Date, _ source: String) {
                    let s = WatchSession(sessionId: id, videoId: video, title: video, channelId: nil, channelName: nil, startedAt: at, seconds: 300, lengthSeconds: 600, source: source)
                    s.profileId = "chk"
                    lc.insert(s)
                }
                sitting("m1", "logvideoA", t0.addingTimeInterval(-600), "app")
                sitting("history:chk/logvideoA", "logvideoA", t0, "history")
                sitting("history:chk/logvideoB", "logvideoB", t0, "history")
                for video in ["logvideoC", "logvideoD"] {
                    let r = WatchRecord(videoId: video, title: video, author: nil, channelId: nil, lengthSeconds: 600, position: 200, lastWatched: t0)
                    r.profileId = "chk"
                    lc.insert(r)
                }
                sitting("m2", "logvideoC", t0.addingTimeInterval(-300), "app")
                try lc.save()
                UserDefaults.standard.removeObject(forKey: "watchLog.backfilled.chk")
                let logWorker = LibraryMaintenance(modelContainer: logBox)
                await logWorker.dropDoubledEstimates(profile: "chk")
                await logWorker.backfillWatchLog(profile: "chk")
                UserDefaults.standard.removeObject(forKey: "watchLog.backfilled.chk")
                let logLeft = try ModelContext(logBox).fetch(FetchDescriptor<WatchSession>()).map(\.sessionId).sorted()
                expect("watch log: an estimate beside a measured sitting goes; backfill skips videos with sittings",
                       logLeft, ["history:chk/logvideoB", "history:chk/logvideoD", "m1", "m2"])
                // Every device keeps the same taste record: more read, then more viewings, then richer; a tie
                // keeps the shared one.
                var tasteA = TasteProfile(), tasteB = TasteProfile()
                tasteA.understood = 10; tasteB.understood = 10; tasteA.viewings = 50; tasteB.viewings = 50
                let tie = tasteA.ranks(above: tasteB)
                tasteA.viewings = 51
                let moreViewings = tasteA.ranks(above: tasteB)
                tasteB.understood = 11
                let moreRead = tasteB.ranks(above: tasteA)
                expect("taste record: one rule on every device", [tie, moreViewings, moreRead], [false, true, true])
                expect("device versions: compared by number", [DeviceVersions.isOlder("0.42.1", than: "0.43.0"), DeviceVersions.isOlder("0.43.0", than: "0.42.10"),
                                                             DeviceVersions.isOlder("0.42", than: "0.42.0")], [true, false, false])
                // An older device's rename, or a bell rung there, isn't dropped when its copy is sealed in.
                let mergeBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let olderRenamed = Playlist(playlistId: "mergelist", name: "Old", details: nil, createdAt: .distantPast)
                olderRenamed.updatedAt = Date(timeIntervalSince1970: 1_000)
                mergeBox.mainContext.insert(olderRenamed)
                let olderRang = ChannelSettings(channelId: "UCmerge", speed: 1)
                mergeBox.mainContext.insert(olderRang)
                let olderTookName = olderRenamed.merge(.init(playlistId: "mergelist", name: "New", details: "d", createdAt: .distantPast, updatedAt: Date(timeIntervalSince1970: 2_000), profileId: ""))
                let olderKeptName = olderRenamed.merge(.init(playlistId: "mergelist", name: "Older", details: nil, createdAt: .distantPast, updatedAt: Date(timeIntervalSince1970: 500), profileId: ""))
                let olderTookBell = olderRang.merge(.init(channelId: "UCmerge", speed: 1.5, notifies: true, profileId: ""))
                expect("older devices' edits: newer name kept, bell and speed kept",
                       ["\(olderTookName) \(olderKeptName) \(olderRenamed.name)", "\(olderTookBell) \(olderRang.notifies) \(olderRang.speed)"], ["true false New", "true true 1.5"])
                // Apple Music library: played often and lately counts most; a song only kept counts a little.
                let musicNow = Date(timeIntervalSince1970: 1_800_000_000)
                let keptOnly = AppleMusicLibrary.love(plays: 0, lastPlayed: nil, added: musicNow.addingTimeInterval(-400 * 86_400), now: musicNow)
                let playedLately = AppleMusicLibrary.love(plays: 49, lastPlayed: musicNow.addingTimeInterval(-86_400), added: nil, now: musicNow)
                let playedLongAgo = AppleMusicLibrary.love(plays: 49, lastPlayed: musicNow.addingTimeInterval(-480 * 86_400), added: nil, now: musicNow)
                expect("apple music: plays and how lately count, not only what's kept",
                       [keptOnly < playedLongAgo, playedLongAgo < playedLately, AppleMusicLibrary.weight(of: 10_000) == 2],
                       [true, true, true])
                let favs = [AppleMusicLibrary.Favourite(title: "A", artist: "X", seconds: 200, score: 5), AppleMusicLibrary.Favourite(title: "B", artist: "Y", seconds: 200, score: 4.9)]
                expect("apple music: the same order all day", LibraryFinds.ordered(favs, day: 1).map(\.title) == LibraryFinds.ordered(favs, day: 1).map(\.title), true)
                // Automatic backups are named so their day and time read back for the list in Settings.
                let backupName = URL(filePath: "/tmp/Library 2026-12-03 025732.json.lzfse")
                expect("automatic backup: its time reads back from its name",
                       [LibraryGuard.date(of: backupName).map { Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: $0) }.map { "\($0.year!)-\($0.month!)-\($0.day!) \($0.hour!):\($0.minute!)" } ?? "nil"],
                       ["2026-12-3 2:57"])
                // Quick notes from another device (NowWatching): newer moves History on, older is ignored, a
                // video not here yet is added, and one taken out here isn't brought back by a late note.
                let noteBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let nc = noteBox.mainContext
                let base = Date(timeIntervalSince1970: 1_800_000_000)
                let here = WatchRecord(videoId: "notevideo01", title: "Here", author: nil, channelId: nil, lengthSeconds: 600, position: 100, lastWatched: base)
                here.profileId = "p"
                nc.insert(here)
                try nc.save()
                func notePlace(_ id: String, _ position: Double, _ minutes: Double, profile: String = "p") -> NowWatching.Place {
                    .init(videoId: id, profile: profile, title: id, author: "A", channelId: nil, length: 600, position: position, watchedAt: base.addingTimeInterval(minutes * 60))
                }
                func notedState() throws -> [String] {
                    try nc.fetch(FetchDescriptor<WatchRecord>(sortBy: [SortDescriptor(\.videoId)])).map { "\($0.videoId)@\(Int($0.position))/\($0.profileId)" }
                }
                @MainActor func noteApply(_ places: [NowWatching.Place], _ removed: [String: Double] = [:]) -> Bool {
                    var removed = removed
                    return NowWatching.apply(places, removed: &removed, in: nc)
                }
                let newer = noteApply([notePlace("notevideo01", 400, 10)])
                let older = noteApply([notePlace("notevideo01", 50, -10)])
                let added = noteApply([notePlace("notevideo02", 200, 5)])
                let takenOut = noteApply([notePlace("notevideo03", 300, 5)], [NowWatching.key("p", "notevideo03"): base.addingTimeInterval(600).timeIntervalSince1970])
                let cleared = noteApply([notePlace("notevideo04", 300, 5)], [NowWatching.key("p", "*"): base.addingTimeInterval(600).timeIntervalSince1970])
                let afterClear = noteApply([notePlace("notevideo05", 300, 20)], [NowWatching.key("p", "*"): base.addingTimeInterval(600).timeIntervalSince1970])
                // Taken out on another device: its note says so, and an earlier note in the same batch isn't put back.
                var gone = notePlace("notevideo06", 0, 10)
                gone.removed = true
                var heard: [String: Double] = [:]
                let tombstoned = NowWatching.apply([notePlace("notevideo06", 300, 5), gone], removed: &heard, in: nc)
                try nc.save()
                expect("quick notes: newer applies, older ignored, new added, removed stays removed",
                       ["\(newer) \(older) \(added) \(takenOut) \(cleared) \(afterClear) \(tombstoned) \(heard.count)"] + (try notedState()),
                       ["true false true false false true false 1", "notevideo01@400/p", "notevideo02@200/p", "notevideo05@300/p"])
                // A new device whose library iCloud hasn't filled yet: a note only moves a video already
                // here, and one not here yet is held back to be read again, not added as a copy.
                var notHeard: [String: Double] = [:], held = false, heldToo = false
                let heldNew = NowWatching.apply([notePlace("notevideo07", 300, 5)], removed: &notHeard, in: nc, mayAdd: false, held: &held)
                let movedOld = NowWatching.apply([notePlace("notevideo01", 500, 30)], removed: &notHeard, in: nc, mayAdd: false, held: &heldToo)
                try nc.save()
                expect("quick notes: before iCloud has filled the library, a note moves a video that's here and holds back one that isn't",
                       ["\(heldNew) \(held) \(movedOld) \(heldToo)"] + (try notedState()).filter { $0.hasPrefix("notevideo01") || $0.hasPrefix("notevideo07") },
                       ["false true true false", "notevideo01@500/p"])
                expect("quick notes: a note's name never shows the video", ["\(NowWatching.name("p", "notevideo01").contains("notevideo01"))", "\(NowWatching.name("p", "notevideo01").count)"], ["false", "34"])
                // Two copies that say exactly the same thing (two devices moved the same records into
                // the encrypted types at once): every device keeps the same one, by its own ID, so
                // they don't each delete the other's.
                @MainActor func keptCopy(_ copies: [(String, String)], subscription: Bool) async throws -> [String] {
                    let box = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                    for (copy, name) in copies {
                        if subscription {
                            let sub = Subscription(channelId: "UCsame", name: name, subscribedAt: .distantPast)
                            sub.copyId = copy
                            box.mainContext.insert(sub)
                        } else {
                            let twin = Profile(profileId: Profiles.mainId, name: name, colorIndex: 2)
                            twin.createdAt = .distantPast
                            twin.copyId = copy
                            box.mainContext.insert(twin)
                        }
                    }
                    try box.mainContext.save()
                    await LibraryMaintenance(modelContainer: box).mergeDuplicates()
                    return subscription ? try ModelContext(box).fetch(FetchDescriptor<Subscription>()).map(\.copyId)
                                        : try ModelContext(box).fetch(FetchDescriptor<Profile>()).map(\.copyId)
                }
                expect("identical copies: every device keeps the same one",
                       [try await keptCopy([("A", "May"), ("B", "May")], subscription: false), try await keptCopy([("B", "May"), ("A", "May")], subscription: false),
                        try await keptCopy([("A", "Sub"), ("B", "Sub")], subscription: true), try await keptCopy([("B", "Sub"), ("A", "Sub")], subscription: true)],
                       [["A"], ["A"], ["A"], ["A"]])
                // Which copy stays never depends on anything that changes: a device that has heard of a later
                // watching and one that hasn't keep the same copy, and it ends with the latest of both.
                @MainActor func keptRecord(_ copies: [(copy: String, minutesAgo: Double, position: Double)]) async throws -> [String] {
                    let box = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                    let base = Date(timeIntervalSince1970: 1_800_000_000)
                    for copy in copies {
                        let record = WatchRecord(videoId: "samevideo01", title: copy.copy == "A" ? "" : "Titled", author: nil, channelId: nil, lengthSeconds: 600,
                                                 position: copy.position, lastWatched: base.addingTimeInterval(-copy.minutesAgo * 60))
                        record.copyId = copy.copy
                        box.mainContext.insert(record)
                    }
                    try box.mainContext.save()
                    await LibraryMaintenance(modelContainer: box).mergeDuplicates()
                    return try ModelContext(box).fetch(FetchDescriptor<WatchRecord>()).map { "\($0.copyId) \(Int($0.position)) \($0.title)" }
                }
                expect("copies that differ: the same one stays on every device, with the latest of both",
                       [try await keptRecord([("A", 5, 100), ("B", 0, 300)]), try await keptRecord([("A", 0, 400), ("B", 2, 300)]), try await keptRecord([("B", 9, 50), ("A", 20, 10)])],
                       [["A 300 Titled"], ["A 400 Titled"], ["A 50 Titled"]])
                expect("each new copy has its own ID",
                       Set((0..<3).map { _ in Subscription(channelId: "UCx", name: "x").copyId }).count, 3)
                // A blank copy and a set-up copy of one profile, before they're merged: the set-up one shows.
                let twoCopies = [Profile(profileId: Profiles.mainId, name: Profiles.mainDefaultName, colorIndex: 0),
                                 Profile(profileId: Profiles.mainId, name: "Sam", colorIndex: 3), Profile(profileId: "kid", name: "Kid", colorIndex: 1)]
                expect("profile: of two copies, the one that was set up is the one shown",
                       [twoCopies.profile(Profiles.mainId)?.name ?? "-", twoCopies.distinct.map(\.name).joined(separator: ",")], ["Sam", "Sam,Kid"])

                // One rule for "watched", from length and position together.
                expect("watched: by length and position",
                       [Watched.isFinished(position: 570, length: 600), Watched.isFinished(position: 560, length: 600),   // 10 min: the last 30 s
                        Watched.isFinished(position: 3430, length: 3600), Watched.isFinished(position: 3300, length: 3600), // an hour: the last 3 min
                        Watched.isFinished(position: 10_500, length: 10_800), Watched.isFinished(position: 10_400, length: 10_800), // 3 h: never more than 5 min
                        Watched.isFinished(position: 28, length: 30), Watched.isFinished(position: 29.2, length: 30)],
                       [true, false, true, false, true, false, false, true])
                expect("watched: in progress is started and not finished",
                       [Watched.isInProgress(progress: 0.02, length: 600), Watched.isInProgress(progress: 0.5, length: 600),
                        Watched.isInProgress(progress: 0.97, length: 600), Watched.isInProgress(progress: nil, length: 600),
                        // A minute of an hour: started, though under 3%.
                        Watched.isInProgress(progress: 0.017, length: 3600), Watched.isInProgress(progress: 0.01, length: 3600)],
                       [false, true, false, false, true, false])
                // A playlist plays as a playlist.
                let playlistResults: [(String, [String], [String])] = await MainActor.run {
                    var results: [(String, [String], [String])] = []
                    func expect(_ name: String, _ actual: [String], _ wanted: [String]) { results.append((name, actual, wanted)) }
                    func v(_ id: String) -> VideoSummary { VideoSummary(id: id, title: id, author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil) }
                    let queue = PlayQueue.shared
                    let wasAutoplay = queue.autoplay
                    queue.autoplay = false
                    queue.clear(); queue.leaveList()
                    let videos = ["a", "b", "c", "d"].map(v)
                    queue.browse(playlistId: "p", name: "Mix", videos: videos)
                    queue.opening("b")
                    expect("playlist: a video opened from its page plays the playlist from there",
                           ["\(queue.position(of: "b")?.index ?? -1) of \(queue.position(of: "b")?.count ?? 0)", queue.next(after: "b", related: [])?.id ?? "-", queue.previous(before: "b")?.id ?? "-"],
                           ["1 of 4", "c", "a"])
                    queue.playNext(v("x"))
                    expect("playlist: something queued plays first", [queue.next(after: "b", related: [])?.id ?? "-"], ["x"])
                    queue.opening("x"); queue.started("x")
                    expect("playlist: then the list carries on from where it was", [queue.list?.name ?? "-", queue.next(after: "x", related: [])?.id ?? "-"], ["Mix", "c"])
                    queue.follow(playlistId: "p", name: "Mix", videos: ["a", "b", "e", "c"].map(v))
                    expect("playlist: changes to it are followed while it plays", [queue.next(after: "b", related: [])?.id ?? "-", "\(queue.list?.videos.count ?? 0)"], ["e", "4"])
                    queue.opening("c")
                    expect("playlist: the end stops, or starts again with Repeat", [queue.next(after: "c", related: [])?.id ?? "-"], ["-"])
                    queue.repeatsList = true
                    expect("playlist: repeat goes back to the top", [queue.next(after: "c", related: [])?.id ?? "-"], ["a"])
                    queue.repeatsList = false
                    queue.setShuffled(true, current: "b", inOrder: [])
                    expect("playlist: shuffling keeps what's played and the one playing in place",
                           [queue.list?.videos.prefix(2).map(\.id).joined() ?? "", "\(Set(queue.list?.videos.map(\.id) ?? []).count)"], ["ab", "4"])
                    // Play Next on a later video of the list: it plays, then the list goes on from where it was.
                    queue.play(list: "p", name: "Mix", videos: ["a", "b", "c", "d", "e"].map(v))
                    queue.opening("a")
                    queue.playNext(v("d"))
                    queue.opening("d"); queue.started("d")
                    expect("playlist: a later video queued with Play Next doesn't skip the ones between", [queue.next(after: "d", related: [])?.id ?? "-"], ["b"])
                    // The video playing is removed from the playlist: what slid into its place is next.
                    queue.opening("b")
                    queue.follow(playlistId: "p", name: "Mix", videos: ["a", "c", "d", "e"].map(v))
                    expect("playlist: removing the video that's playing doesn't end the list", [queue.next(after: "b", related: [])?.id ?? "-"], ["c"])
                    // The same video twice (two devices added it before syncing): once in the list.
                    queue.play(list: "p", name: "Mix", videos: ["a", "x", "b", "x", "c"].map(v))
                    queue.opening("b")
                    expect("playlist: a video in it twice plays once", ["\(queue.list?.videos.count ?? 0)", queue.next(after: "b", related: [])?.id ?? "-"], ["4", "c"])
                    // A page underneath whose playlist changes doesn't start claiming videos again.
                    queue.browse(playlistId: "q", name: "Other", videos: ["m", "n"].map(v))
                    queue.stopBrowsing("q")
                    queue.browsedPlaylistChanged(playlistId: "q", name: "Other", videos: ["m", "n", "o"].map(v))
                    queue.reset()
                    expect("playlist: a change of profile forgets the list", ["\(queue.list == nil)", "\(queue.isEmpty)"], ["true", "true"])
                    queue.browse(playlistId: "p", name: "Mix", videos: videos)
                    queue.opening("b")
                    queue.stopBrowsing("p")
                    queue.opening("zzz")
                    expect("playlist: a video from somewhere else leaves it", ["\(queue.list == nil)"], ["true"])
                    queue.clear(); queue.leaveList(); queue.autoplay = wasAutoplay
                    return results
                }
                for result in playlistResults { expect(result.0, result.1, result.2) }
                // Found on Apple Music: only a sure match.
                expect("apple music: which catalogue tracks are the video's song",
                       [AppleMusic.agrees(track: "Never Gonna Give You Up", by: "Rick Astley", seconds: 213, song: "Never Gonna Give You Up", artist: "Rick Astley", length: 213),
                        AppleMusic.agrees(track: "Never Gonna Give You Up (Cake Mix)", by: "Rick Astley", seconds: 347, song: "Never Gonna Give You Up", artist: "Rick Astley", length: 213),
                        AppleMusic.agrees(track: "Never Gonna Give You Up", by: "Some Cover Band", seconds: 213, song: "Never Gonna Give You Up", artist: "Rick Astley", length: 213),
                        AppleMusic.agrees(track: "Despacito (feat. Daddy Yankee)", by: "Luis Fonsi & Daddy Yankee", seconds: 228, song: "Despacito ft. Daddy Yankee", artist: "Luis Fonsi", length: 232),
                        AppleMusic.agrees(track: "Halo", by: "Beyoncé", seconds: 261, song: "Halo", artist: "Beyonce", length: 263)],
                       [true, false, false, true, true])
                expect("what's new: only what's newer than the last list seen",
                       [WhatsNew.isDue(seen: nil), WhatsNew.isDue(seen: "0.3.3"), WhatsNew.isDue(seen: "0.3.4"), WhatsNew.isDue(seen: "0.3.5"),
                        WhatsNew.isDue(seen: "0.30.6"), WhatsNew.isDue(seen: "0.30.7"), WhatsNew.isDue(seen: "0.31.0"),
                        WhatsNew.isDue(seen: "0.40.0"), WhatsNew.isDue(seen: "0.41.0"), WhatsNew.isDue(seen: "0.42.1"), WhatsNew.isDue(seen: "0.43.0"),
                        WhatsNew.isDue(seen: "0.43.1"), WhatsNew.isDue(seen: "0.43.2"), WhatsNew.isDue(seen: "0.44.0"),
                        WhatsNew.isDue(seen: "0.45.0"), WhatsNew.isDue(seen: "0.46.0"), WhatsNew.isDue(seen: "0.46.1"), WhatsNew.isDue(seen: "0.46.2"),
                        WhatsNew.isDue(seen: "0.46.3"), WhatsNew.isDue(seen: "0.46.4")],
                       [true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, false])

                #if !os(tvOS)
                // The dial on Watch Later.
                expect("time to fill: as close as it comes, in the list's order",
                       [TimeFit.fitting([600, 1200, 300, 900], minutes: 20), TimeFit.fitting([420, 420, 420], minutes: 14), TimeFit.fitting([nil, 0, 240], minutes: 5),
                        TimeFit.fitting([3600], minutes: 30), TimeFit.fitting([], minutes: 30), TimeFit.fitting([615, 615], minutes: 20)],
                       [[2, 3], [0, 1], [2], [], [], [0]])
                expect("time to fill: never over by more than half a minute",
                       [10, 25, 45, 90, 120].map { minutes in
                           let lengths = (0..<120).map { 95 + ($0 * 137) % 2_400 }
                           let total = TimeFit.fitting(lengths, minutes: minutes).reduce(0) { $0 + lengths[$1] }
                           return total <= minutes * 60 + 30 && total * 10 >= minutes * 60 * 8
                       }, [true, true, true, true, true])
                let dialLengths = (0..<60).map { ($0 * 397) % 5_400 + 40 }, table = TimeFit.Table(dialLengths, upTo: DialStep.most)
                expect("dial: each step looked up is what working it out alone gives",
                       stride(from: 5, through: 120, by: 5).allSatisfy { table.fitting($0) == TimeFit.fitting(dialLengths, minutes: $0) }, true)
                // What's finished meanwhile isn't offered any more, by the next turn or where the dial points now.
                let evening = LaterFit()
                evening.load([.init(id: "long", title: "", seconds: 1_200), .init(id: "short", title: "", seconds: 600)], progress: [:])
                evening.turn(to: 20)
                let offered = evening.fitting ?? []
                evening.watched(["short": 0.5])
                let halfway = evening.fitting ?? []
                evening.watched(["long": 1, "short": 0.5])
                expect("dial: finished while it's set, a video isn't offered again", [offered, halfway, evening.fitting ?? [], evening.settled ?? []], [Set(["long"]), ["long"], ["short"], ["short"]])
                // What comes from outside: an ID can't lead out of its folder, and a length or a time can be added up.
                let strays = ["../../MeTube", "..", ".", "", "a/b", "/etc", "é", String(repeating: "a", count: 65)]
                expect("from outside: only plain IDs, and any other keeps to a folder of its own",
                       [strays.allSatisfy { !Incoming.isPlainId($0) }, ["dQw4w9WgXcQ", "-_aZ09-_aZ0"].allSatisfy { Incoming.isPlainId($0) && Incoming.fileName(for: $0) == $0 },
                        Set(strays.map(Incoming.fileName)).count == strays.count && strays.allSatisfy { Incoming.isPlainId(Incoming.fileName(for: $0)) },
                        strays.allSatisfy { DownloadManager.sideFolder(for: $0).standardizedFileURL.deletingLastPathComponent().lastPathComponent == "Downloads" }], [true, true, true, true])
                expect("from outside: lengths and times within reason",
                       ["\(Incoming.length(Int.max) as Int?)", "\(Incoming.length(-1) as Int?)", "\(Incoming.length(1e30) as Int?)", "\(Incoming.length(90.0) as Int?)", "\(Incoming.time(1e30))", "\(Incoming.time(.nan))", "\([Int.max, Int.max, 60].totalLength)"],
                       ["nil", "nil", "nil", "Optional(90)", "604800.0", "0.0", "1209660"])
                var shared = SharedPlaylist(zoneName: "z", ownerName: "o", name: "n", isOwner: false, canEdit: true)
                shared.items = ["../../MeTube", "dQw4w9WgXcQ"].map { SharedPlaylist.Item(videoId: $0, title: "", author: nil, channelId: nil, lengthSeconds: Int.max, addedAt: .now) }
                shared.cover = Data(count: Incoming.largestCover + 1)
                expect("shared playlist: what can't be right is left out", [shared.checked.items.map(\.videoId), shared.checked.items.map { "\($0.lengthSeconds as Int?)" }, ["\(shared.checked.cover == nil)"]],
                       [["dQw4w9WgXcQ"], ["nil"], ["true"]])
                #if !os(tvOS)
                expect("channel: taken down is told from out of reach",
                       ["This account has been terminated for violating YouTube or Google's Terms of Service.", "This channel does not exist.", "The Internet connection appears to be offline.", "Request failed with status code 429"].map(LostChannelActions.isGone),
                       [true, true, false, false])
                #endif
                // A week of History.
                func week(_ watched: [(day: Int, hour: Double, seconds: Double)], now: Double) -> WatchedWeek {
                    var calendar = Calendar(identifier: .gregorian)
                    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
                    let monday = Date(timeIntervalSince1970: 1_797_811_200)
                    let entries = watched.enumerated().map { place, each in
                        let day = monday.addingTimeInterval(Double(each.day) * 86_400), record = WatchRecord(videoId: "week\(place)", title: "W", author: nil, channelId: nil, lengthSeconds: 600)
                        return HistoryEntry(record, day: day, at: day.addingTimeInterval(each.hour * 3_600), seconds: each.seconds, isLatest: true)
                    }
                    return WatchedWeek(start: monday, in: HistoryList(entries), now: monday.addingTimeInterval(now * 3_600), calendar: calendar)
                }
                let sample = week([(0, 9, 600), (0, 10, 1_200), (2, 20, 900), (-7, 8, 300), (-7, 23, 5_000), (-9, 8, 4_000), (7, 1, 700)], now: 12)
                expect("history: a week's days, their time, and the week before up to the same hour",
                       [sample.days.map(\.count), [Int(sample.seconds), Int(sample.secondsBefore)], sample.days.map { Int($0.seconds) }],
                       [[2, 0, 1, 0, 0, 0, 0], [2_700, 300], [1_800, 0, 900, 0, 0, 0, 0]])
                for each in try await namesKindsAndZips(in: root) { expect(each.name, each.found, each.wanted) }
                for each in await playedLists(in: root) { expect(each.name, each.found, each.wanted) }
                for each in try await keepsChecks(in: root) { expect(each.name, each.found, each.wanted) }
                expect("covers: every picture is in the app, once in the chooser",
                       [CoverArt.allCases.filter { $0.file == nil }.map(\.rawValue), CoverArt.groups.flatMap(\.art).map(\.rawValue).sorted()],
                       [[], CoverArt.allCases.map(\.rawValue).sorted()])
                #endif

                // Moving videos in a playlist by hand: the new order is the order of their dates.
                func orderCheck(_ dates: [TimeInterval], moving: [String], at index: Int) -> [String] {
                    let base = Date(timeIntervalSince1970: 1_800_000_000)
                    let list = zip(["a", "b", "c", "d", "e"], dates).map { id, offset in
                        PlaylistItem(playlistId: "check", video: VideoSummary(id: id, title: id, author: nil, channelId: nil, duration: nil,
                                                                             thumbnail: nil, views: nil, published: nil),
                                     addedAt: base.addingTimeInterval(offset))
                    }
                    let moved = moving.compactMap { id in list.first { $0.videoId == id } }
                    let placed = PlaylistOrder.place(moved, at: index, among: list.filter { !moving.contains($0.videoId) }, now: base)
                    let byDate = list.sorted { $0.addedAt > $1.addedAt }.map(\.videoId)
                    // The dates must give the same order as the one returned.
                    return byDate == placed.map(\.videoId) ? byDate : ["dates disagree"] + byDate
                }
                let spaced: [TimeInterval] = [0, -60, -120, -180, -240]
                expect("playlist order: moved by hand",
                       [orderCheck(spaced, moving: ["d"], at: 0),
                        orderCheck(spaced, moving: ["a", "e"], at: 1),
                        orderCheck(spaced, moving: ["b"], at: 4),
                        orderCheck([0, 0, 0, 0, 0], moving: ["e"], at: 1),
                        orderCheck([0, -0.001, -0.002, -0.003, -0.004], moving: ["a", "b"], at: 2)],
                       [["d", "a", "b", "c", "e"],
                        ["b", "a", "e", "c", "d"],
                        ["a", "c", "d", "e", "b"],
                        ["a", "e", "b", "c", "d"],
                        ["c", "d", "a", "b", "e"]])

                // Being told the server is busy: how long to wait (with up to half a second's randomness).
                func busy(_ status: Int, _ retryAfter: String?, attempt: Int = 0) -> String {
                    let url = URL(string: "https://www.youtube.com/")!
                    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                   headerFields: retryAfter.map { ["Retry-After": $0] } ?? [:])!
                    guard let delay = PrivateNetwork.busyDelay(response, attempt: attempt) else { return "no wait" }
                    return "\(Int(delay))s"
                }
                expect("busy servers: polite waits",
                       [busy(429, nil), busy(429, nil, attempt: 1), busy(429, "3"), busy(429, "120"), busy(503, "2"), busy(503, nil), busy(200, nil), busy(404, "5")],
                       ["1s", "2s", "3s", "10s", "2s", "no wait", "no wait", "no wait"])

                // A quality picked by hand: only that resolution's variants are left in the master.
                let sampleMaster = """
                #EXTM3U
                #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Original",URI="https://x/a.m3u8"
                #EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=640x360,CODECS="avc1"
                https://x/360.m3u8
                #EXT-X-STREAM-INF:BANDWIDTH=2,RESOLUTION=1280x720,CODECS="avc1"
                https://x/720.m3u8
                #EXT-X-STREAM-INF:BANDWIDTH=3,RESOLUTION=1920x1080,CODECS="avc1"
                https://x/1080a.m3u8
                #EXT-X-STREAM-INF:BANDWIDTH=4,RESOLUTION=1920x1080,CODECS="vp09"
                https://x/1080v.m3u8
                """
                func kept(_ target: Int) -> [String] {
                    HLSSource.onlyVariants(nearest: target, in: sampleMaster).split(separator: "\n").filter { $0.hasPrefix("https://x/") && $0 != "https://x/a.m3u8" }.map(String.init)
                }
                expect("picked quality: only that resolution is offered",
                       [kept(1080), kept(720), kept(900), kept(144), kept(2160)],
                       [["https://x/1080a.m3u8", "https://x/1080v.m3u8"], ["https://x/720.m3u8"], ["https://x/720.m3u8"], ["https://x/360.m3u8"],
                        ["https://x/1080a.m3u8", "https://x/1080v.m3u8"]])

                // A picked quality means the same on a video of any shape: an upright or wide 1080p is "1080p".
                let shapes: [(Int, Int)] = [(1920, 1080), (1080, 1920), (1920, 804), (854, 480), (1440, 1080), (3840, 1608), (256, 144), (0, 0)]
                expect("qualities: named by their usual step", shapes.map { HLSSource.tier(width: $0.0, height: $0.1) },
                       [1080, 1080, 1080, 480, 1080, 2160, 144, 0])
                let uprightMaster = """
                #EXTM3U
                #EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=720x1280,CODECS="avc1"
                https://x/720.m3u8
                #EXT-X-STREAM-INF:BANDWIDTH=2,RESOLUTION=1080x1920,CODECS="avc1"
                https://x/1080.m3u8
                """
                let upright1080 = HLSSource.onlyVariants(nearest: 1080, in: uprightMaster)
                let uprightLabels = HLSSource.qualityOptions(in: uprightMaster).map(\.label)
                expect("picked quality: an upright video keeps the same step",
                       [upright1080.contains("https://x/1080.m3u8"), upright1080.contains("https://x/720.m3u8"), uprightLabels == ["1080p", "720p"]],
                       [true, false, true])
                let keptQualities: [VideoQuality] = [0, 1080, 900, 4320, 100].map(VideoQuality.init(nearest:))
                expect("kept quality: Settings shows the step it falls in", keptQualities.map(\.rawValue), [0, 1080, 720, 2160, 144])

                // Encryption: the records stored before it move into the encrypted types unchanged.
                func encryptedFields(_ model: any PersistentModel.Type) -> [String] {
                    (Schema([model]).entities.first?.attributes ?? []).filter { $0.options.contains(.allowsCloudEncryption) }.map(\.name).sorted()
                }
                func fields(_ model: any PersistentModel.Type) -> [String] {
                    (Schema([model]).entities.first?.attributes ?? []).map(\.name).filter { $0 != "copyId" }.sorted()
                }
                expect("encrypted fields",
                       LibraryStore.models.map { "\($0): \(encryptedFields($0).joined(separator: ","))" },
                       ["SealedSubscription: avatarURL,channelId,name", "SealedWatchRecord: author,channelId,title,videoId",
                        "SealedChannelSettings: channelId", "SealedPlaylist: details,name,playlistId",
                        "SealedPlaylistItem: author,channelId,playlistId,title,videoId", "SealedChannelGroup: channelIds,name",
                        "SealedProfile: name", "SealedWatchSession: channelId,channelName,title,videoId",
                        "SealedRecapNote: fingerprint,payload"])
                func pairs(_ model: any LegacyRecord.Type) -> String {
                    func sealedType<L: LegacyRecord>(_: L.Type) -> any PersistentModel.Type { L.Sealed.self }
                    let sealed = sealedType(model)
                    let name = Schema([model]).entities.first?.name ?? "?"
                    // Fields added after the move to the encrypted types (nothing old to carry across).
                    let addedSince: Set<String> = ["SealedPlaylist.cover"]
                    let sealedFields = fields(sealed).filter { !addedSince.contains("\(sealed).\($0)") }
                    return "\(name)→\(sealed) \(fields(model) == sealedFields ? "same fields" : "fields differ: \(fields(model)) vs \(sealedFields)")"
                }
                expect("old types keep their names and every field",
                       Legacy.models.map(pairs),
                       ["Profile→SealedProfile same fields", "Subscription→SealedSubscription same fields",
                        "ChannelSettings→SealedChannelSettings same fields", "Playlist→SealedPlaylist same fields",
                        "PlaylistItem→SealedPlaylistItem same fields", "ChannelGroup→SealedChannelGroup same fields",
                        "WatchRecord→SealedWatchRecord same fields", "WatchSession→SealedWatchSession same fields",
                        "RecapNote→SealedRecapNote same fields"])
                do {
                    let sealing = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                    let ctx = sealing.mainContext
                    let when = Date(timeIntervalSince1970: 1_700_000_000.25)
                    let sub = Legacy.Subscription(); sub.channelId = "UCold"; sub.name = "Old"; sub.avatarURL = "https://a/b.jpg"; sub.subscribedAt = when; sub.profileId = "p"; sub.origin = "import"
                    let rec = Legacy.WatchRecord(); rec.videoId = "oldvideo001"; rec.title = "T"; rec.author = "A"; rec.channelId = "UCold"; rec.lengthSeconds = 300; rec.position = 120.5; rec.lastWatched = when; rec.profileId = "p"
                    let set = Legacy.ChannelSettings(); set.channelId = "UCold"; set.speed = 1.5; set.notifies = true; set.profileId = "p"
                    let list = Legacy.Playlist(); list.playlistId = "pl1"; list.name = "Mix"; list.details = "d"; list.createdAt = when; list.updatedAt = when + 5; list.profileId = "p"
                    let item = Legacy.PlaylistItem(); item.playlistId = "pl1"; item.videoId = "oldvideo001"; item.title = "T"; item.author = "A"; item.channelId = "UCold"; item.lengthSeconds = 300; item.addedAt = when; item.profileId = "p"; item.origin = "youtube"
                    let group = Legacy.ChannelGroup(); group.groupId = "g1"; group.name = "News"; group.channelIds = ["UCa", "UCb"]; group.createdAt = when; group.profileId = "p"
                    let profile = Legacy.Profile(); profile.profileId = "p"; profile.name = "Sam"; profile.colorIndex = 3; profile.createdAt = when; profile.photo = Data([1, 2, 3])
                    let sitting = Legacy.WatchSession(); sitting.sessionId = "s1"; sitting.profileId = "p"; sitting.videoId = "oldvideo001"; sitting.title = "T"; sitting.channelId = "UCold"; sitting.channelName = "Old"; sitting.startedAt = when; sitting.seconds = 90; sitting.skippedSeconds = 4; sitting.lengthSeconds = 300; sitting.source = "estimated"; sitting.kind = "video"
                    let note = Legacy.RecapNote(); note.noteId = "n1"; note.profileId = "p"; note.periodId = "2026-11"; note.fingerprint = "f"; note.payload = Data("{}".utf8); note.writtenAt = when
                    let old: [any PersistentModel] = [sub, rec, set, list, item, group, profile, sitting, note]
                    old.forEach { ctx.insert($0) }
                    // Another device already moved this video's history, from an earlier viewing: the later one wins.
                    let moved = WatchRecord(videoId: "oldvideo001", title: "T", author: "A", channelId: "UCold", lengthSeconds: 300, position: 10, lastWatched: when - 100)
                    moved.profileId = "p"
                    ctx.insert(moved)
                    try ctx.save()
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = .sortedKeys
                    func json<T: Encodable>(_ value: T) -> String { String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self) }
                    func before<L: LegacyRecord>(_ type: L.Type) -> [String] { ((try? ctx.fetch(FetchDescriptor<L>())) ?? []).map { json($0.sealed) } }
                    func after<L: LegacyRecord>(_ type: L.Type) -> [String] { ((try? ctx.fetch(FetchDescriptor<L.Sealed>())) ?? []).map { json($0.backup) } }
                    func oldCount<L: LegacyRecord>(of type: L.Type, in ctx: ModelContext) throws -> Int { try ctx.fetchCount(FetchDescriptor<L>()) }
                    let expected = Legacy.models.map { before($0) }
                    let movedCount = Legacy.seal(in: ctx)
                    expect("old records all moved, unchanged", ["\(movedCount) moved"] + Legacy.models.map { after($0).joined() },
                           ["9 moved"] + expected.map { $0.joined() })
                    expect("no old records left", try Legacy.models.map { try oldCount(of: $0, in: ctx) }, Array(repeating: 0, count: 9))
                    expect("moving again finds nothing", Legacy.seal(in: ctx), 0)
                }

                // History by day: a video watched on two days is under both, and one day can go on its own.
                let dayOne = Calendar.current.startOfDay(for: .now.addingTimeInterval(-3 * 86_400)), dayTwo = Calendar.current.startOfDay(for: .now.addingTimeInterval(-86_400))
                for (at, seconds) in [(dayOne.addingTimeInterval(3_600), 120.0), (dayOne.addingTimeInterval(7_200), 180.0), (dayTwo.addingTimeInterval(3_600), 240.0)] {
                    let sitting = WatchSession(videoId: "histday0001", title: "Twice", channelId: nil, channelName: nil, startedAt: at, seconds: seconds, lengthSeconds: 600)
                    sitting.profileId = profile
                    context.insert(sitting)
                }
                try context.save()
                let twice = await library.historyDays(profile: profile)["histday0001"] ?? []
                expect("history: each day it was watched, with that day's time", twice.map { "\($0.day == dayTwo ? "two" : "one") \(Int($0.seconds))" }, ["two 240", "one 300"])
                WatchLog.forget(videoId: "histday0001", days: [dayTwo], in: context)
                try context.save()
                expect("history: one day removed, the other stays", (await library.historyDays(profile: profile)["histday0001"] ?? []).map { Int($0.seconds) }, [300])
                WatchLog.forget(videoId: "histday0001", days: [dayOne], in: context)
                try context.save()
                var signals = TasteSignals.Store()
                signals.signs = [TasteSignals.Sign(act: .rewound, videoId: "histday0001", text: "Twice", at: dayOne.addingTimeInterval(4_000)),
                                 TasteSignals.Sign(act: .shared, videoId: "histday0001", text: "Twice", at: dayTwo.addingTimeInterval(4_000)),
                                 TasteSignals.Sign(act: .shared, videoId: "another0001", text: "Other", at: dayTwo.addingTimeInterval(4_000))]
                signals.forgotten = [TasteSignals.Forgotten(videoId: "histday0001", from: dayTwo, to: dayTwo.addingTimeInterval(86_400))]
                signals.dropForgotten()
                expect("history: that day's signs go with it, no others", signals.signs.map(\.act.rawValue), ["rewound", "shared"])
                let kept = try JSONDecoder().decode(TasteSignals.Store.self, from: JSONEncoder().encode(signals))
                expect("history: what was forgotten is kept, for the other devices", kept.forgotten.count, 1)

                WatchLog.leave(["leftopen01"])
                expect("history: a video taken out while still open isn't put back until more of it is watched",
                       [WatchLog.maySave("leftopen01", at: 300), WatchLog.maySave("leftopen01", at: 305), WatchLog.maySave("leftopen01", at: 330), WatchLog.maySave("leftopen01", at: 331), WatchLog.maySave("other000001", at: 5)],
                       [false, false, true, true, true])
                // What's told of a save: where a video was left is not a change to the library's shape; anything added,
                // removed or renamed is.
                var shaped = 0, any = 0
                let shapeWatch = NotificationCenter.libraryShapeChanged.sink { shaped += 1 }
                let anyWatch = NotificationCenter.libraryChanged.sink { any += 1 }
                func settle() async { try? await Task.sleep(for: .milliseconds(150)) }
                let moving = WatchRecord(videoId: "shapecheck1", title: "Shape", author: nil, channelId: nil, lengthSeconds: 600, position: 10, lastWatched: .now)
                context.insert(moving)
                try context.save()
                await settle()
                let afterInsert = (shaped, any)
                moving.position = 200
                try context.save()
                await settle()
                let afterMove = (shaped, any)
                let renamed = context.watchLater()
                renamed.updatedAt = .now
                try context.save()
                await settle()
                expect("saves: a place moved on isn't a change of shape; an insert or an edit elsewhere is",
                       [afterInsert.0 >= 1, afterMove.0 == afterInsert.0, afterMove.1 > afterInsert.1, shaped > afterMove.0], [true, true, true, true])
                shapeWatch.cancel(); anyWatch.cancel()
                context.delete(moving)
                try context.save()

                // Recap: what counts as finished, and how much of the watching was in KoTube.
                let doneBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let doneLibrary = LibraryMaintenance(modelContainer: doneBox)
                let doneDay = Calendar.current.date(from: DateComponents(year: 2018, month: 3, day: 6, hour: 12)) ?? .now
                @MainActor func sat(_ id: String, _ seconds: Double, of length: Int?, after hours: Double = 0, source: String = WatchSession.measured) {
                    let session = WatchSession(videoId: id, title: id, channelId: "UCdone", channelName: "Done", startedAt: doneDay.addingTimeInterval(hours * 3600),
                                               seconds: seconds, lengthSeconds: length, source: source)
                    session.profileId = profile
                    doneBox.mainContext.insert(session)
                }
                @MainActor func leftOff(_ id: String, at position: Double, of length: Int) {
                    let record = WatchRecord(videoId: id, title: id, author: "Done", channelId: "UCdone", lengthSeconds: length, position: position, lastWatched: doneDay)
                    record.profileId = profile
                    doneBox.mainContext.insert(record)
                }
                // Twice the speed to its end; skipped through to its end; given up on; and a long one over four sittings.
                sat("fastaaaaaaa", 600, of: 1200); leftOff("fastaaaaaaa", at: 1195, of: 1200)
                sat("skipaaaaaaa", 500, of: 1200); leftOff("skipaaaaaaa", at: 1200, of: 1200)
                sat("quitaaaaaaa", 300, of: 1200); leftOff("quitaaaaaaa", at: 300, of: 1200)
                for part in 0..<4 { sat("longaaaaaaa", 3500, of: 14_000, after: Double(part) * 24) }
                // From YouTube's history, which doesn't say how far: four videos.
                for index in 0..<4 { sat("imp\(index)aaaaaaa", 0, of: 900, after: 1, source: "takeout") }
                try doneBox.mainContext.save()
                let doneYear = await doneLibrary.recap(for: .year(2018), profile: profile)
                expect("recap: sped up and skipped through to the end is finished, and imports have no say", doneYear.finishRate, Optional(0.75))
                expect("recap: a long video over four sittings is one watch in KoTube's share", doneYear.appShare, 0.5)

                // Erased here, then another device that hadn't heard sends what it still has.
                let wipeProfile = "wipecheck"
                TasteSignals.remove("old subject", profile: wipeProfile)
                let stale = TasteSignals.load(wipeProfile)
                TasteSignals.erase(wipeProfile)
                expect("erased: a name taken out before it isn't brought back by another device", TasteSignals.merge(stale, profile: wipeProfile).removed.sorted(), [String]())
                TasteSignals.remove("new subject", profile: wipeProfile)
                expect("erased: one taken out since stays out", TasteSignals.merge(stale, profile: wipeProfile).removed.sorted(), ["new subject"])
                try? FileManager.default.removeItem(at: TasteProfile.folder.appending(path: "signals-\(wipeProfile).json"))
                TasteSignals.reread(wipeProfile)

                // History: made off the main thread, and the quick way round to the same list as the long one.
                let listBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let listLibrary = LibraryMaintenance(modelContainer: listBox)
                let listContext = ModelContext(listBox)
                let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: doneDay) ?? doneDay
                var listed: [WatchRecord] = []
                for index in 0..<40 {
                    let at = noon.addingTimeInterval(-Double(index) * 9 * 3600)
                    let record = WatchRecord(videoId: "row\(index)", title: index % 4 == 0 ? "Chess \(index)" : "Row \(index)", author: "Rows", channelId: nil, lengthSeconds: 600, position: 60, lastWatched: at)
                    record.profileId = profile
                    listContext.insert(record)
                    listed.append(record)
                    for earlier in 0..<(index % 3) {
                        let session = WatchSession(videoId: "row\(index)", title: "Row", channelId: nil, channelName: "Rows", startedAt: at.addingTimeInterval(-Double(earlier) * 2 * 86_400), seconds: 120, lengthSeconds: 600)
                        session.profileId = profile
                        listContext.insert(session)
                    }
                }
                // (Two devices' copies of one video: one row a day all the same.)
                let copy = WatchRecord(videoId: "row3", title: "Row 3", author: "Rows", channelId: nil, lengthSeconds: 600, position: 5, lastWatched: noon.addingTimeInterval(-40 * 3600))
                copy.profileId = profile
                listContext.insert(copy)
                try listContext.save()
                var quickList = await listLibrary.historyList(profile: profile)
                let rows = quickList.days.flatMap(\.entries)
                expect("history list: every video once as its latest, every row once, newest first",
                       [quickList.videoCount, Set(rows.map(\.id)).count - rows.count, zip(rows, rows.dropFirst()).filter { $0.at < $1.at }.count, quickList.days.filter { $0.entries.isEmpty }.count], [40, 0, 0, 0])
                // (Twelve records, two of them one video.)
                let opening = await listLibrary.historyStart(profile: profile, limit: 12)
                expect("history list: opened with its newest, the same rows the whole list begins with",
                       [opening.days.flatMap(\.entries) == Array(rows.prefix(opening.days.flatMap(\.entries).count)), opening.videoCount == 11, await listLibrary.historyStart(profile: profile) == quickList], [true, true, true])
                var agreed: [Bool] = []
                for index in [0, 17, 39, 5, 3, 17] {
                    let was = quickList
                    listed[index].lastWatched = noon.addingTimeInterval(Double(index) * 60 + 3600)
                    listed[index].position = 600
                    let sitting = WatchSession(videoId: "row\(index)", title: "Row", channelId: nil, channelName: "Rows", startedAt: noon.addingTimeInterval(Double(index) * 60 + 1800), seconds: 300, lengthSeconds: 600)
                    sitting.profileId = profile
                    listContext.insert(sitting)
                    try listContext.save()
                    let (videos, entries) = await listLibrary.historyEntries(changed: [listed[index].persistentModelID], profile: profile)
                    quickList.replace(videos, with: entries)
                    let whole = await listLibrary.historyList(profile: profile)
                    agreed.append(quickList == whole && quickList != was)
                }
                expect("history list: one video brought up to date gives the list reading it all does", agreed, Array(repeating: true, count: 6))
                expect("history list: searched by name", quickList.matching("chess").videoCount, 10)
                quickList.remove { $0.videoId == "row0" }
                expect("history list: rows taken out, and their video counted out", [quickList.videoCount, quickList.days.flatMap(\.entries).filter { $0.videoId == "row0" }.count], [39, 0])

                // iCloud check-up: which records can be told apart (a profile by its ID alone, empty for the main one).
                func iCloudKey(_ type: String, _ fields: [String], _ values: [String: String]) -> String { LibraryGuard.key(ofType: type, fields: fields) { values[$0] } ?? "unreadable" }
                expect("iCloud check-up: profiles are told apart, so one that's missing is sent again",
                       [iCloudKey("SealedProfile", ["profileId"], ["profileId": "kid"]), iCloudKey("SealedProfile", ["profileId"], ["profileId": ""]),
                        iCloudKey("SealedSubscription", ["profileId", "channelId"], ["profileId": "kid"]), iCloudKey("SealedSubscription", ["profileId", "channelId"], ["profileId": "", "channelId": "UC1"]),
                        iCloudKey("SealedGroupMember", ["profileId", "groupId", "channelId"], ["profileId": "", "channelId": "UC1"]),
                        iCloudKey("SealedGroupMember", ["profileId", "groupId", "channelId"], ["profileId": "", "groupId": "g"])],
                       ["kid", "", "unreadable", "/UC1", "unreadable", "/g/"])

                // Engine updates: when they're looked for, what's held against one, and when one is given up.
                let hour = 3600.0
                for check in try await efficiencyChecks(in: root) { expect(check.name, check.actual, check.wanted) }
                for check in await siriChecks() { expect(check.name, check.actual, check.wanted) }
                // A release from npm: one file of a gzipped archive.
                do {
                    func entry(_ name: String, _ body: Data, type: Character = "0", prefix: String = "") -> Data {
                        var header = Data(count: 512)
                        func put(_ text: String, at: Int) { header.replaceSubrange(at..<at + text.utf8.count, with: Data(text.utf8)) }
                        put(name, at: 0); put(String(format: "%011o", body.count), at: 124); put(String(type), at: 156); put(prefix, at: 345)
                        return header + body + Data(count: (512 - body.count % 512) % 512)
                    }
                    func packed(_ tar: Data, name: Bool = false) -> Data {
                        let deflated = ((try? (tar as NSData).compressed(using: .zlib)) ?? NSData()) as Data
                        return Data([0x1f, 0x8b, 8, name ? 8 : 0, 0, 0, 0, 0, 0, 3]) + (name ? Data("release.tar".utf8) + [0] : Data()) + deflated + Data(count: 8)
                    }
                    let wanted = Data((0..<200_003).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ $0 >> 7) }), other = Data(repeating: 7, count: 300_001), done = Data(count: 1024)
                    let long = "package/" + String(repeating: "deep/", count: 30) + "file.js"
                    let pax = Data("\(long.utf8.count + 9) path=\(long)\n".utf8)
                    func taken(_ name: String, _ archive: Data) -> Data? { (try? EngineLibrary.file(named: name, in: archive)) ?? nil }
                    let release = packed(entry("package/a.js", other) + entry("package/b.js", wanted) + entry("package/c.js", other) + done, name: true)
                    expect("engine: the one file wanted comes whole out of a release", [taken("package/b.js", release) == wanted, taken("package/none.js", release) == nil,
                           taken("b.js", Data([1, 2, 3]) + release) == nil, taken("package/b.js", (Data([1, 2, 3]) + release).dropFirst(3)) == wanted], [true, true, true, true])
                    expect("engine: long names in a release, kept either way", [taken(long, packed(entry("././@LongLink", Data(long.utf8), type: "L") + entry("short", wanted) + done)) == wanted,
                           taken(long, packed(entry("PaxHeader", pax, type: "x") + entry("short", wanted) + done)) == wanted, taken("package/lib/b.js", packed(entry("b.js", wanted, prefix: "package/lib") + done)) == wanted], [true, true, true])
                    expect("engine: a damaged or cut-off release gives nothing", [taken("package/b.js", Data(release.prefix(release.count / 3))) == nil, taken("package/b.js", Data("not an archive at all".utf8)) == nil,
                           taken("package/b.js", packed(entry("package/b.js", wanted).prefix(90_000))) == nil], [true, true, true])
                }
                expect("engine: updates wait for Wi-Fi for a week, and for Low Data Mode to end",
                       [EngineUpdater.isDue(since: 13 * hour, wanted: 0, isMobile: false, isLowData: false), EngineUpdater.isDue(since: 2 * hour, wanted: 0, isMobile: false, isLowData: false),
                        EngineUpdater.isDue(since: nil, wanted: 0, isMobile: false, isLowData: false), EngineUpdater.isDue(since: 13 * hour, wanted: 900 * hour, isMobile: true, isLowData: false),
                        EngineUpdater.isDue(since: 200 * hour, wanted: 0, isMobile: true, isLowData: false), EngineUpdater.isDue(since: nil, wanted: 1 * hour, isMobile: true, isLowData: false),
                        EngineUpdater.isDue(since: nil, wanted: 200 * hour, isMobile: true, isLowData: false), EngineUpdater.isDue(since: 900 * hour, wanted: 900 * hour, isMobile: false, isLowData: true)],
                       [true, false, true, false, true, false, true, false])
                func cannot(_ parts: String...) -> [EngineSelfTest.Failure] { parts.map { EngineSelfTest.Failure(part: $0, why: "x") } }
                expect("engine: only what the version before can still do is held against a newer one",
                       [EngineSelfTest.broken(by: cannot("comments", "playlist"), before: cannot("comments")).map(\.part), EngineSelfTest.broken(by: cannot("comments"), before: cannot("comments", "channel")).map(\.part),
                        EngineSelfTest.broken(by: cannot("comments"), before: cannot("search")).map(\.part), EngineSelfTest.broken(by: cannot("playback"), before: []).map(\.part)],
                       [["playlist"], [], [], ["playback"]])
                var health = EngineHealth.Tally()
                for _ in 0..<3 { health.failed("comments") }
                let threeFailed = health.looksBroken
                health.worked("comments")
                for part in ["comments", "video", "channel", "comments", "video", "comments"] { health.failed(part) }
                let mixedFailed = health.looksBroken
                health.failed("comments")
                expect("engine: the same part failing four times in a row looks broken, a mix of failures doesn't", [threeFailed, mixedFailed, health.looksBroken], [false, false, true])

                expect("engine: what's wrong with one video, an old list or this connection isn't held against it",
                       ["This video is private", "Video unavailable", "This video has been removed by the uploader", "Join this channel to get access to members-only content",
                        "This list has expired. Reload the page.", "Sign in to confirm you're not a bot", "undefined is not an object", "No playable streams"]
                           .map { EngineHealth.isEngines(YouTubeEngine.EngineError.js($0)) }, [false, false, false, false, false, false, true, true])

                // The system log: no addresses, no videos, no names.
                expect("log: addresses and videos' IDs left out",
                       Log.clean("hls: This video is unavailable (dQw4w9WgXcQ) at https://rr1.example.com/videoplayback?id=abc&ip=1.2.3.4 Unavailable read-timeout, 403"),
                       "hls: This video is unavailable ((video)) at (address) Unavailable read-timeout, 403")
                let webRefusal = NSError(domain: NSURLErrorDomain, code: -1001, userInfo: [NSLocalizedDescriptionKey: "secret title", NSURLErrorFailingURLErrorKey: "https://example.com/secret"])
                expect("log: an error by its kind and number, not its words", [webRefusal.logged, "\(YouTubeEngine.EngineError.js("secret title").logged.contains("secret"))", "\(URLError(.timedOut).logged.contains("-1001"))"],
                       ["NSURLErrorDomain -1001", "false", "true"])

                // Shazam: a song it couldn't name isn't listened to again at the next launch.
                let unheard = "unheard0001"
                await AppleMusic.shared.couldNotName(unheard)
                expect("Shazam: not asked again for a while about a song it couldn't name",
                       [await AppleMusic.shared.wasUnnamed(unheard), await AppleMusic.shared.wasUnnamed("other000001"), await AppleMusic.shared.wasUnnamed(unheard, now: .now.addingTimeInterval(70 * 86_400))], [true, false, false])
                await AppleMusic.shared.forgetAll()
                expect("Shazam: forgotten with Clear History", await AppleMusic.shared.wasUnnamed(unheard), false)

                // More like this, taken back: gone, and not brought back by another device that still has it.
                let sayProfile = "saycheck"
                let askedVideo = VideoSummary(id: "saycheck001", title: "Asked", author: "Someone", channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)
                TasteSignals.say(more: true, askedVideo, profile: sayProfile)
                var theirWords = TasteSignals.load(sayProfile)
                TasteSignals.unsay("saycheck001", profile: sayProfile)
                let afterUnsay = TasteSignals.merge(theirWords, profile: sayProfile).said.map(\.videoId)
                theirWords.said = [TasteSignals.Said(videoId: "saycheck001", title: "Asked", author: nil, channelId: nil, more: false, at: .now.addingTimeInterval(60))]
                let saidAgain = TasteSignals.merge(theirWords, profile: sayProfile).said.map(\.more)
                expect("more like this: taken back stays taken back; said again later, it stands", ["\(afterUnsay)", "\(saidAgain)"], ["[]", "[false]"])
                TasteSignals.erase(sayProfile)

                // A square cover between plain bars is cut out of them; a picture without bars isn't touched.
                func picture(bars: Int, barShade: UInt8) -> CGImage? {
                    let width = 320, height = 180
                    var bytes = [UInt8](repeating: 0, count: width * height)
                    var seed: UInt32 = 7
                    for y in 0..<height { for x in 0..<width {
                        seed = seed &* 1_664_525 &+ 1_013_904_223
                        bytes[y * width + x] = x < bars || x >= width - bars ? barShade : UInt8(truncatingIfNeeded: seed >> 24)
                    } }
                    guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
                    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                }
                // A wide picture with black bars above and below (YouTube's 4:3 thumbnails).
                func letterboxed() -> CGImage? {
                    let width = 480, height = 360
                    var bytes = [UInt8](repeating: 0, count: width * height)
                    var seed: UInt32 = 11
                    for y in 0..<height { for x in 0..<width {
                        seed = seed &* 1_664_525 &+ 1_013_904_223
                        bytes[y * width + x] = y < 45 || y >= height - 45 ? 0 : UInt8(truncatingIfNeeded: seed >> 24)
                    } }
                    guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
                    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                }
                let wideIn43 = letterboxed().flatMap(ImageCache.inside)
                expect("pictures: bars above and below are cut, leaving the wide picture",
                       ["\(Int(wideIn43?.minY ?? 0) >= 45 && Int(wideIn43?.minY ?? 0) <= 56)", "\(Int(wideIn43?.width ?? 0) == 480)", "\(Int(wideIn43?.height ?? 0) >= 250 && Int(wideIn43?.height ?? 0) <= 270)"],
                       ["true", "true", "true"])
                let squareInWide = picture(bars: 70, barShade: 120).flatMap(ImageCache.inside)
                expect("pictures: a square cover's bars are found and cut; a picture without them is left whole",
                       ["\(Int(squareInWide?.minX ?? 0) >= 70 && Int(squareInWide?.minX ?? 0) <= 80)", "\(Int(squareInWide?.width ?? 0) >= 160 && Int(squareInWide?.width ?? 0) <= 180)",
                        "\(picture(bars: 0, barShade: 0).flatMap(ImageCache.inside) == nil)"], ["true", "true", "true"])

                for each in startingPlaces(in: context) { expect(each.name, each.found, each.wanted) }
                for each in await TogetherCheck.run(in: context) { expect(each.name, each.found, each.wanted) }
                for each in await MainActor.run(body: { playlistsAndAutoplay() }) { expect(each.name, each.found, each.wanted) }
                for each in await sharingPicture() { expect(each.name, each.found, each.wanted) }
                // A song starts over however it's come to. A talk doesn't.
                @MainActor func over(_ id: String, _ title: String, _ author: String) -> Bool { PlaybackSession.startsOver(id: id, title: title, channelId: nil, author: author, length: 215) }
                let before = over("turncheck01", "Hotel California", "Eagles - Topic")
                PlaybackSession.comesInTurn("turncheck01")
                let songInTurn = over("turncheck01", "Hotel California", "Eagles - Topic")
                PlaybackSession.comesInTurn("turncheck02")
                expect("songs: one starts over, opened by itself or come to in turn, and a talk doesn't", [before, songInTurn, over("turncheck02", "How I built a shed", "Shed Talk")], [true, true, false])

                // Marked as watched by hand: at its end, the rest of it counted once, and no longer started.
                let marked = WatchRecord(videoId: "markcheck01", title: "Marked", author: "Someone", channelId: "UCmark", lengthSeconds: 600, position: 150, lastWatched: .now.addingTimeInterval(-86_400))
                context.insert(marked)
                WatchLog.markWatched(marked, in: context)
                WatchLog.markWatched(marked, in: context)
                let markedSessions = try context.fetch(FetchDescriptor<WatchSession>(predicate: #Predicate { $0.videoId == "markcheck01" }))
                expect("marked as watched: finished, the rest counted once, and held against an open player",
                       ["\(marked.isFinished)", "\(marked.isInProgress)", "\(markedSessions.map(\.seconds))", "\(markedSessions.first?.watchedInKoTube == true)", "\(WatchLog.maySave("markcheck01", at: 150))"],
                       ["true", "false", "[450.0]", "true", "false"])
                markedSessions.forEach(context.delete)
                context.delete(marked)
                try context.save()

                // Backup and restore into an empty library, twice.
                expect("backup covers every model", LibraryBackup.coverageProblems(), [String]())
                let data = try await library.makeBackup()
                let restored = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let restoring = LibraryMaintenance(modelContainer: restored)
                let (restoredOnce, _) = try await restoring.restore(data)
                print(restoredOnce.summary.replacingOccurrences(of: "\n\n", with: " / "))
                // (What this copy of the app itself has learned is put beside it, as iCloud would want it.)
                try restored.mainContext.delete(model: RecapNote.self, where: #Predicate { $0.periodId.starts(with: "taste") })
                for model in LibraryStore.models {
                    expect("restored \(model)", try count(model, in: restored.mainContext), try count(model, in: context))
                }
                let (again, _) = try await restoring.restore(data)
                expect("restoring again adds nothing", again.added.map(\.count).reduce(0, +), 0)
                // One made by someone else, with an ID that's a way out of its folder and times no video has.
                if var file = try JSONSerialization.jsonObject(with: data) as? [String: Any], var sections = file["library"] as? [String: Any] {
                    let when = LibraryBackup.text(of: .now)
                    sections["playlistItems"] = ["../../MeTube", "badcheck001"].map { ["playlistId": "bad", "videoId": $0, "title": "", "lengthSeconds": Int.max, "addedAt": when, "profileId": ""] as [String: Any] }
                    sections["watchTime"] = ["..", "badcheck001"].map { ["sessionId": "bad-\($0)", "profileId": "", "videoId": $0, "title": "", "startedAt": when, "seconds": 1e30, "skippedSeconds": 1e30, "lengthSeconds": 600, "source": "app"] as [String: Any] }
                    file["library"] = sections
                    let other = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                    _ = try await LibraryMaintenance(modelContainer: other).restore(try JSONSerialization.data(withJSONObject: file))
                    let kept = try other.mainContext.fetch(FetchDescriptor<PlaylistItem>()), sat = try other.mainContext.fetch(FetchDescriptor<WatchSession>())
                    expect("a backup's strange IDs, lengths and times aren't taken as they come",
                           [kept.map(\.videoId).joined(), "\(kept.first?.lengthSeconds as Int?)", sat.map(\.videoId).joined(), "\(sat.first?.seconds ?? 0)"], ["badcheck001", "nil", "badcheck001", "604800.0"])
                }
                // What's learned: kept beside the library, in a profile of its own here.
                let learner = "backup-check-\(UUID().uuidString)"
                let noteId = "backupcheck\(Int.random(in: 1000...9999))"
                let liked = VideoSummary(id: noteId, title: "A video", author: "Alpha", channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)
                TasteSignals.say(more: true, liked, profile: learner)
                TasteSignals.remove("Chess", profile: learner)
                TastePassedOver.note("passedover1", profile: learner, now: .now)
                MixNames.restore(["Night Drive"], learner)
                MusicMixModel.restoreRemoved(["mixgone0001": .now], profile: learner)
                VideoNotes.add(VideoNote(kind: "explainer", topics: ["chess"], moods: ["funny"], energy: 1, seriousness: 1, isDark: false), for: noteId)
                TakeoutImporter.Snapshot(importedAt: .now, subscriptions: ["UCalpha"], playlists: [:]).save(profile: learner)
                let packed = try LibraryBackup.encoder().encode(LibraryBackup.Learned.current(profiles: [learner]))
                TasteSignals.erase(learner)
                TastePassedOver.erase(learner)
                MixNames.forget(learner)
                MusicMixModel.forgetRemoved(profile: learner)
                VideoNotes.forgetAll()
                // (As on a new device, where nothing was ever erased.)
                let fresh = TasteProfile.folder.appending(path: "signals-\(learner).json")
                try? FileManager.default.removeItem(at: fresh)
                TasteSignals.reread(learner)
                expect("learned: gone before it's restored", [TasteSignals.load(learner).said.count, TastePassedOver.everything(learner).count, VideoNotes.count], [0, 0, 0])
                let learned = try LibraryBackup.decoder().decode(LibraryBackup.Learned.self, from: packed)
                learned.restore()
                expect("learned: what was said and removed come back", [TasteSignals.load(learner).said.first?.videoId ?? "-", TasteSignals.load(learner).removed.first?.lowercased() ?? "-"], [noteId, "chess"])
                expect("learned: notes, passed over, mix names, the last import come back",
                       [VideoNotes.of(noteId)?.topics.first ?? "-", TastePassedOver.everything(learner).keys.first ?? "-", MixNames.used(learner).first ?? "-", learned.takeout[learner]?.subscriptions?.first ?? "-"], ["chess", "passedover1", "Night Drive", "UCalpha"])
                expect("learned: songs taken out of mixes come back", Array(MusicMixModel.removed(learner).keys), ["mixgone0001"])
                learned.restore()
                expect("learned: restoring again adds nothing", [TasteSignals.load(learner).said.count, MixNames.used(learner).count], [1, 1])
                // Erased here: a backup from before doesn't undo it.
                TasteSignals.erase(learner)
                learned.restore()
                expect("learned: what's erased stays erased", TasteSignals.load(learner).said.count, 0)
                // Both mixes on every device: the second taken only with the first it was made beside.
                let mixer = "mix-sync-check-\(UUID().uuidString)"
                let syncSong = VideoSummary(id: "mixsong0001", title: "A syncSong", author: "Ann", channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)
                let syncedFirst = MusicMix(title: "Calm Evening", reason: "", artists: "Ann", tracks: [syncSong], part: "evening", built: Date(timeIntervalSinceReferenceDate: 820_000_000.123456))
                var syncedSecond = MusicMix(title: "Lively Evening", reason: "", artists: "Ann", tracks: [syncSong], part: "evening", angle: "mood")
                syncedSecond.beside = syncedFirst.built
                await library.publishOtherMix(syncedSecond, profile: mixer)
                var laterFirst = syncedFirst
                laterFirst.built = syncedFirst.built.addingTimeInterval(60)
                let pairedOther = await library.syncedOtherMix(beside: syncedFirst, profile: mixer)
                let strayOther = await library.syncedOtherMix(beside: laterFirst, profile: mixer)
                expect("mix sync: the second comes with its own first, not another", [pairedOther?.title ?? "-", strayOther?.title ?? "-"], ["Lively Evening", "-"])
                // Songs taken out on one device and another: the later date of each, and old ones let go.
                let earlier = Date.now.addingTimeInterval(-3600), later = Date.now.addingTimeInterval(-60)
                _ = await library.syncMixRemoved(["gone1": earlier, "old1": .now.addingTimeInterval(-40 * 86_400)], profile: mixer)
                let mergedRemoved = await library.syncMixRemoved(["gone1": later, "gone2": later], profile: mixer)
                expect("mix sync: songs taken out anywhere are left out everywhere", mergedRemoved.keys.sorted(), ["gone1", "gone2"])
                expect("mix sync: the later of two dates", mergedRemoved["gone1"] == later, true)
                await library.eraseTaste(profile: mixer)
                // What was checked goes to the other devices, comes back from them, and is in backups.
                let checker = "cloud-check-\(UUID().uuidString)", checkedId = "cloudcheck\(Int.random(in: 1000...9999))"
                CloudChecks.add([checkedId: .init(work: "garry's mod", core: ["garry's mod"], backdrop: [], framing: .joke)],
                                verdicts: [.init(link: CloudCheck.Link(narrower: "prop hunt", broader: "garry's mod"), holds: true)], era: CloudChecks.era)
                // An answer to a question asked before a forgetting isn't kept; a video with nothing that held up is counted as tried.
                let askedBefore = CloudChecks.era
                CloudChecks.add([:], asked: ["triedonce"], era: askedBefore)
                CloudChecks.add([:], asked: ["triedonce"], era: askedBefore)
                expect("cloud check: asked twice with nothing that held up, given up on", CloudChecks.kept.isGivenUp("triedonce"), true)
                let packedChecks = CloudChecks.packed()
                await library.syncChecks(profile: checker, ids: [checkedId], subjects: ["prop hunt", "garry's mod"])
                CloudChecks.forgetAll()
                expect("cloud check: forgotten here", CloudChecks.of(checkedId) == nil, true)
                CloudChecks.add(["late": .init(work: nil, core: ["chess"], backdrop: [], framing: .plain)], era: askedBefore)
                expect("cloud check: an answer still on its way when history is cleared isn't kept", CloudChecks.of("late") == nil, true)
                await library.syncChecks(profile: checker, ids: [checkedId], subjects: ["prop hunt", "garry's mod"])
                expect("cloud check: back from iCloud, the video and the link", [CloudChecks.of(checkedId)?.work ?? "-", CloudChecks.kept.confirmed["prop hunt"] ?? "-"], ["garry's mod", "garry's mod"])
                CloudChecks.forgetAll()
                let fromBackup = packedChecks.flatMap(CloudChecks.unpack)
                if let fromBackup { CloudChecks.learn(fromBackup) }
                expect("cloud check: back from a backup", CloudChecks.of(checkedId)?.framing.rawValue ?? "-", "joke")
                CloudChecks.forgetAll()
                await library.eraseTaste(profile: checker)
                for name in ["signals-\(learner).json", "passed-\(learner).json"] { try? FileManager.default.removeItem(at: TasteProfile.folder.appending(path: name)) }
                TasteSignals.reread(learner)
                MixNames.forget(learner)
                MusicMixModel.forgetRemoved(profile: learner)
                let old = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"learned\"", with: "\"unknownLater\"")
                expect("a backup from before any of that still restores", (try? LibraryBackup.decoder().decode(LibraryBackup.self, from: Data(old.utf8)))?.learned == nil, true)
                // Every choice made in Settings.
                let choices = [PlaybackPreferences.qualityKey, PlaybackPreferences.speedKey, PlaybackPreferences.sponsorBlockKey, PlaybackPreferences.backgroundKey,
                               PlaybackPreferences.miniPlayerKey, PlaybackPreferences.showShortsKey, PlaybackPreferences.appearanceKey, PlaybackPreferences.showDislikesKey,
                               PlaybackPreferences.deArrowKey, HeroPicture.stillKey, AppleMusic.enabledKey, WatchLog.enabledKey, RecapSoundtrack.enabledKey,
                               AppleIntelligence.enabledKey, DataSaver.key, DownloadShrinker.enabledKey, UploadNotifier.allChannelsKeyForProfile, "notify.urgent",
                               TasteProfile.enabledKey, PrivateCloud.enabledKey, AppleMusicLibrary.enabledKey, EncryptedDNS.providerKey, "autoplay", "downloads.autoTidy",
                               "pickForMe.minutes", "feed.hideWatched", "home.topPicks", "home.continueWatching", "home.continueListening"]
                expect("every setting is backed up", choices.filter { !LibraryBackup.isBackedUpSetting($0) }, [String]())
                expect("a device's own state isn't", ["playback.volume", "recap.window.corner", "taste.trail", "profile.current", "whatsNew.seenVersion", UploadNotifier.thisDeviceKey].filter(LibraryBackup.isBackedUpSetting), [String]())
                // The feed: a channel that couldn't be reached keeps its videos, and one unsubscribed from goes.
                func upload(_ id: String, _ channel: String, _ day: Double) -> VideoSummary {
                    VideoSummary(id: id, title: id, author: channel, channelId: channel, duration: nil, thumbnail: nil, views: nil, published: nil,
                                 publishedDate: Date(timeIntervalSince1970: day * 86_400))
                }
                let feedBefore = [upload("a1", "A", 3), upload("b1", "B", 2), upload("c1", "C", 1)]
                expect("feed: an unreachable channel keeps its videos",
                       FeedModel.merged(fetched: [upload("a2", "A", 4)], old: feedBefore, asked: ["A", "B"], retrying: false).map(\.id), ["a2", "b1"])
                expect("feed: asking only the failed ones leaves the rest",
                       FeedModel.merged(fetched: [upload("b2", "B", 5)], old: feedBefore, asked: ["B"], retrying: true).map(\.id), ["b2", "a1", "c1"])
                // Times in any script's digits.
                expect("times: in Persian and Hindi digits", [RichText.seconds(in: "۲:۱۵"), RichText.seconds(in: "१:०२:०३"), RichText.seconds(in: "2:15"), RichText.seconds(in: "x:1")],
                       [135, 3723, 135, nil])
                expect("initials: an @handle's first letter", ["@someone", "Alpha", "_9lives", "@", ""].map(InitialCircle.initial), ["S", "A", "9", "@", ""])
                #if !os(tvOS)
                // Saved comments: replies under the wrong comment go, and so do the names that would fetch them.
                func comment(_ id: String, token: String? = nil) -> Comment {
                    Comment(id: id, author: "@a", authorId: nil, avatar: nil, text: id, published: nil, likes: nil, replies: "2", isPinned: false, isOwner: false, repliesToken: token)
                }
                let tidy = SavedComments(comments: [comment("one", token: "r1"), comment("two", token: "r2")], count: nil,
                                         replies: ["one": [comment("one.x"), comment("two.y")], "two": [comment("one.z")]], savedAt: .now).cleaned
                expect("saved comments: only a comment's own replies", [tidy.replies["one"]?.map(\.id), tidy.replies["two"]?.map(\.id)], [["one.x"], nil])
                expect("saved comments: nothing that only worked then", tidy.comments.compactMap(\.repliesToken), [String]())
                // Upload alerts: a video opened on any device has been seen.
                let alerts = ModelContext(try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
                alerts.insert(WatchRecord(videoId: "seen1", title: "", author: nil, channelId: nil, lengthSeconds: nil))
                try alerts.save()
                let opened = await LibraryMaintenance(modelContainer: alerts.container).opened(among: ["seen1", "new1"], profile: Profiles.currentId)
                expect("alerts: opened videos are known", opened, ["seen1"])
                #endif
                // Moving a video in a playlist by its menu.
                let reordered = ModelContext(try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
                let orderList = Playlist(name: "Order")
                reordered.insert(orderList)
                for (offset, id) in ["p1", "p2", "p3", "p4"].enumerated() {
                    let item = PlaylistItem(playlistId: orderList.playlistId, video: upload(id, "A", 1), lengthSeconds: nil)
                    item.addedAt = Date(timeIntervalSince1970: 1_000 - Double(offset))
                    reordered.insert(item)
                }
                try reordered.save()
                var orders: [[String]] = []
                func noted() { orders.append(reordered.items(in: orderList.playlistId).map(\.videoId)) }
                reordered.move("p3", in: orderList.playlistId, by: nil); noted()
                reordered.move("p3", in: orderList.playlistId, by: 1); noted()
                reordered.move("p4", in: orderList.playlistId, by: 5); noted()
                expect("playlist: to the top, later, and no further than the end", orders,
                       [["p3", "p1", "p2", "p4"], ["p1", "p3", "p2", "p4"], ["p1", "p3", "p2", "p4"]])
                let unnamed = Profile(profileId: "", name: Profiles.mainDefaultName, colorIndex: 0)
                let jo = Profile(profileId: "", name: "Jo", colorIndex: 3)
                expect("a new device's profile takes the backup's name", [unnamed.merge(jo.backup), unnamed.name == "Jo", jo.merge(unnamed.backup)], [true, true, false])
                expect("not a backup is refused", (try? await restoring.restore(Data("{}".utf8))) == nil, true)
                #if os(macOS)
                // FreeTube: a made-up folder (history alone, as for someone who never subscribed there),
                // into its own in-memory library; importing again adds nothing.
                let tube = root.appending(path: "freetube")
                try? FileManager.default.removeItem(at: tube)  // (a run before this one leaves its files)
                try write(tube, "history.db", """
                    {"videoId":"ft1aaaaaaaa","title":"One","author":"Alpha","authorId":"UCalpha","lengthSeconds":600,"watchProgress":300,"timeWatched":1700000000000,"_id":"a"}
                    {"videoId":"ft2aaaaaaaa","title":"Two","author":"Beta","authorId":"UCbeta","lengthSeconds":120,"watchProgress":120,"timeWatched":1700086400000,"_id":"b"}
                    {"videoId":"ft1aaaaaaaa","title":"One","author":"Alpha","authorId":"UCalpha","lengthSeconds":600,"watchProgress":450,"timeWatched":1700090000000,"_id":"a"}
                    {"$$deleted":true,"_id":"b"}

                    """)
                let tubeContainer = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let tubeOnce = try FreeTubeImporter.run(into: tubeContainer.mainContext, from: tube)
                let tubeRecords = try tubeContainer.mainContext.fetch(FetchDescriptor<WatchRecord>())
                expect("FreeTube: history without subscriptions, later lines win, deleted ones go",
                       ["\(tubeOnce.historyAdded)", tubeRecords.first?.videoId ?? "-", "\(Int(tubeRecords.first?.position ?? 0))"], ["1", "ft1aaaaaaaa", "450"])
                let tubeTwice = try FreeTubeImporter.run(into: tubeContainer.mainContext, from: tube)
                expect("FreeTube: importing again adds nothing", [tubeTwice.historyAdded, tubeTwice.historyUpdated, try tubeContainer.mainContext.fetchCount(FetchDescriptor<WatchSession>())], [0, 0, 1])
                try write(tube, "profiles.db", "{\"_id\":\"allChannels\",\"subscriptions\":[{\"id\":\"UCalpha\",\"name\":\"Alpha\"}]}\n")
                let onlyHistory = try FreeTubeImporter.run(into: tubeContainer.mainContext, from: tube, historyOnly: true)
                let withSubscriptions = try FreeTubeImporter.run(into: tubeContainer.mainContext, from: tube)
                expect("FreeTube: history only leaves subscriptions out", [onlyHistory.subscriptionsAdded, withSubscriptions.subscriptionsAdded], [0, 1])
                expect("FreeTube: an empty folder is refused", (try? FreeTubeImporter.run(into: tubeContainer.mainContext, from: root.appending(path: "nothing-here"))) == nil, true)
                // (`--freetube <folder>`: the same with a real FreeTube folder, counts only.)
                let args = CommandLine.arguments
                if let at = args.firstIndex(of: "--freetube"), at + 1 < args.count {
                    let real = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                    let found = try FreeTubeImporter.run(into: real.mainContext, from: URL(fileURLWithPath: args[at + 1], isDirectory: true))
                    let again = try FreeTubeImporter.run(into: real.mainContext, from: URL(fileURLWithPath: args[at + 1], isDirectory: true))
                    print("FreeTube folder: \(found.summary)  Again: \(again.historyAdded) history, \(again.subscriptionsAdded) subscriptions, \(again.playlistVideosAdded) playlist videos added.")
                }
                #endif

                // Channel speeds reset: bells stay, on records with a speed and without.
                let channels = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let bells = channels.mainContext
                for (id, speed, rings) in [("UCfast", 1.5, false), ("UCfastbell", 2.0, true), ("UCbell", 1.0, true)] {
                    let settings = ChannelSettings(channelId: id, speed: speed)
                    settings.notifies = rings
                    bells.insert(settings)
                }
                try bells.save()
                bells.resetChannelSpeeds()
                expect("resetting channel speeds keeps every bell",
                       try bells.fetch(FetchDescriptor<ChannelSettings>()).map { "\($0.channelId) \($0.speed) \($0.notifies)" }.sorted(),
                       ["UCbell 1.0 true", "UCfastbell 1.0 true"])

                // Songs on Home: one started on another device (in History, not yet in the log), and a cover
                // YouTube files under Entertainment, are songs; an ordinary video is neither.
                let home = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                for (id, title) in [("coverelse00", "サラマンダー - Somebody（Cover） / Alpha"), ("coverhere00", "A Song (Cover)"), ("chessvideo0", "A Long Game of Chess")] {
                    home.mainContext.insert(WatchRecord(videoId: id, title: title, author: "Alpha", channelId: "UC\(id)", lengthSeconds: 156, position: 78))
                }
                home.mainContext.insert(WatchSession(videoId: "coverhere00", title: "A Song (Cover)", channelId: "UCcoverhere00", channelName: "Alpha", startedAt: .now, seconds: 78, lengthSeconds: 156))
                try home.mainContext.save()
                let sorter = LibraryMaintenance(modelContainer: home)
                let onHome = ["coverelse00", "coverhere00", "chessvideo0"]
                expect("songs are told from videos before their log arrives, whatever YouTube files them under",
                       await sorter.musicVideos(among: onHome, learned: ["coverhere00": "yt:Entertainment", "chessvideo0": "yt:Gaming"], profile: profile).sorted(),
                       ["coverelse00", "coverhere00"])
                expect("the widgets' Continue Watching has no songs", await sorter.widgetLists(profile: profile).continuing.map(\.summary.id), ["chessvideo0"])

                // Links to a moment in a video.
                let momentLinks = ["https://youtu.be/dQw4w9WgXcQ?t=90", "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=1m30s", "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=1h2m3s",
                                   "https://www.youtube.com/embed/dQw4w9WgXcQ?start=45", "https://youtu.be/dQw4w9WgXcQ#t=12", "https://youtu.be/dQw4w9WgXcQ", "https://youtu.be/dQw4w9WgXcQ?t=soon", "https://youtu.be/dQw4w9WgXcQ?t=0"]
                expect("links: the moment one starts at", momentLinks.map { Int(DeepLink.startTime(in: $0) ?? -1) }, [90, 90, 3723, 45, 12, -1, -1, -1])
                let momentLink = DeepLink.video(id: "dQw4w9WgXcQ", title: "A title", at: 90)
                expect("links: the moment survives KoTube's own link", DeepLink(url: momentLink.url) == momentLink, true)

                // Play Just This, and Audio Only going on only to what follows.
                let aloneQueue = PlayQueue()
                let aloneVideos = (0..<3).map { VideoSummary(id: "alone\($0)", title: "\($0)", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil) }
                aloneQueue.play(list: "alonelist", name: "List", videos: aloneVideos)
                aloneQueue.opening("alone1")
                aloneQueue.openAlone("alone1", playing: "alone1")
                expect("play just this: on the video playing, the playlist stops there at once", aloneQueue.list == nil, true)
                aloneQueue.play(list: "alonelist", name: "List", videos: aloneVideos)
                aloneQueue.openAlone("alone2", playing: "alone1")
                aloneQueue.opening("alone0")
                aloneQueue.opening("alone2")
                expect("play just this: forgotten once another video is opened instead", aloneQueue.list?.videos.count ?? 0, 3)
                aloneQueue.opening("alone1")
                expect("audio only: a video from elsewhere isn't one of the playlist's", [aloneQueue.isInList("alone2"), aloneQueue.isInList("elsewhere")], [true, false])

                // The search on every page: what's found, in what order, and what Return does.
                for check in FinderCheck.results() { expect(check.name, check.actual, check.wanted) }
                await FinderCheck.library(context, expect: { expect($0, $1, $2) })

                // Up Next, dragged: a video lands just before the one it's dropped on, wherever it came from.
                let dragged = ["A", "B", "C", "D"].map { VideoSummary(id: $0, title: $0, author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil) }
                @MainActor func afterDrop(_ id: String, on target: String) -> String {
                    let queue = PlayQueue()
                    queue.dropInUpNext(id, on: target, playing: "now", shown: dragged)
                    return queue.upNext(for: "now", lineup: dragged).map(\.id).joined()
                }
                let drops: [String] = [afterDrop("A", on: "C"), afterDrop("D", on: "B"), afterDrop("A", on: "B"), afterDrop("B", on: "B")]
                expect("up next: dragged down or up, it lands where the line shows", drops, ["BACD", "ADBC", "ABCD", "ABCD"])

                // Downloads played as a list aren't one of the library's playlists.
                let offlineQueue = PlayQueue()
                offlineQueue.play(list: "downloads.music", name: "Downloaded Music", videos: dragged)
                offlineQueue.followLibrary { _ in ("Playlist", []) }
                expect("downloads played as a list: something saved to the library leaves the list alone", [offlineQueue.list?.name ?? "-", "\(offlineQueue.list?.videos.count ?? 0)"], ["Downloaded Music", "4"])
                offlineQueue.play(list: "p", name: "Mix", videos: dragged)
                offlineQueue.followLibrary { _ in ("Playlist", []) }
                expect("a playlist deleted while it plays: the list ends", offlineQueue.list == nil, true)

                // Part of a playlist (Watch Later's dial): the rest of it stays out, whatever is saved as it plays.
                let partQueue = PlayQueue(), wholeList = dragged
                partQueue.play(list: "p", name: "Later", videos: [wholeList[0], wholeList[2]], isPart: true)
                partQueue.opening(wholeList[0].id)
                partQueue.followLibrary { _ in ("Later", wholeList) }
                let partKept = partQueue.list?.videos.map(\.id).joined() ?? "-"
                partQueue.setShuffled(true, current: "A", inOrder: wholeList)
                partQueue.followLibrary { _ in ("Later", wholeList) }
                let partShuffled = "\(partQueue.list?.videos.count ?? 0)"
                partQueue.setShuffled(false, current: "A", inOrder: wholeList)
                let partBack = partQueue.list?.videos.map(\.id).joined() ?? "-"
                partQueue.followLibrary { _ in ("Later", [wholeList[0], wholeList[1]]) }
                expect("part of a playlist: only what was chosen plays, less what's taken out", [partKept, partShuffled, partBack, partQueue.list?.videos.map(\.id).joined() ?? "-"], ["AC", "2", "AC", "A"])
                // Home's big first video: how much goes beside it, at each width.
                func beside(_ width: CGFloat, _ others: Int) -> String {
                    LeadLayout.Beside(width: width, minimum: 230, spacing: 22, others: others).map { "\(Int($0.lead)) \($0.columns)x\($0.rows)" } ?? "-"
                }
                expect("home's big video: rows beside it that fill its height, or a plain grid", [beside(600, 20), beside(760, 20), beside(1045, 20), beside(1300, 20), beside(1300, 4), beside(1045, 2)],
                       ["-", "369 1x3", "511 1x3", "506 2x3", "506 1x3", "-"])
                // Watch Later's strip: it ends where the page does, with nothing in it too thin to see.
                let strip = LaterStrip.widths([600, 300, 3, 2], room: 400, least: 24), crowded = LaterStrip.widths([1, 1, 1], room: 40, least: 24)
                expect("strip: as wide as the page, none too thin, in proportion", [strip.map { "\(Int($0.rounded()))" }.joined(separator: " "), "\(Int(strip.reduce(0, +).rounded()))", "\(crowded.count { $0 >= 24 })"], ["235 117 24 24", "400", "3"])
                // Apple TV's Up Next: what's queued, then the rest of the list.
                let linedQueue = PlayQueue()
                linedQueue.play(list: "p", name: "Mix", videos: dragged)
                linedQueue.opening("B")
                linedQueue.playNext(dragged[3])
                let whileListed = linedQueue.lined(after: "B").map(\.id).joined()
                // (Taken out of the playlist while it plays: the rest of it still follows.)
                linedQueue.follow(playlistId: "p", name: "Mix", videos: dragged.filter { $0.id != "B" })
                let withoutIt = linedQueue.lined(after: "B").map(\.id).joined()
                linedQueue.reset()
                expect("lined up: what's queued, then the rest of the playlist, each once", [whileListed, withoutIt, "\(linedQueue.lined(after: "B").count)"], ["DC", "DC", "0"])

                // Back on a video's page goes through the videos played on that page, not ones from before it.
                let sitting = NowPlaying()
                sitting.played(from: dragged[0], to: dragged[1])
                expect("back: a page only goes back through its own videos", "\(sitting.stepsBack(onPageOf: ["A", "B"], from: "B")) \(sitting.stepsBack(onPageOf: ["C"], from: "C")) \(sitting.stepsBack(onPageOf: ["A"], from: "A"))", "true false false")
                _ = sitting.takeBack(from: dragged[1])
                expect("forward: the same", "\(sitting.stepsForward(onPageOf: ["A", "B"], from: "A")) \(sitting.stepsForward(onPageOf: ["C"], from: "C")) \(sitting.stepsForward(onPageOf: ["B"], from: "B"))", "true false false")

                // A viewing from the start again skips what the first one did, except what was asked for back.
                var dealt = SponsorBlock.Dealt()
                dealt.add("ad"); dealt.add("intro"); dealt.keep("intro")
                dealt.startAgain()
                expect("sponsors: skipped again on a replay, unless undone", [dealt.contains("ad"), dealt.contains("intro")], [false, true])

                #if os(macOS)
                // The Mac's sidebar and pages.
                let clip = Route.video(dragged[0])
                let overHome = WindowHistory.Place(selection: .feed, path: [clip])
                let homeAgain: WindowHistory.Place = WindowHistory.choosing(.feed, from: overHome)
                expect("mac: the page you're under, chosen again, is gone back to", homeAgain.path.count, 0)
                let atWatchLater = WindowHistory.Place(selection: .watchLater, path: [])
                let itself: WindowHistory.Place = WindowHistory.opening(Route.playlist(Playlist.watchLaterId), from: atWatchLater)
                let another: WindowHistory.Place = WindowHistory.opening(clip, from: atWatchLater)
                expect("mac: a playlist already showing isn't opened over itself", itself.path.count, 0)
                expect("mac: a video is opened over it", another.path.count, 1)
                expect("mac: Return on several plays the first as they're listed", PlaylistView.firstPicked(["C", "B", "D"], in: ["A", "B", "C", "D"]) ?? "-", "B")
                #endif
                let totals: [Int] = [3600, 60, 5400, 30]
                let sharedLengths: [String] = totals.map { playlistLength($0, more: false) }
                expect("shared playlists: lengths read as other playlists' do", sharedLengths, ["1 hr", "1 min", "1 hr 30 min", "1 min"])

                // Subtitles for Apple TV's player.
                let awkward = HLSSource.webVTT([HLSSource.Cue(start: 1000, end: 2000, text: "I <3 you & me\n\nstill"), HLSSource.Cue(start: 3000, end: 4000, text: " \n ")])
                expect("subtitles: signs kept, and no empty line to end a cue early", awkward, "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nI &lt;3 you &amp; me\nstill\n\n")

                #if !os(tvOS)
                // Captions made here: each piece of sound is as long as its place in the video.
                if let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true), let short = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000) {
                    short.frameLength = 8_000
                    for index in 0..<8_000 { short.int16ChannelData?[0][index] = 7 }
                    let filled = DeviceCaptions.filledOut(short, to: 2, format: format), silent = DeviceCaptions.filledOut(nil, to: 1.5, format: format)
                    expect("device captions: a short piece is filled out with silence, and an empty one is all silence",
                           [Int(filled?.frameLength ?? 0), Int(filled?.int16ChannelData?[0][7_999] ?? -1), Int(filled?.int16ChannelData?[0][8_000] ?? -1), Int(silent?.frameLength ?? 0), Int(silent?.int16ChannelData?[0][100] ?? -1)],
                           [32_000, 7, 0, 24_000, 0])
                }
                #endif

                // Progress bars after a save: only what changed is read, and it always agrees with reading everything.
                let bars = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let barReader = LibraryMaintenance(modelContainer: bars)
                var barChange = NotificationCenter.HistoryChange.none
                let barWatch = NotificationCenter.historyChanged.sink { barChange = barChange.and($0) }
                var shownBars: [String: Double] = [:], barReads: [String] = []
                /// What the window does after a save.
                func catchUpBars() async {
                    try? await Task.sleep(for: .milliseconds(150))
                    let change = barChange
                    barChange = .none
                    switch change {
                    case .none: barReads.append("none")
                    case .all:
                        barReads.append("all")
                        shownBars = await barReader.progressByVideo(profile: profile)
                    case .entries(let entries):
                        barReads.append("\(entries.count)")
                        for (id, value) in await barReader.progress(ofEntries: entries, profile: profile) { shownBars[id] = value }
                    }
                }
                func agrees() async -> Bool { await barReader.progressByVideo(profile: profile) == shownBars }
                let barred = (0..<5).map { WatchRecord(videoId: "barvideo\($0)", title: "Bar \($0)", author: nil, channelId: nil, lengthSeconds: 1000, position: Double($0) * 100) }
                for record in barred { bars.mainContext.insert(record) }
                try bars.mainContext.save()
                await catchUpBars()
                var barsAgreed = [await agrees()]
                barred[1].position = 500
                try bars.mainContext.save()
                await catchUpBars()
                barsAgreed.append(await agrees())
                expect("progress bars: a place moved on reads that video alone", [barReads.last ?? "", "\(shownBars["barvideo1"] ?? 0)"], ["1", "0.5"])
                barred[1].position = 990
                let barCopy = WatchRecord(videoId: "barvideo2", title: "Bar 2 again", author: nil, channelId: nil, lengthSeconds: 1000, position: 600)
                bars.mainContext.insert(barCopy)
                let elsewhere = WatchRecord(videoId: "barvideo3", title: "Another profile's", author: nil, channelId: nil, lengthSeconds: 1000, position: 900)
                elsewhere.profileId = "other"
                bars.mainContext.insert(elsewhere)
                try bars.mainContext.save()
                await catchUpBars()
                barsAgreed.append(await agrees())
                expect("progress bars: finished, and the furthest of two copies; another profile's stays out",
                       [shownBars["barvideo1"] ?? 0, shownBars["barvideo2"] ?? 0, shownBars["barvideo3"] ?? 0], [1, 0.6, 0.3])
                bars.mainContext.insert(Playlist(playlistId: "barlist", name: "List"))
                try bars.mainContext.save()
                await catchUpBars()
                expect("progress bars: a playlist made reads no History", barReads.last ?? "", "none")
                bars.mainContext.delete(barred[4])
                try bars.mainContext.save()
                await catchUpBars()
                barsAgreed.append(await agrees())
                expect("progress bars: one removed from History loses its bar", [barReads.last ?? "", "\(shownBars["barvideo4"] == nil)"], ["all", "true"])
                // As Clear History does it: all at once, naming nothing.
                try bars.mainContext.delete(model: WatchRecord.self, where: #Predicate { $0.profileId == profile })
                NotificationCenter.default.post(name: NotificationCenter.historyEmptied, object: nil)
                bars.mainContext.insert(WatchSession(videoId: "barvideo0", title: "Bar 0", channelId: nil, channelName: nil, startedAt: .now, seconds: 50, lengthSeconds: 1000))
                try bars.mainContext.save()
                await catchUpBars()
                barsAgreed.append(await agrees())
                expect("progress bars: History cleared leaves none", shownBars.count, 0)
                expect("progress bars: the same as reading everything, every time", barsAgreed, [true, true, true, true, true])
                barWatch.cancel()

                // Shared playlists: each profile sees its own, and the ones kept for everyone.
                let sharedLists = ["shared-a", "shared-b", "shared-c"].map { SharedPlaylist(zoneName: $0, ownerName: "me", name: $0, isOwner: true, canEdit: true) }
                let belonging = ["shared-a": Profiles.mainId, "shared-b": "other"]
                expect("the main profile's shared playlists", SharedPlaylists.shown(sharedLists, belonging: belonging, to: Profiles.mainId).map(\.name), ["shared-a", "shared-c"])
                expect("another profile's shared playlists", SharedPlaylists.shown(sharedLists, belonging: belonging, to: "other").map(\.name), ["shared-b", "shared-c"])

                // A library that won't open: set aside whole or left whole, never deleted.
                let shelf = root.appending(path: "set-aside-\(UUID().uuidString)", directoryHint: .isDirectory)
                let store = shelf.appending(path: "Library.store")
                func storeFiles(in folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("Library.store") }.sorted() }
                for suffix in ["", "-wal", "-shm"] { try write(shelf, "Library.store" + suffix, "not a library") }
                expect("a library file that's there and readable can be at fault", LibraryStore.fileIsAtFault(store), true)
                expect("one that isn't there can't", LibraryStore.fileIsAtFault(shelf.appending(path: "None.store")), false)
                try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: store.path)
                expect("one that can't be read just now isn't", LibraryStore.fileIsAtFault(store), false)
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.path)
                let stuck = shelf.appending(path: "Library.store-wal").path
                try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: stuck)
                expect("part of it can't be moved: none of it is", LibraryStore.setAside(store, in: shelf) == nil, true)
                expect("and all of it is still there", storeFiles(in: shelf), ["Library.store", "Library.store-shm", "Library.store-wal"])
                try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: stuck)
                let aside = LibraryStore.setAside(store, in: shelf)
                let keptFiles: [String] = aside.map { storeFiles(in: $0) } ?? []
                expect("set aside whole", keptFiles, ["Library.store", "Library.store-shm", "Library.store-wal"])
                expect("leaving nothing behind", storeFiles(in: shelf).count, 0)
                try? FileManager.default.removeItem(at: shelf)

                // Two ask for the same video and the first gives up while it loads: the other loads it, and nothing
                // waits on for good. (It asked again and again without a pause, and KoTube froze.)
                if DemoSample.isOn {
                    let model = WatchModel(summary: VideoSummary(id: "twoasking01", title: "Two Asking", author: nil, channelId: nil,
                                                                 duration: nil, thumbnail: nil, views: nil, published: nil))
                    let first = Task { await model.load(context: context, autoplay: false) }
                    try await Task.sleep(for: .milliseconds(150))
                    let second = Task { await model.load(context: context, autoplay: false) }
                    try await Task.sleep(for: .milliseconds(150))
                    first.cancel()
                    let began = Date.now
                    await second.value
                    expect("watch page: the first to ask gives up, the other still gets the video", [model.details != nil, Date.now.timeIntervalSince(began) < 10], [true, true])
                    model.retire()
                }
                // `--demo-sample --demo-slow 1`: a download paused or cancelled while it prepares stays so.
                if DemoSample.isOn {
                    let downloads = DownloadManager.shared
                    func sample(_ id: String) -> VideoSummary { VideoSummary(id: id, title: id, author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil) }
                    let ids = ["checkpause0", "checkcancel"]
                    downloads.remove(all: ids)
                    for id in ids { downloads.download(sample(id), height: 360) }
                    try await Task.sleep(for: .milliseconds(300))
                    downloads.pause(ids[0])
                    downloads.remove(ids[1])
                    try await Task.sleep(for: .seconds(6))
                    expect("a download paused while preparing stays paused", downloads.item(ids[0]).map { "\($0.state)" } ?? "gone", "paused")
                    expect("one cancelled while preparing stays gone", downloads.item(ids[1]) == nil, true)
                    downloads.remove(all: ids)
                }
            } catch {
                failed.append("error: \(error)")
                print("✗ error: \(error)")
            }
        }
        await checks.value
        return failed
    }

    private static func write(_ folder: URL, _ path: String, _ text: String) throws {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func history(_ viewings: [(id: String, at: Date)]) -> String {
        let entries = viewings.map { viewing in
            """
            {"header":"YouTube","title":"Watched \(viewing.id)","titleUrl":"https://www.youtube.com/watch?v=\(viewing.id)",\
            "subtitles":[{"name":"Alpha","url":"https://www.youtube.com/channel/UCaaaaaaaaaaaaaaaaaaaaaa"}],\
            "time":"\(viewing.at.formatted(.iso8601))"}
            """
        }
        return "[" + entries.joined(separator: ",") + "]"
    }

    @MainActor
    private static func count(_ model: any Backupable.Type, in context: ModelContext) throws -> Int {
        try model.section(in: context).count
    }
}
#endif
