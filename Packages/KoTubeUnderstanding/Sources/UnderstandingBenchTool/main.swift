import Foundation
import KoTubeUnderstanding

/// `understanding-bench <cases.json> <KoTube backup.json | video-notes.json> [--quiet]`
/// `understanding-bench --hints <KoTube backup.json> <hints.json>`
///
/// Scores the readings a backup (or a notes file) holds against the hand-written cases. Nothing is
/// fetched and nothing is written: the same files give the same score every time. With `--hints`, works
/// out what each channel usually is from a backup's history and readings, for `--notes-bench --hints`.
struct Note: Decodable {
    var kind: String
    var topics: [String]
    var area: String?
    var work: String?
    var core: [String]?
}

struct Notes: Decodable { var notes: [String: Note] }

struct Backup: Decodable {
    struct Learned: Decodable { var notes: Data? }
    struct Viewing: Decodable { var videoId: String?; var channelName: String? }
    struct Library: Decodable { var watchTime: [Viewing]? }
    var learned: Learned?
    var library: Library?
}

func notes(in file: Data) throws -> [String: Note] {
    // A backup holds the notes packed (compressed JSON); a notes file is that JSON as it is.
    let notesJSON: Data
    if let backup = try? JSONDecoder().decode(Backup.self, from: file), let packed = backup.learned?.notes {
        notesJSON = try (packed as NSData).decompressed(using: .lzfse) as Data
    } else {
        notesJSON = file
    }
    return try JSONDecoder().decode(Notes.self, from: notesJSON).notes
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--") }
if CommandLine.arguments.contains("--hints") {
    guard arguments.count == 2 else { fail("usage: understanding-bench --hints <KoTube backup.json> <hints.json>") }
    do {
        let file = try Data(contentsOf: URL(fileURLWithPath: arguments.first!))
        let read = try notes(in: file)
        let viewings = (try JSONDecoder().decode(Backup.self, from: file)).library?.watchTime ?? []
        var seen = Set<String>()
        let sightings = viewings.compactMap { viewing -> ChannelHints.Sighting? in
            guard let id = viewing.videoId, let channel = viewing.channelName, seen.insert(id).inserted, let note = read[id],
                  !["music", "musicLive"].contains(note.kind) else { return nil }
            return ChannelHints.Sighting(channel: channel, kind: note.kind, subject: note.work ?? note.topics.first)
        }
        let hints = ChannelHints.build(sightings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(hints).write(to: URL(fileURLWithPath: arguments.last!))
        print("\(hints.count) channels")
        exit(0)
    } catch {
        fail("Couldn't read: \(error.localizedDescription)")
    }
}
guard arguments.count == 2 else { fail("usage: understanding-bench <cases.json> <KoTube backup.json | video-notes.json> [--quiet]") }
let paths = Array(arguments)
let quiet = CommandLine.arguments.contains("--quiet")

do {
    let cases = try JSONDecoder().decode([UnderstandingBench.Case].self, from: Data(contentsOf: URL(fileURLWithPath: paths[0])))
    let read = try notes(in: try Data(contentsOf: URL(fileURLWithPath: paths[1])))
    let readings = read.mapValues { UnderstandingBench.Reading(kind: $0.kind, field: $0.area, subjects: $0.topics, core: $0.core, work: $0.work) }
    print(UnderstandingBench.describe(UnderstandingBench.score(cases, readings: readings), showingMisses: !quiet))
} catch {
    fail("Couldn't read: \(error.localizedDescription)")
}
