import Foundation

/// Said to the others watching together: whose videos are being gone through, and what comes next in them. (Only the
/// next video is told, not what playlist it's in.)
struct GroupLead: Codable, Sendable {
    struct Item: Codable, Sendable {
        let id: String
        let title: String
        let author: String?
        let channelId: String?
    }
    let videoId: String
    let next: Item?
    /// Not about leading: they've closed the video though they're still in SharePlay (false), or opened it again (true).
    var isHere: Bool?

    init(videoId: String, next: VideoSummary?) {
        self.videoId = videoId
        self.next = next.map { Item(id: $0.id, title: $0.title, author: $0.author, channelId: $0.channelId) }
    }

    /// (From another person's device: only ever a video, with a name of a sensible length.)
    var nextVideo: VideoSummary? {
        guard let next, Incoming.isPlainId(next.id) else { return nil }
        return VideoSummary(id: next.id, title: String(next.title.prefix(200)), author: next.author.map { String($0.prefix(200)) },
                            channelId: next.channelId.flatMap { Incoming.isPlainId($0) ? $0 : nil }, duration: nil,
                            thumbnail: thumbnailURL(for: next.id), views: nil, published: nil)
    }
}

/// Whose videos a group goes through. A video ends for everyone at once, and each device has its own idea of what comes
/// next: only one of them may say. It's whoever opened the video being watched, with the playlist, queue or Up Next
/// they're in. If they leave, one of those still there takes over.
struct GroupTurns {
    let me: UUID
    var present: Set<UUID> = []
    private(set) var videoId: String
    private var claims: [String: UUID] = [:]
    private var nexts: [String: (by: UUID, video: VideoSummary?)] = [:]
    /// Who has closed this video. They can't move anyone on from it.
    private var away: Set<UUID> = []

    init(me: UUID, videoId: String, isMine: Bool) {
        self.me = me
        self.videoId = videoId
        if isMine { claims[videoId] = me }
    }

    /// Nil: not known yet (they're about to say).
    var leader: UUID? {
        let here = present.union([me]).subtracting(away)
        guard let claimed = claims[videoId] else { return here == [me] ? me : nil }
        return here.contains(claimed) ? claimed : Self.first(of: here)
    }

    var leads: Bool { leader == me }
    var isAway: Bool { away.contains(me) }

    mutating func isHere(_ isHere: Bool, _ who: UUID? = nil) {
        if isHere { away.remove(who ?? me) } else { away.insert(who ?? me) }
    }

    /// What the one leading has next. Nil when it's this device that leads.
    var next: VideoSummary? {
        guard let said = nexts[videoId], said.by != me, said.by == leader else { return nil }
        return said.video
    }

    /// Opened on this device, for everyone. The leader's own next video keeps them leading: their playlist goes on.
    mutating func opens(_ id: String) {
        let leading = next?.id == id ? leader : nil
        claims = [id: leading ?? me]
        nexts = [:]
        away = []
        videoId = id
    }

    /// Opened on someone else's device. `isMyNext`: it's what this device said came next, so it goes on leading.
    mutating func moved(to id: String, isMyNext: Bool) {
        let goesOn = leads && isMyNext && claims[id] == nil
        claims = claims.filter { $0.key == id }
        nexts = nexts.filter { $0.key == id }
        if goesOn { claims[id] = me }
        away = []
        videoId = id
    }

    /// Someone says they lead. (It can come before the video it's about.) Two at once: the same one of them, on every device.
    mutating func heard(_ lead: GroupLead, from source: UUID) {
        guard source != me, Incoming.isPlainId(lead.videoId) else { return }
        if let isHere = lead.isHere {
            if lead.videoId == videoId { self.isHere(isHere, source) }
            return
        }
        // (Only ever this video, and the one about to come.)
        if claims.count > 8 { claims = claims.filter { $0.key == videoId }; nexts = nexts.filter { $0.key == videoId } }
        if let claimed = claims[lead.videoId], claimed != source, claimed == me || present.contains(claimed) {
            claims[lead.videoId] = Self.first(of: [claimed, source])
        } else {
            claims[lead.videoId] = source
        }
        if claims[lead.videoId] == source { nexts[lead.videoId] = (source, lead.nextVideo) }
    }

    private static func first(of ids: Set<UUID>) -> UUID? { ids.min { $0.uuidString < $1.uuidString } }
}

/// Where the group is in the video, for a player that can't be given a clock to follow (YouTube's): how far from it this
/// one has drifted, and when it's worth moving it. Each move stops the picture for a moment, so it's done seldom.
struct GroupPace {
    private var line: (item: Double, host: Double, rate: Double)?
    /// How much further on it's sent than it should be: what it takes to get going there. Learned from each move.
    private(set) var lead = 0.3
    private var movedAt: Double?
    private var isMeasured = true
    private var misses = 0
    private var offSince: Double?

    /// Everyone is playing, or about to (`host` can be still to come).
    var isPlaying: Bool { line != nil }

    mutating func plays(from item: Double, at host: Double, rate: Double) {
        line = (item, host, rate)
        offSince = nil
    }

    mutating func stops() {
        line = nil
        offSince = nil
    }

    func expected(at now: Double) -> Double? {
        line.map { $0.item + max(0, now - $0.host) * $0.rate }
    }

    /// It was sent somewhere (by this or an order).
    mutating func moved(at now: Double) {
        movedAt = now
        isMeasured = false
        offSince = nil
    }

    /// Where to send it, playing at `here`, or nil to leave it be.
    mutating func correction(here: Double, now: Double) -> Double? {
        guard let expected = expected(at: now) else { return nil }
        let drift = here - expected
        if let movedAt {
            guard now - movedAt >= 3 else { return nil }
            if !isMeasured {
                isMeasured = true
                // (Much further out than any wait for it: an advert, or a slow connection, that says nothing of the next one.)
                if abs(drift) < 3 { lead = min(max(lead - drift, 0), 2.5) }
                misses = abs(drift) > 0.7 ? misses + 1 : 0
            }
            guard now - movedAt >= 8 else { return nil }
        }
        // (One that never lands right is given more room, rather than stopped every few seconds.)
        guard abs(drift) > min(0.7 * Double(1 + misses), 3) else { offSince = nil; return nil }
        guard let offSince else { self.offSince = now; return nil }
        guard now - offSince >= 0.9 else { return nil }
        moved(at: now)
        return expected + lead
    }
}
