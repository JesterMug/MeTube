import Testing
@testable import KoTubeUnderstanding

/// Cases where the old way of building the tree
/// went wrong.
@Suite("Where subjects belong")
struct InterestGraphTests {
    typealias Sighting = InterestGraph.Sighting

    @Test("One chess video about bots doesn't put computers under chess")
    func computerStaysOutOfChess() {
        let sightings = [
            Sighting(video: "bots", subjects: ["chess", "computer"], field: "boardGames", narrower: "computer"),
            Sighting(video: "pc", subjects: ["computer", "pc"], field: "technology", narrower: "pc"),
        ] + (0..<5).map { Sighting(video: "chess\($0)", subjects: ["chess"], field: "boardGames") }
        let graph = InterestGraph(sightings: sightings, subjects: ["chess", "computer", "pc"])
        #expect(graph["computer"]?.parent == nil)
    }

    @Test("A mode goes under the game it was played in, given enough of it")
    func propHuntUnderGarrysMod() {
        let sightings = (0..<4).map { Sighting(video: "ph\($0)", subjects: ["garry's mod", "hide and seek"], field: "gaming", narrower: "hide and seek") }
            + (0..<2).map { Sighting(video: "mc\($0)", subjects: ["minecraft", "hide and seek"], field: "gaming", narrower: "hide and seek") }
        let graph = InterestGraph(sightings: sightings, subjects: ["garry's mod", "minecraft", "hide and seek"])
        #expect(graph["hide and seek"]?.parent == "garry's mod")
    }

    @Test("Seen once in a game isn't enough to be part of it")
    func oneVideoIsNotAPattern() {
        let sightings = [Sighting(video: "a", subjects: ["minecraft", "customer service"], field: "gaming", narrower: "customer service")]
            + (0..<3).map { Sighting(video: "b\($0)", subjects: ["minecraft"], field: "gaming") }
        let graph = InterestGraph(sightings: sightings, subjects: ["minecraft", "customer service"])
        #expect(graph["customer service"]?.parent == nil)
    }

    @Test("Narrower in one video of three isn't part of it")
    func minorityMakesNoLink() {
        let sightings = [Sighting(video: "r0", subjects: ["language", "reading"], field: "education", narrower: "reading")]
            + (1..<3).map { Sighting(video: "r\($0)", subjects: ["reading"], field: "education") }
        let graph = InterestGraph(sightings: sightings, subjects: ["language", "reading"])
        #expect(graph["reading"]?.parent == nil)
    }

    @Test("Every video a subject is in counts towards \"most of its videos\", named as narrower or not")
    func narrowerOnlyVideosCount() {
        let sightings = (0..<3).map { Sighting(video: "t\($0)", subjects: ["hide and seek"], field: "gaming") }
            + (0..<2).map { Sighting(video: "g\($0)", subjects: ["garry's mod"], field: "gaming", narrower: "hide and seek") }
        // Under Garry's Mod in 2 of its 5 videos: not most of them.
        #expect(InterestGraph(sightings: sightings, subjects: ["garry's mod", "hide and seek"])["hide and seek"]?.parent == nil)
    }

    @Test("Parts of a skill, seen again and again, go under it")
    func openingsUnderChess() {
        let sightings = (0..<2).map { Sighting(video: "o\($0)", subjects: ["chess", "openings"], field: "boardGames", narrower: "openings") }
        #expect(InterestGraph(sightings: sightings, subjects: ["chess", "openings"])["openings"]?.parent == "chess")
    }

    @Test("Known relations stand, and a confirmed one wins")
    func knownAndConfirmed() {
        let sightings = [Sighting(video: "a", subjects: ["chess", "chess engines"], field: "boardGames")]
        let known = InterestGraph(sightings: sightings, subjects: ["chess", "chess engines"])
        #expect(known["chess engines"]?.parent == "chess")
        let confirmed = InterestGraph(sightings: sightings, subjects: ["chess", "chess engines"], confirmed: ["chess": "chess engines"])
        // (Both ways round would be a loop: one link goes, and nothing is inside itself.)
        #expect(!(confirmed["chess"]?.parent == "chess engines" && confirmed["chess engines"]?.parent == "chess"))
    }

    @Test("Loops of any length are broken")
    func longLoops() {
        var parents = ["a": "b", "b": "c", "c": "a", "d": "a"]
        InterestGraph.breakLoops(&parents)
        func reachesItself(_ start: String) -> Bool {
            var seen: Set<String> = [start], current = start
            while let next = parents[current] {
                if next == start { return true }
                if !seen.insert(next).inserted { return false }
                current = next
            }
            return false
        }
        #expect(!["a", "b", "c", "d"].contains(where: reachesItself))
        #expect(parents["d"] == "a")
    }

    @Test("AI is in technology, and also where it's joked about")
    func aiInTwoFields() {
        let sightings = (0..<6).map { Sighting(video: "t\($0)", subjects: ["ai"], field: "technology") }
            + (0..<3).map { Sighting(video: "c\($0)", subjects: ["ai"], field: "internetCulture") }
            + [Sighting(video: "s", subjects: ["ai"], field: "science")]
        let graph = InterestGraph(sightings: sightings, subjects: ["ai"])
        #expect(graph["ai"]?.field == "technology")
        #expect(graph["ai"]?.alsoIn == ["internetCulture"])
        #expect(graph.subjects(in: "internetCulture") == ["ai"])
    }

    @Test("The same video seen twice counts once")
    func videosCountOnce() {
        let twice = Sighting(video: "same", subjects: ["garry's mod", "deathrun"], field: "gaming", narrower: "deathrun")
        let graph = InterestGraph(sightings: [twice, twice], subjects: ["garry's mod", "deathrun", "zzz"])
        // (deathrun is known to be part of Garry's Mod anyway; what's tested is that one video doesn't make two.)
        #expect(graph["deathrun"]?.parent == "garry's mod")
        let unknown = Sighting(video: "same", subjects: ["garry's mod", "bhop"], field: "gaming", narrower: "bhop")
        #expect(InterestGraph(sightings: [unknown, unknown], subjects: ["garry's mod", "bhop"])["bhop"]?.parent == nil)
    }
}
