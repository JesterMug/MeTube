import Foundation

/// What a music mix is called: a short, plain name that says what its songs are, how they feel and,
/// last, the time of day it's for ("Wistful J-Pop", "Calm Japanese Evening", "Upbeat 80s Synth-Pop").
/// What the songs share comes from their notes, and the name is put together from that. Not one used lately.
enum MixNames {
    struct Moment: Sendable {
        var mood: VideoMood?
        var genre: String?
        /// The language most of its songs are in, as a word ("Japanese"). Never the one everyone speaks here.
        var language: String?
        /// The decade most of its songs are from (1980).
        var era: Int?
        /// "morning", "afternoon", "evening", "night".
        var part: String
        var isWeekend = false
        /// `ListeningPlace`.
        var place: String?
        var month = 1
        /// What sets it apart from the mix for now: nil for that one, "mood", "rested" or "seasonal" for another.
        var angle: String?

        init(mood: VideoMood?, genre: String?, place: String? = nil, angle: String? = nil, now: Date = .now) {
            self.angle = angle
            self.mood = mood
            self.genre = genre
            self.place = place
            part = TasteProfile.part(of: now)
            isWeekend = Calendar.current.isDateInWeekend(now)
            month = Calendar.current.component(.month, from: now)
        }

        /// What its songs really share, from their notes, over what the moment alone suggested. A name
        /// only promises what most of the songs are: a genre, language or decade the songs don't bear out
        /// is left out ("Calm J-Pop" with a Satie piece and a jazz standard in it becomes "Calm Evening").
        func of(_ tracks: [VideoSummary], note: (String) -> VideoNote? = VideoNotes.of) -> Moment {
            let notes = tracks.compactMap { note($0.id) }
            var moment = self
            // Too few songs known to say what they are: nothing promised but the mood and the hour.
            guard notes.count >= max(4, tracks.count / 2) else {
                moment.genre = nil
                return moment
            }
            func most<T: Hashable>(_ values: [T], share: Double) -> T? {
                var count: [T: Int] = [:]
                for value in values { count[value, default: 0] += 1 }
                guard let top = count.max(by: { ($0.value, "\($1.key)") < ($1.value, "\($0.key)") }),
                      Double(top.value) >= share * Double(notes.count) else { return nil }
                return top.key
            }
            if let mood = most(notes.flatMap { $0.moods }, share: Self.moodShare).flatMap(VideoMood.init(rawValue:)) { moment.mood = mood }
            else {
                let energy = Double(notes.reduce(0) { $0 + $1.energy }) / Double(notes.count)
                moment.mood = energy <= 0.5 ? .relaxing : energy >= 1.6 ? .energetic : moment.mood
            }
            // The genre the listening leaned to stays only when the songs bear it out.
            moment.genre = most(notes.compactMap(\.genre).map { $0.lowercased() }, share: Self.share)
            let here = Locale.current.language.languageCode?.identifier
            if let code = most(notes.compactMap(\.language).map { $0.lowercased() }, share: Self.share), code != here, code != "en",
               let word = Locale(identifier: "en").localizedString(forLanguageCode: code) {
                moment.language = word
            }
            moment.era = most(notes.compactMap(\.era), share: Self.share)
            return moment
        }

        /// How many of the known songs a genre, language or decade must cover to be in the name.
        static let share = 0.65
        /// A mood is looser (songs carry two or three): still the one most of them have.
        static let moodShare = 0.4
    }

    // MARK: Put together

    /// How a mood is said in a name: plainly, so the name tells what the mix is like.
    private static let feelings: [VideoMood: [String]] = [
        .relaxing: ["Calm", "Easy", "Slow", "Unhurried"], .cosy: ["Cosy", "Warm"],
        .funny: ["Playful", "Light"], .uplifting: ["Bright", "Feel-Good", "Uplifting"],
        .inspiring: ["Soaring", "Inspiring"], .exciting: ["Lively", "Exciting"],
        .intense: ["Intense", "Heavy"], .thoughtful: ["Quiet", "Reflective", "Thoughtful"],
        .educational: ["Curious"], .nostalgic: ["Nostalgic", "Throwback"],
        .sad: ["Blue", "Bittersweet", "Wistful"], .dark: ["Moody", "Dark"],
        .scary: ["Eerie"], .romantic: ["Tender", "Romantic"],
        .energetic: ["Upbeat", "Energetic", "High-Energy"], .focus: ["Focus", "Steady", "Deep-Focus"],
    ]

    private static let hours: [String: [String]] = [
        "morning": ["Morning"], "afternoon": ["Afternoon"], "evening": ["Evening"], "night": ["Night", "Late Night"],
    ]

    private static func decade(_ era: Int) -> String { era >= 2000 ? "\(era)s" : "\(era % 100)s" }

    private static func monthName(_ month: Int) -> String { Calendar.current.monthSymbols[max(0, min(11, month - 1))] }

    /// The names it could go by, the most telling first: what the songs are and how they feel, then the
    /// time of day.
    static func candidates(_ moment: Moment) -> [String] {
        let parts = hours[moment.part] ?? ["Evening"], month = monthName(moment.month)
        let moods = moment.mood.flatMap { feelings[$0] } ?? []
        let genre = moment.genre.map(spelled), language = moment.language, era = moment.era.map(decade)
        var names: [String] = []
        switch moment.angle {
        case "rested":
            names += ["Back in Rotation"] + (genre.map { ["\($0) Favourites Again", "\($0) Rediscovered"] } ?? []) + ["Old Favourites Again", "Favourites, Rediscovered"]
        case "seasonal":
            names += ["This Time Last Year", "\(month) Again", "\(month) Favourites"]
        default: break
        }
        if moment.place == "car" {
            names += moods.map { "\($0) \(genre ?? parts[0]) Drive" } + ["\(genre ?? parts[0]) Drive"]
        }
        // "Wistful J-Pop", "Upbeat 80s Synth-Pop", "Calm Japanese Evening".
        if let genre {
            names += moods.map { "\($0) \(genre)" }
            if let era { names += ["\(era) \(genre)"] + moods.map { "\($0) \(era) \(genre)" } }
        }
        if let era { names += moods.map { "\($0) \(era)" } + ["\(era) Favourites"] }
        for part in parts {
            if let genre { names += moods.map { "\($0) \(genre) \(part)" } + ["\(genre) \(part)"] }
            if let language { names += moods.map { "\($0) \(language) \(part)" } + ["\(language) \(part)"] }
            if moment.isWeekend { names += moods.map { "\($0) Weekend \(part)" } }
            names += moods.map { "\($0) \(part)" }
        }
        if let language { names += moods.map { "\($0) in \(language)" } }
        if moods.isEmpty, genre == nil, language == nil { names += parts.map { "Your \($0)" } + (moment.isWeekend ? ["Your Weekend"] : []) }
        var seen = Set<String>()
        return names.filter { $0.count <= longest && seen.insert($0.lowercased()).inserted }
    }

    static func composed(_ moment: Moment, avoiding used: [String] = [], seed: Int) -> String {
        let all = candidates(moment)
        let fresh = all.filter { name in !used.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
        // The most telling one not used lately; all used, the one used longest ago.
        if let first = fresh.first { return first }
        let order = used.map { $0.lowercased() }
        return all.min { (order.lastIndex(of: $0.lowercased()) ?? -1) < (order.lastIndex(of: $1.lowercased()) ?? -1) } ?? "Your \(moment.part.capitalized)"
    }

    private static let kept = ["j-pop": "J-Pop", "k-pop": "K-Pop", "r&b": "R&B", "edm": "EDM", "lo-fi": "Lo-Fi", "hip-hop": "Hip-Hop", "rnb": "R&B"]

    /// As it's said in a name ("J-Pop", "Synth-Pop").
    static func spelled(_ genre: String) -> String { kept[genre.lowercased()] ?? genre.capitalized }

    /// As it's said in a sentence ("J-Pop", "classical").
    static func said(_ genre: String) -> String { kept[genre.lowercased()] ?? genre.lowercased() }

    private static let longest = 24

    // MARK: Asked for

    private static func usedKey(_ profile: String) -> String { "mix.names.\(profile)" }

    static func name(for moment: Moment, tracks: [VideoSummary], profile: String) async -> String {
        let moment = moment.of(tracks)
        let used = UserDefaults.standard.stringArray(forKey: usedKey(profile)) ?? []
        let chosen = composed(moment, avoiding: used, seed: Calendar.current.ordinality(of: .day, in: .era, for: .now) ?? used.count)
        UserDefaults.standard.set(Array((used + [chosen]).suffix(30)), forKey: usedKey(profile))
        return chosen
    }

    static func used(_ profile: String) -> [String] { UserDefaults.standard.stringArray(forKey: usedKey(profile)) ?? [] }
    static func restore(_ names: [String], _ profile: String) {
        let mine = used(profile)
        UserDefaults.standard.set(Array((names.filter { !mine.contains($0) } + mine).suffix(30)), forKey: usedKey(profile))
    }
    static func forget(_ profile: String) { UserDefaults.standard.removeObject(forKey: usedKey(profile)) }
}
