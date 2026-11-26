import Foundation

/// The words on each recap card. Written from rules here, the same on every device; a device with
/// Apple Intelligence writes its own on top (`RecapWriter`), keeping these for anything it leaves out.
struct RecapCaptions: Sendable, Hashable, Codable {
    /// A short title for the stretch ("The Year of Chess"), only when Apple Intelligence wrote one.
    var theme: String?
    /// Written by Apple Intelligence (on this device or another of yours).
    var isWritten = false
    var intro: String
    var time: String
    var topChannel: String
    var channels: String
    var videos: String
    var clock: String
    var rhythm: String
    var finish: String
    var koTube: String
    var discoveries: String
    var personality: String

    static func rules(for recap: Recap) -> RecapCaptions {
        RecapCaptions(theme: nil, isWritten: false, intro: intro(recap), time: time(recap), topChannel: topChannel(recap), channels: channels(recap),
                      videos: videos(recap), clock: clock(recap), rhythm: rhythm(recap), finish: finish(recap),
                      koTube: koTube(recap), discoveries: discoveries(recap), personality: personality(recap))
    }

    private static func intro(_ recap: Recap) -> String {
        recap.period.isYear
            ? "Your year of watching, from the first play to the last. Worked out on this device, for you alone."
            : "A look back at \(recap.period.shortTitle): what you watched, when, and who kept you watching."
    }

    private static func time(_ recap: Recap) -> String {
        if recap.hasImported, recap.appViewings > 0, recap.totalSeconds > recap.appSeconds + 60 {
            return "Time from your imported history is as far as it was played; YouTube doesn't say how long the rest lasted."
        }
        let days = recap.totalSeconds / 86_400
        if days >= 1 {
            return "That's \(days.formatted(.number.precision(.fractionLength(0...1)))) whole days, end to end, across \(RecapFormat.count(recap.videoCount, "video"))."
        }
        let minutes = Int(recap.totalSeconds / 60)
        if minutes >= 120 {
            return "That's \(minutes.formatted()) minutes, across \(RecapFormat.count(recap.videoCount, "video"))."
        }
        let perDay = recap.totalSeconds / Double(max(recap.daysWatched, 1))
        return "About \(RecapFormat.duration(perDay)) on each day you watched."
    }

    private static func topChannel(_ recap: Recap) -> String {
        guard let top = recap.topChannels.first else { return "" }
        let share = recap.totalWeight > 0 ? top.weight / recap.totalWeight : 0
        if share >= 0.15 {
            return "\(RecapFormat.percent(share)) of everything you watched was \(top.name)."
        }
        if top.days >= 10 {
            return "You came back to \(top.name) on \(top.days) different days."
        }
        if top.videos >= 5 {
            return "\(RecapFormat.count(top.videos, "video")), and you kept coming back for more."
        }
        return "Out of \(RecapFormat.count(recap.channelCount, "channel")), this one came out on top."
    }

    private static func channels(_ recap: Recap) -> String {
        guard recap.topChannels.count >= 2 else { return "" }
        let topFive = recap.topChannels.reduce(0) { $0 + $1.weight }
        let share = recap.totalWeight > 0 ? topFive / recap.totalWeight : 0
        return share >= 0.5
            ? "These \(recap.topChannels.count) made up \(RecapFormat.percent(share)) of your watching."
            : "Your favourites, out of \(RecapFormat.count(recap.channelCount, "channel")) you watched."
    }

    private static func videos(_ recap: Recap) -> String {
        guard let top = recap.topVideos.first else { return "" }
        if let repeated = recap.topVideos.max(by: { $0.sittings < $1.sittings }), repeated.sittings >= 3 {
            return "You came back to “\(repeated.title)” \(repeated.sittings) times."
        }
        return top.seconds >= 60
            ? "Your most-watched video held you for \(RecapFormat.duration(top.seconds))."
            : "The videos you spent the most time with."
    }

    /// The card's headline already names the day and hour; this says what kind of watcher that makes you.
    private static func clock(_ recap: Recap) -> String {
        guard recap.peakHour != nil else { return "" }
        let night = recap.share(hours: Recap.nightHours), morning = recap.share(hours: Recap.morningHours)
        let weekend = recap.share(hours: Array(0..<24), weekdays: Recap.weekend)
        if night >= 0.3 { return "\(RecapFormat.percent(night)) of your videos started after \(RecapFormat.hour(22)). Late nights suit you." }
        if morning >= 0.25 { return "\(RecapFormat.percent(morning)) started before \(RecapFormat.hour(9)). An early start." }
        if weekend >= 0.45 { return "\(RecapFormat.percent(weekend)) of your watching was at the weekend." }
        return "Your favourite time to press play, from every video you started."
    }

    private static func rhythm(_ recap: Recap) -> String {
        var parts: [String] = []
        if recap.period.isYear, let busiest = recap.buckets.max(by: { $0.seconds < $1.seconds }), busiest.seconds > 0 {
            let name = Calendar.current.monthSymbols[busiest.id % 12]
            parts.append("\(name) was your busiest month.")
        }
        if recap.longestStreak >= 3 {
            parts.append("Your longest run was \(recap.longestStreak) days in a row.")
        }
        parts.append("You watched on \(recap.daysWatched) of \(RecapFormat.count(recap.daysInPeriod, "day")).")
        return parts.joined(separator: " ")
    }

    private static func finish(_ recap: Recap) -> String {
        guard let rate = recap.finishRate else {
            return recap.longestSitting.map { "Your longest sitting: \(RecapFormat.duration($0.seconds)) in one go." } ?? ""
        }
        switch rate {
        case 0.7...: return "You see things through: \(RecapFormat.percent(rate)) of videos watched to the end."
        case ..<0.35: return "You know what you like, fast. Only \(RecapFormat.percent(rate)) made it to the end."
        default: return "\(RecapFormat.percent(rate)) of the videos you started, you finished."
        }
    }

    private static func koTube(_ recap: Recap) -> String {
        // About 15 seconds an ad: what the ads alone would have cost. Only what was watched in KoTube.
        let adTime = Double(recap.estimatedAds) * 15 + recap.skippedSeconds
        let since = recap.kotubeSince.flatMap { date in
            recap.period.interval().contains(date) ? " since you started on \(date.formatted(.dateTime.month(.wide).day()))" : nil
        } ?? ""
        guard adTime >= 120 else { return "Just the videos you chose, with nothing in between\(since)." }
        return "That's about \(RecapFormat.duration(adTime)) of your life back\(since), spent on the videos instead."
    }

    private static func discoveries(_ recap: Recap) -> String {
        var parts: [String] = []
        if let latest = recap.newChannels.last {
            parts.append("Your latest find: \(latest.name).")
        }
        let backlog = Double(recap.watchLaterBacklogSeconds)
        if backlog >= 86_400 {
            parts.append("Watch Later would take \(RecapFormat.duration(backlog)) to get through. No rush.")
        } else if backlog >= 600 {
            parts.append("\(RecapFormat.duration(backlog)) of Watch Later, saved for a quiet evening.")
        }
        return parts.joined(separator: " ")
    }

    private static func personality(_ recap: Recap) -> String {
        switch recap.personality {
        case .nightOwl:
            "\(RecapFormat.percent(recap.share(hours: Recap.nightHours))) of your videos started after \(RecapFormat.hour(22)). The best ones come out at night."
        case .earlyBird:
            "\(RecapFormat.percent(recap.share(hours: Recap.morningHours))) of your videos started before \(RecapFormat.hour(9)). A video with the first coffee."
        case .deepDiver:
            "Your videos ran \(RecapFormat.duration(recap.averageLength)) on average. You don't skim, you settle in."
        case .loyalist:
            if let top = recap.topChannels.first, recap.totalWeight > 0 {
                "\(top.name) had \(RecapFormat.percent(top.weight / recap.totalWeight)) of your attention. You know who your people are."
            } else {
                "You know who your people are, and you keep coming back."
            }
        case .explorer:
            "\(RecapFormat.count(recap.channelCount, "channel")) across \(RecapFormat.count(recap.videoCount, "video")). Always after something new."
        case .completionist:
            "\(RecapFormat.percent(recap.finishRate ?? 0)) of videos watched to the very end. Not a second wasted."
        case .sampler:
            "You try a lot and keep only the best. Life's too short for the wrong video."
        case .marathoner:
            "A \(recap.longestStreak)-day streak. Once you start, you keep going."
        case .weekender:
            "\(RecapFormat.percent(recap.share(hours: Array(0..<24), weekdays: Recap.weekend))) of your watching happened on weekends."
        case .regular:
            "A little, often. Steady, in a good way: the classic way to watch."
        }
    }
}

/// Numbers and times the way the recap says them.
enum RecapFormat {
    /// "4 hr 12 min", "35 min", "40 sec"; "61 days" from two days up.
    static func duration(_ seconds: Double) -> String {
        if seconds >= 2 * 86_400 { return count(Int((seconds / 86_400).rounded()), "day") }
        let total = Int(seconds.rounded())
        let hours = total / 3600, minutes = (total % 3600) / 60
        if hours > 0 { return minutes > 0 ? "\(hours) hr \(minutes) min" : "\(hours) hr" }
        if minutes > 0 { return "\(minutes) min" }
        return "\(total) sec"
    }

    /// The headline figure: hours from an hour up (to a tenth under ten hours), minutes below that.
    static func headline(_ seconds: Double) -> (value: Double, unit: String, digits: Int) {
        if seconds >= 3600 {
            let hours = seconds / 3600
            let digits = hours < 10 ? 1 : 0
            let shown = digits == 1 ? (hours * 10).rounded() / 10 : hours.rounded()
            return (shown, shown == 1 ? "hour" : "hours", shown == shown.rounded() ? 0 : digits)
        }
        let minutes = (seconds / 60).rounded()
        return (minutes, minutes == 1 ? "minute" : "minutes", 0)
    }

    /// A headline value as shown ("1.4", "212").
    static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    /// "1 video", "12 videos".
    static func count(_ value: Int, _ noun: String) -> String {
        "\(value.formatted()) \(noun)\(value == 1 ? "" : "s")"
    }

    static func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// "9 PM", or "21:00" where the clock runs to 24 hours.
    static func hour(_ hour: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(hour: hour)) ?? .now
        return uses24HourClock
            ? date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
            : date.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated)))
    }

    private static var uses24HourClock: Bool {
        !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")
    }

    /// "Sundays" (1 = Sunday).
    static func weekdayPlural(_ weekday: Int) -> String {
        Calendar.current.weekdaySymbols[(weekday - 1) % 7] + "s"
    }

    /// "S", "M"… (1 = Sunday).
    static func weekdayInitial(_ weekday: Int) -> String {
        Calendar.current.veryShortWeekdaySymbols[(weekday - 1) % 7]
    }
}
