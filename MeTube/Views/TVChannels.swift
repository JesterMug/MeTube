#if os(tvOS)
import SwiftUI

/// Apple TV's Channels: the ones with something new larger and ringed, first, and the page in the light of the one the
/// remote is on, with the last thing it posted.
struct TVChannelWall: View {
    let subscriptions: [Subscription]
    @Environment(FeedModel.self) private var feed
    @Environment(\.watchProgress) private var progress
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var news = TVChannelLine()

    var body: some View {
        let fresh = ChannelNews.fresh(in: feed.videos, progress: progress)
        let last = Dictionary(feed.videos.compactMap { video in video.channelId.map { ($0, video) } }, uniquingKeysWith: { first, _ in first })
        let new = subscriptions.filter { fresh.contains($0.channelId) }, rest = subscriptions.filter { !fresh.contains($0.channelId) }
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24, alignment: .top), count: typeSize.isAccessibilitySize ? 4 : 6), spacing: 54) {
                // (One list: a channel whose new video was just watched moves down it, and the remote with it.)
                ForEach(new + rest) { bubble($0, isNew: fresh.contains($0.channelId), last: last[$0.channelId]) }
            }
            .padding(.top, 110)
            .padding(.bottom, 80)
        }
        .scrollClipDisabled()
        .overlay(alignment: .topTrailing) {
            TVChannelLineView(news: news).offset(y: -44)
        }
        .houseLights(.picture(new.first?.avatarURL ?? subscriptions.first?.avatarURL))
        .toolbar(.hidden, for: .navigationBar)
    }

    private func bubble(_ sub: Subscription, isNew: Bool, last: VideoSummary?) -> some View {
        TVChannelBubble(sub: sub, isNew: isNew, last: last.map { [$0.displayTitle, $0.age].compactMap { $0 }.joined(separator: ", ") } ?? "Nothing new lately") { news.line = $0 }
    }
}

/// What the channel in focus last posted. (Apart from the wall, which isn't drawn again as the remote moves.)
@MainActor @Observable
private final class TVChannelLine {
    var line = ""
}

private struct TVChannelLineView: View {
    let news: TVChannelLine

    var body: some View {
        Text(news.line).font(.body).foregroundStyle(.muted).lineLimit(1).frame(maxWidth: 1200, alignment: .trailing)
            .contentTransition(.opacity)
            .animation(.press, value: news.line)
            .accessibilityHidden(true)
    }
}

private struct TVChannelBubble: View {
    let sub: Subscription
    let isNew: Bool
    let last: String
    let focused: (String) -> Void
    @FocusState private var isFocused: Bool
    @State private var isAsking = false

    var body: some View {
        NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
            VStack(spacing: 22) {
                TVBubble(url: sub.avatarURL, name: sub.name, size: isNew ? 200 : 156, isNew: isNew).onScreenItem(channel: sub.channelId)
                Text(sub.name).font(.body.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.tvAvatar)
        .contextMenu { Button("Unsubscribe", systemImage: "person.badge.minus", role: .destructive) { isAsking = true } }
        // (Asked here: a notice on Apple TV has no Undo to press.)
        .alert("Unsubscribe from \(sub.name)?", isPresented: $isAsking) {
            UnsubscribeButton(sub)
            Button("Cancel", role: .cancel) {}
        }
        .focused($isFocused)
        .lightsRoom(.picture(sub.avatarURL))
        .onChange(of: isFocused) { _, now in if now { focused(last) } }
        .accessibilityLabel(isNew ? "\(sub.name), new videos" : sub.name)
        .accessibilityHint(last)
    }
}
#endif
