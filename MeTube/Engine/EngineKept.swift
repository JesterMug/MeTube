import Foundation

/// What youtubei.js works out from YouTube's player script, kept between launches. The script is close to
/// four megabytes and takes seconds to read, all on the engine's one queue, and changes every few days:
/// it was fetched and read again after every launch that needed the route it's for. In Caches: the system may
/// clear it, and it's then worked out again.
enum EngineKept {
    /// The newest few only (YouTube runs a couple of versions side by side).
    static let most = 3
    static let largest = 4 * 1024 * 1024

    static var folder: URL { URL.cachesDirectory.appending(path: "MeTube/Player", directoryHint: .isDirectory) }

    /// A name that's a file's and nothing else (the script chooses it).
    private static func file(_ key: String, in folder: URL) -> URL? {
        guard !key.isEmpty, key.count <= 64, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return folder.appending(path: key + ".txt")
    }

    static func read(_ key: String, in folder: URL = folder) -> String? {
        file(key, in: folder).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// Nil: forgotten.
    static func keep(_ value: String?, for key: String, in folder: URL = folder) {
        guard let file = file(key, in: folder) else { return }
        let files = FileManager.default
        guard let value, value.utf8.count <= largest else { try? files.removeItem(at: file); return }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(value.utf8).write(to: file, options: .atomic)
        let kept = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        guard kept.count > most else { return }
        func written(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        for old in kept.sorted(by: { written($0) > written($1) }).dropFirst(most) { try? files.removeItem(at: old) }
    }
}
