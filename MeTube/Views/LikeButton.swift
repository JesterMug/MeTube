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

    @MainActor static func votes(for id: String) async -> Votes? {
        guard PlaybackPreferences.showDislikes else { return nil }
        if let known = cache[id] { return known }
        guard let url = URL(string: "https://returnyoutubedislikeapi.com/votes?videoId=\(id)"),
              let (data, response) = try? await PrivateNetwork.session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let votes = try? JSONDecoder().decode(Votes.self, from: data) else { return nil }
        cache[id] = votes
        return votes
    }
}

/// "1.2M"
func compactCount(_ value: Int) -> String { value.formatted(.number.notation(.compactName)) }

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
            .task(id: "\(video.id)|\(showDislikes)") { votes = showDislikes ? await ReturnYouTubeDislike.votes(for: video.id) : nil }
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
                    Image(systemName: isLiked ? "heart.fill" : "heart")
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: isLiked)
                        .foregroundStyle(isLiked ? AnyShapeStyle(Color.metubeRed) : AnyShapeStyle(.primary))
                    if let votes { Text(compactCount(votes.likes)).font(.subheadline.weight(.semibold).monospacedDigit()) }
                }
            }
            .accessibilityLabel(isLiked ? "Liked" : "Like")
            .accessibilityValue(votes.map { "\(compactCount($0.likes)) likes" } ?? "")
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
                if let votes { Text(compactCount(votes.likes)).monospacedDigit() } else { Text(isLiked ? "Liked" : "Like") }
            } icon: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: isLiked)
            }
            .noSquish()
        }
        .accessibilityLabel(isLiked ? "Liked" : "Like")
        .accessibilityValue(votes.map { "\(compactCount($0.likes)) likes" } ?? "")
    }
}
