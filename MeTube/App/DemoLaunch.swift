#if DEBUG
import AVFoundation
import Foundation
import SwiftData

/// Debug-only launch arguments for driving the app from the command line (simulators, screenshots):
///   --demo-seed            add a few sample subscriptions if the library is empty
///   --demo-tab <name>      feed | history | channels | search
///   --demo-search <query>  open Search and run the query
///   --demo-video <id>      open the watch page for a video
///   --demo-palette <query> open the ⌘K palette with a query typed in
///   --demo-seek <fraction> after a few seconds, seek to that fraction of the video and log progress
///   --demo-at <seconds>    after a few seconds, seek there and log the playhead for 16s (SponsorBlock checks)
///   --demo-recap-seed      fill an empty watch log with a year of sample viewings
///   --demo-recap-card <n>  open this year's recap at card n, held still (with --demo-tab recap)
///   --demo-interests <a,b> use these words as the profile's interests (Search's browse tiles)
enum DemoLaunch {
    static func value(_ key: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static var wantsSeed: Bool { CommandLine.arguments.contains("--demo-seed") }

    /// `--demo-interests chess,science`: interests to use instead of finding them.
    static var interests: [Interest]? {
        value("--demo-interests").map { list in
            list.split(separator: ",").map { word in
                let word = word.trimmingCharacters(in: .whitespaces).lowercased()
                return Interest(name: word.capitalized, keywords: [word])
            }
        }
    }

    /// Seeks (twice, far apart) and prints the playhead every 2s, so a stall shows up in the log.
    @MainActor
    static func exerciseSeeking(_ player: AVPlayer) {
        let fraction = value("--demo-seek").flatMap(Double.init)
        let at = value("--demo-at").flatMap(Double.init)
        guard fraction != nil || at != nil else { return }
        Task { @MainActor in
            func log(_ label: String) {
                let item = player.currentItem
                let size = item?.presentationSize ?? .zero
                print("[seek] \(label) t=\(Int(player.currentTime().seconds)) rate=\(player.rate) status=\(item?.status.rawValue ?? -1) " +
                      "stalled=\(player.timeControlStatus == .waitingToPlayAtSpecifiedRate) size=\(Int(size.width))x\(Int(size.height)) " +
                      "err=\(item?.error?.localizedDescription ?? "-")")
                fflush(stdout)
            }
            try? await Task.sleep(for: .seconds(6))
            log("start")
            if let at {
                await player.seek(to: CMTime(seconds: at, preferredTimescale: 600))
                log("seeked to \(Int(at))")
                for i in 1...8 { try? await Task.sleep(for: .seconds(2)); log("+\(i * 2)s") }
                return
            }
            guard let fraction else { return }
            for target in [fraction, fraction / 3] {
                let duration = player.currentItem?.duration.seconds ?? 0
                guard duration.isFinite, duration > 0 else { log("no duration"); return }
                await player.seek(to: CMTime(seconds: duration * target, preferredTimescale: 600))
                log("seeked to \(Int(duration * target))")
                for i in 1...5 { try? await Task.sleep(for: .seconds(2)); log("+\(i * 2)s") }
            }
        }
    }

    /// `--demo-watch-later N`: fills Watch Later with N videos (real thumbnails, distinct ids), to test
    /// a big library's layout and speed. Only when Watch Later is empty.
    @MainActor
    static func seedWatchLater(_ context: ModelContext) {
        guard let count = value("--demo-watch-later").flatMap(Int.init), count > 0 else { return }
        let list = context.watchLater()
        guard context.items(in: list.playlistId).isEmpty else { return }
        let real = ["dQw4w9WgXcQ", "jNQXAC9IVRw", "9bZkp7q19f0", "kJQP7kiw5Fk", "w6uX9jamcwQ", "fJ9rUzIMcZQ"]
        for i in 0..<count {
            let source = real[i % real.count]
            let video = VideoSummary(id: "seed\(i)_\(source)", title: i % 7 == 0 ? "An unusually long video title that goes on and on to check wrapping across several lines \(i)" : "Seeded video \(i)",
                                     author: "Seed Channel", channelId: nil, duration: "\(3 + i % 40):\(String(format: "%02d", i % 60))",
                                     thumbnail: "https://i.ytimg.com/vi/\(source)/hqdefault.jpg", views: "\(i)K views", published: "1 day ago")
            context.insert(PlaylistItem(playlistId: list.playlistId, video: video, lengthSeconds: 180 + i * 7,
                                        addedAt: Date.now.addingTimeInterval(-Double(i))))
        }
        try? context.save()
    }

    /// `--demo-recap-seed`: a year of sample viewings (real video IDs, so thumbnails load) spread across
    /// months, weekdays and hours, so every recap card has something to show. Only when the log is empty.
    @MainActor
    static func seedWatchLog(_ context: ModelContext) {
        guard CommandLine.arguments.contains("--demo-recap-seed"),
              ((try? context.fetchCount(FetchDescriptor<WatchSession>(predicate: WatchSession.inProfile))) ?? 0) == 0 else { return }
        let videos: [(id: String, title: String, channel: String, channelName: String, length: Int)] = [
            ("aqz-KE-bpKQ", "Big Buck Bunny 60fps 4K", "UCSMOQeBJ2RAnuFungnQOxLg", "Blender", 635),
            ("jNQXAC9IVRw", "Me at the zoo", "UC4QobU6STFB0P71PMvOGN5A", "jawed", 19),
            ("dQw4w9WgXcQ", "Rick Astley - Never Gonna Give You Up", "UCuAXFkgsw1L7xaCfnd5JJOw", "Rick Astley", 213),
            ("9bZkp7q19f0", "PSY - GANGNAM STYLE", "UCrDkAvwZum-UTjHmzDI2iIw", "officialpsy", 253),
            ("kJQP7kiw5Fk", "Luis Fonsi - Despacito ft. Daddy Yankee", "UCLp8RBhQHu9wSsq62j_Md6A", "Luis Fonsi", 282),
            ("fJ9rUzIMcZQ", "Queen – Bohemian Rhapsody", "UCiMhD4jzUqG-IgPzUmmytRQ", "Queen Official", 359),
        ]
        let calendar = Calendar.current
        let year = calendar.component(.year, from: .now)
        var generator = SystemRandomNumberGenerator()
        for day in stride(from: 0, to: 330, by: 3) {
            guard let date = calendar.date(from: DateComponents(year: year, month: 1, day: 1 + day,
                                                                 hour: [20, 21, 22, 7, 13, 23][(day / 3) % 6])),
                  date < .now else { continue }
            let video = videos[(day / 3) % videos.count]
            let seconds = Double(video.length) * Double.random(in: 0.4...1, using: &generator)
            let session = WatchSession(videoId: video.id, title: video.title, channelId: video.channel, channelName: video.channelName,
                                       startedAt: date, seconds: seconds.rounded(), lengthSeconds: video.length)
            session.skippedSeconds = day % 4 == 0 ? 45 : 0
            context.insert(session)
        }
        // Podcast episodes (long, and saying so), and one day spent on a single channel.
        let episodes: [(id: String, title: String, length: Int)] = [
            ("LXb3EKWsInQ", "The Deep Dive Podcast #41: Why Everything Takes Longer", 4_920),
            ("ScMzIvxBSi4", "The Deep Dive Podcast #42: The Planning Fallacy", 5_340),
            ("YE7VzlLtp-4", "The Deep Dive Podcast #43: Sleep, Allegedly", 3_780),
        ]
        for (offset, episode) in episodes.enumerated() {
            guard let date = calendar.date(from: DateComponents(year: year, month: 2 + offset * 3, day: 9, hour: 18)), date < .now else { continue }
            context.insert(WatchSession(videoId: episode.id, title: episode.title, channelId: "UCdemoPodcast000000000000", channelName: "The Deep Dive Podcast",
                                        startedAt: date, seconds: Double(episode.length) * 0.8, lengthSeconds: episode.length))
        }
        // Recent watching of two followed channels, with History entries: what Top Picks and the topics
        // on the Search page are worked out from.
        let followed: [(channel: String, name: String, titles: [String])] = [
            ("UCdemoChessCorner00000000", "ChessCorner", ["Chess opening traps you must know", "The Sicilian Defense explained", "Chess endgames beginners get wrong",
                                                          "World Chess Championship analysis"]),
            ("UCdemoCircuitLab000000000", "Circuit Lab", ["Building a silent gaming PC", "Is this GPU worth it?", "The gaming PC nobody asked for"]),
        ]
        for (index, entry) in followed.enumerated() {
            for (offset, title) in entry.titles.enumerated() {
                let date = Date.now.addingTimeInterval(-Double(offset * 3 + index + 1) * 86_400)
                let id = "demoSeen\(index)\(offset)a"
                context.insert(WatchSession(videoId: id, title: title, channelId: entry.channel, channelName: entry.name,
                                            startedAt: date, seconds: 800, lengthSeconds: 900))
                let record = WatchRecord(videoId: id, title: title, author: entry.name, channelId: entry.channel, lengthSeconds: 900, lastWatched: date)
                record.position = 880
                context.insert(record)
            }
        }
        // Music played lately (Continue Listening on Home), one of them left half-way, and a video
        // left unfinished (History says so).
        let songs: [(id: String, title: String, artist: String, length: Int, position: Double)] = [
            ("fJ9rUzIMcZQ", "Queen – Bohemian Rhapsody (Official Video Remastered)", "Queen Official", 359, 359),
            ("dQw4w9WgXcQ", "Rick Astley - Never Gonna Give You Up (Official Video)", "Rick Astley", 213, 96),
            ("kJQP7kiw5Fk", "Luis Fonsi - Despacito ft. Daddy Yankee", "Luis Fonsi", 282, 282),
            ("JGwWNGJdvx8", "Ed Sheeran - Shape of You (Official Music Video)", "Ed Sheeran", 263, 263),
        ]
        for (offset, song) in songs.enumerated() {
            let date = Date.now.addingTimeInterval(-Double(offset + 1) * 3_000)
            let session = WatchSession(videoId: song.id, title: song.title, channelId: "UCdemoSong\(offset)", channelName: song.artist,
                                       startedAt: date, seconds: song.position, lengthSeconds: song.length)
            session.kind = WatchKind.music
            context.insert(session)
            let record = WatchRecord(videoId: song.id, title: song.title, author: song.artist, channelId: "UCdemoSong\(offset)", lengthSeconds: song.length, lastWatched: date)
            record.position = song.position
            context.insert(record)
        }
        // A playlist of them, to play as a playlist.
        let mix = Playlist(name: "Weekend Mix")
        context.insert(mix)
        for (offset, song) in songs.enumerated() {
            let video = VideoSummary(id: song.id, title: song.title, author: song.artist, channelId: "UCdemoSong\(offset)",
                                     duration: formatDuration(song.length), thumbnail: thumbnailURL(for: song.id), views: nil, published: nil)
            context.insert(PlaylistItem(playlistId: mix.playlistId, video: video, lengthSeconds: song.length,
                                        addedAt: Date.now.addingTimeInterval(-Double(offset) * 60)))
        }
        let unfinished = WatchRecord(videoId: "jNQXAC9IVRw", title: "A long documentary about elephants", author: "Vsauce", channelId: "UC6nSFpj9HTCZ5t-N3Rm3-HA",
                                     lengthSeconds: 2400, lastWatched: Date.now.addingTimeInterval(-1_200))
        unfinished.position = 912
        context.insert(unfinished)
        if let bingeDay = calendar.date(from: DateComponents(year: year, month: 3, day: 14, hour: 10)), bingeDay < .now {
            for part in 0..<6 {
                context.insert(WatchSession(videoId: "bingeDemo0\(part)", title: "Building a Desk, Part \(part + 1)", channelId: "UCdemoWorkshop00000000000",
                                            channelName: "Slow Workshop", startedAt: bingeDay.addingTimeInterval(Double(part) * 1_500),
                                            seconds: 1_200, lengthSeconds: 1_320))
            }
        }
        try? context.save()
    }

    @MainActor
    static func seedIfNeeded(_ context: ModelContext) {
        seedWatchLater(context)
        seedWatchLog(context)
        guard wantsSeed, ((try? context.fetchCount(FetchDescriptor<Subscription>())) ?? 0) == 0 else { return }
        let samples = [
            ("UC6nSFpj9HTCZ5t-N3Rm3-HA", "Vsauce"),
            ("UCdemoCircuitLab000000000", "Circuit Lab"),
            ("UCdemoChessCorner00000000", "ChessCorner"),
            ("UC2C_jShtL725hvbm1arSV9w", "CGP Grey"),
            ("UCHnyfMqiRRG1u-2MsSQLbXA", "Veritasium"),
            ("UCsXVk37bltHxD1rDPwtNM8Q", "Kurzgesagt – In a Nutshell"),
        ]
        for (id, name) in samples { context.insert(Subscription(channelId: id, name: name)) }
        try? context.save()
    }
}
#endif
