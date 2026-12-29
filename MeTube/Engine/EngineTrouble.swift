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
///
/// Better still is not to get there: YouTube allows a connection so many questions an hour (about a thousand,
/// between all your devices), and opening a video needs a few. What nobody is waiting for has an hourly
/// allowance of its own, well short of that with several devices at it.
final class EngineRest: Sendable {
    static let shared = EngineRest(defaults: .standard, key: "engine.rest")
    /// For channels' lists of videos, which YouTube goes on answering while it refuses videos. They rest only
    /// when one of them is refused.
    static let lists = EngineRest(defaults: .standard, key: "engine.rest.lists", allowance: listAllowance)
    /// For what's asked about a video beside the way it's played: the website's own question, which has its category, and
    /// the iPhone app's, which has its captions. YouTube asks those two to prove they're no bot while it answers the
    /// others, so being refused them says nothing of the rest.
    static let asides = EngineRest(defaults: .standard, key: "engine.rest.asides")
    /// For the videos you open. On only when a video's own streams are what was refused (a search or a list refused says
    /// nothing about them), and over as soon as one plays.
    static let videos = EngineRest(defaults: .standard, key: "engine.rest.videos")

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

    /// What's asked in the background in an hour, counted from the first question of it.
    struct Hour: Equatable, Sendable {
        var began: Date
        var asked: Int

        func isOver(_ now: Date) -> Bool { now.timeIntervalSince(began) >= 3600 || now < began }
    }
    static let hourlyAllowance = 80
    /// The same for channels' lists (one has the lengths of a whole channel's cards).
    static let listAllowance = 240
    /// How long that many questions take, at an hour's allowance an hour.
    static func minutes(toAsk questions: Int) -> Double { Double(questions) / Double(hourlyAllowance) * 60 }

    private let key: String
    private var hourKey: String { key + ".hour" }
    private let spell: OSAllocatedUnfairLock<Spell?>
    private let hour: OSAllocatedUnfairLock<Hour?>
    private nonisolated(unsafe) let defaults: UserDefaults

    private let allowance: Int

    init(defaults: UserDefaults, key: String, allowance: Int = hourlyAllowance) {
        self.defaults = defaults
        self.allowance = allowance
        self.key = key
        func kept(_ key: String) -> (Date, Double)? {
            guard let pair = defaults.array(forKey: key) as? [Double], pair.count == 2 else { return nil }
            return (Date(timeIntervalSince1970: pair[0]), pair[1])
        }
        spell = OSAllocatedUnfairLock(initialState: kept(key).map { Spell(until: $0.0, length: $0.1) })
        hour = OSAllocatedUnfairLock(initialState: kept(key + ".hour").map { Hour(began: $0.0, asked: Int($0.1)) })
    }

    /// Whether a video being opened goes straight to YouTube's own player: refused a short while ago, KoTube would
    /// only be refused again, and each time makes it last. Not when it's asked for (Try Again), nor when there's
    /// nothing to show of the video without asking (opened from a link).
    static func skipsAsking(isRefused: Bool, isAskedFor: Bool, hasTitle: Bool, hasPlayer: Bool) -> Bool {
        isRefused && !isAskedFor && hasTitle && hasPlayer
    }

    /// Nothing is asked in the background: YouTube refused, or this hour's allowance is used up.
    func isOn(now: Date = .now) -> Bool {
        isRefused(now: now) || hour.withLock { $0 }.map { !$0.isOver(now) && $0.asked >= allowance } ?? false
    }

    /// YouTube refused a short while ago. (A clock put back doesn't leave it resting for days.)
    func isRefused(now: Date = .now) -> Bool {
        spell.withLock { $0 }.map { $0.until > now && $0.until.timeIntervalSince(now) <= Self.longest } ?? false
    }

    /// One more question in the background, if there may be one. `requests`: how many it takes.
    func mayAsk(_ requests: Int = 1, now: Date = .now) -> Bool {
        guard !isRefused(now: now) else { return false }
        let (hour, isLast) = hour.withLock { hour -> (Hour?, Bool) in
            var next = hour.flatMap { $0.isOver(now) ? nil : $0 } ?? Hour(began: now, asked: 0)
            guard next.asked < allowance else { return (nil, false) }
            next.asked += requests
            hour = next
            return (next, next.asked >= allowance)
        }
        guard let hour else { return false }
        defaults.set([hour.began.timeIntervalSince1970, Double(hour.asked)], forKey: hourKey)
        if isLast { Log.engine.notice("this hour's background questions are used up") }
        return true
    }

    func refused(now: Date = .now) {
        let (before, after) = spell.withLock { spell in
            let before = spell
            spell = Self.next(after: spell, now: now)
            return (before, spell)
        }
        guard let after, after != before else { return }
        defaults.set([after.until.timeIntervalSince1970, after.length], forKey: key)
        Log.engine.notice("YouTube is being asked too much (\(self.key, privacy: .public)): nothing in the background for \(Int(after.length / 60)) minutes")
    }

    /// It's answering again: nothing more to wait for, and the next rest is a short one.
    func answered() {
        guard spell.withLock({ spell in defer { spell = nil }; return spell != nil }) else { return }
        defaults.removeObject(forKey: key)
    }

    /// What asking for a video's streams came to: refused, or (with its full streams) answered. Streams that came another
    /// way with the full ones refused are a refusal, and any other reason for missing them is neither.
    func heard(full: Bool, skipped: [String], now: Date = .now) {
        if full { answered() } else if skipped.contains(where: EngineTrouble.isRefusal) { refused(now: now) }
    }

    /// Whether an answer to a video's own request is the bot check (it comes as an answer like any other).
    static func isRefusal(status: Int, path: String, body: Data) -> Bool {
        if status == 429 { return true }
        // (Only what it says of playing this video, near the top: the same words elsewhere mean nothing.)
        guard path.hasSuffix("/player"), let start = body.range(of: Data("playabilityStatus".utf8))?.lowerBound else { return false }
        return EngineTrouble.isRefusal(String(decoding: body[start..<min(start + 1500, body.endIndex)], as: UTF8.self))
    }

    /// Whether a request for a passing playlist was sent off somewhere that isn't a video: to prove it's no bot, say.
    static func isTurnedAway(_ answer: HTTPURLResponse?, asked url: URL) -> Bool {
        guard url.path() == "/watch_videos", let answer, (300..<400).contains(answer.statusCode) else { return false }
        guard let place = answer.value(forHTTPHeaderField: "Location"), let target = URL(string: place, relativeTo: url)?.absoluteURL else { return false }
        return target.path() != "/watch" || target.host()?.hasSuffix("youtube.com") != true
    }

    /// Whether a request about a video is one of `asides` (the others are how it's played).
    static func isAside(path: String, request: Data?) -> Bool {
        guard path.hasSuffix("/player"), let request else { return false }
        return [#""clientName":"WEB""#, #""clientName":"iOS""#].contains { request.range(of: Data($0.utf8)) != nil }
    }
}
