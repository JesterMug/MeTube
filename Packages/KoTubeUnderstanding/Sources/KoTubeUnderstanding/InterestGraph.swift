/// Where subjects belong: the fields each one is in, and what (if anything) each is part of.
///
/// Built from counts of the videos each subject came up in, so one odd reading can't decide anything.
/// A subject can be in several fields ("AI" in technology, and in internet culture where it's joked
/// about). Something is only part of something else when that's known for certain, or when it was
/// noted as the narrower part of that same subject in more than one video, and in most of its videos
/// ("prop hunt" in Garry's Mod, "openings" in chess).
public struct InterestGraph: Sendable, Equatable {
    /// One subject's place.
    public struct Placement: Sendable, Equatable {
        /// The field it's most often in.
        public var field: String?
        /// Other fields it's really in too, most first.
        public var alsoIn: [String]
        /// The subject it's part of, if any.
        public var parent: String?

        public init(field: String? = nil, alsoIn: [String] = [], parent: String? = nil) {
            self.field = field
            self.alsoIn = alsoIn
            self.parent = parent
        }
    }

    /// What one video said about where its subjects belong.
    public struct Sighting: Sendable, Equatable {
        public var video: String
        public var subjects: [String]
        public var field: String?
        /// The narrower thing within its first subject: a game's mode ("prop hunt" in "garry's mod"), a
        /// part of a skill ("openings" in "chess").
        public var narrower: String?

        public init(video: String, subjects: [String], field: String? = nil, narrower: String? = nil) {
            self.video = video
            self.subjects = subjects
            self.field = field
            self.narrower = narrower
        }
    }

    public private(set) var placements: [String: Placement] = [:]

    public subscript(subject: String) -> Placement? { placements[subject] }

    /// How much of a subject's videos a second field needs before it's shown, and in how many videos.
    static let alsoShare = 0.25, alsoLeast = 2
    /// In how many videos something must be noted as narrower than a subject for the link to stand.
    static let linkLeast = 2

    /// `subjects`: the subjects being kept (a link to anything else is dropped). `confirmed`: links
    /// confirmed elsewhere (by the larger model), narrower first, taken as they are. `rejected`: links
    /// found not to hold (computer isn't part of chess), never made however often they're noted.
    public init(sightings: [Sighting], subjects: Set<String>, confirmed: [String: String] = [:], rejected: Set<CloudCheck.Link> = []) {
        var fields: [String: [String: Int]] = [:]
        var videos: [String: Set<String>] = [:]
        var within: [String: [String: Set<String>]] = [:]
        for sighting in sightings {
            for subject in Set(sighting.subjects) where subjects.contains(subject) {
                videos[subject, default: []].insert(sighting.video)
                if let field = sighting.field, field != "other" { fields[subject, default: [:]][field, default: 0] += 1 }
            }
            if let narrower = sighting.narrower, let subject = sighting.subjects.first, narrower != subject {
                within[narrower, default: [:]][subject, default: []].insert(sighting.video)
                // (Seen in this video, listed among its subjects or not: "most of its videos" counts every one.)
                if subjects.contains(narrower) { videos[narrower, default: []].insert(sighting.video) }
            }
        }

        var parents: [String: String] = [:]
        for subject in subjects {
            func holds(_ broader: String) -> Bool { !rejected.contains(CloudCheck.Link(narrower: subject, broader: broader)) }
            if let parent = confirmed[subject] ?? Vocabulary.knownParent(of: subject).flatMap({ holds($0) ? $0 : nil }), subjects.contains(parent), parent != subject {
                parents[subject] = parent
            } else if let (broader, seen) = within[subject]?.filter({ holds($0.key) }).max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) }),
                      subjects.contains(broader), broader != subject, seen.count >= Self.linkLeast,
                      seen.count * 2 > (videos[subject]?.count ?? 0) {
                parents[subject] = broader
            }
        }
        Self.breakLoops(&parents)

        for subject in subjects {
            let counts = fields[subject] ?? [:]
            let total = counts.values.reduce(0, +)
            let ranked = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            let also = ranked.dropFirst().filter { $0.value >= Self.alsoLeast && Double($0.value) >= Self.alsoShare * Double(total) }.map(\.key)
            placements[subject] = Placement(field: ranked.first?.key, alsoIn: also, parent: parents[subject])
        }
    }

    /// No subject ends up inside itself, however long the way round: the link that closes a loop goes.
    static func breakLoops(_ parents: inout [String: String]) {
        for start in parents.keys.sorted() {
            var seen: Set<String> = [start]
            var current = start
            while let next = parents[current] {
                if seen.contains(next) {
                    parents[current] = nil
                    break
                }
                seen.insert(next)
                current = next
            }
        }
    }

    /// Subjects in a field, including those that are also in it.
    public func subjects(in field: String) -> [String] {
        placements.filter { $0.value.field == field || $0.value.alsoIn.contains(field) }.map(\.key).sorted()
    }
}
