import SwiftUI

/// For You: the newest uploads from your subscriptions you'd most likely want, ranked by how much
/// you watch each channel and whether a video's title fits your interests. Worked out on the device.
enum ForYou {
    struct Pick: Identifiable, Hashable {
        let video: VideoSummary
        /// Why it's here: an interest ("Chess"), or the channel.
        let reason: String
        /// The reason is an interest Apple Intelligence found.
        let isWritten: Bool
        var id: String { video.id }
    }

    /// Only the last two weeks' uploads; at most two per channel, so one channel can't take over.
    static func rank(_ videos: [VideoSummary], taste: Taste, interests: [Interest], now: Date = .now, limit: Int = 10) -> [Pick] {
        let window: TimeInterval = 14 * 86_400
        var scored: [(pick: Pick, score: Double)] = []
        for video in videos where video.isShort != true && !taste.watched.contains(video.id) {
            guard let date = video.publishedDate, now.timeIntervalSince(date) < window else { continue }
            let words = Set(TitleWords.of(video.title))
            // The interest with the most of its words in the title.
            let interest = interests.map { ($0, $0.keywords.filter(words.contains).count) }
                .filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
            let affinity = taste.affinity(video.channelId)
            let freshness = 1 - max(0, now.timeIntervalSince(date)) / window
            let score = affinity * 0.6 + (interest == nil ? 0 : 0.3) + freshness * 0.1
            guard score >= 0.2 else { continue }
            let reason: String
            if let interest {
                reason = interest.name
            } else if affinity >= 0.5 {
                reason = "One of your favourites"
            } else {
                reason = "You watch \(video.author ?? "this channel")"
            }
            scored.append((Pick(video: video, reason: reason, isWritten: interest?.isWritten ?? false), score))
        }
        var perChannel: [String: Int] = [:]
        return scored.sorted { $0.score > $1.score }.compactMap { entry in
            let channel = entry.pick.video.channelId ?? entry.pick.video.author ?? ""
            perChannel[channel, default: 0] += 1
            return perChannel[channel]! <= 2 ? entry.pick : nil
        }
        .prefix(limit)
        .map { $0 }
    }
}

extension ForYou {
    /// For You for the profile showing: its taste and interests, applied to the feed.
    @MainActor
    static func picks(for videos: [VideoSummary], progress: [String: Double]) async -> [Pick] {
        guard !videos.isEmpty else { return [] }
        let taste = await LibraryMaintenance(modelContainer: LibraryStore.shared).taste(profile: Profiles.currentId)
        let interests = await Interests.current(for: taste)
        return rank(videos, taste: taste, interests: interests).filter { (progress[$0.video.id] ?? 0) < 0.9 }
    }
}

/// Home's For You shelf (Home shows it once there are at least three picks).
struct ForYouShelf: View {
    let picks: [ForYou.Pick]
    @Environment(\.watchProgress) private var progress

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("For You").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                if picks.contains(where: \.isWritten) {
                    Image(systemName: "apple.intelligence")
                        .foregroundStyle(.muted)
                        .accessibilityLabel("Interests found with Apple Intelligence")
                }
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(picks) { pick in card(pick) }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

    #if os(tvOS)
    private static let width: CGFloat = 400
    private static let spacing: CGFloat = 48
    #else
    private static let width: CGFloat = 250
    private static let spacing: CGFloat = 16
    #endif

    @ViewBuilder private func card(_ pick: ForYou.Pick) -> some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: Route.video(pick.video)) { VideoThumbnail(video: pick.video, progress: progress[pick.video.id]) }
                .buttonStyle(.card)
            caption(pick)
        }
        .frame(width: Self.width)
        #else
        NavigationLink(value: Route.video(pick.video)) {
            VStack(alignment: .leading, spacing: 10) {
                VideoThumbnail(video: pick.video, progress: progress[pick.video.id], cornerRadius: 14)
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
                caption(pick)
            }
            .frame(width: Self.width)
            .contentShape(Rectangle())
            .hoverLift()
        }
        .buttonStyle(.plain)
        .contextMenu { VideoContextMenu(video: pick.video) }
        #endif
    }

    private func caption(_ pick: ForYou.Pick) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(pick.video.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Label(pick.reason, systemImage: pick.isWritten ? "sparkles" : "person.crop.circle")
                .font(.caption.weight(.medium))
                .foregroundStyle(.muted)
                .lineLimit(1)
        }
    }
}
