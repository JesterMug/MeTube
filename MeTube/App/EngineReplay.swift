#if DEBUG
import Foundation
import os

/// `--engine-record <folder>` keeps what YouTube answers the engine, in the order asked; `--engine-replay
/// <folder>` gives the same answers back without asking it anything. For measuring the engine again and again
/// without adding to the requests this connection makes.
enum EngineReplay {
    private static let recording = DemoLaunch.value("--engine-record").map { URL(filePath: $0) }
    private static let replaying = DemoLaunch.value("--engine-replay").map { URL(filePath: $0) }
    private static let counts = OSAllocatedUnfairLock(initialState: [String: Int]())

    /// Where a request's answer is: its address without the details, and which one of those it is.
    private static func file(_ url: URL, in folder: URL) -> URL {
        let name = url.path.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined().suffix(80)
        let number = counts.withLock { $0[String(name), default: 0] += 1; return $0[String(name)]! }
        return folder.appending(path: "\(name)-\(number)")
    }

    static func answer(to url: URL) -> (type: String, body: Data)? {
        guard let replaying else { return nil }
        let file = file(url, in: replaying)
        guard let body = try? Data(contentsOf: file) else { print("[replay] nothing kept for \(file.lastPathComponent)"); return nil }
        return ((try? String(contentsOf: file.appendingPathExtension("type"), encoding: .utf8)) ?? "text/plain", body)
    }

    static func keep(_ body: Data, _ type: String?, for url: URL) {
        guard let recording else { return }
        let file = file(url, in: recording)
        try? FileManager.default.createDirectory(at: recording, withIntermediateDirectories: true)
        try? body.write(to: file)
        try? Data((type ?? "text/plain").utf8).write(to: file.appendingPathExtension("type"))
    }
}
#endif
