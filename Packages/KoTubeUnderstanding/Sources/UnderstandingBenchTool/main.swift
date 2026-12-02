import Foundation
import KoTubeUnderstanding

/// `understanding-bench <cases.json> <KoTube backup.json | video-notes.json> [--quiet]`
///
/// Scores the readings a backup (or a notes file) holds against the hand-written cases. Nothing is
/// fetched and nothing is written: the same files give the same score every time.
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
    var learned: Learned?
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--") }
guard arguments.count == 2 else { fail("usage: understanding-bench <cases.json> <KoTube backup.json | video-notes.json> [--quiet]") }
let paths = Array(arguments)
let quiet = CommandLine.arguments.contains("--quiet")

do {
    let cases = try JSONDecoder().decode([UnderstandingBench.Case].self, from: Data(contentsOf: URL(fileURLWithPath: paths[0])))
    let file = try Data(contentsOf: URL(fileURLWithPath: paths[1]))
    // A backup holds the notes packed (compressed JSON); a notes file is that JSON as it is.
    let notesJSON: Data
    if let backup = try? JSONDecoder().decode(Backup.self, from: file), let packed = backup.learned?.notes {
        notesJSON = try (packed as NSData).decompressed(using: .lzfse) as Data
    } else {
        notesJSON = file
    }
    let notes = try JSONDecoder().decode(Notes.self, from: notesJSON).notes
    let readings = notes.mapValues { UnderstandingBench.Reading(kind: $0.kind, field: $0.area, subjects: $0.topics, core: $0.core, work: $0.work) }
    print(UnderstandingBench.describe(UnderstandingBench.score(cases, readings: readings), showingMisses: !quiet))
} catch {
    fail("Couldn't read: \(error.localizedDescription)")
}
