import SwiftData
import SwiftUI

/// Return YouTube Dislike: community estimates of a video's likes and dislikes
/// (returnyoutubedislikeapi.com). Only the video's ID is sent. Off in Settings › Content.
enum ReturnYouTubeDislike {
    struct Votes: Decodable, Equatable {
        let likes: Int
        let dislikes: Int
    }

    @MainActor private static var cache: [String: Votes] = [:]
    /// Being asked for now, so the two that show them ask once between them.
    @MainActor private static var asking: [String: Task<Votes?, Never>] = [:]

    @MainActor static func votes(for id: String) async -> Votes? {
        guard PlaybackPreferences.showDislikes else { return nil }
        if let known = cache[id] { return known }
        if let running = asking[id] { return await running.value }
        // (No answer: asked twice more, a little later each time. After that, not until the video is opened again.)
        let task = Task { @MainActor () -> Votes? in
            for wait in [0.0, 2, 8] {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if let votes = await ask(for: id) { return votes }
            }
            return nil
        }
        asking[id] = task
        let votes = await task.value
        asking[id] = nil
        cache[id] = votes
        return votes
    }

    private static func ask(for id: String) async -> Votes? {
        guard let url = URL(string: "https://returnyoutubedislikeapi.com/votes?videoId=\(id)"),
              let (data, response) = try? await PrivateNetwork.session.data(for: URLRequest(url: url, timeoutInterval: 6)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let votes = try? JSONDecoder().decode(Votes.self, from: data) else { return nil }
        return votes
    }
}

/// "1.2M"
func compactCount(_ value: Int) -> String { value.formatted(.number.notation(.compactName)) }

/// "1 like", "1.2K likes".
func compactCount(_ value: Int, of noun: String) -> String { "\(compactCount(value)) \(noun)\(value == 1 ? "" : "s")" }

/// Like a video: it goes into Liked Videos (yours, synced through iCloud; YouTube isn't told), with the
/// like and dislike counts beside it when Return YouTube Dislike is on.
struct LikeButton: View {
    enum Style { case symbol, tv }

    let video: VideoSummary
    var style: Style = .symbol
    @Environment(\.modelContext) private var context
    @Query(filter: PlaylistItem.inProfile) private var matches: [PlaylistItem]
    @State private var votes: ReturnYouTubeDislike.Votes?
    @AppStorage(PlaybackPreferences.showDislikesKey) private var showDislikes = true

    init(video: VideoSummary, style: Style = .symbol) {
        self.video = video
        self.style = style
        let id = video.id, liked = Playlist.likedId
        let profile = Profiles.currentId
        _matches = Query(filter: #Predicate<PlaylistItem> { $0.playlistId == liked && $0.videoId == id && $0.profileId == profile })
    }

    private var isLiked: Bool { !matches.isEmpty }

    var body: some View {
        content
            .task(id: "\(video.id)|\(showDislikes)") {
                // (Never another video's: gone as this one opens, and an answer that comes after it has left is too late.)
                votes = nil
                guard showDislikes else { return }
                let found = await ReturnYouTubeDislike.votes(for: video.id)
                if !Task.isCancelled { votes = found }
            }
            .animation(.morph, value: isLiked)
            .animation(.press, value: votes)
            #if os(iOS)
            .feels(.land, trigger: isLiked)
            #endif
    }

    @ViewBuilder private var content: some View {
        switch style {
        case .symbol:
            Button { context.toggleLike(video) } label: {
                HStack(spacing: 6) {
                    Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: isLiked)
                        .foregroundStyle(isLiked ? AnyShapeStyle(Color.metubeRed) : AnyShapeStyle(.primary))
                    if let votes { Text(compactCount(votes.likes)).font(.subheadline.weight(.semibold).monospacedDigit()) }
                }
            }
            .accessibilityLabel(isLiked ? "Liked" : "Like")
            .accessibilityValue(votes.map { compactCount($0.likes, of: "like") } ?? "")
            .help(isLiked ? "Remove from Liked Videos" : "Like (adds to Liked Videos)")
        case .tv:
            likeButton
        }
    }

    private var likeButton: some View {
        Button {
            context.toggleLike(video)
        } label: {
            Label {
                if let votes {
                    HStack(spacing: 14) {
                        Text(compactCount(votes.likes))
                        Image(systemName: "hand.thumbsdown").padding(.leading, 14).opacity(0.75)
                        Text(compactCount(votes.dislikes)).opacity(0.75)
                    }
                    .monospacedDigit()
                } else {
                    Text(isLiked ? "Liked" : "Like")
                }
            } icon: {
                Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: isLiked)
            }
            .noSquish()
        }
        .accessibilityLabel(isLiked ? "Liked" : "Like")
        .accessibilityValue(votes.map { "\(compactCount($0.likes, of: "like")), \(compactCount($0.dislikes, of: "dislike"))" } ?? "")
    }
}
