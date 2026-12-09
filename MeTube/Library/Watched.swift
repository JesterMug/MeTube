import Foundation

/// When a video counts as watched: one rule for History, Continue Watching, downloads, widgets,
/// search and Recap, from the video's length and how far it was played together.
///
/// A video is finished when what's left is short both as a share and in time: the last 5%, but never
/// more than five minutes. So an hour-long video is done three minutes from the end (the credits, the
/// "thanks for watching"), a three-hour one isn't done with nine minutes of it still to go, and a
/// thirty-second clip has to be played to its last second or so.
enum Watched {
    /// How much of the end may be left unplayed.
    static func allowance(length: Double) -> Double { min(300, max(1, length * 0.05)) }

    static func isFinished(position: Double, length: Double) -> Bool {
        length > 0 && length - position <= allowance(length: length)
    }

    /// From a fraction played (0...1), where that's what there is. Without a length, 95%.
    static func isFinished(progress: Double?, length: Int?) -> Bool {
        guard let progress else { return false }
        guard let length, length > 0 else { return progress >= 0.95 }
        return isFinished(position: progress * Double(length), length: Double(length))
    }

    /// How much recent history Continue Watching looks through: enough that a run of Shorts (left out
    /// of it) doesn't push everything started out of reach.
    static let recentForContinuing = 120

    /// Played this long, a video is started whatever its length (a minute of an hour-long one is
    /// under 3% of it, yet more than a glance).
    static let startedSeconds: Double = 45

    /// Started (more than a glance: 3% of it, or 45 seconds) and not finished: what Continue Watching
    /// and "unfinished" mean.
    static func isInProgress(progress: Double?, length: Int?) -> Bool {
        guard let progress, progress > 0.03 || length.map({ progress * Double($0) >= startedSeconds }) == true else { return false }
        return !isFinished(progress: progress, length: length)
    }
}

extension WatchRecord {
    var isFinished: Bool { Watched.isFinished(progress: progress, length: lengthSeconds) }
    var isInProgress: Bool { Watched.isInProgress(progress: progress, length: lengthSeconds) }
}
