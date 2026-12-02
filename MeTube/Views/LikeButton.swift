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
    enum Style { case pill, toolbar, tv }

    let video: VideoSummary
    var style: Style = .pill
    @Environment(\.modelContext) private var context
    @Query(filter: PlaylistItem.inProfile) private var matches: [PlaylistItem]
    @State private var votes: ReturnYouTubeDislike.Votes?
    @AppStorage(PlaybackPreferences.showDislikesKey) private var showDislikes = true

    init(video: VideoSummary, style: Style = .pill) {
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
            .animation(.smooth(duration: 0.25), value: votes)
            #if os(iOS)
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: isLiked)
            #endif
    }

    @ViewBuilder private var content: some View {
        switch style {
        case .pill:
            #if os(iOS)
            HStack(spacing: 10) {
                likeButton.buttonStyle(.plain)
                if let votes {
                    Rectangle().fill(.primary.opacity(0.2)).frame(width: 1, height: 18)
                    dislikes(votes)
                }
            }
            .pillStyle()
            #else
            // A glass capsule: like and its count, a hairline, then the dislike count.
            HStack(spacing: 10) {
                likeButton.buttonStyle(.plain)
                if let votes {
                    Rectangle().fill(.primary.opacity(0.2)).frame(width: 1, height: 18)
                    dislikes(votes).foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 13.5, weight: .semibold))
            .padding(.horizontal, 15)
            .frame(height: 36)
            .glassCapsule()
            .contentShape(.capsule)
            .help(isLiked ? "Remove from Liked Videos" : "Like (adds to Liked Videos)")
            #endif
        case .toolbar:
            likeButton
                .help(isLiked ? "Remove from Liked Videos" : "Like (adds to Liked Videos)")
            if let votes { dislikes(votes).foregroundStyle(.secondary).padding(.horizontal, 6) }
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
                Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: isLiked)
            }
            .noSquish()
            #if os(macOS)
            // The whole height of the pill (and a little either side) is clickable, not just the text.
            .frame(minHeight: 36)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .padding(.horizontal, -6)
            #elseif os(iOS)
            // (In its pill: a finger's height and a little either side, not just the words.)
            .frame(minHeight: style == .pill ? 44 : nil)
            .padding(.horizontal, style == .pill ? 10 : 0)
            .contentShape(Rectangle())
            .padding(.horizontal, style == .pill ? -10 : 0)
            #endif
        }
        .accessibilityLabel(isLiked ? "Liked" : "Like")
        .accessibilityValue(votes.map { "\(compactCount($0.likes)) likes" } ?? "")
    }

    private func dislikes(_ votes: ReturnYouTubeDislike.Votes) -> some View {
        Label(compactCount(votes.dislikes), systemImage: "hand.thumbsdown")
            .monospacedDigit()
            .noSquish()
            .accessibilityLabel("\(compactCount(votes.dislikes)) dislikes")
    }
}
