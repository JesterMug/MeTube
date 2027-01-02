#if !os(tvOS)
import AVFoundation
import GroupActivities

/// A player SharePlay can keep in step without it being Apple's: what the group's orders are carried out on.
@MainActor protocol GroupPlayer: AnyObject {
    var videoId: String { get }
    /// It answers, and can be told things.
    var isReady: Bool { get }
    /// Its picture is moving, as far as it has said.
    var isMoving: Bool { get }
    /// Paused by something other than KoTube (a call, the system).
    var isHeldBack: Bool { get }
    var hasEnded: Bool { get }
    var isFetching: Bool { get }
    /// Where it is this moment.
    var livePosition: Double { get }
    var duration: Double? { get }
    var speed: Double { get }
    /// Everyone is about to start, once they all can.
    var waitsForOthers: Bool { get set }
    func playHere()
    func pauseHere()
    func seekHere(to seconds: Double)
    func takeSpeed(_ speed: Double)
}

/// Keeps YouTube's player in step with the others in SharePlay, whichever player theirs is. What's pressed here is asked
/// of the group, and every order that comes back (from here or another device) is carried out on the player. With nobody
/// else there yet, it's the other way round: the player does as it's told at once, and the group is told where it is.
/// (Asked then, the system waits ten seconds for the others before it says play.)
@MainActor
final class EmbeddedTogether {
    private weak var player: (any GroupPlayer)?
    private let videoId: String
    private let ear = Ear()
    private let coordinator: AVDelegatingPlaybackCoordinator
    private var pace = GroupPace()
    /// This one can't keep up for now (an advert, a slow connection, a phone call): the group isn't held to it.
    private var suspension: AVCoordinatedPlaybackSuspension?
    private var work: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    private var movedAt = EmbeddedTogether.now
    private var nudgedAt = 0.0
    private let asksAlone: Bool
    private var isAlone: Bool { !asksAlone && coordinator.otherParticipants.isEmpty }
    /// The fastest YouTube's player goes.
    private static let fastest = 2.0

    nonisolated static var now: Double { CMClockGetHostTimeClock().time.seconds }

    /// `session`: nil in the checks, where the coordinator has only this player. `asksAlone`: it's asked all the same.
    init(_ player: some GroupPlayer, session: GroupSession<WatchTogether>?, asksAlone: Bool = false) {
        self.player = player
        self.asksAlone = asksAlone
        videoId = player.videoId
        coordinator = AVDelegatingPlaybackCoordinator(playbackControlDelegate: ear)
        ear.together = self
        if let session { coordinator.coordinateWithSession(session) }
        // Where it is now is where a group with nothing of its own yet begins.
        tell(isPlaying: player.isMoving)
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                self.look()
            }
        }
    }

    /// The group is where this player is.
    private func tell(isPlaying: Bool) {
        guard let player else { return }
        let place = player.livePosition
        coordinator.transitionToItem(withIdentifier: videoId, proposingInitialTimingBasedOn: Self.timebase(at: place, rate: isPlaying ? player.speed : 0))
        if isPlaying { pace.plays(from: place, at: Self.now, rate: player.speed) } else { pace.stops() }
        toldPlace = place
    }
    /// Where it was last said to be, paused.
    private var toldPlace = 0.0

    private static func timebase(at seconds: Double, rate: Double) -> CMTimebase? {
        guard let timebase = try? CMTimebase(sourceClock: CMClockGetHostTimeClock()) else { return nil }
        try? timebase.setTime(CMTime(seconds: seconds, preferredTimescale: 600))
        try? timebase.setRate(rate)
        return timebase
    }

    /// Out of the group: the player goes on by itself.
    func end() {
        watch?.cancel()
        asking?.cancel()
        work?.cancel()
        ear.together = nil
        suspension?.end()
        suspension = nil
        coordinator.transitionToItem(withIdentifier: nil, proposingInitialTimingBasedOn: nil)
        player?.waitsForOthers = false
    }

    // MARK: Asked here, for everyone

    /// What's been asked for here and not granted yet.
    private struct Wish {
        var plays: Bool?
        var place: Double?
        var speed: Double?

        func isGranted(by order: Order) -> Bool {
            if let plays, order.plays != plays { return false }
            if let place, abs((order.place ?? -10) - place) >= 2 { return false }
            if let speed, let rate = order.rate, abs(rate - speed) >= 0.01 { return false }
            return speed == nil || plays == false || order.plays
        }
    }
    private var wish = Wish()
    private var asking: Task<Void, Never>?

    /// Asks the group. One thing asked right after another is now and then lost, or crossed by an order already on its way:
    /// all that's wished for is asked again until the order that comes grants it.
    private func want(_ change: (inout Wish) -> Void) {
        endSuspension()
        change(&wish)
        asking?.cancel()
        ask()
        asking = Task { [weak self] in
            for turn in 1...4 {
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, !Task.isCancelled else { return }
                if turn < 4 { self.ask() }
            }
            // (Someone else's wish won, or it was so already: back to where everyone is.)
            self?.wish = Wish()
            self?.coordinator.reapplyCurrentItemStateToPlaybackControlDelegate()
        }
    }

    private func ask() {
        if wish.plays == false { coordinator.coordinateRateChange(to: 0, options: []) }
        if let place = wish.place { coordinator.coordinateSeek(to: CMTime(seconds: place, preferredTimescale: 600), options: []) }
        if wish.plays == true || (wish.plays == nil && wish.speed != nil) {
            coordinator.coordinateRateChange(to: Float(wish.speed ?? player?.speed ?? 1), options: [])
        }
    }

    private func heard(_ order: Order) {
        guard asking != nil, wish.isGranted(by: order) else { return }
        asking?.cancel()
        asking = nil
        wish = Wish()
    }

    /// Opened here for everyone: it starts from where this player is. (One of the others can have been ready first, at the beginning.)
    func begin() {
        guard let player else { return }
        if isAlone { player.playHere(); return tell(isPlaying: true) }
        let place = player.livePosition
        want { $0.plays = true; $0.place = place > 1 ? place : nil }
    }

    func play() {
        guard let player else { return }
        if isAlone { player.playHere(); return tell(isPlaying: true) }
        let startsOver = player.hasEnded
        want { $0.plays = true; if startsOver { $0.place = 0 } }
    }

    func pause() {
        if isAlone { player?.pauseHere(); return tell(isPlaying: false) }
        // (Here at once: nobody presses pause to wait for it.)
        player?.pauseHere()
        player?.waitsForOthers = false
        pace.stops()
        want { $0.plays = false }
    }

    func seek(to seconds: Double) {
        if isAlone {
            player?.seekHere(to: seconds)
            if !pace.isPlaying { player?.pauseHere() }
            return tell(isPlaying: pace.isPlaying)
        }
        want { $0.place = seconds }
    }

    /// (Paused, it's kept for when it plays.)
    func setSpeed(_ speed: Double) {
        if pace.isPlaying, !isAlone { return want { $0.speed = speed } }
        player?.takeSpeed(speed)
        if isAlone { tell(isPlaying: pace.isPlaying) }
    }

    // MARK: The group's orders

    fileprivate enum Order: Sendable {
        /// (Without a place: from where it is, as when only the speed changes.)
        case play(rate: Double, item: Double?, host: Double)
        case pause(willPlay: Bool)
        case seek(to: Double, willPlay: Bool)
        case getReady(by: Date?)

        /// It's to play, now or once everyone can.
        var plays: Bool {
            switch self {
            case .play, .getReady: true
            case .pause(let willPlay), .seek(_, let willPlay): willPlay
            }
        }
        var place: Double? {
            switch self {
            case .play(_, let item, _): item
            case .seek(let seconds, _): seconds
            default: nil
            }
        }
        var rate: Double? { if case .play(let rate, _, _) = self { rate } else { nil } }
    }

    fileprivate func follow(_ order: Order, for id: String, done: @escaping @Sendable () -> Void) {
        guard id == videoId, let player else { return done() }
        heard(order)
        // (On its way from before Pause was pressed.)
        if wish.plays == false, order.plays { return done() }
        #if DEBUG
        NSLog("[together] %@", "\(order)")
        #endif
        work?.cancel()
        // (However it goes, each order is answered: the group waits for that.)
        work = Task { [weak self] in
            await self?.carryOut(order, on: player)
            done()
        }
    }

    private func carryOut(_ order: Order, on player: any GroupPlayer) async {
        switch order {
        case .play(let rate, let asked, let host):
            let item = asked ?? pace.expected(at: host) ?? player.livePosition
            pace.plays(from: item, at: host, rate: rate)
            movedAt = Self.now
            player.takeSpeed(min(rate, Self.fastest))
            await settle(player, for: 3, until: { player.isReady })
            guard !Task.isCancelled else { return }
            let wait = host - Self.now
            if wait > 0.05 {
                if abs(player.livePosition - item) > 0.3 { player.seekHere(to: item) }
                try? await Task.sleep(for: .seconds(min(wait, 10)))
                guard !Task.isCancelled else { return }
            }
            player.waitsForOthers = false
            let now = Self.now, place = pace.expected(at: now) ?? item
            if abs(player.livePosition - place) > (player.isMoving ? 0.7 : 0.3) {
                player.seekHere(to: place + pace.lead)
                pace.moved(at: now)
            }
            if !player.isMoving { player.playHere() }
            // Faster than YouTube's player goes: everyone at the most it can do, rather than this one left behind.
            if rate > Self.fastest { coordinator.coordinateRateChange(to: Float(Self.fastest), options: []) }
        case .pause(let willPlay):
            pace.stops()
            player.pauseHere()
            player.waitsForOthers = willPlay
            if willPlay { await settle(player, for: 3, until: { player.isReady && !player.isFetching }) }
        case .seek(let seconds, let willPlay):
            pace.stops()
            player.pauseHere()
            // (A pause comes as a move to where it is.)
            if abs(player.livePosition - seconds) > 0.3 || player.hasEnded {
                player.seekHere(to: seconds)
                // (YouTube's player starts by itself when it's sent somewhere before it has ever played.)
                player.pauseHere()
            }
            player.waitsForOthers = willPlay
            // (What it says at once is from before it went.)
            try? await Task.sleep(for: .milliseconds(200))
            await settle(player, for: 3, until: { player.isReady && !player.isFetching })
        case .getReady(let due):
            player.waitsForOthers = true
            await settle(player, for: min(max(due?.timeIntervalSinceNow ?? 3, 0), 10), until: { player.isReady && !player.isFetching })
        }
    }

    private func settle(_ player: any GroupPlayer, for seconds: Double, until isDone: () -> Bool) async {
        let end = Self.now + seconds
        while !isDone(), Self.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    // MARK: Keeping up

    /// Twice a second: still moving, and where the others are?
    private func look() {
        if isAlone { return lookAlone() }
        guard let player, player.isReady, !player.hasEnded else { return }
        guard let expected = pace.expected(at: Self.now) else {
            // (Everyone is paused, and it started by itself.)
            if player.isMoving { player.pauseHere() }
            return
        }
        let now = Self.now
        // (At the end there's nowhere further to be.)
        if let length = player.duration, length > 0, expected > length - 1 { return endSuspension() }
        if player.isMoving {
            movedAt = now
            if suspension != nil { endSuspension(); return }
            if let place = pace.correction(here: player.livePosition, now: now) {
                #if DEBUG
                NSLog("[together] at %.1f, moved to %.1f", player.livePosition, place)
                #endif
                player.seekHere(to: place)
            }
            return
        }
        guard now - movedAt > 2 else { return }
        if suspension == nil { suspension = coordinator.beginSuspension(for: player.isHeldBack ? .audioSessionInterrupted : .stallRecovery) }
        // (Sent part way in, YouTube's player now and then stays there without starting: told again.)
        if !player.isHeldBack, now - nudgedAt > 4 {
            nudgedAt = now
            player.playHere()
        }
    }

    /// Nobody to keep up with: whoever comes finds the group where this player is.
    private func lookAlone() {
        guard let player, player.isReady else { return }
        suspension?.end()
        suspension = nil
        // (Fetching what comes next, it's still on its way.)
        guard !player.isFetching, !player.waitsForOthers else { return }
        let place = pace.expected(at: Self.now) ?? toldPlace
        if player.isMoving != pace.isPlaying || abs(player.livePosition - place) > 0.5 { tell(isPlaying: player.isMoving) }
    }

    /// It can keep up again. (The system then says where the group has got to.)
    private func endSuspension() {
        guard let suspension else { return }
        self.suspension = nil
        suspension.end()
    }

    /// Hears the coordinator, on whichever thread it speaks, and passes its orders on in turn.
    private final class Ear: NSObject, AVPlaybackCoordinatorPlaybackControlDelegate {
        @MainActor weak var together: EmbeddedTogether?

        private nonisolated func pass(_ order: Order, for id: String, _ done: @escaping @Sendable () -> Void) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let together = self.together else { return done() }
                    together.follow(order, for: id, done: done)
                }
            }
        }

        nonisolated func playbackCoordinator(_ coordinator: AVDelegatingPlaybackCoordinator, didIssue playCommand: AVDelegatingPlaybackCoordinatorPlayCommand,
                                             completionHandler: @escaping @Sendable () -> Void) {
            pass(.play(rate: Double(playCommand.rate), item: playCommand.itemTime.isNumeric ? Incoming.time(playCommand.itemTime.seconds) : nil, host: playCommand.hostClockTime.isNumeric ? playCommand.hostClockTime.seconds : EmbeddedTogether.now),
                 for: playCommand.expectedCurrentItemIdentifier, completionHandler)
        }

        nonisolated func playbackCoordinator(_ coordinator: AVDelegatingPlaybackCoordinator, didIssue pauseCommand: AVDelegatingPlaybackCoordinatorPauseCommand,
                                             completionHandler: @escaping @Sendable () -> Void) {
            pass(.pause(willPlay: pauseCommand.shouldBufferInAnticipationOfPlayback), for: pauseCommand.expectedCurrentItemIdentifier, completionHandler)
        }

        nonisolated func playbackCoordinator(_ coordinator: AVDelegatingPlaybackCoordinator, didIssue seekCommand: AVDelegatingPlaybackCoordinatorSeekCommand,
                                             completionHandler: @escaping @Sendable () -> Void) {
            pass(.seek(to: Incoming.time(seekCommand.itemTime.seconds), willPlay: seekCommand.shouldBufferInAnticipationOfPlayback),
                 for: seekCommand.expectedCurrentItemIdentifier, completionHandler)
        }

        nonisolated func playbackCoordinator(_ coordinator: AVDelegatingPlaybackCoordinator, didIssue bufferingCommand: AVDelegatingPlaybackCoordinatorBufferingCommand,
                                             completionHandler: @escaping @Sendable () -> Void) {
            pass(.getReady(by: bufferingCommand.completionDueDate), for: bufferingCommand.expectedCurrentItemIdentifier, completionHandler)
        }
    }
}
#endif
