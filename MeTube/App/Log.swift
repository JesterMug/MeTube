import Foundation
import os

/// The app's logs, in the system log (Console, `log stream --predicate 'subsystem == "dev.metube.app"'`),
/// by area. Dynamic values stay private (redacted) unless marked public.
enum Log {
    private static let subsystem = "dev.metube.app"

    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let feed = Logger(subsystem: subsystem, category: "feed")
    static let downloads = Logger(subsystem: subsystem, category: "downloads")
    static let library = Logger(subsystem: subsystem, category: "library")
    /// iCloud: what was sent and brought in, and any save that was refused.
    static let sync = Logger(subsystem: subsystem, category: "sync")
    static let playback = Logger(subsystem: subsystem, category: "playback")
    static let sharePlay = Logger(subsystem: subsystem, category: "shareplay")
    static let intelligence = Logger(subsystem: subsystem, category: "intelligence")

    /// Text from elsewhere (an engine's message, a player's note) without any address or video's ID in it:
    /// what was watched, and the links it came by, stay out of the system log.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"[a-zA-Z][a-zA-Z0-9+.-]*://[^\s"'<>]+"#, with: "(address)", options: .regularExpression)
            // Eleven characters with a capital, digit or dash among them ("unavailable" is only a word).
            .replacingOccurrences(of: #"(?<![\w-])(?![A-Z]?[a-z]+(?![\w-]))(?![a-z]+-[a-z]+(?![\w-]))[\w-]{11}(?![\w-])"#, with: "(video)", options: .regularExpression)
    }
}

extension Error {
    /// For the log: what kind of failure, and its number. Never its whole description, which can hold the
    /// address asked for, a record's name or what a model was asked.
    var logged: String {
        let error = self as NSError
        var text = "\(error.domain) \(error.code)"
        // (A Swift error's case, less anything it carries: "timeout", not what timed out.)
        if !(type(of: self) is NSError.Type), let name = String(describing: self).split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }).first, name.count <= 40 {
            text += " \(name)"
        }
        if let under = error.userInfo[NSUnderlyingErrorKey] as? NSError { text += " (\(under.domain) \(under.code))" }
        // (iCloud, when only some of what was sent was refused: why, without which.)
        if let parts = error.userInfo["CKPartialErrors"] as? [AnyHashable: NSError] {
            text += " [" + Set(parts.values.map { "\($0.code)" }).sorted().joined(separator: ", ") + "]"
        }
        return text
    }
}
