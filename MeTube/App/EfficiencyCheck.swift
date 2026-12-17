#if DEBUG && !os(tvOS)
import Foundation
import SwiftData

extension EngineCheck {
    /// Part of `--library-check`: that what was made cheaper still does what it did.
    @MainActor
    static func efficiencyChecks(in root: URL) async throws -> [(name: String, actual: String, wanted: String)] {
        var found: [(name: String, actual: String, wanted: String)] = []
        func expect(_ name: String, _ actual: some Equatable, _ wanted: some Equatable) { found.append((name, "\(actual)", "\(wanted)")) }
        // Who goes first at the engine, what it keeps, and how often the widgets and the watch log are written.
        let turns = EngineTurns()
        var order: [String] = []
        let first = Task { @MainActor in try? await turns.take { order.append("front"); try await Task.sleep(for: .milliseconds(120)); order.append("front done") } }
        try? await Task.sleep(for: .milliseconds(20))
        let quiet = (0..<4).map { number in
            Task { @MainActor in
                try? await EngineTurns.$current.withValue(.quiet) {
                    try await turns.take {
                        order.append("quiet")
                        // (What it asks in turn doesn't wait for itself.)
                        try await turns.take { try await Task.sleep(for: .milliseconds(number < 2 ? 80 : 1)) }
                        order.append("quiet done")
                    }
                }
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        quiet[3].cancel()
        _ = await first.value
        for task in quiet { _ = await task.value }
        var atOnce = 0, mostAtOnce = 0
        for step in order { atOnce += step == "quiet" ? 1 : step == "quiet done" ? -1 : 0; mostAtOnce = max(mostAtOnce, atOnce) }
        expect("engine: quiet questions wait for the one someone asked, then go two at a time, and one given up isn't asked",
               [order.prefix(2).joined(separator: ", "), "\(order.count { $0 == "quiet" }) asked", "\(mostAtOnce) at once"], ["front, front done", "3 asked", "2 at once"])
        let keptIn = root.appending(path: "kept", directoryHint: .isDirectory)
        for name in ["one", "two", "three", "four"] { EngineKept.keep(name, for: name, in: keptIn); try? await Task.sleep(for: .milliseconds(15)) }
        EngineKept.keep("outside", for: "../outside", in: keptIn)
        expect("engine: the newest three player scripts worked out are kept, and only under names of their own",
               [EngineKept.read("one", in: keptIn), EngineKept.read("two", in: keptIn), EngineKept.read("four", in: keptIn), EngineKept.read("../outside", in: keptIn)].map { $0 ?? "-" },
               ["-", "two", "four", "-"])
        let waiting = DownloadManager.shared.mark(for: "aqz-KE-bpKQ"), other = DownloadManager.shared.mark(for: "cadence01aa")
        var marks = ["\(waiting.state?.rawValue ?? "none")"]
        DownloadManager.shared.showDemo()
        marks += ["\(waiting.state?.rawValue ?? "none") \(waiting.progress)", "\(DownloadManager.shared.mark(for: "eRsGyueVLvQ").state?.rawValue ?? "none")", "\(other.state?.rawValue ?? "none")"]
        DownloadManager.shared.showDemo(false)
        marks.append("\(waiting.state?.rawValue ?? "none")")
        expect("downloads: each card's mark follows its own video alone", marks, ["none", "finished 1.0", "finished", "none", "none"])
        let sitting = WatchTimeTracker(videoId: "cadence01aa", title: "Cadence", channelId: nil, channelName: nil, lengthSeconds: 3_600)
        let logBook = ModelContext(try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)))
        var logged: [Double] = []
        for (watched, now) in [(5.0, false), (12, false), (42, false), (72, false), (135, false), (165, false), (170, true)] {
            sitting.pretend(watched: watched)
            sitting.write(into: logBook, now: now)
            logged.append((try? logBook.fetch(FetchDescriptor<WatchSession>()))?.first?.seconds ?? 0)
        }
        expect("watch log: written once it counts, then every two minutes of playing, and at once on a pause", logged, [0, 12, 12, 12, 135, 135, 170] as [Double])
        var reloads = ShelfReloads()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let asked = [reloads.isDue(newList: false, isPlaying: true, now: start), reloads.isDue(newList: false, isPlaying: true, now: start + 30), reloads.isBehind,
                     reloads.isDue(newList: true, isPlaying: true, now: start + 60), reloads.isDue(newList: false, isPlaying: true, now: start + 90),
                     reloads.isDue(newList: false, isPlaying: false, now: start + 95), reloads.isBehind, reloads.isDue(newList: false, isPlaying: true, now: start + 800)]
        expect("widgets: told at once of another video and when playing stops, now and then of a bar moving", asked, [true, false, true, true, false, true, false, true])
        return found
    }
}
#endif
