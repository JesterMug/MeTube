#if DEBUG && os(macOS)
import Foundation
import SwiftData

extension EngineCheck {
    /// `--perf-check`: how long the work behind the screens takes, with a full profile: 5,000 videos read, 6,000
    /// viewings, 1,500 videos to choose from. Made up, in memory: nothing is fetched and nothing kept.
    static func perfCheckAndExit() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        func timed(_ name: String, _ times: Int = 5, _ body: () -> Void) {
            var best = Double.infinity
            for _ in 0..<times {
                let start = ContinuousClock.now
                body()
                let took = start.duration(to: .now).components
                best = min(best, Double(took.seconds) * 1000 + Double(took.attoseconds) / 1e15)
            }
            print(String(format: "%8.2f ms  %@", best, name))
        }
        let words = (0..<400).map { "subject\($0)" }, kinds = ["explainer", "comedy", "gameplay", "documentary", "review", "music", "tutorial"]
        var notes: [String: VideoNote] = [:]
        for index in 0..<5_000 {
            notes["v\(index)"] = VideoNote(kind: kinds[index % 7], topics: (0..<4).map { "\(words[(index * 7 + $0 * 13) % 400]) \(words[(index + $0) % 400])" }, moods: ["thoughtful", "exciting"],
                                           energy: index % 3, seriousness: index % 3, isDark: false, people: ["Person \(index % 60)"], language: "en",
                                           outline: (0..<6).map { section in (0..<4).map { words[(index + section * 5 + $0) % 400] } }, level: index % 3, style: "narrated")
        }
        let now = Date.now
        let viewings = (0..<6_000).map { index in
            TasteProfile.Viewing(videoId: "v\(index % 4_500)", title: "A title about \(words[index % 400]) and \(words[(index * 3) % 400]) number \(index)", channelId: "UC\(index % 300)", channelName: "Channel \(index % 300)",
                                 startedAt: now.addingTimeInterval(-Double(index) * 5_000), seconds: 500, length: 700, isMusic: index % 7 == 5)
        }
        let signs = (0..<400).map { TasteSignals.Sign(act: .replayedPart, videoId: "v\($0)", text: "t", at: now, seconds: 60, length: 600) }
        var record = TasteProfile()
        timed("building the profile (daily, in the background)", 2) { record = TasteProfile.build(from: viewings, signs: signs, now: now, note: { notes[$0] }) }
        let videos = (0..<1_500).map { index in
            VideoSummary(id: "v\(index * 3)", title: "Something about \(words[index % 400]) with \(words[(index * 11) % 400])", author: "Channel \(index % 300)", channelId: "UC\(index % 300)",
                         duration: "12:34", thumbnail: nil, views: nil, published: "2 days ago")
        }
        for (id, note) in notes { VideoNotes.add(note, for: id) }
        timed("how well 1,500 videos fit") { for video in videos { _ = record.fit(video, now: now) } }
        timed("the same, many at once") { let matcher = record.matcher(now: now); for video in videos { _ = matcher.fit(video) } }
        let matcher = record.matcher(now: now)
        let apart = videos.filter { abs(matcher.fit($0) - record.fit($0, now: now)) > 0.0001 }.count
        print("          \(apart) of 1,500 judged differently")
        timed("why, for one video", 20) { _ = record.reasons(for: videos[5]) }
        let cached = record
        timed("Pick for Me, matching 1,500") {
            let ask = PickForMe.Ask(words: Array(words.prefix(12)), moods: [], near: Dictionary(uniqueKeysWithValues: words.suffix(60).map { ($0, "x") }), subjects: ["subject1"])
            for video in videos { _ = PickForMe.match(video, ask, note: VideoNotes.of(video.id)) }
        }
        timed("close meanings of 12 words", 3) { _ = PickForMe.near(["space", "chess", "cooking", "car", "piano", "history", "comedy", "film", "ocean", "garden", "coding", "travel"]) }
        timed("the record, saved") { _ = try? JSONEncoder().encode(cached) }
        timed("notes, saved (5,000)", 2) { _ = try? JSONEncoder().encode(notes) }
        let data = (try? JSONEncoder().encode(notes)) ?? Data()
        print("          notes file \(data.count / 1024) KB, record \(((try? JSONEncoder().encode(cached))?.count ?? 0) / 1024) KB")
        timed("notes, read at launch", 2) { _ = try? JSONDecoder().decode([String: VideoNote].self, from: data) }
        let cues = (0..<3_000).map { (at: Double($0) * 1.2, text: "some words about \(words[$0 % 400]) and the \(words[($0 * 5) % 400]) here") }
        timed("what's said in an hour", 2) { _ = VideoInside.said(cues, length: 3_600, replayed: 0.5) }
        let tallied = Dictionary(uniqueKeysWithValues: (0..<3_000).map { ("v\($0)", LibraryMaintenance.VideoTally(title: "t", channel: nil, length: 600, weight: 100)) })
        timed("Recap's subjects", 2) { _ = LibraryMaintenance.interests(in: tallied, note: { notes[$0] }) }
        // After each save while a video plays, with 50,000 videos in History and as many sittings.
        let shelf = URL.temporaryDirectory.appending(path: "KoTubePerf-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            defer { done.signal() }
            guard let container = try? ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(url: shelf.appending(path: "Perf.store"), cloudKitDatabase: .none)) else { return print("no store") }
            let filling = ModelContext(container), profile = Profiles.currentId
            var playing: WatchRecord?
            for index in 0..<50_000 {
                let at = now.addingTimeInterval(-Double(index) * 900)
                let record = WatchRecord(videoId: "v\(index)", title: "A title about number \(index)", author: "Channel \(index % 300)", channelId: "UC\(index % 300)", lengthSeconds: 600, position: Double(index % 600), lastWatched: at)
                filling.insert(record)
                filling.insert(WatchSession(videoId: "v\(index)", title: "A title about number \(index)", channelId: "UC\(index % 300)", channelName: "Channel \(index % 300)", startedAt: at, seconds: 300, lengthSeconds: 600))
                if index == 0 { playing = record }
            }
            try? filling.save()
            guard let entry = playing?.persistentModelID else { return }
            let worker = LibraryMaintenance(modelContainer: container)
            func timed(_ name: String, _ body: () async -> Void) async {
                var took: [Double] = []
                for _ in 0..<5 {
                    let start = ContinuousClock.now
                    await body()
                    took.append(start.duration(to: .now) / .milliseconds(1))
                }
                print(String(format: "%8.2f ms  %@", took.sorted()[2], name))
            }
            await timed("progress bars, all of History (as after every save before)") { _ = await worker.progressByVideo(profile: profile) }
            await timed("progress bars, the one playing") { _ = await worker.progress(ofEntries: [entry], profile: profile) }
            // History as the page read it: every entry, and how it then worked out its rows. (Here on this
            // worker; the page did it on the interface's own thread, after every save.)
            for round in 0..<3 {
                let context = ModelContext(container)
                for again in 0..<2 {
                    let start = ContinuousClock.now
                    let all = (try? context.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile }, sortBy: [SortDescriptor(\.lastWatched, order: .reverse)]))) ?? []
                    var rows = 0, seen = Set<String>()
                    for record in all where seen.insert(record.videoId).inserted { rows += record.lastWatched > .distantPast ? 1 : 0 }
                    print(String(format: "%8.2f ms  History, every entry read (%@, %d rows, round %d)", start.duration(to: .now) / .milliseconds(1), again == 0 ? "opened" : "after a save", rows, round + 1))
                }
            }
            await timed("History, the whole list made in the background") { _ = await worker.historyList(profile: profile) }
            await timed("History, its newest to open the page with") { _ = await worker.historyStart(profile: profile) }
            let whole = await worker.historyList(profile: profile)
            await timed("History, the one playing brought up to date") {
                let (videos, entries) = await worker.historyEntries(changed: [entry], profile: profile)
                var list = whole
                list.replace(videos, with: entries)
            }
            await timed("the widgets' lists") { _ = await worker.widgetLists(profile: profile) }
        }
        done.wait()
        try? FileManager.default.removeItem(at: shelf)
        let perf = "perf-check"
        timed("one small sign noted (file)", 5) { TasteSignals.say(more: true, videos[Int.random(in: 0..<1500)], profile: perf) }
        timed("a pick shown, noted", 5) { TastePassedOver.note("v\(Int.random(in: 0..<9999))", profile: perf, now: now) }
        TasteProfile.erase(perf)
        try? FileManager.default.removeItem(at: TasteProfile.folder.appending(path: "signals-\(perf).json"))
        TasteSignals.reread(perf)
        exit(0)
    }
}
#endif
