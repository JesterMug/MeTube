import Foundation
import Testing
@testable import KoTubeUnderstanding

@Suite("Holding the larger model's answers to what's known")
struct CloudCheckTests {
    typealias Video = CloudCheck.Video
    typealias Answer = CloudCheck.Answer
    typealias Link = CloudCheck.Link

    let meccha = Video(id: "m", title: "I Can't Believe This Worked (Meccha Chameleon)", channel: "PixelHarbor", kind: "gameplay",
                       field: "gaming", work: nil, subjects: ["minecraft", "multiplayer"])
    let bakery = Video(id: "b", title: "I Got A Job At A Bakery…", channel: "BrambleBox", description: "Bakery Simulator gameplay", kind: "gameplay",
                       field: "food", subjects: ["bakery", "customer service"])

    @Test("A game the video names is taken; one it doesn't is a guess, and dropped")
    func work() {
        let named = CloudCheck.accepted(Answer(work: "Meccha Chameleon", core: ["meccha chameleon"], backdrop: [], framing: "joke"), for: meccha)
        #expect(named?.work == "meccha chameleon")
        #expect(named?.framing == .joke)
        let guessed = CloudCheck.accepted(Answer(work: "Garry's Mod", core: ["minecraft"], backdrop: [], framing: "plain"), for: meccha)
        #expect(guessed?.work == nil)
        #expect(guessed?.core == ["minecraft"])
    }

    @Test("What a game is set in goes to the backdrop, and the game comes first for gameplay")
    func backdrop() throws {
        let checked = try #require(CloudCheck.accepted(Answer(work: "Bakery Simulator", core: ["bakery simulator", "bakery"], backdrop: ["bakery", "customer service"], framing: "plain"), for: bakery))
        #expect(checked.backdrop == ["bakery", "customer service"])
        #expect(checked.core == ["bakery simulator"])
        #expect(checked.subjects() == ["bakery simulator"])
    }

    @Test("Names neither read nor named, noise, and an unknown framing")
    func ungrounded() {
        let answer = Answer(work: "", core: ["chess openings", "montage", "minecraft"], backdrop: ["space"], framing: "satire")
        let checked = CloudCheck.accepted(answer, for: meccha)
        #expect(checked?.core == ["minecraft"])
        #expect(checked?.backdrop == [])
        #expect(checked?.framing == .unsure)
        #expect(CloudCheck.accepted(Answer(work: "", core: ["chess openings"], backdrop: [], framing: "plain"), for: meccha) == nil)
    }

    @Test("Only links that were asked about are kept, once each")
    func links() {
        let asked: Set<Link> = [Link(narrower: "prop hunt", broader: "garry's mod"), Link(narrower: "computer", broader: "chess")]
        let verdicts = CloudCheck.accepted([("Prop Hunt", "Garry's Mod", true), ("computer", "chess", false), ("computer", "chess", true), ("ai", "chess", true)], asked: asked)
        #expect(verdicts.map(\.link.narrower) == ["prop hunt", "computer"])
        #expect(verdicts.map(\.holds) == [true, false])
    }

    @Test("A link found not to hold isn't made, however often it's noted")
    func rejected() {
        let sightings = (0..<3).map { InterestGraph.Sighting(video: "c\($0)", subjects: ["chess"], field: "gaming", narrower: "computer") }
        let subjects: Set<String> = ["chess", "computer"]
        #expect(InterestGraph(sightings: sightings, subjects: subjects)["computer"]?.parent == "chess")
        let graph = InterestGraph(sightings: sightings, subjects: subjects, rejected: [Link(narrower: "computer", broader: "chess")])
        #expect(graph["computer"]?.parent == nil)
    }

    @Test("Links asked about: the most noted first, none decided already")
    func questions() {
        let sightings = (0..<3).map { InterestGraph.Sighting(video: "g\($0)", subjects: ["garry's mod"], narrower: "prop hunt") }
            + [InterestGraph.Sighting(video: "c", subjects: ["chess"], narrower: "computer")]
        let subjects: Set<String> = ["garry's mod", "prop hunt", "chess", "computer"]
        #expect(CloudCheck.questions(sightings: sightings, subjects: subjects, decided: []).first == Link(narrower: "prop hunt", broader: "garry's mod"))
        let left = CloudCheck.questions(sightings: sightings, subjects: subjects, decided: [Link(narrower: "prop hunt", broader: "garry's mod")])
        #expect(!left.contains(Link(narrower: "prop hunt", broader: "garry's mod")))
        #expect(left.contains(Link(narrower: "computer", broader: "chess")))
    }

    @Test("The most watched first; among equals, the reading least sure of; none checked already")
    func order() {
        let sure = Video(id: "s", title: "Gmod Prop Hunt", kind: "gameplay", field: "gaming", work: "garry's mod", subjects: ["garry's mod"])
        let kept = CloudCheck.Kept(checked: ["b": CloudCheck.Checked(work: nil, core: ["bakery"], backdrop: [], framing: .plain)])
        let ordered = CloudCheck.order([sure, meccha, bakery], weights: ["s": 1, "m": 1, "b": 5], kept: kept)
        #expect(ordered.map(\.id) == ["m", "s"])
        // Asked twice with nothing that held up: left for others, until what's asked changes.
        let given = CloudCheck.Kept(tried: ["m": .init(times: 2), "s": .init(version: 0, times: 5)])
        #expect(CloudCheck.order([sure, meccha], weights: [:], kept: given).map(\.id) == ["s"])
    }

    @Test("Videos are numbered and their first reading is shown")
    func describe() {
        let text = CloudCheck.describe([bakery])
        #expect(text.hasPrefix("Video 1\nTitle: I Got A Job At A Bakery…"))
        #expect(text.contains("First reading: kind gameplay; field food; about bakery, customer service"))
    }

    @Test("Kept answers from two devices: the later of each, none from before an erase")
    func merged() {
        let old = Date(timeIntervalSince1970: 1_000), mid = Date(timeIntervalSince1970: 2_000), new = Date(timeIntervalSince1970: 3_000)
        let link = Link(narrower: "computer", broader: "chess")
        let mine = CloudCheck.Kept(checked: ["a": .init(work: nil, core: ["chess"], backdrop: [], framing: .plain, checkedAt: old)],
                                   verdicts: [link: .init(link: link, holds: true, decidedAt: new)])
        let theirs = CloudCheck.Kept(checked: ["a": .init(work: nil, core: ["chess engines"], backdrop: [], framing: .joke, checkedAt: new),
                                              "b": .init(work: nil, core: ["ai"], backdrop: [], framing: .plain, checkedAt: old)],
                                     verdicts: [link: .init(link: link, holds: false, decidedAt: mid)])
        let both = mine.merged(with: theirs)
        #expect(both.checked["a"]?.core == ["chess engines"])
        #expect(both.verdicts[link]?.holds == true)
        #expect(both.confirmed == ["computer": "chess"])
        let since = mine.merged(with: theirs, since: mid)
        #expect(since.checked.keys.sorted() == ["a"])
        #expect(since.rejected.isEmpty)
    }

    @Test("The work it's of counts, whatever kind of video: a commentary on a show is about the show")
    func workCounts() {
        let flash = CloudCheck.Checked(work: "the flash", core: [], backdrop: [], framing: .plain)
        #expect(flash.subjects() == ["the flash"])
    }
}
