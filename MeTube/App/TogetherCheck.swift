#if DEBUG && !os(tvOS)
import AVFoundation
import Foundation
import SwiftData

/// Checks of watching together: whose videos come next, staying in time, and YouTube's player following the group's
/// orders (from the system's own coordinator, on a stand-in player). And of where that player takes a video up.
@MainActor
enum TogetherCheck {
    typealias Result = (name: String, found: String, wanted: String)

    static func run(in context: ModelContext) async -> [Result] {
        turns() + pace() + places(in: context) + (await orders())
    }

    private static func video(_ id: String) -> VideoSummary {
        VideoSummary(id: id, title: id, author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)
    }

    private static func turns() -> [Result] {
        var found: [Result] = []
        let ids = (0..<3).map { _ in UUID() }.sorted { $0.uuidString < $1.uuidString }
        let (a, b, c) = (ids[1], ids[0], ids[2]), everyone = Set(ids)
        func device(_ me: UUID, starts: Bool = false) -> GroupTurns {
            var turns = GroupTurns(me: me, videoId: "one", isMine: starts)
            turns.present = everyone
            return turns
        }
        var (first, second, third) = (device(a, starts: true), device(b), device(c))
        found.append(("together: nobody but the one who began moves on, before they've said so", "\([first.leads, second.leads, third.leads])", "\([true, false, false])"))
        let lead = GroupLead(videoId: "one", next: video("two"))
        second.heard(lead, from: a)
        third.heard(lead, from: a)
        found.append(("together: the others have the next video of the one leading", "\([first.next?.id, second.next?.id, third.next?.id])", "\([nil, "two", "two"] as [String?])"))
        // Next pressed by someone else, in the playlist of the one leading: it's still their playlist.
        second.opens("two")
        first.moved(to: "two", isMyNext: true)
        third.moved(to: "two", isMyNext: false)
        third.heard(GroupLead(videoId: "two", next: video("three")), from: a)
        found.append(("together: Next pressed by another keeps the playlist's owner leading", "\([first.leads, second.leads, third.leads])", "\([true, false, false])"))
        // Another video opened by hand: theirs from here.
        third.opens("other")
        let claim = GroupLead(videoId: "other", next: nil)
        first.heard(claim, from: c)
        first.moved(to: "other", isMyNext: false)
        second.moved(to: "other", isMyNext: false)
        second.heard(claim, from: c)
        found.append(("together: who opens another video leads from there, however the news comes", "\([first.leads, second.leads, third.leads])", "\([false, false, true])"))
        first.present = [a, b]
        second.present = [a, b]
        found.append(("together: they leave, and one of the others takes over", "\([first.leads, second.leads])", "\([false, true])"))
        // The one leading closes the video, and comes back to it, still in SharePlay.
        var (gone, stays) = (device(a, starts: true), device(b))
        stays.heard(GroupLead(videoId: "one", next: video("two")), from: a)
        gone.isHere(false)
        var message = GroupLead(videoId: "one", next: nil)
        message.isHere = false
        stays.heard(message, from: a)
        let handed = [gone.leads, stays.leads, stays.next == nil]
        gone.isHere(true)
        message.isHere = true
        stays.heard(message, from: a)
        found.append(("together: the one leading closes the video, and another leads until they're back", "\(handed + [gone.leads, stays.leads])", "\([false, true, true, true, false])"))
        // Both open the same one at once.
        var (left, right) = (device(a), device(b))
        left.opens("same")
        right.opens("same")
        left.heard(GroupLead(videoId: "same", next: nil), from: b)
        right.heard(GroupLead(videoId: "same", next: nil), from: a)
        found.append(("together: two at once, and only one leads", "\([left.leads, right.leads])", "\([false, true])"))
        var alone = GroupTurns(me: a, videoId: "one", isMine: false)
        alone.present = [a]
        found.append(("together: alone, it's this device", "\(alone.leads)", "true"))
        let odd = GroupLead(videoId: "one", next: VideoSummary(id: "../../x", title: "x", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil))
        found.append(("together: what isn't a video isn't taken from another device", "\(odd.nextVideo == nil)", "true"))
        return found
    }

    /// An hour of playing, looked at twice a second, on a player that takes `delay` to get going after each move.
    private static func drifts(delay: Double, rate: Double = 1, startsOff: Double, slows: Double = 0) -> (moves: Int, worst: Double) {
        var pace = GroupPace(), here = startsOff, moves = 0, worst = 0.0, held = 0.0
        pace.plays(from: 0, at: 0, rate: rate)
        for step in 1...7200 {
            let now = Double(step) / 2
            if now > held { here += min(0.5, now - held) * (rate - slows) }
            if let place = pace.correction(here: here, now: now) {
                moves += 1
                here = place
                held = now + delay
            }
            if now > 40 { worst = max(worst, abs(here - now * rate)) }
        }
        return (moves, worst)
    }

    private static func pace() -> [Result] {
        var found: [Result] = []
        let near = drifts(delay: 0.3, startsOff: 0.4), far = drifts(delay: 0.9, startsOff: -20), slow = drifts(delay: 2, startsOff: -5), fast = drifts(delay: 0.5, rate: 2, startsOff: 9)
        found.append(("in step: near enough is left alone", "\(near.moves)", "0"))
        found.append(("in step: one behind is brought up in a move or two, then left alone", "\([far, slow, fast].map { (1...3).contains($0.moves) && $0.worst < 1.5 })", "\([true, true, true])"))
        let drifting = drifts(delay: 0.5, startsOff: 0, slows: 0.002)
        found.append(("in step: one that loses 7 seconds an hour is moved now and then, never far out", "\((3...12).contains(drifting.moves) && drifting.worst < 1.5)", "true"))
        var still = GroupPace()
        still.plays(from: 10, at: 0, rate: 1)
        still.stops()
        found.append(("in step: paused, it stays where it is", "\(still.correction(here: 50, now: 9) == nil)", "true"))
        var coming = GroupPace()
        coming.plays(from: 30, at: 100, rate: 1)
        found.append(("in step: a start still to come waits at its place", "\([coming.expected(at: 98), coming.expected(at: 102)])", "\([30, 32] as [Double?])"))
        return found
    }

    private static func places(in context: ModelContext) -> [Result] {
        func taken(known: Int?, kept: Int?, left: Double, joins: Bool = false) -> String {
            let record = WatchRecord(videoId: "embedplace1", title: "How I built a shed", author: "Shed Talk", channelId: nil, lengthSeconds: kept)
            record.position = left
            let place = EmbeddedPlayback.place(for: record, known: known, joins: joins, in: context)
            return "\(Int(place.start)) \(place.undecided.map { "\(Int($0))" } ?? "-")"
        }
        return [("YouTube's player: where it was left, by the length it had, the one it has now, or once it's known",
                 "\([taken(known: nil, kept: 900, left: 120), taken(known: 900, kept: nil, left: 120), taken(known: nil, kept: nil, left: 120)])", "\(["120 -", "120 -", "0 120"])"),
                ("YouTube's player: nearly over or hardly begun, at the beginning. Joining others, where they are",
                 "\([taken(known: nil, kept: 900, left: 890), taken(known: nil, kept: nil, left: 3), taken(known: nil, kept: 900, left: 120, joins: true)])", "\(["0 -", "0 -", "0 -"])")]
    }

    /// Plays as YouTube's player does, as far as the group can tell.
    private final class StandIn: GroupPlayer {
        let videoId = "standin0001"
        var isReady = true, isStuck = false, isHeldBack = false, hasEnded = false, isFetching = false, waitsForOthers = false
        var isMoving: Bool { isOn && !isStuck }
        var duration: Double? = 600
        private(set) var speed = 1.0
        private var isOn = false, place = 0.0, since = EmbeddedTogether.now
        private(set) var seeks = 0
        var livePosition: Double { place + (isMoving ? (EmbeddedTogether.now - since) * speed : 0) }
        private func mark() { place = livePosition; since = EmbeddedTogether.now }
        func playHere() { mark(); isOn = true }
        func pauseHere() { mark(); isOn = false }
        func seekHere(to seconds: Double) { place = seconds; since = EmbeddedTogether.now; seeks += 1 }
        func takeSpeed(_ speed: Double) { mark(); self.speed = speed }
        func drag(_ seconds: Double) { mark(); place += seconds }
    }

    /// `--demo-together`: the same on YouTube's player itself, told in the log.
    static func demo(_ playback: EmbeddedPlayback) {
        playback.join(nil, asksAlone: true)
        // `--demo-together paused`: joining others who are paused part way in, before it has ever played.
        if DemoLaunch.value("--demo-together") == "paused" {
            playback.together?.seek(to: 90)
            Task {
                for second in [2, 3, 4] {
                    try? await Task.sleep(for: .seconds(second))
                    NSLog("[together-demo] joined a pause at 90: %@ at %.1f", playback.isMoving ? "playing" : "still", playback.livePosition)
                }
            }
            return
        }
        Task {
            @MainActor func say(_ what: String) { NSLog("[together-demo] %@: %@ at %.1f", what, playback.isMoving ? "playing" : "still", playback.livePosition) }
            func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            @MainActor func playing() async { for _ in 0..<60 where !playback.isMoving { await wait(0.25) } }
            await wait(1)
            await playing()
            say("started")
            playback.pause()
            await wait(1)
            playback.seek(to: 90)
            await wait(2)
            say("moved to 90 while paused")
            playback.play()
            await playing()
            say("played")
            await wait(4)
            _ = try? await playback.webView.evaluateJavaScript("player.seekTo(70,true);1")
            await wait(5)
            say("pulled back to 70, 5 s ago (wanted: about 99)")
            _ = try? await playback.webView.evaluateJavaScript("player.pauseVideo();1")
            await wait(4)
            say("paused by the system")
            playback.play()
            await wait(1)
            await playing()
            say("Play pressed")
            await wait(5)
            playback.pause()
            await wait(1)
            say("the end")
        }
    }

    private static func until(_ seconds: Double = 4, _ isSo: () -> Bool) async -> Bool {
        let end = Date.now + seconds
        while !isSo(), Date.now < end { try? await Task.sleep(for: .milliseconds(50)) }
        return isSo()
    }

    private static func orders() async -> [Result] {
        async let alone = alone(), asked = asked()
        return await alone + asked
    }

    /// Nobody else there yet: what's pressed is done at once.
    private static func alone() async -> [Result] {
        let player = StandIn(), group = EmbeddedTogether(player, session: nil)
        group.play()
        let plays = player.isMoving
        group.seek(to: 200)
        group.setSpeed(1.5)
        let moves = player.isMoving && abs(player.livePosition - 200) < 1 && player.speed == 1.5
        group.pause()
        let pauses = !player.isMoving
        group.seek(to: 50)
        try? await Task.sleep(for: .seconds(1.5))
        let stays = !player.isMoving && player.livePosition == 50
        group.play()
        player.drag(-12)
        try? await Task.sleep(for: .seconds(1.5))
        let isLeft = player.seeks == 2
        group.end()
        return [("together, alone so far: play, a move, speed and pause at once, and nothing moves it but you", "\([plays, moves, pauses, stays, isLeft])", "\([true, true, true, true, true])")]
    }

    /// With others there, as far as the coordinator is told: it's asked, and its orders are followed.
    private static func asked() async -> [Result] {
        var found: [Result] = []
        let player = StandIn()
        player.seekHere(to: 100)
        player.playHere()
        let group = EmbeddedTogether(player, session: nil, asksAlone: true)
        group.setSpeed(1.5)
        let speeds = await until { player.speed == 1.5 }, goesOn = player.isMoving && abs(player.livePosition - 101) < 3
        found.append(("SharePlay's orders on YouTube's player: another speed, from where it is", "\([speeds, goesOn])", "\([true, true])"))
        group.pause()
        let pauses = await until { !player.isMoving }
        group.seek(to: 50)
        let moves = await until { player.livePosition == 50 }
        try? await Task.sleep(for: .seconds(1))
        found.append(("SharePlay's orders on YouTube's player: a pause, and a move while paused", "\([pauses, moves, player.isMoving, player.waitsForOthers])", "\([true, true, false, false])"))
        group.play()
        let waits = await until { player.waitsForOthers }, plays = await until(14) { player.isMoving }
        found.append(("SharePlay's orders on YouTube's player: play, once the others can", "\([waits, plays, player.waitsForOthers])", "\([true, true, false])"))
        player.drag(-12)
        let behind = await until(12) { player.livePosition > 50 }
        found.append(("fallen behind, it catches up", "\(behind)", "true"))
        player.isStuck = true
        try? await Task.sleep(for: .seconds(3))
        let seeks = player.seeks
        player.isStuck = false
        let back = await until(13) { player.isMoving && player.seeks > seeks }
        found.append(("held up by an advert, it goes back to where everyone is", "\(back)", "true"))
        group.end()
        player.pauseHere()
        group.play()
        try? await Task.sleep(for: .milliseconds(400))
        found.append(("out of the group, it's left alone", "\(player.isMoving)", "false"))
        return found
    }
}
#endif
