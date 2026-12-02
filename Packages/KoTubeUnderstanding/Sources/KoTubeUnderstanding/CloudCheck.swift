import Foundation

/// A second look at what the device made of videos, by a larger model that knows more of the world: the
/// game a video is of, what it's really about and what it's only set in, whether its title is a joke;
/// and whether one subject is part of another. Nothing it says is taken as it is: each answer is held to
/// what the videos say of themselves and to the names already known.
public enum CloudCheck {
    /// Bumped when what's asked changes, so answers to an earlier question are asked again.
    public static let version = 1
    /// Videos sent at once, and the most links asked about at once.
    public static let batch = 12, mostLinks = 20

    /// One subject said to be part of another: prop hunt of Garry's Mod.
    public struct Link: Hashable, Sendable, Codable, Comparable {
        public var narrower: String
        public var broader: String

        public init(narrower: String, broader: String) {
            self.narrower = Vocabulary.canonical(narrower)
            self.broader = Vocabulary.canonical(broader)
        }

        public static func < (a: Link, b: Link) -> Bool { (a.narrower, a.broader) < (b.narrower, b.broader) }
    }

    /// How a title means what it says.
    public enum Framing: String, Codable, Sendable, CaseIterable {
        case plain, joke, parody, clickbait, unsure
    }

    /// A video as sent: its public facts, and what the device made of it.
    public struct Video: Sendable, Equatable {
        public var id: String
        public var title: String
        public var channel: String
        public var description: String
        public var kind: String
        public var field: String?
        public var work: String?
        public var subjects: [String]
        public var backdrop: [String]
        /// What's named along it, part by part.
        public var outline: [[String]]

        public init(id: String, title: String, channel: String = "", description: String = "", kind: String, field: String? = nil,
                    work: String? = nil, subjects: [String] = [], backdrop: [String] = [], outline: [[String]] = []) {
            self.id = id
            self.title = title
            self.channel = channel
            self.description = description
            self.kind = kind
            self.field = field
            self.work = work
            self.subjects = subjects
            self.backdrop = backdrop
            self.outline = outline
        }

        /// What the video says of itself: a name the model gives must be in here, or among what was read.
        var text: String { ([title, channel, description] + outline.map { $0.joined(separator: ", ") }).joined(separator: "\n") }
    }

    /// The model's answer for one video, as given.
    public struct Answer: Sendable, Equatable {
        public var work: String
        public var core: [String]
        public var backdrop: [String]
        public var framing: String

        public init(work: String, core: [String], backdrop: [String], framing: String) {
            self.work = work
            self.core = core
            self.backdrop = backdrop
            self.framing = framing
        }
    }

    /// A video checked, as kept: what it's of and about, and what it's only set in.
    public struct Checked: Codable, Sendable, Equatable {
        public var work: String?
        public var core: [String]
        public var backdrop: [String]
        public var framing: Framing
        public var checkedAt: Date
        public var version: Int

        public init(work: String?, core: [String], backdrop: [String], framing: Framing, checkedAt: Date = .now, version: Int = CloudCheck.version) {
            self.work = work
            self.core = core
            self.backdrop = backdrop
            self.framing = framing
            self.checkedAt = checkedAt
            self.version = version
        }

        /// The subjects a video counts towards: the game, show or book it's of first, then what it's really
        /// about. (A commentary on a show is about that show too.)
        public func subjects() -> [String] {
            var seen = Set<String>()
            return ([work].compactMap(\.self) + core).filter { seen.insert($0).inserted }
        }
    }

    /// Whether a link holds, and when that was decided.
    public struct Verdict: Codable, Sendable, Equatable {
        public var link: Link
        public var holds: Bool
        public var decidedAt: Date

        public init(link: Link, holds: Bool, decidedAt: Date = .now) {
            self.link = link
            self.holds = holds
            self.decidedAt = decidedAt
        }
    }

    /// Everything checked: kept on each device and passed between them.
    public struct Kept: Codable, Sendable, Equatable {
        public var checked: [String: Checked] = [:]
        public var verdicts: [Link: Verdict] = [:]
        /// Videos asked about with nothing that held up, and how often, under which version: not asked
        /// again and again (their place goes to others) until what's asked changes.
        public var tried: [String: Tried]?

        public struct Tried: Codable, Sendable, Equatable {
            public var version: Int
            public var times: Int
            public init(version: Int = CloudCheck.version, times: Int) { self.version = version; self.times = times }
        }

        public init(checked: [String: Checked] = [:], verdicts: [Link: Verdict] = [:], tried: [String: Tried]? = nil) {
            self.checked = checked
            self.verdicts = verdicts
            self.tried = tried
        }

        public var isEmpty: Bool { checked.isEmpty && verdicts.isEmpty && (tried ?? [:]).isEmpty }

        /// Asked about too often under this version with nothing that held up.
        public func isGivenUp(_ id: String) -> Bool { tried?[id].map { $0.version == CloudCheck.version && $0.times >= 2 } ?? false }

        /// Each video's and each link's later answer, of both; none from before `erased`.
        public func merged(with other: Kept, since erased: Date? = nil) -> Kept {
            let after = erased ?? .distantPast
            var kept = Kept(checked: checked.filter { $0.value.checkedAt > after }, verdicts: verdicts.filter { $0.value.decidedAt > after })
            for (id, theirs) in other.checked where theirs.checkedAt > after && kept.checked[id].map({ theirs.checkedAt > $0.checkedAt }) ?? true {
                kept.checked[id] = theirs
            }
            for (link, theirs) in other.verdicts where theirs.decidedAt > after && kept.verdicts[link].map({ theirs.decidedAt > $0.decidedAt }) ?? true {
                kept.verdicts[link] = theirs
            }
            // (Tried: the later version's count, the higher of two at the same. Gone once one held up.)
            // (Nothing tried before an erase is remembered: what's asked about after it starts afresh.)
            var tried = erased == nil ? (self.tried ?? [:]) : [:]
            for (id, theirs) in (erased == nil ? other.tried : nil) ?? [:] {
                guard let mine = tried[id] else { tried[id] = theirs; continue }
                if theirs.version > mine.version || (theirs.version == mine.version && theirs.times > mine.times) { tried[id] = theirs }
            }
            for id in kept.checked.keys { tried[id] = nil }
            kept.tried = tried.isEmpty ? nil : tried
            return kept
        }

        /// Links that hold, narrower to broader, and those that don't, for the subject web.
        public var confirmed: [String: String] {
            Dictionary(verdicts.values.filter(\.holds).map { ($0.link.narrower, $0.link.broader) }) { a, b in min(a, b) }
        }
        public var rejected: Set<Link> { Set(verdicts.values.filter { !$0.holds }.map(\.link)) }
    }

    // MARK: Holding answers to what's known

    /// An answer as it can be kept, or nil when there's nothing in it that holds. A name is kept only if
    /// the device found it in the video, or the video names it itself: one that's neither was guessed.
    public static func accepted(_ answer: Answer, for video: Video, now: Date = .now) -> Checked? {
        let text = video.text
        let read = Set((video.subjects + video.backdrop + [video.work].compactMap(\.self)).map(Vocabulary.canonical))
        func grounded(_ name: String) -> Bool { read.contains(name) || Vocabulary.isNamed(name, in: text) }
        func clean(_ names: [String], most: Int) -> [String] {
            var seen = Set<String>()
            return names.map(Vocabulary.canonical)
                .filter { !$0.isEmpty && $0.count <= 60 && $0.split(separator: " ").count <= 7 }
                .filter { !Vocabulary.isNoise($0, field: video.field) && grounded($0) && seen.insert($0).inserted }
                .prefix(most).map(\.self)
        }
        let named = Vocabulary.canonical(answer.work)
        let work = !named.isEmpty && named.count <= 60 && !Vocabulary.isNoise(named) && Vocabulary.isNamed(named, in: text) ? named : nil
        let backdrop = clean(answer.backdrop, most: 3).filter { $0 != work }
        let core = clean(answer.core, most: 4).filter { !backdrop.contains($0) }
        guard work != nil || !core.isEmpty else { return nil }
        return Checked(work: work, core: core, backdrop: backdrop, framing: Framing(rawValue: answer.framing.lowercased()) ?? .unsure, checkedAt: now)
    }

    /// Answers about links that can be kept: both names known, and not the same.
    public static func accepted(_ answers: [(narrower: String, broader: String, holds: Bool)], asked: Set<Link>, now: Date = .now) -> [Verdict] {
        var seen = Set<Link>()
        return answers.compactMap { answer in
            let link = Link(narrower: answer.narrower, broader: answer.broader)
            guard asked.contains(link), seen.insert(link).inserted else { return nil }
            return Verdict(link: link, holds: answer.holds, decidedAt: now)
        }
    }

    // MARK: What to ask

    /// Whether the device's reading of a video is worth a second look before the others': gameplay with no
    /// game named, nothing found to be about, or noise among what was.
    public static func isUnsure(_ video: Video) -> Bool {
        (video.kind == "gameplay" && video.work == nil) || video.subjects.isEmpty
            || video.subjects.contains { Vocabulary.isNoise($0, field: video.field) }
    }

    /// The videos to check next: the most watched first, and among those watched about as much, the
    /// readings least sure of. `weights`: how much each was watched. None checked under this version again.
    public static func order(_ videos: [Video], weights: [String: Double], kept: Kept) -> [Video] {
        videos.filter { (kept.checked[$0.id].map { $0.version < version } ?? true) && !kept.isGivenUp($0.id) }
            .sorted { a, b in
                let (wa, wb) = (weights[a.id] ?? 0, weights[b.id] ?? 0)
                // (Rounded, so a little more watching doesn't outrank a reading that's plainly unsure.)
                let (ra, rb) = ((wa * 4).rounded(), (wb * 4).rounded())
                if ra != rb { return ra > rb }
                if isUnsure(a) != isUnsure(b) { return isUnsure(a) }
                return a.id < b.id
            }
    }

    /// Links worth asking about: each subject's most noted broader subject, and the known ones, that
    /// haven't been decided yet. Most noted first.
    public static func questions(sightings: [InterestGraph.Sighting], subjects: Set<String>, decided: Set<Link>) -> [Link] {
        var noted: [Link: Int] = [:]
        for sighting in sightings {
            guard let narrower = sighting.narrower, let broader = sighting.subjects.first, narrower != broader,
                  subjects.contains(narrower), subjects.contains(broader) else { continue }
            noted[Link(narrower: narrower, broader: broader), default: 0] += 1
        }
        for subject in subjects {
            if let parent = Vocabulary.knownParent(of: subject), subjects.contains(parent) { noted[Link(narrower: subject, broader: parent), default: 0] += 1 }
        }
        return noted.filter { !decided.contains($0.key) }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .prefix(mostLinks).map(\.key)
    }

    // MARK: The question

    /// The videos as they're put to the model, each numbered. Everything from the videos is marked as data.
    public static func describe(_ videos: [Video]) -> String {
        videos.enumerated().map { index, video in
            var lines = ["Video \(index + 1)", "Title: \(video.title.prefix(140))"]
            if !video.channel.isEmpty { lines.append("Channel: \(video.channel.prefix(60))") }
            let description = video.description.split(whereSeparator: \.isNewline).joined(separator: " ")
            if !description.isEmpty { lines.append("Description: \(description.prefix(500))") }
            if !video.outline.isEmpty { lines.append("Named along it: " + video.outline.map { $0.joined(separator: ", ") }.joined(separator: "; ").prefix(500)) }
            var read = ["kind \(video.kind)"]
            if let field = video.field { read.append("field \(field)") }
            if let work = video.work { read.append("of \(work)") }
            if !video.subjects.isEmpty { read.append("about \(video.subjects.joined(separator: ", "))") }
            if !video.backdrop.isEmpty { read.append("set in \(video.backdrop.joined(separator: ", "))") }
            lines.append("First reading: " + read.joined(separator: "; "))
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// The links as they're put to the model.
    public static func describe(_ links: [Link]) -> String {
        links.map { "\($0.narrower) → \($0.broader)" }.joined(separator: "\n")
    }

    /// What each channel's recent videos are called: a channel's jokes are read knowing the channel.
    public static func describe(channels: [String: [String]]) -> String {
        channels.sorted { $0.key < $1.key }.map { channel, titles in
            "\(channel): " + titles.prefix(6).map { "“\($0.prefix(80))”" }.joined(separator: ", ")
        }.joined(separator: "\n")
    }
}
