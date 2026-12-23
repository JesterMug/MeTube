import Foundation
import os

/// What went wrong between the engine and YouTube, told apart: the connection, a hiccup worth asking
/// about again, or YouTube saying it has been asked too much.
enum EngineTrouble {
    // MARK: The connection

    /// A failed request goes to the script as text and comes back as text, in the language of the device.
    /// Its number goes with it, so it's known for what it is on the way out.
    static func marked(_ error: Error) -> String {
        guard let error = error as? URLError else { return error.localizedDescription }
        return "[net \(error.code.rawValue)] \(error.localizedDescription)"
    }

    /// The connection's failure behind an engine's message, when that's what it was.
    static func connection(in message: String) -> URLError? {
        guard let match = message.firstMatch(of: #/\[net (-?\d+)\]/#), let code = Int(match.1) else { return nil }
        let error = URLError(URLError.Code(rawValue: code))
        return isConnection(error) ? error : nil
    }

    /// Nothing to do with the video, or with what YouTube allows: the request didn't get through.
    static func isConnection(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .callIsActive, .timedOut,
                .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed, .cannotLoadFromNetwork].contains(error.code)
    }

    // MARK: Asking again

    /// Why the full streams (`hls`) were passed over is worth a second question: a dropped connection, a server
    /// error, or an answer that came without them. Never when YouTube says no, or that it's being asked too much.
    static func isPassing(_ reason: String) -> Bool {
        if isRefusal(reason) { return false }
        if connection(in: reason) != nil || reason.contains("no HLS manifest") { return true }
        return reason.firstMatch(of: #/status code 5\d\d/#) != nil
    }

    /// Whether the full streams were passed over for a reason worth asking about again.
    static func missedFullStreams(_ skipped: [String]) -> Bool {
        skipped.contains { $0.hasPrefix("hls:") && isPassing($0) }
    }

    /// YouTube has had enough of this connection for now (the bot check, too many requests).
    static func isRefusal(_ text: String) -> Bool {
        text.range(of: "not a bot|status code 429|try again later", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// Asked too much, YouTube starts refusing videos themselves. So once it says so, everything nobody is waiting
/// for (lengths, kinds, mixes) stops for a while, and what's left of its patience goes to what you open.
final class EngineRest: Sendable {
    static let shared = EngineRest(defaults: .standard)

    struct Spell: Equatable, Sendable {
        var until: Date
        var length: TimeInterval
    }
    static let shortest: TimeInterval = 15 * 60, longest: TimeInterval = 2 * 3600

    /// The next rest: longer each time it's refused again soon after the last one, and one is never cut short.
    static func next(after last: Spell?, now: Date) -> Spell {
        guard let last, now.timeIntervalSince(last.until) < longest else { return Spell(until: now + shortest, length: shortest) }
        // (Several refused at once are one refusal.)
        guard now >= last.until else { return last }
        let length = min(last.length * 2, longest)
        return Spell(until: now + length, length: length)
    }

    private static let key = "engine.rest"
    private let spell: OSAllocatedUnfairLock<Spell?>
    private nonisolated(unsafe) let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let kept = defaults.array(forKey: Self.key) as? [Double]
        spell = OSAllocatedUnfairLock(initialState: kept.flatMap { $0.count == 2 ? Spell(until: Date(timeIntervalSince1970: $0[0]), length: $0[1]) : nil })
    }

    /// (A clock put back doesn't leave it resting for days.)
    func isOn(now: Date = .now) -> Bool {
        spell.withLock { $0 }.map { $0.until > now && $0.until.timeIntervalSince(now) <= Self.longest } ?? false
    }

    func refused(now: Date = .now) {
        let (before, after) = spell.withLock { spell in
            let before = spell
            spell = Self.next(after: spell, now: now)
            return (before, spell)
        }
        guard let after, after != before else { return }
        defaults.set([after.until.timeIntervalSince1970, after.length], forKey: Self.key)
        Log.engine.notice("YouTube is being asked too much: nothing in the background for \(Int(after.length / 60)) minutes")
    }

    /// Whether an answer to a video's own request is the bot check (it comes as an answer like any other).
    static func isRefusal(status: Int, path: String, body: Data) -> Bool {
        if status == 429 { return true }
        // (Only what it says of playing this video, near the top: the same words elsewhere mean nothing.)
        guard path.hasSuffix("/player"), let start = body.range(of: Data("playabilityStatus".utf8))?.lowerBound else { return false }
        return EngineTrouble.isRefusal(String(decoding: body[start..<min(start + 1500, body.endIndex)], as: UTF8.self))
    }
}
