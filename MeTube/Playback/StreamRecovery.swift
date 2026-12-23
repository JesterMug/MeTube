import Foundation

/// What to do when a stream goes wrong, going by what has gone wrong with this video so far. Its links are
/// fetched again and it carries on from the same moment, as often as that could help. Only when it can't is
/// another way of playing it tried, the last of which is YouTube's own player.
struct StreamRecovery {
    enum Step: Equatable {
        /// Fetched again after this many seconds. `plain`: offered in H.264 alone, which every device plays.
        case again(after: Double, plain: Bool)
        case nextRoute
        /// Stopped at the same place again, near its end: it's simply that long.
        case finish
    }

    private struct Try { let at: Date, time: Double, trouble: StreamWatch.Trouble }
    private var tries: [Try] = []

    /// Within this many seconds is the same place (each try plays the few seconds it had again).
    static let samePlace = 20.0
    /// How long what went wrong before still counts.
    static let memory: TimeInterval = 600

    /// - Parameters:
    ///   - isFull: the route that plays videos to their end. The others are cut off part way, so they get one more go.
    mutating func step(for trouble: StreamWatch.Trouble, at time: Double, length: Int?, isFull: Bool, now: Date = .now) -> Step {
        tries.removeAll { now.timeIntervalSince($0.at) > Self.memory }
        // Too many requests is about this connection, not this place in the video: longer between each.
        if trouble == .busy {
            let waits = [8.0, 20, 45, 90], before = tries.count { $0.trouble == .busy }
            guard before < waits.count else { return .nextRoute }
            tries.append(Try(at: now, time: time, trouble: trouble))
            return .again(after: waits[before], plain: false)
        }
        // How often in a row it has stopped here, for a reason of the stream's own.
        let here = tries.reversed().prefix { $0.trouble == .busy || abs($0.time - time) < Self.samePlace }.filter { $0.trouble != .busy }
        if trouble == .cutOff, !here.isEmpty, let length, time > Double(length) * 0.9 { return .finish }
        let waits: [Double] = switch (isFull, trouble) {
        case (false, _): [0]
        // Not arriving is the connection's doing far more often than YouTube's, whose own player would wait as long.
        case (true, .stuck): [0, 3, 8]
        case (true, _): [0, 2, 6]
        }
        guard here.count < waits.count, tries.count < 12 else { return .nextRoute }
        tries.append(Try(at: now, time: time, trouble: trouble))
        // Stopped twice where it can't be the links: one of its formats may be what this device can't play.
        let isFormat = trouble == .failed || trouble == .cutOff
        return .again(after: waits[here.count], plain: isFull && isFormat && !here.isEmpty)
    }

    mutating func startOver() { tries = [] }
}

/// A place a new stream is to carry on from, and whether it has. Loading, the player's clock says nought,
/// then the place itself (it has only been told of it), then the start of the piece it's in, and for a
/// moment that it's playing there. Only a clock that runs says anything.
struct TakingUp {
    let place: Double
    private var last: Double?
    private var moved = 0.0

    /// How far short of it is as good as there. (A video opening starts at the piece the place is in, which is quicker.)
    private let slack: Double

    init(place: Double, slack: Double = 0.5) { self.place = place; self.slack = slack }

    /// Playing on from there, or steadily short of it (the stream has no such place).
    mutating func isThere(at seconds: Double, playing: Bool, rate: Double = 1) -> Bool {
        // (A jump isn't playing.)
        if playing, let last, seconds > last, seconds - last < 1.6 * max(rate, 1) { moved += seconds - last } else { moved = 0 }
        last = playing ? seconds : nil
        return moved >= (seconds >= place - slack ? 0.3 : 1.5)
    }
}
