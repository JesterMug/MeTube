#if DEBUG && !os(tvOS)
import Foundation
import SwiftData

extension EngineCheck {
    /// `MeTube --recap-write-check [runs]`: builds a sample year in a throwaway in-memory library
    /// (never the real one), prints the facts Apple Intelligence is given and the captions it writes,
    /// a few times over, so the prompt can be judged on what it actually produces. Needs Apple
    /// Intelligence on this Mac.
    static func recapWriteCheckAndExit() -> Never {
        let args = CommandLine.arguments
        let runs = args.firstIndex(of: "--recap-write-check").flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil } ?? 2
        Task { @MainActor in
            do {
                let container = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let context = container.mainContext
                let profile = Profiles.currentId
                let calendar = Calendar.current
                let year = calendar.component(.year, from: .now)
                func log(_ id: String, _ title: String, _ channel: String, month: Int, day: Int, hour: Int, seconds: Double, length: Int?,
                         kind: String? = nil, source: String = WatchSession.measured) {
                    guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)), date < .now else { return }
                    let session = WatchSession(videoId: id, title: title, channelId: "UC" + channel, channelName: channel,
                                               startedAt: date, seconds: seconds, lengthSeconds: length, source: source)
                    session.profileId = profile
                    session.kind = kind
                    context.insert(session)
                }
                // A chess-and-hardware viewer who listens to Queen and one podcast.
                for week in 0..<40 {
                    let month = 1 + week / 4, day = 1 + (week % 4) * 7
                    log("chess\(week)", "World Chess Championship Game \(week % 14 + 1) Recap", "ChessCorner", month: month, day: day, hour: 22, seconds: 1500, length: 1800)
                    if week % 2 == 0 { log("ltt\(week)", "Building a silent gaming PC, part \(week / 2 + 1)", "Circuit Lab", month: month, day: day + 1, hour: 21, seconds: 700, length: 900) }
                    if week % 3 == 0 { log("sab\(week)", "Why physicists still argue about time", "Veritasium", month: month, day: day + 2, hour: 23, seconds: 500, length: 620) }
                    log("song\(week % 6)", ["Bohemian Rhapsody", "Don't Stop Me Now", "Under Pressure", "Radio Ga Ga", "Somebody to Love", "Killer Queen"][week % 6],
                        week % 6 == 5 ? "David Bowie - Topic" : "Queen - Topic", month: month, day: day + 3, hour: 8, seconds: 0, length: nil, kind: WatchKind.music, source: "takeout")
                    log("song0", "Bohemian Rhapsody", "Queen - Topic", month: month, day: day + 4, hour: 8, seconds: 0, length: nil, kind: WatchKind.music, source: "takeout")
                    if week % 5 == 0 { log("pod\(week)", "The Deep Dive Podcast #\(40 + week / 5): Why everything takes longer", "The Deep Dive Podcast", month: month, day: day + 5, hour: 18, seconds: 3600, length: 4800) }
                }
                // A late find that climbs into the top five (and has the last months to itself).
                for week in 0..<14 {
                    let month = 8 + week / 4, day = 2 + (week % 4) * 7
                    for part in 0..<3 {
                        log("zip\(week)-\(part)", ["Fixing my 3D printer's warped bed", "The best 3D printing upgrades", "Printing a working gearbox"][part],
                            "Zip Tie Tech", month: month, day: day, hour: 19 + part, seconds: 1100, length: 1200)
                    }
                }
                for part in 0..<6 { log("desk\(part)", "Building a Desk, Part \(part + 1)", "Slow Workshop", month: 3, day: 14, hour: 10 + part, seconds: 1200, length: 1320) }
                try context.save()

                let recap = await LibraryMaintenance(modelContainer: container).recap(for: .year(year), profile: profile)
                let interests = ["Chess", "PC building", "Physics"]
                print("FACTS\n" + RecapWriter.facts(for: recap, interests: interests))
                print("\nSTANDARD")
                for (name, text) in rows(.rules(for: recap)) { print("  \(name): \(text)") }
                guard AppleIntelligence.isReady else { print("\nApple Intelligence isn't available here: \(AppleIntelligence.status)"); exit(0) }
                for run in 1...max(1, runs) {
                    let start = Date.now
                    let reading = await RecapWriter.read(recap, interests: interests)
                    print("\nRUN \(run) (\(Int(Date.now.timeIntervalSince(start))) s): title \(reading?.theme ?? "–"), "
                          + "top channel about \(reading?.topChannelTopic ?? "–"), mostly \(reading?.mainTopic ?? "–"), channels "
                          + recap.topChannels.map { "\($0.name): \(reading?.channelTopics?[$0.id] ?? "–")" }.joined(separator: ", "))
                    let captions = RecapCaptions.rules(for: recap, reading: reading)
                    for (name, text) in rows(captions) where rows(.rules(for: recap)).first(where: { $0.0 == name })?.1 != text {
                        print("  \(name): \(text)")
                    }
                }
                exit(0)
            } catch {
                print("✗ \(error)")
                exit(1)
            }
        }
        dispatchMain()
    }

    private static func rows(_ captions: RecapCaptions) -> [(String, String)] {
        [("intro", captions.intro), ("time", captions.time), ("topChannel", captions.topChannel), ("channels", captions.channels),
         ("videos", captions.videos), ("music", captions.music), ("podcasts", captions.podcasts), ("clock", captions.clock),
         ("rhythm", captions.rhythm), ("binge", captions.binge), ("finish", captions.finish), ("koTube", captions.koTube),
         ("discoveries", captions.discoveries), ("personality", captions.personality)]
    }
}
#endif
