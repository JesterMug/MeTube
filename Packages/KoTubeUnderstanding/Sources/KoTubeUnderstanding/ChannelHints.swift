/// What each channel's videos usually are, from the ones already read: a hint for reading the next one
/// ("mostly gameplay: Garry's Mod, Minecraft and Grand Theft Auto"). A "job at a bakery" from a channel
/// that plays games is most likely a game.
public enum ChannelHints {
    /// One video already read.
    public struct Sighting: Sendable, Equatable {
        public var channel: String
        public var kind: String
        /// What it was of or about: the game played, else its main subject.
        public var subject: String?

        public init(channel: String, kind: String, subject: String?) {
            self.channel = channel
            self.kind = kind
            self.subject = subject
        }
    }

    /// How many of a channel's videos must have been read before anything is said of it, and in how
    /// many a subject must come up to be named.
    static let leastVideos = 3, leastPerSubject = 2, mostSubjects = 3

    /// Channel → its hint. Only channels with enough read and a kind that's most of them.
    public static func build(_ sightings: [Sighting]) -> [String: String] {
        var hints: [String: String] = [:]
        for (channel, seen) in Dictionary(grouping: sightings, by: \.channel) where !channel.isEmpty && seen.count >= leastVideos {
            let kinds = Dictionary(grouping: seen, by: \.kind).mapValues(\.count)
            guard let (kind, count) = kinds.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), kind != "other", count * 2 > seen.count else { continue }
            var counts: [String: Int] = [:]
            for sighting in seen {
                guard let subject = sighting.subject.map(Vocabulary.canonical), !Vocabulary.isNoise(subject) else { continue }
                counts[subject, default: 0] += 1
            }
            let ranked = counts.filter { $0.value >= leastPerSubject }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            let subjects = ranked.prefix(mostSubjects).map { written($0.key) }
            // (A games channel's games aren't named: the next video can be any game, and a name steers the reading.)
            hints[channel] = subjects.isEmpty || kind == "gameplay" ? "mostly \(kind)" : "mostly \(kind): \(listed(subjects))"
        }
        return hints
    }

    static func written(_ name: String) -> String {
        if let known = Vocabulary.written(name) { return known }
        let small: Set<Substring> = ["of", "the", "and", "in", "on", "a", "an", "to", "for", "vs"]
        return name.split(separator: " ").enumerated().map { index, word in
            index > 0 && small.contains(word) ? String(word) : word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    static func listed(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
