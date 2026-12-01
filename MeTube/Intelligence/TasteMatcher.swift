import Foundation

/// The record made ready for judging many videos: everything looked up once, so a screenful or a whole
/// library takes a moment. Always the same answer as `TasteProfile.fit`.
struct TasteMatcher: Sendable {
    private let record: TasteProfile
    private let channels: [String: Double]
    /// Topics by their words, so only those a title could hold are looked at.
    private let topics: [String: [(key: String, words: [String], worth: Double, index: Int)]]
    private let avoided: [String: [(key: String, words: [String], worth: Double, index: Int)]]
    private let formats: [String: Double]
    private let areas: [String: Double]
    private let usualNow: [String: Double]
    private let usualHere: [String: Double]
    private let languages: Set<String>
    private let knowsLanguages: Bool
    private let now: Date
    private let after: String?

    init(_ record: TasteProfile, now: Date = .now) {
        self.record = record
        self.now = now
        channels = Dictionary(zip(record.channelIds, record.channels.map { $0.weight * 0.25 }), uniquingKeysWith: { first, _ in first })
        func byWord(_ entries: [(String, Double)]) -> [String: [(key: String, words: [String], worth: Double, index: Int)]] {
            var found: [String: [(key: String, words: [String], worth: Double, index: Int)]] = [:]
            for (index, entry) in entries.enumerated() {
                let words = Topic.words(entry.0)
                guard let first = words.first else { continue }
                found[first, default: []].append((words.joined(separator: " "), words, entry.1, index))
            }
            return found
        }
        topics = byWord(record.topics.map { ($0.name, $0.weight * 0.25 * (1 + max(0, $0.trend) * 0.4)) })
        avoided = byWord(record.avoid.map { ($0.name, $0.weight * 0.6) })
        formats = Dictionary(record.formats.map { ($0.name, $0.weight * 0.15) }, uniquingKeysWith: { first, _ in first })
        areas = Dictionary(record.areas.map { ($0.name, $0.weight * 0.1) }, uniquingKeysWith: { first, _ in first })
        func usual(_ rhythms: [TasteProfile.Rhythm], _ part: String?, _ worth: Double) -> [String: Double] {
            Dictionary(rhythms.first { $0.part == part }?.kinds.map { ($0.name, $0.weight * worth) } ?? [], uniquingKeysWith: { first, _ in first })
        }
        usualNow = usual(record.rhythms, TasteProfile.part(of: now), 0.08)
        usualHere = ListeningPlace.current.map { usual(record.places, $0, 0.05) } ?? [:]
        languages = Set(record.languages.map(\.name))
        knowsLanguages = record.languages.reduce(0) { $0 + $1.evidence } >= 30
        after = TasteMoment.kind
    }

    func fit(_ video: VideoSummary) -> Double {
        guard !record.isEmpty else { return 0 }
        var score = video.channelId.flatMap { channels[$0] } ?? 0
        let note = VideoNotes.of(video.id)
        let titleWords = TitleWords.of(video.title)
        let title = Set(titleWords), subjects = Set((note?.topics ?? []).map(Topic.key))
        // First words: of the title, and of each subject.
        var starts = title
        for subject in subjects { if let first = subject.split(separator: " ").first { starts.insert(String(first)) } }
        var about = 0.0
        for start in starts {
            for topic in topics[start] ?? [] where subjects.contains(topic.key) || topic.words.allSatisfy(title.contains) { about += topic.worth }
        }
        score += min(0.45, about)
        if let note {
            score += note.area.flatMap { areas[$0] } ?? 0
            score += formats[note.kind] ?? 0
            score += usualNow[note.kind] ?? 0
            score += usualHere[note.kind] ?? 0
            if knowsLanguages, let language = note.language, !languages.contains(language) { score -= 0.08 }
            score += min(0.15, record.moods.reduce(0) { $0 + (note.moods.contains($1.name) ? $1.weight * 0.08 : 0) })
        }
        score += record.habits.fit(video, note: note, now: now, after: after)
        if !record.avoid.isEmpty {
            var against = 0.0
            var counted = Set<Int>()
            for start in starts {
                for topic in avoided[start] ?? [] where (subjects.contains(topic.key) || topic.words.allSatisfy(title.contains)) && counted.insert(topic.index).inserted { against += topic.worth }
            }
            let author = video.author?.lowercased()
            for (index, entry) in record.avoid.enumerated() where !counted.contains(index) && (entry.name == note?.kind || entry.name == author) { against += entry.weight * 0.6 }
            score -= min(1, against)
        }
        return max(-1, min(1, score))
    }
}

extension TasteProfile {
    func matcher(now: Date = .now) -> TasteMatcher { TasteMatcher(self, now: now) }
}
