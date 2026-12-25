#if DEBUG
import Foundation

/// The checks of what's said when YouTube refuses a video (`--library-check`).
@MainActor enum RefusalCheck {
    static func results() -> [(name: String, actual: [String], wanted: [String])] {
        func engine(_ words: String) -> PlaybackProblem {
            PlaybackProblem(NSError(domain: "engine", code: 1, userInfo: [NSLocalizedDescriptionKey: words]), afterStreamFailure: false)
        }
        func embed(_ code: Int?, refused: Bool) -> PlaybackProblem { PlaybackProblem(embedCode: code, isRefusedForNow: refused, isUp: true) }
        func said(_ problems: [PlaybackProblem]) -> [String] { problems.map { "\($0)" } }
        let store = UserDefaults(suiteName: "library-check.refusals")!
        store.removePersistentDomain(forName: "library-check.refusals")
        let videos = EngineRest(defaults: store, key: "videos"), now = Date.now
        var heard: [Bool] = []
        for (full, skipped) in [(false, ["hls: no HLS manifest"]), (false, ["hls: Sign in to confirm you're not a bot"]), (true, []), (true, ["pot: status code 429"])] {
            videos.heard(full: full, skipped: skipped, now: now)
            heard.append(videos.isRefused(now: now))
        }
        videos.refused(now: now)
        heard.append(EngineRest(defaults: store, key: "videos").isRefused(now: now))
        videos.answered()
        heard.append(EngineRest(defaults: store, key: "videos").isRefused(now: now))
        store.removePersistentDomain(forName: "library-check.refusals")
        return [
            ("refusals: only a video's own refusal counts, and one that plays ends it, on the next launch too", heard.map { "\($0)" }, ["false", "true", "false", "false", "true", "false"]),
            ("refusals: the bot check is the connection's, for now", said([engine("Sign in to confirm you\u{2019}re not a bot"), engine("Request failed with status code 429"), engine("No playable streams")]),
             ["refusedForNow", "refusedForNow", "refused"]),
            ("refusals: a private or age-restricted video is still said to be one", said([engine("This is a private video"), engine("Sign in to confirm your age")]), ["privateVideo", "ageRestricted"]),
            ("refusals: YouTube's embedded player is tried first", ["\(engine("Sign in to confirm you're not a bot").triesYouTubePlayer)"], ["true"]),
            ("refusals: not allowed in the embedded player, with the connection refused and without", said([embed(150, refused: true), embed(101, refused: true), embed(150, refused: false)]),
             ["refusedAndNotEmbeddable", "refusedAndNotEmbeddable", "onlyOnYouTube"]),
            ("refusals: while it lasts, a video goes straight to YouTube's player", ["\(EngineRest.skipsAsking(isRefused: true, isAskedFor: false, hasTitle: true, hasPlayer: true))"], ["true"]),
            ("refusals: but it's asked again for Try Again, a link, Apple TV, and once it's over",
             [EngineRest.skipsAsking(isRefused: true, isAskedFor: true, hasTitle: true, hasPlayer: true), EngineRest.skipsAsking(isRefused: true, isAskedFor: false, hasTitle: false, hasPlayer: true),
              EngineRest.skipsAsking(isRefused: true, isAskedFor: false, hasTitle: true, hasPlayer: false), EngineRest.skipsAsking(isRefused: false, isAskedFor: false, hasTitle: true, hasPlayer: true)].map { "\($0)" },
             ["false", "false", "false", "false"]),
            ("refusals: its other answers", said([embed(100, refused: true), embed(5, refused: true), embed(153, refused: false), embed(nil, refused: true)]),
             ["unavailable", "refusedForNow", "refused", "unreachable"]),
        ]
    }
}
#endif
