import Testing
@testable import KoTubeUnderstanding

@Suite("What a channel usually is")
struct ChannelHintsTests {
    typealias Sighting = ChannelHints.Sighting

    @Test("A games channel is said to be one, without naming games; others say what they're about")
    func gamesChannel() {
        let sightings = (0..<5).map { _ in Sighting(channel: "PixelHarbor", kind: "gameplay", subject: "gmod") }
            + (0..<3).map { _ in Sighting(channel: "PixelHarbor", kind: "gameplay", subject: "minecraft") }
            + [Sighting(channel: "PixelHarbor", kind: "gameplay", subject: "pratfall"),
               Sighting(channel: "PixelHarbor", kind: "commentary", subject: "uno")]
        #expect(ChannelHints.build(sightings)["PixelHarbor"] == "mostly gameplay")
        let chess = (0..<4).map { _ in Sighting(channel: "ChessCorner", kind: "commentary", subject: "chess") }
        #expect(ChannelHints.build(chess)["ChessCorner"] == "mostly commentary: Chess")
    }

    @Test("Too few videos, or no kind that's most of them: nothing said")
    func tooLittle() {
        let few = [Sighting(channel: "A", kind: "gameplay", subject: "chess"), Sighting(channel: "A", kind: "gameplay", subject: "chess")]
        let mixed = [Sighting(channel: "B", kind: "gameplay", subject: nil), Sighting(channel: "B", kind: "vlog", subject: nil),
                     Sighting(channel: "B", kind: "review", subject: nil), Sighting(channel: "B", kind: "tutorial", subject: nil)]
        #expect(ChannelHints.build(few + mixed).isEmpty)
    }

    @Test("Noise isn't named as what a channel is about")
    func noNoise() {
        let sightings = (0..<4).map { _ in Sighting(channel: "C", kind: "gameplay", subject: "montage") }
        #expect(ChannelHints.build(sightings)["C"] == "mostly gameplay")
    }
}
