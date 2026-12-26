import CryptoKit
import Foundation

/// What comes from outside this library (a shared playlist other people can change, a backup, an import, SharePlay),
/// checked before it's kept. An ID becomes part of a file's name and a length is added up with others, so neither is
/// taken as it comes.
enum Incoming {
    /// Letters, figures, "-" and "_" only, as every ID of YouTube's and KoTube's own is: nothing that means something in a path.
    static func isPlainId(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "_"): true
            default: false
            }
        }
    }

    /// A profile's ID. The main profile's is empty.
    static func isProfileId(_ id: String) -> Bool { id.isEmpty || isPlainId(id) }

    /// The name of a video's own folder or file. An ID that isn't one gets a name of its own that can't lead anywhere else.
    static func fileName(for id: String) -> String {
        isPlainId(id) ? id : "other-" + SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// No video is longer than a week.
    static let longest = 7 * 86_400

    /// A video's length in seconds, or nil where it can't be one.
    static func length(_ seconds: Int?) -> Int? { seconds.flatMap { (0...longest).contains($0) ? $0 : nil } }
    static func length(_ seconds: Double?) -> Int? { seconds.flatMap { $0 >= 0 && $0 <= Double(longest) ? Int($0) : nil } }

    /// Time spent on one video, or a place in it.
    static func time(_ seconds: Double) -> Double { seconds.isFinite ? min(max(seconds, 0), Double(longest)) : 0 }

    /// A cover is a small JPEG. Anything far larger isn't one.
    static let largestCover = 4 * 1_024 * 1_024
    static func cover(_ data: Data?) -> Data? { data.flatMap { $0.count <= largestCover ? $0 : nil } }
}

extension Sequence<Int> {
    /// Lengths added up. (One saved before they were checked can be any number, and a sum too large to hold stops the app.)
    var totalLength: Int { reduce(0) { $0 + Swift.min(Swift.max($1, 0), Incoming.longest) } }
}
