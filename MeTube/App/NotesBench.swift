#if DEBUG && !os(tvOS)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension EngineCheck {
    /// `--notes-bench <cases.json> <cache folder>`: reads a set of videos whose kind and field are
    /// known, and says how many came out right, and how long each took. What's fetched of each video is kept
    /// in the folder, so a second run asks YouTube nothing and reads the very same material.
    ///
    /// A case: `{"find": "words to search for" or "id": "…", "kinds": ["gameplay"], "areas": ["gaming"], "subject": ["garry"]}`
    /// (any listed kind or field is right; `subject`: words one of which its subjects must hold).
    static func notesBenchAndExit() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        struct Case: Decodable {
            var find: String?
            var id: String?
            var kinds: [String]
            var areas: [String]
            var subject: [String]?
        }
        struct Kept: Codable {
            var id: String
            var title: String
            var text: String
            var isMusic: Bool
            var era: Int?
            var language: String?
            var channel: String?
            var picture: Data?
        }
        let args = CommandLine.arguments.drop { $0 != "--notes-bench" }.dropFirst().prefix { !$0.hasPrefix("-") }.map { $0 }
        Task { @MainActor in
            guard args.count == 2, let data = try? Data(contentsOf: URL(fileURLWithPath: args[0])), let cases = try? JSONDecoder().decode([Case].self, from: data) else {
                print("usage: --notes-bench <cases.json> <cache folder>"); exit(1)
            }
            guard AppleIntelligence.isReady else { print("Apple Intelligence isn't available here: \(AppleIntelligence.status)"); exit(0) }
            let folder = URL(fileURLWithPath: args[1], isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var kindsRight = 0, areasRight = 0, subjectsRight = 0, subjectsAsked = 0, read = 0, seconds = 0.0
            for (index, item) in cases.enumerated() {
                let name = (item.id ?? item.find ?? "\(index)").map { $0.isLetter || $0.isNumber ? $0 : "_" }.map(String.init).joined().prefix(60)
                let file = folder.appending(path: "\(name).json")
                var kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }
                if kept == nil {
                    var id = item.id, title = ""
                    if id == nil, let find = item.find, let found = try? await YouTubeEngine.shared.search(find).videos.first { (id, title) = (found.id, found.title) }
                    guard let id, case .ready(let material) = await VideoNotes.gather(id, title: title) else { print("✗ \(item.find ?? item.id ?? "?"): not fetched"); continue }
                    var picture: Data?
                    if let image = material.picture, let out = CFDataCreateMutable(nil, 0), let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) {
                        CGImageDestinationAddImage(destination, image, nil)
                        if CGImageDestinationFinalize(destination) { picture = out as Data }
                    }
                    kept = Kept(id: id, title: title, text: material.text, isMusic: material.isMusic, era: material.era, language: material.language, channel: material.channel, picture: picture)
                    try? JSONEncoder().encode(kept).write(to: file)
                    // (One at a time, unhurried: YouTube is only asked on the first run.)
                    try? await Task.sleep(for: .seconds(1.5))
                }
                guard let kept else { continue }
                let picture = kept.picture.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                let material = VideoNotes.Material(id: kept.id, text: kept.text, picture: picture, isMusic: kept.isMusic, era: kept.era, language: kept.language, outline: nil, channel: kept.channel)
                let start = Date.now
                guard case .note(let note) = await VideoNotes.read(material) else { print("✗ \(kept.id): not read"); continue }
                let took = Date.now.timeIntervalSince(start)
                read += 1
                seconds += took
                let kindRight = item.kinds.contains(note.kind), areaRight = item.areas.contains(note.area ?? "other")
                var subjectRight: Bool?
                if let wanted = item.subject {
                    subjectsAsked += 1
                    subjectRight = note.topics.contains { topic in wanted.contains { topic.contains($0.lowercased()) } }
                    if subjectRight == true { subjectsRight += 1 }
                }
                if kindRight { kindsRight += 1 }
                if areaRight { areasRight += 1 }
                let title = kept.text.split(separator: "\n").first.map { String($0.dropFirst(7).prefix(60)) } ?? kept.id
                print("\(kindRight ? "✓" : "✗")\(areaRight ? "✓" : "✗")\(subjectRight.map { $0 ? "✓" : "✗" } ?? "·") \(title)\n     \(note.kind) · \(note.area ?? "-") · \(note.topics.joined(separator: " | ")) [\(note.specific ?? "-")] · \(note.moods.joined(separator: " ")) · \(note.people.joined(separator: ", ")) · \(note.language ?? "-") level \(note.level.map(String.init) ?? "-")  \(String(format: "%.1f", took)) s"
                      + (kindRight && areaRight ? "" : "\n     wanted \(item.kinds.joined(separator: "/")) · \(item.areas.joined(separator: "/"))"))
            }
            print("\n\(read) read. Kind right: \(kindsRight) (\(read > 0 ? kindsRight * 100 / read : 0)%). Field right: \(areasRight) (\(read > 0 ? areasRight * 100 / read : 0)%). Subject right: \(subjectsRight) of \(subjectsAsked). \(String(format: "%.1f", read > 0 ? seconds / Double(read) : 0)) s each.")
            exit(0)
        }
        dispatchMain()
    }
}
#endif
