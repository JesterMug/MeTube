#if DEBUG
import AVFoundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import QuartzCore
import SwiftData

/// Debug-only launch arguments for driving the app from the command line (simulators, screenshots):
///   --demo-seed            add a few sample subscriptions if the library is empty
///   --demo-tab <name>      feed | history | channels | search
///   --demo-search <query>  open Search and run the query
///   --demo-video <id>      open the watch page for a video
///   --demo-audio-only      that video as sound alone
///   --demo-download <id>   download a video at 360p (its comments are saved when it finishes)
///   --demo-downloads       sample finished downloads (videos and songs) on the Downloads page, nothing saved
///   --demo-offline         act as if there were no connection (saved comments shown at once)
///   --demo-playlist <id>   open a playlist's page (music-mix: the mix)
///   --demo-play            play that playlist from its start, instead of opening its page
///   --demo-playlists       several more playlists (a long name, one video, none, a chosen cover) and one shared
///   --demo-many-playlists <n> …and that many besides
///   --demo-about <text>    the seeded playlist's description (with --demo-playlist id,id,…)
///   --demo-edit-about      the seeded playlist's description editor, open
///   --demo-mix             a sample music mix, kept as it is (its description written as on any device)
///   --demo-channel <id>    open a channel's page
///   --demo-palette <query> open the ⌘K palette with a query typed in
///   --demo-seek <fraction> after a few seconds, seek to that fraction of the video and log progress
///   --demo-at <seconds>    after a few seconds, seek there and log the playhead for 16s (SponsorBlock checks)
///   --demo-recap-seed      fill an empty watch log with a year of sample viewings
///   --demo-recap-card <n>  open this year's recap at card n, held still (with --demo-tab recap)
///   --demo-interests <a,b> use these words as the profile's interests (Search's browse tiles)
///   --demo-takeout <folder> import a Google Takeout export straight after launch
///   --demo-history <n>     mark n saved videos as watched, unevenly across days
///   --demo-started <n>     the n newest Watch Later videos, started and left part way
///   --demo-controls-wait <s> the player's controls stay that long after the last use (checks driven slowly)
///   --demo-no-english-captions  act as if videos had no English captions (going back shows translated ones)
///   --hang-log             print every time the main thread stalls for over a quarter of a second
///   --hang-least 0.1       …or for over this long
///   --demo-slow <s>        with --demo-sample: every answer takes this long
///   --demo-sample          every video is Apple's sample stream with made-up details, chapters and Up Next:
///                          the engine asks YouTube for nothing (pictures and channel feeds still load)
///   --demo-captions        …with captions to choose (none of their words arrive)
///   --demo-embedded        play every video in YouTube's embedded player (normally only ones KoTube can't finish)
///   --demo-embedded bare   the same, knowing nothing of the video, as when YouTube refuses KoTube
///   --demo-shareplay-moves <id,id>  every 6 seconds, as if someone watching together went to the next of these
///                          ("+id": opened by hand on a page of its own, "back": Back)
///   --demo-together        YouTube's player follows SharePlay's orders (play, a move, falling behind, pause), with nobody else there
///   --demo-beside          Mac, with --demo-sample: pages opened, left and gone back to, each measured against the sidebar
///   --demo-avoid <routes>  skip these stream routes (comma-separated), as when YouTube refuses them
///   --demo-picture-outage <s> pictures fail for that many seconds after launch (placeholders, recovery)
///   --window-size <WxH>    Mac: the window at that size (with --window-shot)
///   --window-shot <png>    Mac: after --window-shot-after seconds (default 10), save the window as a
///                          picture and quit (works with the display asleep, unlike screencapture)
enum DemoLaunch {
    /// `--debug-redraws`: pages print what made them draw again (debugging scroll jumps).
    static let debugRedraws = CommandLine.arguments.contains("--debug-redraws")

    /// `--hang-log`: prints every time the main thread goes unanswered for over a quarter of a second
    /// (what a frozen screen is), and for how long. For checking that long jobs don't freeze the app.
    static func logHangs() {
        let thread = Thread {
            var worst = 0.0, count = 0
            let began = Date.now, least = value("--hang-least").flatMap(Double.init) ?? 0.25
            while true {
                let asked = Date.now
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let stall = Date.now.timeIntervalSince(asked)
                if stall > least {
                    count += 1
                    worst = max(worst, stall)
                    let line = String(format: "HANG %.2f s (number %d, worst %.2f s) from %.2f s\n", stall, count, worst, asked.timeIntervalSince(began))
                    // To the file named after the flag when there is one (a simulator's output isn't easy to get at).
                    if let path = value("--hang-log"), path.hasPrefix("/"), let handle = FileHandle(forWritingAtPath: path) ?? {
                        FileManager.default.createFile(atPath: path, contents: nil)
                        return FileHandle(forWritingAtPath: path)
                    }() {
                        handle.seekToEndOfFile()
                        handle.write(Data(line.utf8))
                        try? handle.close()
                    } else {
                        print(line, terminator: "")
                        fflush(stdout)
                    }
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        thread.start()
    }

    /// `--demo-turn-dial <file>`: Watch Later's dial turned round and back by itself, a step every 60 ms, and how long the
    /// main thread was busy with each step.
    @MainActor static func turnDial(_ set: @escaping (Int?) -> Void) {
        guard let path = value("--demo-turn-dial") else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            var woke = CACurrentMediaTime(), busy: [Double] = [], since = 0.0
            let watcher = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, activity in
                if activity == .afterWaiting { woke = CACurrentMediaTime() } else { since += CACurrentMediaTime() - woke }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), watcher, .commonModes)
            for step in Array(1...24) + Array((1...24).reversed()) + Array(1...24) {
                let began = CACurrentMediaTime()
                since = 0
                set(step * DialStep.minutes)
                try? await Task.sleep(for: .milliseconds(60))
                busy.append(max(since, CACurrentMediaTime() - began - 0.06) * 1_000)
            }
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), watcher, .commonModes)
            let sorted = busy.sorted()
            let line = String(format: "dial: %d steps, busy %.1f ms in the middle, %.1f at nine in ten, %.1f at worst\n", busy.count, sorted[sorted.count / 2], sorted[sorted.count * 9 / 10], sorted.last ?? 0)
            print(line)
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    #if os(iOS)
    /// `--demo-scroll-list <file>`: the page scrolled down, back up and down again by itself, as fast as a flick, and how
    /// long the main thread was busy with each frame (with where on the page the slowest were).
    @MainActor static func scrollList() {
        guard let path = value("--demo-scroll-list") else { return }
        let speed = value("--demo-scroll-speed").flatMap(Double.init) ?? 2_400
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            func scrollViews(in view: UIView) -> [UIScrollView] { ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews) }
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            // (The page's own: the one that goes on furthest down.)
            guard let page = windows.flatMap(scrollViews).filter({ $0.window != nil && $0.bounds.height > 300 }).max(by: { $0.contentSize.height < $1.contentSize.height }) else {
                try? "scroll: no page\n".write(toFile: path, atomically: true, encoding: .utf8)
                return
            }
            var lines = ""
            for (name, way) in [("down", 1.0), ("up", -1), ("down again", 1)] {
                var woke = CACurrentMediaTime(), frames: [(busy: Double, at: Double)] = []
                let watcher = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, Int.max) { _, activity in
                    MainActor.assumeIsolated {
                        if activity == .afterWaiting { woke = CACurrentMediaTime() } else { frames.append(((CACurrentMediaTime() - woke) * 1_000, page.contentOffset.y)) }
                    }
                }
                let from = page.contentOffset.y, began = CACurrentMediaTime()
                let mover = FrameMover {
                    let end = max(0, page.contentSize.height - page.bounds.height + page.adjustedContentInset.bottom)
                    page.contentOffset.y = min(end, max(-page.adjustedContentInset.top, from + way * speed * (CACurrentMediaTime() - began)))
                }
                CFRunLoopAddObserver(CFRunLoopGetMain(), watcher, .commonModes)
                try? await Task.sleep(for: .seconds(5))
                mover.stop()
                CFRunLoopRemoveObserver(CFRunLoopGetMain(), watcher, .commonModes)
                // (The passes with something drawn in them.)
                let busy = frames.map(\.busy).filter { $0 > 0.5 }.sorted()
                guard !busy.isEmpty else { continue }
                let worst = frames.sorted { $0.busy > $1.busy }.prefix(8).map { String(format: "%.0f at %.0f", $0.busy, $0.at) }.joined(separator: ", ")
                lines += String(format: "%@: %d frames, busy %.1f ms in the middle, %.1f at nine in ten, %d over 8 ms, %d over 16 ms. Slowest: ", name, busy.count,
                                busy[busy.count / 2], busy[busy.count * 9 / 10], busy.count { $0 > 8 }, busy.count { $0 > 16 }) + worst + "\n"
                try? await Task.sleep(for: .milliseconds(700))
            }
            print(lines)
            try? lines.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    /// Something done with every frame.
    private final class FrameMover: NSObject {
        private var link: CADisplayLink?
        private let move: () -> Void
        @MainActor init(_ move: @escaping () -> Void) {
            self.move = move
            super.init()
            link = CADisplayLink(target: self, selector: #selector(step))
            link?.add(to: .main, forMode: .common)
        }
        @objc private func step() { move() }
        @MainActor func stop() { link?.invalidate() }
    }
    #endif

    #if os(macOS)
    /// `--demo-scroll <points a second>`: after eight seconds the page scrolls down for five seconds and back up,
    /// twice, a step at a time as a trackpad moves it (with `--hang-log`, or a trace).
    @MainActor static func scrollPage() {
        guard let speed = value("--demo-scroll").flatMap(Double.init) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            func scrollViews(in view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews) }
            guard let content = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 })?.contentView,
                  let page = scrollViews(in: content).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
                print("scroll: no page"); return
            }
            for way in [1.0, -1, 1, -1] {
                let began = Date.now, from = page.contentView.bounds.origin.y
                var steps = 0, worst = 0.0, late = 0, last = Date.now
                while Date.now.timeIntervalSince(began) < 5 {
                    let most = max(0, (page.documentView?.frame.height ?? 0) - page.contentView.bounds.height)
                    let y = min(max(from + way * speed * Date.now.timeIntervalSince(began), -page.contentInsets.top), most)
                    page.contentView.scroll(to: NSPoint(x: 0, y: y))
                    page.reflectScrolledClipView(page.contentView)
                    steps += 1
                    try? await Task.sleep(for: .milliseconds(8))
                    let gap = Date.now.timeIntervalSince(last)
                    last = .now
                    worst = max(worst, gap)
                    if gap > 0.025 { late += 1 }
                }
                print("scroll: \(way > 0 ? "down" : "up") to \(Int(page.contentView.bounds.origin.y)), \(steps) steps, \(late) late, worst \(Int(worst * 1000)) ms")
            }
            print("scroll: done")
        }
    }

    /// `--window-shot <png>`: draws the main window's content into a PNG, then quits.
    @MainActor static func shootWindow(to path: String) {
        let delay = value("--window-shot-after").flatMap(Double.init) ?? 10
        // `--window-size 700x900`: the window at that size first (narrow and wide layouts).
        if let size = value("--window-size")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 }) else { return }
                window.setFrame(NSRect(x: 40, y: 40, width: size[0], height: size[1]), display: true)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            // The Settings window when it was opened, else the main window.
            let settingsShown = value("--demo-tab") == "settings"
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 400
                                                             && ($0.identifier?.rawValue.contains("Settings") ?? false) == settingsShown }),
                  let view = window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                print("window-shot: no window"); exit(1)
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            // See-through parts would come out white: put the window's own background under them.
            let size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            let image = NSImage(size: size, flipped: false) { rect in
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    rect.fill()
                }
                rep.draw(in: rect)
                return true
            }
            let data = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
            let written = (try? data?.write(to: URL(fileURLWithPath: path))) != nil
            print(written ? "window-shot: \(path)" : "window-shot: couldn't write \(path)")
            exit(written ? 0 : 1)
        }
    }
    #endif

    /// `--demo-history <n>`: marks up to n saved videos (playlists, Watch Later) as watched, some days
    /// with a few and some with a great many, so History is as long and uneven as a real one.
    @MainActor static func fillHistory(_ count: Int, in context: ModelContext) {
        guard ((try? context.fetchCount(FetchDescriptor<WatchRecord>())) ?? 0) < count / 2 else { return }
        let items = ((try? context.fetch(FetchDescriptor<PlaylistItem>(sortBy: [SortDescriptor(\.videoId)]))) ?? []).filter { !$0.title.isEmpty }
        var seen = Set<String>()
        for (index, item) in items.enumerated() where seen.count < count && seen.insert(item.videoId).inserted {
            // Every seventh day is a heavy one (a hundred or so); the rest have a handful.
            let day = index < 120 ? 1 : (index % 9 == 0 ? index / 9 : 7 * (index / 130))
            let length = 300 + (index * 137) % 2400
            context.insert(WatchRecord(videoId: item.videoId, title: item.title, author: item.author, channelId: item.channelId,
                                       lengthSeconds: length, position: index % 5 == 0 ? Double(length) * 0.4 : Double(length),
                                       lastWatched: Date.now.addingTimeInterval(-Double(day) * 86_400 - Double(index % 50) * 600)))
        }
        context.saveOrLog()
    }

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
                // (Another video has taken over: this one's player has no stream, and no time.)
                guard let item = player.currentItem, player.currentTime().isNumeric else { return print("[seek] \(label) gone") }
                let size = item.presentationSize
                print("[seek] \(label) t=\(Int(player.currentTime().seconds)) rate=\(player.rate) status=\(item.status.rawValue) " +
                      "stalled=\(player.timeControlStatus == .waitingToPlayAtSpecifiedRate) size=\(Int(size.width))x\(Int(size.height)) " +
                      "err=\(item.error?.localizedDescription ?? "-")")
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
            // `--demo-real-videos`: the real videos themselves (they play and download), up to six.
            let realOnes = CommandLine.arguments.contains("--demo-real-videos")
            if realOnes, i >= real.count { break }
            let video = VideoSummary(id: realOnes ? source : "seed\(i)_\(source)", title: i % 7 == 0 ? "An unusually long video title that goes on and on to check wrapping across several lines \(i)" : "Seeded video \(i)",
                                     author: "Seed Channel", channelId: nil, duration: "\(3 + i % 40):\(String(format: "%02d", i % 60))",
                                     thumbnail: "https://i.ytimg.com/vi/\(source)/hqdefault.jpg", views: "\(i)K views", published: "1 day ago")
            context.insert(PlaylistItem(playlistId: list.playlistId, video: video, lengthSeconds: 180 + i * 7,
                                        addedAt: Date.now.addingTimeInterval(-Double(i))))
        }
        context.saveOrLog()
    }

    /// `--demo-playlist id,id,…`: a playlist of those videos, newest first, to check how its row looks
    /// (a song's square cover, say). Only when there's no playlist yet.
    @MainActor
    static func seedPlaylist(_ context: ModelContext) {
        guard let ids = value("--demo-playlist")?.split(separator: ",").map(String.init), !ids.isEmpty, ids != ["watch-later"],
              ((try? context.fetch(FetchDescriptor<Playlist>())) ?? []).allSatisfy(\.isBuiltIn) else { return }
        // (Its ID is the option's own text, so the same option opens it.)
        let list = Playlist(playlistId: ids.joined(separator: ","), name: "Seeded Playlist", details: value("--demo-about"))
        context.insert(list)
        for (i, id) in ids.enumerated() {
            let video = VideoSummary(id: id, title: "Seeded song \(i)", author: "Seed Channel", channelId: nil, duration: "3:00",
                                     thumbnail: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg", views: "", published: "")
            context.insert(PlaylistItem(playlistId: list.playlistId, video: video, lengthSeconds: 180, addedAt: Date.now.addingTimeInterval(-Double(i))))
        }
        context.saveOrLog()
    }

    /// `--demo-playlists`: enough of them to see how the Library lists playlists, of every kind it draws differently.
    @MainActor
    static func seedPlaylists(_ context: ModelContext) {
        guard CommandLine.arguments.contains("--demo-playlists") else { return }
        let isNew = ((try? context.fetch(FetchDescriptor<Playlist>())) ?? []).allSatisfy { $0.name != "Cinematography" }
        let films = ["aqz-KE-bpKQ", "eRsGyueVLvQ", "WxfZkMm3wcg", "R6MlUcmOul8", "mN0zPOpADL4"]
        func video(_ place: Int) -> VideoSummary {
            VideoSummary(id: films[place], title: "Open film \(place + 1)", author: "Blender", channelId: nil, duration: "12:00", thumbnail: thumbnailURL(for: films[place]), views: nil, published: nil)
        }
        let samples: [(name: String, videos: [Int], cover: CoverArt?)] = [
            ("Calm Weekend Evenings by the Sea with Friends", [0, 1, 2, 3, 4], nil), ("Cinematography", [1], nil), ("Cooking", [2, 0], .pottery), ("Drives", [], nil), ("Films to See Again", [3, 4, 1, 0], nil)]
        let words = ["Morning", "Night", "Travel", "Études", "Garden", "Jazz", "Piano", "Lectures", "Quiet", "Running", "Science", "Trains", "Under the Sea", "Woodwork", "Ideas", "Baking", "Kites", "Zoo", "2026", "Harbour"]
        let more = (0..<(isNew ? value("--demo-many-playlists").flatMap(Int.init) ?? 0 : 0)).map { index in
            let list = Playlist(name: "\(words[index % words.count]) \(index / words.count + 1)", createdAt: .now.addingTimeInterval(-Double(index + 1) * 86_400))
            context.insert(list)
            context.insert(PlaylistItem(playlistId: list.playlistId, video: video(index % 5), lengthSeconds: 720, addedAt: list.createdAt))
            return list
        }
        if !more.isEmpty { print("seeded \(more.count) playlists") }
        for sample in samples where isNew {
            let list = Playlist(name: sample.name)
            list.cover = sample.cover?.file.flatMap { try? Data(contentsOf: $0) }
            context.insert(list)
            for place in sample.videos { context.insert(PlaylistItem(playlistId: list.playlistId, video: video(place), lengthSeconds: 720 * (place + 1), addedAt: .now.addingTimeInterval(-Double(place)))) }
        }
        context.saveOrLog()
        var shared = SharedPlaylist(zoneName: "demo", ownerName: "demo", name: "Film Club", isOwner: true, canEdit: true)
        shared.items = [0, 1, 2, 3].map { SharedPlaylist.Item(videoId: films[$0], title: "", author: nil, channelId: nil, lengthSeconds: 720, addedAt: .now) }
        shared.people = ["Alex", "Sam"]
        // (After it has looked for the real ones, and found none.)
        Task { try? await Task.sleep(for: .seconds(2)); SharedPlaylists.shared.showDemo([shared]) }
    }

    /// `--demo-recap-seed`: a year of sample viewings (real video IDs, so thumbnails load) spread across
    /// months, weekdays and hours, so every recap card has something to show. Only when the log is empty.
    @MainActor
    static func seedWatchLog(_ context: ModelContext) {
        guard CommandLine.arguments.contains("--demo-recap-seed") else { return }
        // What the sample videos are about (kept in memory only), for Recap's subjects.
        let about: [(area: String, kind: String, subject: String, narrower: [String], level: Int?)] = [
            ("boardGames", "tutorial", "chess", ["openings", "openings", "endgames", "world championship"], 1),
            ("technology", "review", "gaming pc", ["graphics cards", "graphics cards", "cooling"], nil),
            ("food", "tutorial", "bread", ["sourdough", "focaccia", "sourdough", "brioche"], 0)]
        for (index, entry) in about.enumerated() {
            for offset in 0..<4 {
                let narrower = entry.narrower[offset % entry.narrower.count]
                VideoNotes.add(VideoNote(kind: entry.kind, topics: [entry.subject, narrower], area: entry.area, specific: narrower, moods: ["educational"], energy: 1, seriousness: 1, isDark: false,
                                         level: entry.level.map { min(2, $0 + offset / 2) }, style: "narrated"), for: "demoSeen\(index)\(offset)a")
            }
        }
        guard ((try? context.fetchCount(FetchDescriptor<WatchSession>(predicate: WatchSession.inProfile))) ?? 0) == 0 else { return }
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
            ("UCJHA_jMfCvEnv-3kRjTCQXw", "Babish Culinary Universe", ["Sourdough bread from scratch", "The perfect focaccia", "Every mistake in a first loaf", "Brioche, slowly"]),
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
        context.saveOrLog()
    }

    /// `--demo-started <n>`: the n newest Watch Later videos, started a moment ago and left part way
    /// (Continue Watching).
    @MainActor static func seedStarted(_ context: ModelContext) {
        guard let count = value("--demo-started").flatMap(Int.init), count > 0 else { return }
        let laterId = Playlist.watchLaterId
        var descriptor = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == laterId },
                                                       sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        descriptor.fetchLimit = count
        for (index, item) in ((try? context.fetch(descriptor)) ?? []).enumerated() {
            let id = item.videoId
            // The video's real length where known (as its picture's badge shows), so pages agree.
            let length = item.lengthSeconds ?? DurationStore.shared.seconds(for: id) ?? 1_200
            let position = Double(length) * (0.3 + 0.1 * Double(index % 4))
            let watchedAt = Date.now.addingTimeInterval(-Double(index) * 1_800)
            if let record = try? context.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.videoId == id })).first {
                record.position = position
                record.lengthSeconds = length
                record.lastWatched = watchedAt
            } else {
                context.insert(WatchRecord(videoId: id, title: item.title, author: item.author, channelId: item.channelId,
                                           lengthSeconds: length, position: position, lastWatched: watchedAt))
            }
        }
        context.saveOrLog()
    }

    /// `--demo-continue`: four real videos started part way, for Continue Watching and the Apple TV hero.
    @MainActor static func seedContinue(_ context: ModelContext) {
        guard CommandLine.arguments.contains("--demo-continue") else { return }
        let videos: [(id: String, title: String, channel: String, channelId: String, length: Int)] = [
            ("aqz-KE-bpKQ", "Big Buck Bunny 60fps 4K - Official Blender Foundation Short Film", "Blender", "UCSMOQeBJ2RAnuFungnQOxLg", 635),
            ("eRsGyueVLvQ", "Sintel - Open Movie by Blender Foundation", "Blender", "UCSMOQeBJ2RAnuFungnQOxLg", 888),
            ("WxfZkMm3wcg", "Tears of Steel - Blender VFX Open Movie", "Blender", "UCSMOQeBJ2RAnuFungnQOxLg", 734),
            ("jNQXAC9IVRw", "Me at the zoo", "jawed", "UC4QobU6STFB0P71PMvOGN5A", 19),
        ]
        for (index, video) in videos.enumerated() {
            let id = video.id
            guard ((try? context.fetchCount(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.videoId == id }))) ?? 0) == 0 else { continue }
            context.insert(WatchRecord(videoId: video.id, title: video.title, author: video.channel, channelId: video.channelId,
                                       lengthSeconds: video.length, position: Double(video.length) * (0.25 + 0.15 * Double(index)),
                                       lastWatched: Date.now.addingTimeInterval(-Double(index) * 3_600)))
        }
        context.saveOrLog()
    }

    /// `--demo-mix`: a calm mix of J-Pop with classical and jazz beside it.
    static var sampleMix: MusicMix? {
        guard CommandLine.arguments.contains("--demo-mix") else { return nil }
        let songs: [(id: String, title: String, artist: String, length: String)] = [
            ("fJ9rUzIMcZQ", "melt", "BIN", "3:20"), ("dQw4w9WgXcQ", "D(evil) feat. yama", "春野", "2:37"),
            ("S-Xm7s9eGxU", "Gymnopédie No.1", "Satie", "3:36"), ("kJQP7kiw5Fk", "インスタント", "BIN", "3:02"),
            ("JGwWNGJdvx8", "金木犀 feat.Ado", "くじら", "4:21"), ("9bZkp7q19f0", "Sleeping town (feat. yama)", "くじら", "3:18"),
            ("CvFH_6DNRCY", "Clair de Lune", "Debussy", "5:01"), ("djV11Xbc914", "Autumn Leaves", "Bill Evans", "5:58"),
            ("jNQXAC9IVRw", "snow jam", "Rin音", "3:15"), ("w6uX9jamcwQ", "Blue in Green", "Miles Davis", "5:37"),
        ]
        let tracks = songs.map { VideoSummary(id: $0.id, title: "\($0.title) - \($0.artist)", author: "\($0.artist) - Topic", channelId: nil,
                                              duration: $0.length, thumbnail: thumbnailURL(for: $0.id), views: nil, published: nil) }
        return MusicMix(title: "Calm Evening", reason: "Your evening mix", artists: "BIN, 春野 and more", tracks: tracks,
                        part: TasteProfile.part(of: .now), why: [.init(symbol: "moon", text: "Songs you play in the evening")])
    }

    /// `--demo-timeline <click|drag|mixed>`: presses on the player's bar, by themselves.
    static let timelineTest = value("--demo-timeline")

    /// `--demo-feed-arrivals <seconds>`: a made-up feed on Home, with new videos every so often.
    static let feedArrivals = value("--demo-feed-arrivals").flatMap(Double.init)

    @MainActor
    static func seedIfNeeded(_ context: ModelContext) {
        seedContinue(context)
        seedWatchLater(context)
        seedPlaylist(context)
        seedPlaylists(context)
        seedWatchLog(context)
        seedStarted(context)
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
        context.saveOrLog()
    }
}

/// `--demo-sample`: videos that need nothing from YouTube, for trying the player, its queue and every
/// page around it without adding to the requests this connection makes.
enum DemoSample {
    static let isOn = CommandLine.arguments.contains("--demo-sample")
    static let stream = URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8")!
    /// The sample stream's own length.
    static let length = 600

    /// What the engine would have said. Anything there's no sample of fails, as with no connection.
    static func answer(to function: String, _ args: [String: Any]) throws -> Data? {
        guard isOn else { return nil }
        let id = args["id"] as? String ?? "sample"
        switch function {
        case "video" where id.hasPrefix("gone"):
            throw YouTubeEngine.EngineError.js("This video is private.")
        case "video":
            return try JSONSerialization.data(withJSONObject: [
                "id": id, "title": "Sample \(id)", "author": "Sample Channel", "channelId": "UCsample", "description": "0:00 Opening",
                "lengthSeconds": length, "viewCount": 1234, "isLive": false, "hlsManifestUrl": stream.absoluteString,
                "captions": CommandLine.arguments.contains("--demo-captions") ? [["url": "https://example.invalid/captions", "language": "en", "name": "English", "isAuto": false] as [String: Any]] : [],
                "formats": [], "route": "hls"] as [String: Any])
        case "several":
            return try JSONSerialization.data(withJSONObject: ["gone": [], "videos": (args["ids"] as? [String] ?? []).map { ["id": $0, "title": "", "duration": "9:36", "views": "38K views"] }] as [String: Any])
        case "watchExtras":
            return try JSONSerialization.data(withJSONObject: [
                "description": CommandLine.arguments.contains("--demo-comments")
                    ? (1...14).map { "Paragraph \($0) of a long description, with enough words in it to run over more than one line on a television across the room, as many real ones do." }.joined(separator: "\n\n")
                    : "A sample video.", "published": "Dec 1, 2026", "subscriberCount": "1K subscribers",
                "related": (1...6).map { ["id": "sample0000\($0)", "title": "Next Sample \($0)", "author": "Sample Channel", "duration": "10:00", "views": "\($0 * 47)K views", "published": "\($0) days ago"] },
                "chapters": (0..<8).map { ["title": "Chapter \($0 + 1)", "start": Double($0 * 75)] as [String: Any] }] as [String: Any])
        case "comments" where CommandLine.arguments.contains("--demo-comments"):
            // A page that arrives, a second that fails the first time it's asked for, then arrives.
            let more = args["token"] as? String != nil
            if more, !refusedComments { refusedComments = true; throw URLError(.networkConnectionLost) }
            return try JSONSerialization.data(withJSONObject: [
                "count": "9",
                "comments": (more ? 7...9 : 1...6).map { ["id": "c\($0)", "author": "@viewer\($0)", "text": $0 == 2 ? "The good part starts at ۲:۱۵ and again at 3:30" : "Sample comment \($0)", "isPinned": false, "isOwner": false] as [String: Any] },
                "next": more ? NSNull() : "more" as Any] as [String: Any])
        case "search":
            let pictures = ["aqz-KE-bpKQ", "eRsGyueVLvQ", "WxfZkMm3wcg", "jNQXAC9IVRw", "9bZkp7q19f0", "w6uX9jamcwQ", "fJ9rUzIMcZQ", "kJQP7kiw5Fk"]
            return try JSONSerialization.data(withJSONObject: ["videos": pictures.enumerated().map { place, id in
                ["id": id, "title": "Found Video \(place + 1)", "author": "Sample Channel", "channelId": "UCsample", "duration": "\(9 + place):36",
                 "views": "\(38 + place * 41)K views", "published": "\(place + 1) days ago"] as [String: Any]
            }] as [String: Any])
        case "channel":
            let pictures = ["aqz-KE-bpKQ", "eRsGyueVLvQ", "WxfZkMm3wcg", "jNQXAC9IVRw", "9bZkp7q19f0", "w6uX9jamcwQ", "fJ9rUzIMcZQ", "kJQP7kiw5Fk"]
            return try JSONSerialization.data(withJSONObject: [
                "id": id, "name": "Sample Channel", "handle": "@sample", "subscriberCount": "1.24M subscribers", "videoCount": "186 videos",
                "description": "Slow answers to quick questions about the sky. A new one most Fridays, from a shed with a hole in the roof. Write in with yours, and it may be the next one.",
                "avatar": "https://i.ytimg.com/vi/eRsGyueVLvQ/hqdefault.jpg", "banner": "https://i.ytimg.com/vi/aqz-KE-bpKQ/maxresdefault.jpg",
                "videos": (0..<24).map { place in
                    ["id": place < pictures.count ? pictures[place] : "sample1\(String(format: "%04d", place))", "title": place % 5 == 1 ? "A longer title that runs on to a second line, number \(place + 1)" : "Sample Video \(place + 1)",
                     "channelId": id, "duration": "\(9 + place):36", "views": "\(38 + place * 41)K views", "published": place == 0 ? "40 minutes ago" : "\(place) days ago"] as [String: Any]
                }] as [String: Any])
        default:
            throw URLError(.notConnectedToInternet)
        }
    }
    private nonisolated(unsafe) static var refusedComments = false
}
#endif
