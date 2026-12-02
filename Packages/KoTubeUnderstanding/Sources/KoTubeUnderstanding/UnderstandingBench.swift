/// Scores what KoTube made of videos against answers written by hand, one facet at a time, so a change
/// to how videos are read can be measured before it ships. The cases live in `tools/understanding-bench.json`.
public enum UnderstandingBench {
    /// One video and its right answers.
    public struct Case: Codable, Sendable, Equatable {
        public var id: String
        public var channel: String
        public var title: String
        /// Any of these is right.
        public var kinds: [String]
        public var fields: [String]
        /// The game, show or book it's of, where it's of one.
        public var work: String?
        /// Each group must have one of its names among the subjects it's really about.
        public var core: [[String]]?
        /// Names that must not be taken as what it's about: a setting, a wrong game, a word with no subject.
        public var notCore: [String]?
        public var why: String?

        public init(id: String, channel: String = "", title: String = "", kinds: [String], fields: [String], work: String? = nil,
                    core: [[String]]? = nil, notCore: [String]? = nil, why: String? = nil) {
            self.id = id
            self.channel = channel
            self.title = title
            self.kinds = kinds
            self.fields = fields
            self.work = work
            self.core = core
            self.notCore = notCore
            self.why = why
        }
    }

    /// What was made of one video.
    public struct Reading: Sendable, Equatable {
        public var kind: String
        public var field: String?
        /// Every subject it was given, as given.
        public var subjects: [String]
        /// Those it's really about, where the reading says (nil: all of them).
        public var core: [String]?
        /// The game, show or book it's of, where the reading says.
        public var work: String?

        public init(kind: String, field: String?, subjects: [String], core: [String]? = nil, work: String? = nil) {
            self.kind = kind
            self.field = field
            self.subjects = subjects
            self.core = core
            self.work = work
        }
    }

    public enum Facet: String, CaseIterable, Sendable {
        /// How it's made.
        case kind
        /// Its field.
        case field
        /// The game, show or book it's of, named.
        case work
        /// What it's about, found.
        case core
        /// Settings, wrong games and empty words kept out of what it's about.
        case keptOut
        /// No noise among its subjects at all.
        case clean
    }

    public struct Miss: Sendable, Equatable {
        public var id: String
        public var title: String
        public var facet: Facet
        public var detail: String
    }

    public struct Report: Sendable, Equatable {
        public var passed: [Facet: Int] = [:]
        public var asked: [Facet: Int] = [:]
        public var misses: [Miss] = []
        /// Cases with no reading to score.
        public var unread: [String] = []
        /// Cases right in every facet asked of them.
        public var allRight = 0
        public var scored = 0

        public func share(_ facet: Facet) -> Double? {
            guard let asked = asked[facet], asked > 0 else { return nil }
            return Double(passed[facet] ?? 0) / Double(asked)
        }
    }

    public static func score(_ cases: [Case], readings: [String: Reading]) -> Report {
        var report = Report()
        for item in cases {
            guard let reading = readings[item.id] else {
                report.unread.append(item.id)
                continue
            }
            report.scored += 1
            let names = Set(reading.subjects.map(Vocabulary.canonical))
            let core = Set((reading.core ?? reading.subjects).map(Vocabulary.canonical).filter { !Vocabulary.isNoise($0, field: reading.field) })
            var right = true
            func check(_ facet: Facet, _ ok: Bool, _ detail: @autoclosure () -> String) {
                report.asked[facet, default: 0] += 1
                if ok {
                    report.passed[facet, default: 0] += 1
                } else {
                    right = false
                    report.misses.append(Miss(id: item.id, title: item.title, facet: facet, detail: detail()))
                }
            }
            check(.kind, item.kinds.contains(reading.kind), "\(reading.kind), wanted \(item.kinds.joined(separator: " or "))")
            check(.field, reading.field.map(item.fields.contains) ?? false, "\(reading.field ?? "none"), wanted \(item.fields.joined(separator: " or "))")
            if let work = item.work.map(Self.titled) {
                // ("The Odyssey" and "Odyssey" are the same work.)
                // (A numbered one is the same work: "Ace Combat 8" is Ace Combat, "GTA 6" Grand Theft Auto.)
                func sameWork(_ name: String) -> Bool { let name = Self.titled(name); return name == work || name.hasPrefix(work + " ") }
                let named = reading.work.map(sameWork) == true || names.contains(where: sameWork)
                check(.work, named, "\(reading.work ?? "no work"); subjects \(reading.subjects.sorted()), wanted \(work)")
            }
            if let groups = item.core, !groups.isEmpty {
                let missing = groups.filter { group in !group.map(Vocabulary.canonical).contains(where: core.contains) }
                check(.core, missing.isEmpty, "missing \(missing.map { $0.joined(separator: "/") }); had \(core.sorted())")
            }
            if let wrong = item.notCore, !wrong.isEmpty {
                let taken = wrong.map(Vocabulary.canonical).filter(core.contains)
                check(.keptOut, taken.isEmpty, "took \(taken) as what it's about")
            }
            let noise = reading.subjects.filter { Vocabulary.isNoise($0, field: reading.field) }
            check(.clean, noise.isEmpty, "noise \(noise)")
            if right { report.allRight += 1 }
        }
        return report
    }

    /// A work's name without a leading "the".
    static func titled(_ name: String) -> String {
        let name = Vocabulary.canonical(name)
        return name.hasPrefix("the ") ? String(name.dropFirst(4)) : name
    }

    /// The report as lines of text.
    public static func describe(_ report: Report, showingMisses: Bool = true) -> String {
        var lines = ["\(report.scored) of \(report.scored + report.unread.count) cases scored; \(report.allRight) right in every way."]
        for facet in Facet.allCases {
            guard let share = report.share(facet) else { continue }
            lines.append("  \(facet.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)) \(report.passed[facet] ?? 0)/\(report.asked[facet] ?? 0)  \(Int((share * 100).rounded()))%")
        }
        if showingMisses, !report.misses.isEmpty {
            lines.append("Misses:")
            for miss in report.misses { lines.append("  [\(miss.facet.rawValue)] \(miss.title.prefix(60)): \(miss.detail)") }
        }
        if !report.unread.isEmpty { lines.append("No reading for: \(report.unread.joined(separator: ", "))") }
        return lines.joined(separator: "\n")
    }
}
