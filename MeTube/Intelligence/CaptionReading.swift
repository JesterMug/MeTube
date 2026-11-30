import Foundation
import os

/// How often captions are asked for to learn from (the player's own are always fetched): what's being
/// watched, and a few a day to catch up, well apart. Refused once, none for a day.
enum CaptionReading {
    enum Reason { case watching, catchingUp }

    private struct State {
        var last = Date.distantPast
        var day = 0
        var watched = 0
        var caughtUp = 0
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let refusedKey = "captions.refusedUntil", countKey = "captions.caughtUp"

    static func mayRead(_ reason: Reason, now: Date = .now) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.double(forKey: refusedKey) < now.timeIntervalSince1970 else { return false }
        let today = Int(now.timeIntervalSince1970 / 86_400)
        let kept = defaults.array(forKey: countKey) as? [Int] ?? []
        let allowed: (Bool, Int?) = state.withLock { state in
            if state.day != today {
                state = State(last: state.last, day: today, watched: 0, caughtUp: kept.first == today ? kept.last ?? 0 : 0)
            }
            switch reason {
            case .watching:
                guard state.watched < 40, now.timeIntervalSince(state.last) >= 20 else { return (false, nil) }
                state.watched += 1
                state.last = now
                return (true, nil)
            case .catchingUp:
                guard state.caughtUp < 12, now.timeIntervalSince(state.last) >= 120 else { return (false, nil) }
                state.caughtUp += 1
                state.last = now
                return (true, state.caughtUp)
            }
        }
        if let count = allowed.1 { defaults.set([today, count], forKey: countKey) }
        return allowed.0
    }

    static func refused() {
        UserDefaults.standard.set(Date.now.timeIntervalSince1970 + 86_400, forKey: refusedKey)
    }
}
