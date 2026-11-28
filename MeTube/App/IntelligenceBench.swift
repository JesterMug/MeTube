#if DEBUG && os(macOS)
import Foundation
import SwiftData

extension EngineCheck {
    /// `MeTube --intelligence-bench <takeout folder>`: fills the library this copy uses with a large,
    /// real-looking one (the export's subscriptions and playlists, then the newest videos of every
    /// subscribed channel as history and Watch Later), and times everything Apple Intelligence and the
    /// library do with it: how long each takes, and how hard this process worked meanwhile.
    ///
    /// Only for the unsigned test copy, whose library is its own (never the installed app's). The
    /// library is built once and kept, so the app can then be opened on it to see a first launch.
    static func intelligenceBenchAndExit() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        let args = CommandLine.arguments
        let folder = args.firstIndex(of: "--intelligence-bench").flatMap { args.indices.contains($0 + 1) ? URL(fileURLWithPath: args[$0 + 1]) : nil }
        Task { @MainActor in
            let context = LibraryStore.shared.mainContext
            let profile = Profiles.currentId
            if ((try? context.fetchCount(FetchDescriptor<WatchRecord>())) ?? 0) < 100 {
                guard let folder else { print("usage: --intelligence-bench <takeout folder>"); exit(2) }
                await buildLibrary(from: folder, into: context, profile: profile)
            }
            let maintenance = await LibraryMaintenance.background()
            UserDefaults.standard.removeObject(forKey: "watchLog.backfilled.\(profile.isEmpty ? "main" : profile)")
            await maintenance.backfillWatchLog(profile: profile)
            let counts = [(try? context.fetchCount(FetchDescriptor<Subscription>())) ?? 0, (try? context.fetchCount(FetchDescriptor<WatchRecord>())) ?? 0,
                          (try? context.fetchCount(FetchDescriptor<Playlist>())) ?? 0, (try? context.fetchCount(FetchDescriptor<PlaylistItem>())) ?? 0,
                          (try? context.fetchCount(FetchDescriptor<WatchSession>())) ?? 0]
            print("LIBRARY  \(counts[0]) channels, \(counts[1]) in history, \(counts[2]) playlists holding \(counts[3]) videos, \(counts[4]) viewings logged\n")

            print("WITHOUT APPLE INTELLIGENCE")
            await timed("merge duplicates (whole library)") { await maintenance.mergeDuplicates() }
            await timed("progress of every video") { _ = await maintenance.progressByVideo(profile: profile) }
            var taste = Taste()
            await timed("taste (what you watch)") { taste = await maintenance.taste(profile: profile) }
            await timed("topics from repeated words") { _ = Interests.rules(from: taste.recentTitles) }
            let saved = ((try? context.fetch(FetchDescriptor<PlaylistItem>())) ?? []).map(\.summary)
            await timed("For You ranking over \(saved.count) videos") { _ = ForYou.rank(saved, taste: taste, interests: [], limit: 40) }
            await timed("Top Picks from the feed") { _ = TopPicks.inside(saved, taste: taste, interests: []) }
            await timed("library search, plain words") { _ = await LibrarySearch.search("review") }
            let year = RecapPeriod.year(of: .now)
            var recap: Recap?
            await timed("Recap figures for the year") { recap = await maintenance.recap(for: year, profile: profile) }

            guard AppleIntelligence.isReady else { print("\nApple Intelligence isn't available here: \(AppleIntelligence.status)"); exit(0) }
            print("\nWITH APPLE INTELLIGENCE")
            var interests: [Interest] = []
            await timed("topics (Search tiles, Top Picks)") { interests = await Interests.written(from: taste.recentVideos).interests ?? [] }
            print("      → \(interests.map { "\($0.name) [\($0.channels.count) ch, \($0.keywords.prefix(3).joined(separator: " "))]" }.joined(separator: ", "))")
            for request in ["something long I saved last month", "the video about cooking I didn't finish"] {
                await timed("library search: “\(request)”") { _ = await LibrarySearch.search(request) }
            }
            let candidates = ((try? context.fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == "watch-later" }))) ?? [])
                .map { PickForMe.Candidate(video: $0.summary, length: $0.lengthSeconds, addedAt: $0.addedAt) }
            let ranked = PickForMe.ranked(candidates, minutes: nil, taste: taste, progress: [:])
            for mood in ["Something funny", "something relaxing", "learn to code", "music", "space", "cooking dinner", "a workout"] {
                if let words = try? await PickForMe.words(for: mood) { print("      words: \(words.joined(separator: " "))") }
                var picked: [PickForMe.Pick] = []
                await timed("Pick for Me, “\(mood)”, from \(candidates.count) saved") { picked = (try? await PickForMe.picks(from: ranked, mood: mood)) ?? [] }
                for pick in picked { print("      → \(pick.video.title.prefix(60))  —  \(pick.reason)") }
                if picked.isEmpty { print("      → nothing fits") }
            }
            if let recap {
                await timed("Recap captions for the year") { _ = await RecapWriter.read(recap, interests: interests.map(\.name)) }
            }
            exit(0)
        }
        dispatchMain()
    }

    /// `MeTube --mood-bench`: how long Pick for Me waits for a mood's words: asked cold, asked after
    /// the sheet's warm-up, and asked again (remembered). Forgets the remembered words first.
    static func moodBenchAndExit() -> Never {
        Task { @MainActor in
            guard AppleIntelligence.isReady else { print("Apple Intelligence isn't available here: \(AppleIntelligence.status)"); exit(0) }
            UserDefaults.standard.removeObject(forKey: "pickForMe.moodWords")
            UserDefaults.standard.removeObject(forKey: "pickForMe.moodWords.order")
            await timed("cold: “something calm”") { _ = try? await PickForMe.words(for: "something calm") }
            PickForMe.prepareForMood()
            try? await Task.sleep(for: .seconds(3))  // choosing a length meanwhile
            await timed("warmed up: “something to learn”") { _ = try? await PickForMe.words(for: "something to learn") }
            await timed("remembered: “something calm”") { _ = try? await PickForMe.words(for: "something calm") }
            exit(0)
        }
        dispatchMain()
    }

    /// Wall-clock time, and the processor time this process used meanwhile (the model itself runs in a
    /// system process, so its work shows in the first figure, not the second).
    @MainActor
    private static func timed(_ label: String, _ work: () async -> Void) async {
        let began = Date.now, cpu = clock()
        await work()
        let wall = Date.now.timeIntervalSince(began), used = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
        print("  \(label.padding(toLength: 52, withPad: " ", startingAt: 0)) \(String(format: "%7.2f s", wall))   app CPU \(String(format: "%5.2f s", used))")
    }

    @MainActor
    private static func buildLibrary(from folder: URL, into context: ModelContext, profile: String) async {
        do {
            let (result, _) = try TakeoutImporter.run(from: folder, into: context, profile: profile, previous: nil)
            print("Takeout: \(result.summary)")
        } catch {
            print("Takeout: \(error.localizedDescription)")
        }
        // Takeout gives playlist videos as IDs alone: their titles and channels are fetched as the app
        // does after an import, and waited for here.
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            var resumed = false
            TakeoutBackfill.run(in: context) { done, total in
                if done >= total, !resumed { resumed = true; finished.resume() }
            }
        }
        let items = ((try? context.fetch(FetchDescriptor<PlaylistItem>(sortBy: [SortDescriptor(\.videoId)]))) ?? []).filter { !$0.title.isEmpty }
        print("Titled: \(items.count) playlist videos")
        // History: half of them, spread over the past ten months, mostly finished.
        let day = 86_400.0
        var watched = 0
        let later = items.count { $0.playlistId == Playlist.watchLaterId }
        var seen = Set<String>()
        for (index, item) in items.enumerated() where index % 2 == 0 && seen.insert(item.videoId).inserted {
            let length = 300 + (index * 137) % 2400
            let record = WatchRecord(videoId: item.videoId, title: item.title, author: item.author,
                                     // The title lookup gives a channel's name, not its ID: one made from the name stands in.
                                     channelId: item.channelId ?? item.author.map { "UCbench" + $0.filter(\.isLetter) }, lengthSeconds: length,
                                     position: index % 7 == 0 ? Double(length) * 0.4 : Double(length),
                                     lastWatched: Date.now.addingTimeInterval(-Double((index * 53) % 300) * day - Double(index % 20) * 3600))
            context.insert(record)
            watched += 1
        }
        try? context.save()
        print("Built: \(watched) in history, \(later) in Watch Later")
    }
}
#endif
