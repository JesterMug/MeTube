import Testing
@testable import KoTubeUnderstanding

@Suite("How subjects are named")
struct VocabularyTests {
    @Test("One name however it's spelt", arguments: [
        ("gmod", "garry's mod"), ("Garrys Mod", "garry's mod"), ("  Garry's   Mod ", "garry's mod"),
        ("Artificial Intelligence", "ai"), ("death run", "deathrun"), ("GTA 6", "grand theft auto vi"), ("chess bots", "chess engines"),
    ])
    func canonical(_ pair: (String, String)) {
        #expect(Vocabulary.canonical(pair.0) == pair.1)
    }

    @Test("A work counts as named only if the video names it", arguments: [
        ("garry's mod", "Title: Gmod Deathrun Funny Moments", true), ("meccha chameleon", "Title: I Can't Believe This Worked (Meccha Chameleon)", true),
        ("grand theft auto vi", "Title: I'm Getting Very Wacky in GTA 6", true), ("slither.io", "Title: BrambleBox Tries To Win A Game Of Slither.IO", true),
        ("garry's mod", "Title: Fears to Fathom - Full Playthrough", false), ("wordle", "Title: BrambleBox Is Back to Debunking Every Ghost Video", false), ("uno", "Title: The unofficial guide", false), ("uno", "Title: Uno Funny Moments", true),
    ])
    func named(_ item: (String, String, Bool)) {
        #expect(Vocabulary.isNamed(item.0, in: item.1) == item.2)
    }

    @Test("Spellings that differ only in spaces become the one used most")
    func spellings() {
        let merged = Vocabulary.spellings(["death run": 10, "deathrun": 26, "open source": 3, "opensource": 1, "chess": 60])
        #expect(merged == ["death run": "deathrun", "opensource": "open source"])
    }

    @Test("Written the way people write it", arguments: [
        ("ai", "AI"), ("iphone", "iPhone"), ("gmod", "Garry's Mod"), ("ai art", "AI Art"), ("macos", "macOS"),
    ])
    func written(_ pair: (String, String)) {
        #expect(Vocabulary.written(pair.0) == pair.1)
    }

    @Test("Plain names are left to title case")
    func plainNames() {
        #expect(Vocabulary.written("chess") == nil)
        #expect(Vocabulary.written("black holes") == nil)
    }

    @Test("Noise: formats, run-together field names, empty words and modes with no game", arguments: [
        "montage", "internetculture", "filmandtv", "device", "variant", "multiplayer", "word", "computer", "game", "solo",
    ])
    func noise(_ name: String) {
        #expect(Vocabulary.isNoise(name))
    }

    @Test("Real subjects aren't noise", arguments: [
        "chess", "ai", "garry's mod", "prop hunt", "wordle", "philosophy", "pc building", "reading", "word games",
    ])
    func notNoise(_ name: String) {
        #expect(!Vocabulary.isNoise(name))
    }

    @Test("A subject that's only the video's own field adds nothing")
    func ownField() {
        #expect(Vocabulary.isNoise("philosophy", field: "philosophy"))
        #expect(Vocabulary.isNoise("internet culture", field: "internetCulture"))
        #expect(!Vocabulary.isNoise("psychology", field: "science"))
    }
}
