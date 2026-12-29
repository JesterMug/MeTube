import Foundation

/// How subjects are named: one name however it's spelt, written the way people write it, and never a
/// word that says nothing about what someone likes.
///
/// Subjects are kept lowercase ("garry's mod", "ai"), as notes store them. Everything here is plain
/// data and pure functions, so the same answer comes back on every device and in every test.
public enum Vocabulary {
    // MARK: One name

    /// The one name a subject is kept under: lowercase, single-spaced, and its usual name where it
    /// goes by another ("gmod" → "garry's mod", "artificial intelligence" → "ai").
    public static func canonical(_ name: String) -> String {
        let plain = name.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?\"“”'‘’"))
        return aliases[plain] ?? plain
    }

    /// Letters and figures only: "death run", "deathrun" and "death-run" are the same.
    public static func compact(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Names written differently but the same once spaces and marks go ("death run" and "deathrun"),
    /// each mapped to whichever of them is most used. `counts`: how often each name is used.
    /// Names with no other spelling aren't in the result.
    public static func spellings(_ counts: [String: Double]) -> [String: String] {
        var groups: [String: [String]] = [:]
        // ("C", "C++" and "C#" come down to one letter, and are three things.)
        for name in counts.keys where compact(name).count >= 3 { groups[compact(name), default: []].append(name) }
        var merged: [String: String] = [:]
        for names in groups.values where names.count > 1 {
            // The most used, and on a tie the one with spaces (the more readable), then the first alphabetically.
            let kept = names.max { a, b in
                (counts[a] ?? 0, a.count, b) < (counts[b] ?? 0, b.count, a)
            }!
            for name in names where name != kept { merged[name] = kept }
        }
        return merged
    }

    /// Other names a subject goes by.
    static let aliases: [String: String] = [
        "gmod": "garry's mod", "garrys mod": "garry's mod", "garry mod": "garry's mod",
        "gta": "grand theft auto", "gta v": "grand theft auto v", "gta 5": "grand theft auto v", "gta 6": "grand theft auto vi", "gta vi": "grand theft auto vi",
        "cod": "call of duty", "mc": "minecraft",
        "artificial intelligence": "ai", "a.i": "ai", "a.i.": "ai",
        "ml": "machine learning", "llm": "large language models", "llms": "large language models",
        "death run": "deathrun", "prop hunting": "prop hunt",
        "f1": "formula 1", "formula one": "formula 1",
        "opensource": "open source", "freewill": "free will",
        "chess bots": "chess engines", "chess bot": "chess engines", "chess computer": "chess engines",
    ]

    /// Whether `text` names `name` itself, or by another of its names ("gmod" for Garry's Mod): a game or
    /// show a reading says a video is of must be named in what the video says of itself, or it was guessed.
    public static func isNamed(_ name: String, in text: String) -> Bool {
        let wanted = canonical(name)
        guard !wanted.isEmpty else { return false }
        let plain = " " + words(of: text).joined(separator: " ") + " "
        let spellings = [wanted] + aliases.filter { $0.value == wanted || wanted.hasPrefix($0.value + " ") }.map(\.key)
        return spellings.contains { plain.contains(" " + words(of: $0).joined(separator: " ") + " ") }
            // (Run together, "slither.io" as "slitherio": only for names long enough not to turn up inside other words.)
            || (compact(wanted).count >= 6 && plain.replacingOccurrences(of: " ", with: "").contains(compact(wanted)))
    }

    /// Lowercase words, apostrophes kept within them ("garry's").
    static func words(of text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }).map { $0.replacingOccurrences(of: "’", with: "'") }
    }

    // MARK: Written

    /// How a subject is written where that isn't plain title case ("AI", "iPhone", "Garry's Mod"); nil
    /// for the rest, which the app writes in title case.
    public static func written(_ name: String) -> String? {
        let key = canonical(name)
        if let known = writing[key] { return known }
        // Each word that has its own way of being written ("ai art" → "AI Art").
        let words = key.split(separator: " ").map(String.init)
        guard words.count > 1, words.contains(where: { writing[$0] != nil }) else { return nil }
        return words.enumerated().map { index, word in
            if let known = writing[word] { return known }
            if index > 0, small.contains(word) { return word }
            return word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    private static let small: Set<String> = ["of", "the", "and", "in", "on", "a", "an", "to", "for", "vs"]

    static let writing: [String: String] = [
        "ai": "AI", "agi": "AGI", "llm": "LLM", "gpt": "GPT", "chatgpt": "ChatGPT", "openai": "OpenAI", "deepmind": "DeepMind",
        "iphone": "iPhone", "ipad": "iPad", "imac": "iMac", "ios": "iOS", "ipados": "iPadOS", "macos": "macOS", "tvos": "tvOS",
        "watchos": "watchOS", "visionos": "visionOS", "airpods": "AirPods", "macbook": "MacBook", "macbook pro": "MacBook Pro",
        "youtube": "YouTube", "tiktok": "TikTok", "playstation": "PlayStation", "xbox": "Xbox", "nvidia": "Nvidia",
        "pc": "PC", "gpu": "GPU", "cpu": "CPU", "ssd": "SSD", "usb": "USB", "rtx": "RTX", "amd": "AMD",
        "ui": "UI", "ux": "UX", "api": "API", "vr": "VR", "diy": "DIY", "asmr": "ASMR", "iq": "IQ", "tv": "TV",
        "nfl": "NFL", "nba": "NBA", "wwe": "WWE", "ufc": "UFC", "uno": "UNO", "d&d": "D&D", "dnd": "D&D",
        "garry's mod": "Garry's Mod", "grand theft auto": "Grand Theft Auto", "grand theft auto v": "Grand Theft Auto V",
        "grand theft auto vi": "Grand Theft Auto VI", "formula 1": "Formula 1",
        "the flash": "The Flash", "x-men": "X-Men",
    ]

    // MARK: Noise

    /// Says nothing about what someone likes: a format ("montage"), a field's own name used as a
    /// subject ("internetculture"), a word with no subject in it ("device", "variant"), or a game's
    /// mode with no game ("multiplayer"). `field`: the video's own field, where it has one; a subject
    /// that's only that field again ("philosophy" in philosophy) adds nothing either.
    public static func isNoise(_ name: String, field: String? = nil) -> Bool {
        let key = canonical(name)
        guard key.count >= 2 else { return true }
        if formats.contains(key) || empty.contains(key) || genericModes.contains(key) { return true }
        // A field's name run together ("internetculture", "filmandtv"): an answer in the wrong place.
        if joinedFields.contains(key) { return true }
        if let field, compact(key) == compact(field) { return true }
        return false
    }

    /// The fields whose names are two words or more, as they're stored run together.
    static let joinedFields: Set<String> = ["boardgames", "filmandtv", "worldnews", "internetculture", "truecrime"]

    /// How a video is made, not what it's about.
    static let formats: Set<String> = [
        "montage", "compilation", "funny moments", "highlights", "highlight", "best moments", "gameplay", "let's play",
        "playthrough", "walkthrough", "commentary", "reaction", "reactions", "vlog", "tutorial", "review", "reviews", "podcast",
        "interview", "documentary", "explainer", "lecture", "challenge", "animation", "ambience", "news", "stream", "livestream",
        "clip", "clips", "edit", "edits", "shorts", "trailer", "full episode", "episode", "series", "internet culture", "entertainment",
    ]

    /// Words that stand for no subject at all.
    static let empty: Set<String> = [
        "device", "devices", "variant", "variants", "model", "models", "tools", "tool", "app", "apps", "game", "games", "word", "words",
        "computer", "computers", "chat", "upgrades", "upgrade", "interior", "creative", "setup", "map", "maps", "mode", "modes", "level",
        "levels", "thumbnail", "comments", "comment", "receiving", "part", "thing", "stuff", "person", "people", "video", "videos",
        "deleted", "offensive", "trial", "explosions", "bike", "job", "instruction", "precision", "customization",
    ]

    /// Ways of playing that any game can have: on their own they say nothing about which game.
    static let genericModes: Set<String> = ["multiplayer", "single player", "singleplayer", "solo", "co-op", "coop", "online", "sandbox", "pvp", "pve"]

    // MARK: Known relations

    /// A few relations known for certain, narrower first: true whatever any one video says.
    public static func knownParent(of name: String) -> String? { knownParents[canonical(name)] }

    static let knownParents: [String: String] = [
        "prop hunt": "garry's mod", "deathrun": "garry's mod", "trouble in terrorist town": "garry's mod",
        "chess engines": "chess", "chess openings": "chess", "chess variants": "chess", "endgames": "chess",
        "wordle": "word games",
    ]
}
