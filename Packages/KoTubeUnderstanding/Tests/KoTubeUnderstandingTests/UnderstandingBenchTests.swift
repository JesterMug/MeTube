import Testing
@testable import KoTubeUnderstanding

@Suite("Scoring readings against hand-written answers")
struct UnderstandingBenchTests {
    typealias Case = UnderstandingBench.Case
    typealias Reading = UnderstandingBench.Reading

    let bakery = Case(id: "bakery", title: "I Got A Job At A Bakery…", kinds: ["gameplay"], fields: ["gaming", "horror"],
                      notCore: ["bakery", "customer service"])
    let pratfall = Case(id: "pratfall", title: "Pratfall - A Bunch of Dumb Diggers Fall in a Hole", kinds: ["gameplay"], fields: ["gaming"],
                        work: "pratfall", core: [["pratfall"]], notCore: ["minecraft"])

    @Test("A setting taken as what it's about, and the wrong field, are each a miss")
    func bakeryMisses() {
        let report = UnderstandingBench.score([bakery], readings: [
            "bakery": Reading(kind: "gameplay", field: "food", subjects: ["bakery", "customer service", "horror"]),
        ])
        #expect(report.passed[.kind] == 1)
        #expect(report.passed[.field, default: 0] == 0)
        #expect(report.misses.contains { $0.facet == .keptOut })
        #expect(report.allRight == 0)
    }

    @Test("The wrong game misses the work and what it's about, and noise is counted")
    func wrongGame() {
        let report = UnderstandingBench.score([pratfall], readings: [
            "pratfall": Reading(kind: "gameplay", field: "gaming", subjects: ["minecraft", "multiplayer", "montage"]),
        ])
        #expect(Set(report.misses.map(\.facet)) == [.work, .core, .keptOut, .clean])
    }

    @Test("A right reading passes everything, whatever the spelling")
    func rightReading() {
        let gmod = Case(id: "gmod", kinds: ["gameplay"], fields: ["gaming"], work: "garry's mod", core: [["garry's mod"]], notCore: ["tomb raider"])
        let report = UnderstandingBench.score([gmod], readings: [
            "gmod": Reading(kind: "gameplay", field: "gaming", subjects: ["gmod", "deathrun", "tomb raider"], core: ["gmod", "deathrun"], work: "Garry's Mod"),
        ])
        #expect(report.misses.isEmpty)
        #expect(report.allRight == 1)
    }

    @Test("A work is named with or without its \"the\"")
    func leadingThe() {
        let odyssey = Case(id: "o", kinds: ["review"], fields: ["filmAndTV"], work: "the odyssey")
        let report = UnderstandingBench.score([odyssey], readings: ["o": Reading(kind: "review", field: "filmAndTV", subjects: ["odyssey"])])
        #expect(report.passed[.work] == 1)
    }

    @Test("Cases with nothing read are listed, not scored")
    func unread() {
        let report = UnderstandingBench.score([bakery, pratfall], readings: [:])
        #expect(report.scored == 0)
        #expect(report.unread == ["bakery", "pratfall"])
        #expect(report.share(.kind) == nil)
    }
}
