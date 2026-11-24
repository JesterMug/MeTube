import AppKit
import SwiftData
import SwiftUI

/// Responsive grid of video cards. Cards push `Route.video` onto the enclosing NavigationStack.
struct VideoGrid: View {
    let videos: [VideoSummary]
    /// Called when the last card appears, to load another page.
    var onReachEnd: (() -> Void)? = nil

    @Query private var records: [WatchRecord]

    var body: some View {
        let progress = Dictionary(records.map { ($0.videoId, $0.progress ?? 0) }, uniquingKeysWith: max)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 20)], alignment: .leading, spacing: 28) {
            ForEach(videos) { video in
                VideoCard(video: video, progress: progress[video.id])
                    .onAppear { if video.id == videos.last?.id { onReachEnd?() } }
            }
        }
    }
}

struct VideoCard: View {
    let video: VideoSummary
    var progress: Double? = nil
    @State private var isHovering = false

    var body: some View {
        NavigationLink(value: Route.video(video)) {
            VStack(alignment: .leading, spacing: 8) {
                thumbnail
                Text(video.title)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text([video.author, video.views, video.published].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .contextMenu {
            if let channelId = video.channelId {
                NavigationLink(value: Route.channel(id: channelId, name: video.author)) {
                    Label("Go to Channel", systemImage: "person.crop.square")
                }
            }
            Button("Copy Link", systemImage: "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(video.watchURL.absoluteString, forType: .string)
            }
            Link(destination: video.watchURL) { Label("Open in Browser", systemImage: "safari") }
        }
    }

    private var thumbnail: some View {
        ZStack(alignment: .bottom) {
            AsyncImage(url: video.thumbnail.flatMap(URL.init(string:))) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Rectangle().fill(.quaternary)
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipped()

            HStack {
                Spacer()
                if let duration = video.duration {
                    Text(duration)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)
                }
            }
            .padding(6)
            .padding(.bottom, progress != nil ? 4 : 0)

            if let progress, progress > 0.01 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.35))
                        Rectangle().fill(.red).frame(width: geo.size.width * progress)
                    }
                }
                .frame(height: 4)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .scaleEffect(isHovering ? 1.02 : 1)
        .animation(.easeOut(duration: 0.15), value: isHovering)
    }
}

struct AvatarView: View {
    let url: String?
    var size: CGFloat = 36

    var body: some View {
        AsyncImage(url: url.flatMap { URL(string: $0.hasPrefix("//") ? "https:" + $0 : $0) }) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.tertiary)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

struct SubscribeButton: View {
    let channelId: String
    let name: String
    let avatarURL: String?

    @Environment(\.modelContext) private var context
    @Query private var matches: [Subscription]

    init(channelId: String, name: String, avatarURL: String?) {
        self.channelId = channelId
        self.name = name
        self.avatarURL = avatarURL
        _matches = Query(filter: #Predicate<Subscription> { $0.channelId == channelId })
    }

    var body: some View {
        let isSubscribed = !matches.isEmpty
        Button {
            context.toggleSubscription(channelId: channelId, name: name, avatarURL: avatarURL)
        } label: {
            Label(isSubscribed ? "Subscribed" : "Subscribe", systemImage: isSubscribed ? "checkmark" : "plus")
        }
        .buttonStyle(.borderedProminent)
        .tint(isSubscribed ? .gray : .red)
        .controlSize(.large)
    }
}
