import Foundation

/// Lengths and view counts for what's on the screen, asked for together: up to fifty videos in one question (see
/// `YouTubeEngine.several`). Asked about one at a time, as they were, a page of cards was a question apiece, of the
/// kind YouTube refuses first, and being refused stopped everything else for a while.
///
/// Cards say what they want as they come to rest, and take it back when they've scrolled away. What's wanted is
/// gathered for a moment, and any room left in the question goes to videos likely to be wanted next.
@MainActor
final class VideoLookup {
    static let shared = VideoLookup()
    static let most = 50

    private var wanted: [String] = []
    private var underWay: Set<String> = []
    private var gathering: Task<Void, Never>?
    private var isAsking = false
    /// Others without a length, best first: the feed's, further down.
    var likely: () -> [String] = { [] }

    func want(_ id: String) {
        guard !underWay.contains(id), !wanted.contains(id) else { return }
        wanted.append(id)
        gather()
    }

    func drop(_ id: String) { wanted.removeAll { $0 == id } }

    private func gather() {
        guard gathering == nil, !isAsking, !wanted.isEmpty else { return }
        gathering = Task {
            try? await Task.sleep(for: .milliseconds(350))
            gathering = nil
            await ask()
        }
    }

    private func ask() async {
        // (Offline, or YouTube wants leaving alone: the cards ask again when they're next on screen.)
        guard Connection.isUp, !EngineRest.lists.isOn() else { wanted = []; return }
        // The latest to come on screen first.
        var ids = Array(wanted.suffix(Self.most).reversed())
        guard !ids.isEmpty else { return }
        wanted.removeLast(ids.count)
        if ids.count < Self.most {
            let here = Set(ids)
            ids += likely().lazy.filter { !here.contains($0) && !DurationStore.shared.isKnown($0) }.prefix(Self.most - ids.count)
        }
        isAsking = true
        underWay.formUnion(ids)
        if let answer = try? await YouTubeEngine.shared.several(ids) { Self.learn(answer, of: ids) }
        underWay.subtract(ids)
        isAsking = false
        gather()
    }

    /// What came is given to whoever shows it, and one with no length to give (live, private, gone) isn't asked about
    /// again for a day.
    static func learn(_ answer: SeveralVideos, of ids: [String]) {
        for video in answer.videos {
            if let seconds = video.duration.flatMap(parseDuration), seconds > 0 { DurationStore.shared.learned(video.id, seconds: seconds) }
            if let views = video.views.flatMap(Self.count) { ViewCountStore.shared.learned(video.id, views: views) }
        }
        let answered = Set(answer.videos.map(\.id)).union(answer.gone)
        for id in ids where answered.contains(id) && DurationStore.shared.seconds(for: id) == nil { DurationStore.shared.hasNone(id) }
    }

    /// "1.8B views" as a number, near enough to say it again.
    nonisolated static func count(_ views: String) -> Int? {
        guard let match = views.firstMatch(of: #/([\d.,]+)\s*([KMB]?)/#), let number = Double(match.1.replacing(",", with: "")) else { return nil }
        let scale: Double = switch match.2 { case "K": 1e3; case "M": 1e6; case "B": 1e9; default: 1 }
        return Int(number * scale)
    }
}

/// What YouTube says of several videos at once.
struct SeveralVideos: Decodable, Sendable {
    let videos: [VideoSummary]
    /// Private or removed: it wouldn't put them in a list.
    let gone: [String]
}

extension YouTubeEngine {
    /// Lengths, titles, channels and views of up to fifty videos in one question, in its quiet turn. (Lists go on being
    /// answered while videos are refused: see `EngineRest.lists`.)
    func several(_ ids: [String]) async throws -> SeveralVideos {
        guard !EngineRest.lists.isRefused() else { throw URLError(.resourceUnavailable) }
        return try await EngineTurns.$isShown.withValue(true) {
            try await EngineTurns.$current.withValue(.quiet) { try await call("several", ["ids": ids]) }
        }
    }
}
