import Foundation

/// One card's caption in its two parts: what the figures say, exactly, and the dry remark after it.
/// Apple Intelligence may write the remark; the fact is always the app's own.
struct RecapLine: Sendable, Hashable {
    var fact: String
    var aside = ""

    var text: String { [fact, aside].filter { !$0.isEmpty }.joined(separator: " ") }
    var isEmpty: Bool { fact.isEmpty && aside.isEmpty }

    init(_ fact: String, _ aside: String = "") {
        self.fact = fact
        self.aside = aside
    }
}

/// The words on each recap card, as shown.
struct RecapCaptions: Sendable, Hashable, Codable {
    /// A short title for the stretch ("Openings and Overclocks"), only when Apple Intelligence wrote one.
    var theme: String?
    /// Some of it written by Apple Intelligence (on this device or another of yours).
    var isWritten = false
    var intro: String
    var time: String
    var topChannel: String
    var channels: String
    var videos: String
    var music = ""
    var podcasts = ""
    /// For a period with neither music nor podcasts: it says so.
    var listening = ""
    var clock: String
    var rhythm: String
    var binge = ""
    var finish: String
    var koTube: String
    var discoveries: String
    var personality: String

    /// The captions for a recap: the standard ones, the same on every device, made more particular by
    /// what Apple Intelligence read in it (when it has).
    static func rules(for recap: Recap, reading: RecapReading? = nil) -> RecapCaptions {
        var captions = RecapLines.rules(for: recap, reading: reading).captions
        captions.theme = reading?.theme
        captions.isWritten = reading?.isEmpty == false
        return captions
    }
}

/// What Apple Intelligence read in a recap: a title for it, and in a word or two what the watching
/// was about. It names things; it doesn't write the captions. Every word of a caption is the app's
/// own, with these slotted in, so nothing on a card can be invented.
struct RecapReading: Codable, Sendable, Hashable {
    /// "Openings and Overclocks"
    var theme: String?
    /// What the number one channel is about: "chess".
    var topChannelTopic: String?
    /// What most of the watching was about: "chess and pc building".
    var mainTopic: String?
    /// What each top channel is about, by channel ID: "chess" for ChessCorner.
    var channelTopics: [String: String]? = nil
    var isEmpty: Bool { theme == nil && topChannelTopic == nil && mainTopic == nil && (channelTopics ?? [:]).isEmpty }

    /// Topics without the ones another already says ("building", beside "PC building"), in order.
    static func withoutRepeats(_ topics: [String]) -> [String] {
        func words(_ topic: String) -> Set<String> { Set(topic.lowercased().split(separator: " ").map(String.init)) }
        return topics.filter { topic in
            !topics.contains { other in other != topic && words(topic).isSubset(of: words(other)) }
        }
    }
}

/// Every card's caption in its two parts, written from rules. With a reading from Apple Intelligence
/// (`RecapWriter`) a few of them name what the watching was about.
///
/// The tone is a friend's: the figure first, then a dry aside. It teases the habit, never the person.
struct RecapLines: Sendable, Hashable {
    var intro, time, topChannel, channels, videos, music, podcasts, listening, clock, rhythm, binge, finish, koTube, discoveries, personality: RecapLine

    var captions: RecapCaptions {
        RecapCaptions(theme: nil, isWritten: false, intro: intro.text, time: time.text, topChannel: topChannel.text, channels: channels.text,
                      videos: videos.text, music: music.text, podcasts: podcasts.text, listening: listening.text,
                      clock: clock.text, rhythm: rhythm.text,
                      binge: binge.text, finish: finish.text, koTube: koTube.text, discoveries: discoveries.text,
                      personality: personality.text)
    }

    static func rules(for recap: Recap, reading: RecapReading? = nil) -> RecapLines {
        RecapLines(intro: intro(recap, reading), time: time(recap, reading), topChannel: topChannel(recap, reading), channels: channels(recap, reading),
                   videos: videos(recap), music: music(recap), podcasts: podcasts(recap), listening: listening(recap),
                   clock: clock(recap, reading), rhythm: rhythm(recap),
                   binge: binge(recap, reading), finish: finish(recap), koTube: koTube(recap), discoveries: discoveries(recap),
                   personality: personality(recap, reading))
    }

    private static let none = RecapLine("")

    /// One of several remarks for the same situation, always the same one for the same recap and card,
    /// so a recap reads the same each time it's opened while one month's doesn't repeat the last's.
    private static func one(of remarks: [String], for recap: Recap, card: Int) -> String {
        guard !remarks.isEmpty else { return "" }
        let seed = recap.period.id.unicodeScalars.reduce(card &* 31) { ($0 &* 33) &+ Int($1.value) }
        // (`magnitude`, not `abs`: the wrapping sum can be Int.min, which `abs` can't turn positive.)
        return remarks[Int(seed.magnitude % UInt(remarks.count))]
    }

    /// The opening has no figure of its own: the whole line is the remark.
    private static func intro(_ recap: Recap, _ reading: RecapReading?) -> RecapLine {
        if let topic = reading?.mainTopic {
            return RecapLine("", recap.period.isYear
                ? "Your year of watching, start to finish. Mostly \(topic), which will surprise nobody."
                : "A look back at \(recap.period.shortTitle). Mostly \(topic), which will surprise nobody.")
        }
        return RecapLine("", recap.period.isYear
            ? "Your year of watching, start to finish: what you watched, when, and who you couldn't stay away from."
            : "A look back at \(recap.period.shortTitle): what you watched, when, and who you couldn't stay away from.")
    }

    private static func time(_ recap: Recap, _ reading: RecapReading?) -> RecapLine {
        if recap.hasImported, recap.appViewings > 0, recap.totalSeconds > recap.appSeconds + 60 {
            return RecapLine("YouTube's history doesn't say how long you watched, so that time is worked out from each video's length.")
        }
        let days = recap.totalSeconds / 86_400
        if days >= 1 {
            let amount = days.formatted(.number.precision(.fractionLength(0...1)))
            return RecapLine("That's \(amount) \(amount == "1" ? "day" : "days"), end to end, across \(RecapFormat.count(recap.videoCount, "video")).",
                             one(of: ["Time well spent, obviously.", "Not that anyone was counting. Well, one of us was.",
                                      "You could have walked somewhere far. You stayed in."], for: recap, card: 1))
        }
        let minutes = Int(recap.totalSeconds / 60)
        if minutes >= 120 {
            return RecapLine("That's \(minutes.formatted()) minutes, across \(RecapFormat.count(recap.videoCount, "video")).",
                             one(of: ["You could have learned the cello. You chose this.", "All of it essential viewing, no doubt.",
                                      "Roughly a part-time job, without the pay."], for: recap, card: 1))
        }
        let perDay = recap.totalSeconds / Double(max(recap.daysWatched, 1))
        return RecapLine("About \(RecapFormat.duration(perDay)) on each day you watched.",
                         one(of: ["Practically restraint.", "A model of moderation. For now."], for: recap, card: 1))
    }

    private static func topChannel(_ recap: Recap, _ reading: RecapReading?) -> RecapLine {
        guard let top = recap.topChannels.first else { return none }
        let share = recap.totalWeight > 0 ? top.weight / recap.totalWeight : 0
        // With the channel's subject known, the remark is about that; otherwise about the habit.
        let aboutTopic = reading?.topChannelTopic.map { topic in
            one(of: ["That is a great deal of \(topic).", "You could teach \(topic) by now.",
                     "At this point \(topic) should be paying you."], for: recap, card: 2)
        }
        if share >= 0.15 {
            return RecapLine("\(RecapFormat.percent(share)) of everything you watched was \(top.name).",
                             aboutTopic ?? one(of: ["Variety is overrated anyway.", "Everyone else was just passing through."], for: recap, card: 2))
        }
        if top.days >= 10 {
            return RecapLine("You came back to \(top.name) on \(top.days) different days.", aboutTopic ?? "They should know your name by now.")
        }
        if top.videos >= 5 {
            return RecapLine("\(RecapFormat.count(top.videos, "video")), and you kept coming back.", aboutTopic ?? "Just one more, presumably.")
        }
        return RecapLine("Out of \(RecapFormat.count(recap.channelCount, "channel")), this one came out on top.", "Narrowly, but a win is a win.")
    }

    private static func channels(_ recap: Recap, _ reading: RecapReading?) -> RecapLine {
        guard recap.topChannels.count >= 2 else { return none }
        let topFive = recap.topChannels.reduce(0) { $0 + $1.weight }
        let share = recap.totalWeight > 0 ? topFive / recap.totalWeight : 0
        var line = share >= 0.5
            ? RecapLine("These \(recap.topChannels.count) made up \(RecapFormat.percent(share)) of your watching.", "The rest never stood a chance.")
            : RecapLine("Your favourites, out of \(RecapFormat.count(recap.channelCount, "channel")) you watched.", "You do get around.")
        if let newcomer = recap.newcomer {
            let day = newcomer.since.formatted(.dateTime.month(.wide).day())
            line.fact += newcomer.name == recap.topChannels.first?.name
                ? " \(newcomer.name) only turned up on \(day), and went straight to the top."
                : " \(newcomer.name) only turned up on \(day), and still made it in."
        }
        // What they're each about, in their order: "Chess, PC building and physics, in that order."
        var subjects: [String] = []
        for channel in recap.topChannels {
            if let topic = reading?.channelTopics?[channel.id], !subjects.contains(topic) { subjects.append(topic) }
        }
        // "building" says nothing "PC building" hasn't.
        subjects = RecapReading.withoutRepeats(subjects)
        let named = recap.topChannels.filter { reading?.channelTopics?[$0.id] != nil }.count
        if subjects.count >= 2 {
            line.aside = capitalizedFirst(Array(subjects.prefix(3)).formatted(.list(type: .and))) + ", in that order."
        } else if let only = subjects.first, named >= 3 {
            line.aside = "\(capitalizedFirst(only)), from every angle."
        }
        return line
    }

    /// "PC building" stays as it is; "chess" becomes "Chess".
    private static func capitalizedFirst(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// What a channel among the top five is about, by its name.
    private static func topic(ofChannelNamed name: String, in recap: Recap, _ reading: RecapReading?) -> String? {
        recap.topChannels.first { $0.name == name }.flatMap { reading?.channelTopics?[$0.id] }
    }

    private static func videos(_ recap: Recap) -> RecapLine {
        guard let top = recap.topVideos.first else { return none }
        if let repeated = recap.topVideos.max(by: { $0.sittings < $1.sittings }), repeated.sittings >= 3 {
            return RecapLine("You came back to “\(repeated.title)” \(repeated.sittings) times.", one(of: ["In case it had changed, presumably.", "It ends the same way every time, you know."], for: recap, card: 4))
        }
        return top.seconds >= 60
            ? RecapLine("Your most-watched video held you for \(RecapFormat.duration(top.seconds)).", one(of: ["It must have been important.", "Riveting stuff, evidently."], for: recap, card: 4))
            : RecapLine("The videos you spent the most time with.")
    }

    private static func music(_ recap: Recap) -> RecapLine {
        guard let music = recap.music else { return none }
        if let song = music.onRepeat {
            let artist = WatchKind.artistName(fromChannel: song.channelName ?? "")
            return RecapLine("You played “\(WatchKind.songTitle(song.title, artist: artist))” \(song.sittings) times.",
                             "It isn't stuck in your head, you put it there.")
        }
        if let artist = music.topArtists.first, artist.videos >= 3 {
            return RecapLine("\(artist.name) led the way, \(RecapFormat.count(artist.videos, "song")) deep.", "The neighbours know the words by now.")
        }
        return RecapLine("\(RecapFormat.count(music.songs, "song")), \(RecapFormat.count(music.plays, "play")).", "A soundtrack, more or less.")
    }

    private static func podcasts(_ recap: Recap) -> RecapLine {
        guard let podcasts = recap.podcasts else { return none }
        if podcasts.seconds >= 3600 {
            return RecapLine("\(RecapFormat.duration(podcasts.seconds)) of other people talking.", "You listened to nearly all of it.")
        }
        if let show = podcasts.topShows.first {
            return RecapLine("\(show.name) did most of the talking.", "You did most of the nodding.")
        }
        return RecapLine("\(RecapFormat.count(podcasts.episodes, "episode")).", "Some of it was even about the topic.")
    }

    /// Neither music nor podcasts: said plainly, rather than finding some that weren't there.
    private static func listening(_ recap: Recap) -> RecapLine {
        guard recap.music == nil, recap.podcasts == nil else { return none }
        return RecapLine("No music and no podcasts \(recap.periodPhrase): it was all video.",
                         one(of: ["Your ears had the time off.", "Eyes only, then."], for: recap, card: 6))
    }

    /// The card's headline already names the day and hour; this says what kind of watcher that makes you.
    private static func clock(_ recap: Recap, _ reading: RecapReading?) -> RecapLine {
        guard recap.peakHour != nil else { return none }
        let night = recap.share(hours: Recap.nightHours), morning = recap.share(hours: Recap.morningHours)
        let weekend = recap.share(hours: Array(0..<24), weekdays: Recap.weekend)
        // Who those hours went on, when one channel clearly had them: by subject where it's known.
        func who(_ moment: String, _ fallback: String) -> String {
            guard let name = recap.momentChannels[moment] else { return fallback }
            if let topic = topic(ofChannelNamed: name, in: recap, reading) { return "Mostly \(topic), courtesy of \(name)." }
            return "Mostly \(name), at that hour."
        }
        if night >= 0.3 { return RecapLine("\(RecapFormat.percent(night)) of your videos started after \(RecapFormat.hour(22)).", who("night", one(of: ["Sleep is for other people.", "Tomorrow can look after itself."], for: recap, card: 7))) }
        if morning >= 0.25 { return RecapLine("\(RecapFormat.percent(morning)) started before \(RecapFormat.hour(9)).", who("morning", "Videos before breakfast: bold.")) }
        if weekend >= 0.45 {
            let aside = recap.momentChannels["weekend"].map { name in
                topic(ofChannelNamed: name, in: recap, reading).map { "Mostly \($0), with \(name)." } ?? "\(name) had most of them."
            }
            return RecapLine("\(RecapFormat.percent(weekend)) of your watching was at the weekend.", aside ?? "Big plans, clearly.")
        }
        return RecapLine("Your favourite time to press play.", "Very consistent of you.")
    }

    private static func rhythm(_ recap: Recap) -> RecapLine {
        var parts: [String] = []
        if recap.period.isYear, let busiest = recap.buckets.max(by: { $0.seconds < $1.seconds }), busiest.seconds > 0 {
            let name = Calendar.current.monthSymbols[busiest.id % 12]
            parts.append("\(name) was your busiest month.")
        }
        if recap.longestStreak >= 3 {
            parts.append("Your longest run was \(recap.longestStreak) days in a row.")
        }
        // A year that began on one channel and ended on another says so, in place of the streak.
        if let shift = recap.shift {
            if parts.count > 1 { parts.removeLast() }
            parts.append("You began the year on \(shift.from) and ended it on \(shift.to).")
        }
        parts.append("You watched on \(recap.daysWatched) of \(RecapFormat.count(recap.daysInPeriod, "day")).")
        let everyDay = recap.daysInPeriod >= 7 && Double(recap.daysWatched) >= Double(recap.daysInPeriod) * 0.8
        return RecapLine(parts.joined(separator: " "), everyDay ? "Days off are clearly not your style." : "")
    }

    private static func binge(_ recap: Recap, _ reading: RecapReading?) -> RecapLine {
        guard let binge = recap.binge else { return none }
        let topic = reading?.channelTopics?[binge.channel.id]
        return RecapLine("\(RecapFormat.count(binge.videos, "video")) from \(binge.channel.name) in one day.",
                         topic.map { "That's a lot of \($0) for one day." } ?? "“Just one more” has a lot to answer for.")
    }

    private static func finish(_ recap: Recap) -> RecapLine {
        guard let rate = recap.finishRate else {
            return recap.longestSitting.map { RecapLine("Your longest sitting: \(RecapFormat.duration($0.seconds)) in one go.", "Do stretch occasionally.") } ?? none
        }
        switch rate {
        case 0.7...: return RecapLine("You see things through: \(RecapFormat.percent(rate)) of videos watched to the end.", one(of: ["Even the outros, apparently.", "Someone has to read the credits."], for: recap, card: 10))
        case ..<0.35: return RecapLine("Only \(RecapFormat.percent(rate)) made it to the end.", one(of: ["You have places to be, clearly.", "The endings will have to manage without you."], for: recap, card: 10))
        default: return RecapLine("\(RecapFormat.percent(rate)) of the videos you started, you finished.", "The others know what they did.")
        }
    }

    private static func koTube(_ recap: Recap) -> RecapLine {
        // About 15 seconds an ad: what the ads alone would have cost. Only what was watched in KoTube.
        let adTime = Double(recap.estimatedAds) * 15 + recap.skippedSeconds
        let since = recap.kotubeSince.flatMap { date in
            recap.period.interval().contains(date) ? " since you started on \(date.formatted(.dateTime.month(.wide).day()))" : nil
        } ?? ""
        guard adTime >= 120 else { return RecapLine("Just the videos you chose, with nothing in between\(since).", "The advertisers will cope.") }
        return RecapLine("That's about \(RecapFormat.duration(adTime)) of your life back\(since).", one(of: ["The advertisers send their regards.", "The advertisers will recover, eventually."], for: recap, card: 11))
    }

    private static func discoveries(_ recap: Recap) -> RecapLine {
        var fact = "", aside = ""
        if let latest = recap.newChannels.last {
            fact = "Your latest find: \(latest.name)."
        }
        let backlog = Double(recap.watchLaterBacklogSeconds)
        if backlog >= 86_400 {
            fact += (fact.isEmpty ? "" : " ") + "Watch Later would take \(RecapFormat.duration(backlog)) to get through."
            aside = "Any day now."
        } else if backlog >= 600 {
            fact += (fact.isEmpty ? "" : " ") + "\(RecapFormat.duration(backlog)) of Watch Later, saved for a quiet evening."
            aside = "It keeps not arriving."
        }
        return RecapLine(fact, aside)
    }

    // MARK: Moments

    /// The Moments card's lines: from the wider history, each only where it holds.
    static func moments(_ recap: Recap) -> [(symbol: String, text: String)] {
        var lines: [(symbol: String, text: String)] = []
        let thisPeriod = recap.period.isYear ? "This year" : "This month"
        if let first = recap.first {
            let day = first.date.formatted(.dateTime.day().month(.wide))
            let from = first.video.channelName.map { ", from \($0)" } ?? ""
            lines.append(("flag.fill", "\(recap.period.isYear ? "Your year" : "It") began on \(day) with “\(first.video.title)”\(from)."))
        }
        if let longtime = recap.longtime {
            let calendar = Calendar.current
            let since = calendar.component(.year, from: longtime.since) < recap.period.year
                ? String(calendar.component(.year, from: longtime.since))
                : longtime.since.formatted(.dateTime.month(.wide))
            lines.append(("heart.fill", "You've been watching \(longtime.name) since \(since)."))
        }
        if let before = recap.previousTop, let now = recap.topChannels.first?.name {
            lines.append(("arrow.triangle.2.circlepath", "\(recap.period.isYear ? "Last year" : "Last month") belonged to \(before). \(thisPeriod), \(now)."))
        }
        if let long = recap.longestFinished, let length = long.lengthSeconds {
            lines.append(("checkmark.seal.fill", "You saw all \(RecapFormat.duration(Double(length))) of “\(long.title)” through to the end."))
        }
        if let milestone = recap.milestone {
            lines.append(("rosette", "Video number \(milestone.count.formatted()) came on \(milestone.date.formatted(.dateTime.day().month(.wide)))."))
        }
        return Array(lines.prefix(5))
    }

    /// Under the interests.
    static func interestsCaption(_ recap: Recap) -> String {
        guard recap.interests.count >= 2 else { return "" }
        let first = recap.interests[0], second = recap.interests[1]
        return second.weight >= 0.8 ? "\(first.name) and \(second.name.lowercased()), neck and neck." : "\(first.name) came first, and by some way."
    }

    /// Under the Moments: a line on what they add up to.
    static func momentsCaption(_ recap: Recap) -> String {
        recap.longtime != nil ? "Some things stay. Some things change." : "The details that made it yours."
    }

    /// The figure behind a trait, whether or not it's the one in the title: one plain sentence.
    static func evidence(for trait: RecapPersonality, in recap: Recap) -> String {
        let percent = RecapFormat.percent
        switch trait {
        case .nightOwl: return "\(percent(recap.share(hours: Recap.nightHours))) of your videos started after \(RecapFormat.hour(22))."
        case .earlyBird: return "\(percent(recap.share(hours: Recap.morningHours))) of your videos started before \(RecapFormat.hour(9))."
        case .lunchBreaker: return "\(percent(recap.share(hours: [11, 12, 13]))) of your videos started around midday."
        case .deepDiver, .snacker: return "Your videos ran \(RecapFormat.duration(recap.averageLength)) on average."
        case .loyalist:
            guard let top = recap.topChannels.first, recap.totalWeight > 0 else { return "One channel had most of your attention." }
            return "\(top.name) had \(percent(top.weight / recap.totalWeight)) of your attention."
        case .explorer: return "\(RecapFormat.count(recap.channelCount, "channel")) across \(RecapFormat.count(recap.videoCount, "video"))."
        case .completionist: return "\(percent(recap.finishRate ?? 0)) of videos watched to the end."
        case .sampler: return "\(percent(1 - (recap.finishRate ?? 1))) of videos left before the end."
        case .marathoner: return "A \(recap.longestStreak)-day streak."
        case .weekender: return "\(percent(recap.share(hours: Array(0..<24), weekdays: Recap.weekend))) of your watching was at weekends."
        case .binger:
            if let binge = recap.binge { return "\(RecapFormat.count(binge.videos, "video")) from one channel in a day." }
            if let day = recap.biggestDay { return "Your biggest day ran \(RecapFormat.duration(day.seconds))." }
            return "Whole days given over to it."
        case .rewatcher: return "\(percent(recap.repeatShare)) of your viewing was something you'd already seen."
        case .collector: return "\(RecapFormat.count(recap.watchLaterBacklog, "video")) waiting in Watch Later."
        case .musicLover: return "\(percent(recap.music?.share ?? 0)) of what you played was music."
        case .podcastListener: return "\(percent(recap.podcasts?.share ?? 0)) of your time went on podcasts."
        case .omnivore: return "\(recap.categories.values.filter { $0 >= 0.1 }.count) subjects with a real share each, and no favourite."
        case .regular: return "A steady mix, with nothing far out in front."
        case .gamer, .scholar, .technologist, .maker, .comedyFan, .sportsFan, .newsHound, .cinephile, .petrolhead, .traveller, .animalLover, .peopleWatcher:
            let name = trait.category ?? ""
            return "\(percent(recap.categories[name] ?? 0)) of your videos were in \(name)."
        }
    }

    /// A trait's figure on its own, large: the number and what it counts ("42%", "after 10 pm").
    static func figure(for trait: RecapPersonality, in recap: Recap) -> (value: String, label: String)? {
        let percent = RecapFormat.percent
        switch trait {
        case .nightOwl: return (percent(recap.share(hours: Recap.nightHours)), "after \(RecapFormat.hour(22))")
        case .earlyBird: return (percent(recap.share(hours: Recap.morningHours)), "before \(RecapFormat.hour(9))")
        case .lunchBreaker: return (percent(recap.share(hours: [11, 12, 13])), "around midday")
        case .deepDiver, .snacker: return (RecapFormat.duration(recap.averageLength), "a typical video")
        case .loyalist:
            guard let top = recap.topChannels.first, recap.totalWeight > 0 else { return nil }
            return (percent(top.weight / recap.totalWeight), "one channel")
        case .explorer: return (recap.channelCount.formatted(), "channels")
        case .completionist: return (percent(recap.finishRate ?? 0), "finished")
        case .sampler: return (percent(1 - (recap.finishRate ?? 1)), "left early")
        case .marathoner: return (recap.longestStreak.formatted(), "days in a row")
        case .weekender: return (percent(recap.share(hours: Array(0..<24), weekdays: Recap.weekend)), "at weekends")
        case .binger:
            if let binge = recap.binge { return (binge.videos.formatted(), "videos in a day") }
            return recap.biggestDay.map { (RecapFormat.duration($0.seconds), "in one day") }
        case .rewatcher: return (percent(recap.repeatShare), "seen before")
        case .collector: return (recap.watchLaterBacklog.formatted(), "saved for later")
        case .musicLover: return (percent(recap.music?.share ?? 0), "music")
        case .podcastListener: return (percent(recap.podcasts?.share ?? 0), "podcasts")
        case .omnivore: return (recap.categories.values.filter { $0 >= 0.1 }.count.formatted(), "subjects")
        case .regular: return nil
        case .gamer, .scholar, .technologist, .maker, .comedyFan, .sportsFan, .newsHound, .cinephile, .petrolhead, .traveller, .animalLover, .peopleWatcher:
            let name = trait.category ?? ""
            return (percent(recap.categories[name] ?? 0), name)
        }
    }

    /// Something that goes with a trait: a second fact from the same part of the watching, when
    /// there is one worth saying.
    static func context(for trait: RecapPersonality, in recap: Recap) -> String? {
        switch trait {
        case .nightOwl, .earlyBird, .lunchBreaker:
            return peakHour(in: recap).map { "Your busiest hour was \(RecapFormat.hour($0))." }
        case .deepDiver, .snacker:
            guard let sitting = recap.longestSitting, sitting.seconds >= 60 else { return nil }
            return "Your longest sitting: \(RecapFormat.duration(sitting.seconds)) of “\(sitting.title)”."
        case .loyalist:
            guard let top = recap.topChannels.first else { return nil }
            return "\(RecapFormat.count(top.videos, "video")) across \(RecapFormat.count(top.days, "day"))."
        case .explorer:
            return recap.newChannels.isEmpty ? nil : "\(RecapFormat.count(recap.newChannels.count, "channel")) you started following \(recap.periodPhrase)."
        case .completionist, .sampler:
            return recap.averageLength > 0 ? "A typical video of yours runs \(RecapFormat.duration(recap.averageLength))." : nil
        case .marathoner:
            return "You watched on \(recap.daysWatched.formatted()) of \(RecapFormat.count(recap.daysInPeriod, "day"))."
        case .weekender:
            return peakWeekday(in: recap).map { "Your busiest day of the week: \($0)." }
        case .binger:
            guard let day = recap.binge?.date ?? recap.biggestDay?.date else { return nil }
            let on = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
            return recap.binge.map { "\($0.channel.name), on \(on)." } ?? "That was \(on)."
        case .rewatcher:
            guard let most = recap.topVideos.max(by: { $0.sittings < $1.sittings }), most.sittings >= 2 else { return nil }
            return "Most replayed: “\(most.title)”, \(most.sittings.formatted()) times."
        case .collector:
            return recap.watchLaterBacklogSeconds >= 600 ? "That's \(RecapFormat.duration(Double(recap.watchLaterBacklogSeconds))) of video waiting." : nil
        case .musicLover:
            if let song = recap.music?.topSongs.first { return "Most played: “\(song.title)”." }
            return recap.music?.topArtists.first.map { "Most played artist: \($0.name)." }
        case .podcastListener:
            return recap.podcasts?.topShows.first.map { "Mostly \($0.name)." }
        case .omnivore:
            let top = recap.categories.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3).map(\.key)
            return top.isEmpty ? nil : "Among them: \(top.formatted(.list(type: .and)))."
        case .regular:
            return nil
        case .gamer, .scholar, .technologist, .maker, .comedyFan, .sportsFan, .newsHound, .cinephile, .petrolhead, .traveller, .animalLover, .peopleWatcher:
            let own = trait.category ?? ""
            guard let next = recap.categories.filter({ $0.key != own }).max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), next.value >= 0.05 else { return nil }
            return "Next came \(next.key), at \(RecapFormat.percent(next.value))."
        }
    }

    /// The hour of the day most viewings started in, and the weekday most fell on.
    static func peakHour(in recap: Recap) -> Int? {
        let byHour = (0..<24).map { hour in (0..<7).reduce(0) { $0 + recap.clock[$1 * 24 + hour] } }
        guard let most = byHour.max(), most > 0 else { return nil }
        return byHour.firstIndex(of: most)
    }

    static func peakWeekday(in recap: Recap) -> String? {
        let byDay = (0..<7).map { day in recap.clock[(day * 24)..<(day * 24 + 24)].reduce(0, +) }
        guard let most = byDay.max(), most > 0, let day = byDay.firstIndex(of: most) else { return nil }
        // The clock's first day is Sunday, as the calendar's list of names is.
        return Calendar.current.weekdaySymbols[day]
    }

    /// The period in a handful of figures, for the grid: how much, how spread out, and when.
    static func figures(in recap: Recap) -> [(value: String, label: String)] {
        var list: [(value: String, label: String)] = []
        let headline = RecapFormat.headline(recap.totalSeconds)
        list.append((RecapFormat.number(headline.value, digits: headline.digits), "\(headline.unit) watched"))
        list.append((recap.videoCount.formatted(), recap.videoCount == 1 ? "video" : "videos"))
        list.append((recap.channelCount.formatted(), recap.channelCount == 1 ? "channel" : "channels"))
        list.append((recap.daysWatched.formatted(), "of \(RecapFormat.count(recap.daysInPeriod, "day")) with a video in them"))
        if let hour = peakHour(in: recap) { list.append((RecapFormat.hour(hour), "your busiest hour")) }
        if let weekday = peakWeekday(in: recap) { list.append((weekday, "your busiest day")) }
        if recap.longestStreak >= 2 { list.append((recap.longestStreak.formatted(), "days in a row, at best")) }
        if let day = recap.biggestDay, day.seconds >= 1800 { list.append((RecapFormat.duration(day.seconds), "on your biggest day")) }
        if recap.averageLength >= 30 { list.append((RecapFormat.duration(recap.averageLength), "a typical video")) }
        if let rate = recap.finishRate { list.append((RecapFormat.percent(rate), "watched to the end")) }
        // An even number, so the grid has no hole in it.
        return Array(list.prefix(list.count - list.count % 2))
    }

    /// "38% of what you watched was gaming."
    private static func subject(_ recap: Recap, _ was: String, _ aside: String) -> RecapLine {
        let share = recap.personality.category.flatMap { recap.categories[$0] } ?? 0
        return RecapLine(share > 0 ? "\(RecapFormat.percent(share)) of what you watched \(was)." : "A good part of what you watched \(was).", aside)
    }

    /// The figure is always the app's own; the remark after it is Apple Intelligence's line about
    /// you when there is one, and the stock one otherwise.
    private static func personality(_ recap: Recap, _ reading: RecapReading?) -> RecapLine {
        let line = personality(recap)
        // A habit, with what Apple Intelligence found the watching to be about ("Mostly chess and PC
        // building. Who needs mornings."). A personality that is itself a subject already says it.
        guard !recap.personality.isAboutContent, let topic = reading?.mainTopic, !line.aside.isEmpty else { return line }
        return RecapLine(line.fact, "Mostly \(topic). \(line.aside)")
    }

    private static func personality(_ recap: Recap) -> RecapLine {
        switch recap.personality {
        case .nightOwl:
            RecapLine("\(RecapFormat.percent(recap.share(hours: Recap.nightHours))) of your videos started after \(RecapFormat.hour(22)).", "Who needs mornings.")
        case .earlyBird:
            RecapLine("\(RecapFormat.percent(recap.share(hours: Recap.morningHours))) of your videos started before \(RecapFormat.hour(9)).",
                      "A video with the first coffee, like someone with their life together.")
        case .deepDiver:
            RecapLine("Your videos ran \(RecapFormat.duration(recap.averageLength)) on average.", "You don't skim, you move in.")
        case .loyalist:
            if let top = recap.topChannels.first, recap.totalWeight > 0 {
                RecapLine("\(top.name) had \(RecapFormat.percent(top.weight / recap.totalWeight)) of your attention.", "Everyone else is just visiting.")
            } else {
                RecapLine("You know who your people are, and you keep coming back.", "Everyone else is just visiting.")
            }
        case .explorer:
            RecapLine("\(RecapFormat.count(recap.channelCount, "channel")) across \(RecapFormat.count(recap.videoCount, "video")).", "Commitment is for other people.")
        case .completionist:
            RecapLine("\(RecapFormat.percent(recap.finishRate ?? 0)) of videos watched to the very end.", "Credits and all.")
        case .sampler:
            RecapLine("You try a lot and keep only the best.", "Thirty seconds is a fair trial.")
        case .marathoner:
            RecapLine("A \(recap.longestStreak)-day streak.", "Rest days are a rumour.")
        case .weekender:
            RecapLine("\(RecapFormat.percent(recap.share(hours: Array(0..<24), weekdays: Recap.weekend))) of your watching happened on weekends.", "Monday wouldn't understand.")
        case .binger:
            if let day = recap.biggestDay, day.seconds >= 3600 {
                RecapLine("Your biggest day ran \(RecapFormat.duration(day.seconds)) across \(RecapFormat.count(day.videos, "video")).", "Somebody had the day off.")
            } else if let binge = recap.binge {
                RecapLine("\(RecapFormat.count(binge.videos, "video")) from one channel in a single day.", "Somebody had the day off.")
            } else {
                RecapLine("When you watch, you really watch.", "Somebody had the day off.")
            }
        case .rewatcher:
            RecapLine("\(RecapFormat.percent(recap.repeatShare)) of your viewing was something you'd already seen.", "You know how it ends. That's the point.")
        case .collector:
            RecapLine("Watch Later holds \(RecapFormat.count(recap.watchLaterBacklog, "video")) you haven't started.", "Saving them is the fun part, admittedly.")
        case .musicLover:
            RecapLine("\(RecapFormat.percent(recap.music?.share ?? 0)) of what you played was music.", "The videos are what's on between songs.")
        case .podcastListener:
            RecapLine("\(RecapFormat.percent(recap.podcasts?.share ?? 0)) of your time went on podcasts.", "You could host one by now.")
        case .lunchBreaker:
            RecapLine("\(RecapFormat.percent(recap.share(hours: [11, 12, 13]))) of your videos started around midday.", "Lunch is a two-screen affair.")
        case .snacker:
            RecapLine("Your videos ran \(RecapFormat.duration(recap.averageLength)) on average.", "In, out, next.")
        case .gamer: subject(recap, "was gaming", "You'd have played it yourself, but this is quicker.")
        case .scholar: subject(recap, "was there to teach you something", "School never had a skip button.")
        case .technologist: subject(recap, "was science and technology", "You read the spec sheet for fun.")
        case .maker: subject(recap, "showed you how to do something", "The garage is filling up.")
        case .comedyFan: subject(recap, "was comedy", "Cheaper than therapy.")
        case .sportsFan: subject(recap, "was sport", "You'd have made that pass.")
        case .newsHound: subject(recap, "was news and politics", "Someone has to keep up.")
        case .cinephile: subject(recap, "was film and animation", "The feature is optional. The essays aren't.")
        case .petrolhead: subject(recap, "was cars and things with engines", "It's research, for a car you'll buy one day.")
        case .traveller: subject(recap, "was travel", "The suitcase is practically packed.")
        case .animalLover: subject(recap, "was animals", "Entirely reasonable.")
        case .peopleWatcher: subject(recap, "was people talking about their lives", "You know them better than their neighbours do.")
        case .omnivore:
            RecapLine("\(recap.categories.values.filter { $0 >= 0.1 }.count) different subjects, and no favourite among them.", "Curiosity, well fed.")
        case .regular:
            RecapLine("A little, often.", "Suspiciously well-adjusted.")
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
