import Foundation
import Observation

/// Why a video can't play, sorted into what can be said about it and what's worth offering: a
/// private or removed video won't play anywhere, so there's no Try Again; one YouTube only refuses
/// to KoTube's player is tried in YouTube's own first.
enum PlaybackProblem: Equatable, Sendable {
    case privateVideo
    case unavailable
    case ageRestricted
    case membersOnly
    case notStarted
    case offline
    /// There's a connection, but the request didn't get through it.
    case unreachable
    /// It started, then YouTube refused the rest on every route (videos made for children).
    case stoppedPartWay
    /// YouTube is turning this connection away for now (the bot check, too many requests).
    case refusedForNow
    /// The same, and its owner doesn't let it play in YouTube's embedded player either.
    case refusedAndNotEmbeddable
    /// Its owner lets it play on YouTube and nowhere else.
    case onlyOnYouTube
    /// YouTube wouldn't serve it to KoTube (a refused stream), or anything else.
    case refused
    /// The downloaded file can't be played, and there's no connection to stream it instead.
    case damagedDownload

    init(_ error: Error, afterStreamFailure: Bool) {
        if EngineTrouble.isConnection(error) {
            self = [.notConnectedToInternet, .dataNotAllowed].contains((error as? URLError)?.code) || !Connection.isUp ? .offline : .unreachable
            return
        }
        let text = error.localizedDescription
        func says(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if says(#"\bprivate\b"#) {
            self = .privateVideo
        } else if says(#"\bunavailable\b|been removed|no longer available|terminated|deleted"#) {
            self = .unavailable
        } else if says("confirm your age|inappropriate for some users|age-restricted") {
            self = .ageRestricted
        } else if says("members|join this channel") {
            self = .membersOnly
        } else if says("premiere|will begin|scheduled|live event") {
            self = .notStarted
        } else if says("offline|not connected|internet connection") {
            self = .offline
        } else if EngineTrouble.isRefusal(text) {
            self = .refusedForNow
        } else {
            self = afterStreamFailure ? .stoppedPartWay : .refused
        }
    }

    /// YouTube's embedded player couldn't play it either. Its codes: 100 for removed or private, 101 and 150 for
    /// an owner who doesn't allow it there. (None at all: it never answered, which is the connection's doing.)
    init(embedCode code: Int?, isRefusedForNow: Bool, isUp: Bool) {
        self = switch code {
        case nil: isUp ? .unreachable : .offline
        case 100: .unavailable
        case 101, 150: isRefusedForNow ? .refusedAndNotEmbeddable : .onlyOnYouTube
        default: isRefusedForNow ? .refusedForNow : .refused
        }
    }

    var title: String {
        switch self {
        case .privateVideo: "Private Video"
        case .unavailable: "Video Unavailable"
        case .ageRestricted: "Age-Restricted Video"
        case .membersOnly: "Members-Only Video"
        case .notStarted: "Not Started Yet"
        case .offline: "You're Offline"
        case .unreachable: "Can't Reach YouTube"
        case .refusedForNow, .refusedAndNotEmbeddable: "Can't Play This Right Now"
        case .onlyOnYouTube: "Only Plays on YouTube"
        case .stoppedPartWay, .refused: "Can't Play This Video"
        case .damagedDownload: "Download Is Damaged"
        }
    }

    var message: String {
        switch self {
        case .privateVideo: "Its owner has made it private, so only people they've shared it with can watch it."
        case .unavailable: "It's been removed, or isn't available any more."
        case .ageRestricted: "YouTube asks you to sign in to confirm your age before it plays."
        case .membersOnly: "It's only for members of the channel."
        case .notStarted: "This premiere or live stream hasn't begun."
        case .offline: "Connect to the internet to watch it."
        case .unreachable: "Your connection dropped or is too slow. Check it, then try again."
        case .stoppedPartWay: "YouTube stopped this video part way. Some videos, like ones made for children, only play in full on YouTube."
        case .refusedForNow: "YouTube has had too many requests from your connection, so it's refusing videos. This usually passes by itself."
        case .refusedAndNotEmbeddable: "YouTube is refusing your connection for now, and this video's owner doesn't allow it in other players. This usually passes by itself."
        case .onlyOnYouTube: "Its owner doesn't let it play anywhere else."
        case .refused: "YouTube isn't letting KoTube play this video right now."
        case .damagedDownload: "Connect to the internet to watch it, then download it again."
        }
    }

    var symbol: String {
        switch self {
        case .privateVideo: "lock.fill"
        case .unavailable: "video.slash.fill"
        case .ageRestricted: "person.badge.shield.checkmark.fill"
        case .membersOnly: "star.circle.fill"
        case .notStarted: "clock.fill"
        case .offline: "wifi.slash"
        case .unreachable: "wifi.exclamationmark"
        case .refusedForNow, .refusedAndNotEmbeddable: "hourglass"
        case .onlyOnYouTube: "play.rectangle.fill"
        case .stoppedPartWay, .refused, .damagedDownload: "exclamationmark.triangle.fill"
        }
    }

    /// Worth asking again (it may play in a moment).
    var canRetry: Bool { [.notStarted, .offline, .unreachable, .stoppedPartWay, .refusedForNow, .refusedAndNotEmbeddable, .refused, .damagedDownload].contains(self) }

    /// YouTube itself may play it (signed in, a member, or simply its own player).
    var opensOnYouTube: Bool { ![.unavailable, .offline, .unreachable, .damagedDownload].contains(self) }

    /// YouTube's embedded player is tried before saying anything.
    var triesYouTubePlayer: Bool { [.stoppedPartWay, .refusedForNow, .refused].contains(self) }

    /// The connection's doing: tried again by itself once it's back.
    var isConnection: Bool { self == .offline || self == .unreachable }

    /// Won't change by itself: remembered, so History can say so.
    var isLasting: Bool { self == .privateVideo || self == .unavailable }
}

/// Videos found to be private or removed when opened, so History and lists can say so. Kept on this
/// device (in its settings, at most a few hundred), and forgotten once a video plays again.
@MainActor @Observable
final class UnavailableVideos {
    static let shared = UnavailableVideos()
    private static let key = "unavailableVideos"
    private(set) var reasons: [String: String]

    private init() {
        reasons = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    /// "Private" or "Unavailable", for a video found to be one.
    func label(for videoId: String) -> String? {
        switch reasons[videoId] {
        case "private": "Private"
        case "unavailable": "Unavailable"
        default: nil
        }
    }

    func note(_ problem: PlaybackProblem, for videoId: String) {
        let reason: String? = switch problem {
        case .privateVideo: "private"
        case .unavailable: "unavailable"
        default: nil
        }
        guard let reason, reasons[videoId] != reason else { return }
        reasons[videoId] = reason
        if reasons.count > 500, let oldest = reasons.keys.first(where: { $0 != videoId }) { reasons[oldest] = nil }
        UserDefaults.standard.set(reasons, forKey: Self.key)
    }

    /// It played: whatever was noted no longer holds.
    func cleared(_ videoId: String) {
        guard reasons[videoId] != nil else { return }
        reasons[videoId] = nil
        UserDefaults.standard.set(reasons, forKey: Self.key)
    }
}
