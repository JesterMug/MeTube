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
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.gridMinimum), spacing: Layout.gridSpacing, alignment: .top)],
                  alignment: .leading, spacing: Layout.gridSpacing * 1.4) {
            ForEach(videos) { video in
                VideoCard(video: video, progress: progress[video.id])
                    .onAppear { if video.id == videos.last?.id { onReachEnd?() } }
            }
        }
    }
}

/// A video in the content layer: thumbnail, title, and one line of metadata. No glass here —
/// Liquid Glass is reserved for navigation and controls (HIG: Materials).
struct VideoCard: View {
    let video: VideoSummary
    var progress: Double? = nil

    var body: some View {
        #if os(tvOS)
        // tvOS: only the artwork is the focusable card; the text below rides along (system pattern).
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: Route.video(video)) { VideoThumbnail(video: video, progress: progress) }
                .buttonStyle(.card)
                .contextMenu { VideoContextMenu(video: video) }
            captions
        }
        #else
        NavigationLink(value: Route.video(video)) {
            VStack(alignment: .leading, spacing: 10) {
                VideoThumbnail(video: video, progress: progress).hoverLift()
                captions
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { VideoContextMenu(video: video) }
        #endif
    }

    private var captions: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(video.title)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(video.metadataLine)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 2)
    }
}

extension VideoSummary {
    var metadataLine: String {
        [author, views, published].compactMap { $0 }.joined(separator: " · ")
    }
}

struct VideoThumbnail: View {
    let video: VideoSummary
    var progress: Double? = nil
    var cornerRadius: CGFloat = Layout.thumbnailRadius

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                AsyncImage(url: video.thumbnail.flatMap(URL.init(string:)), transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let duration = video.duration ?? DurationStore.shared.text(for: video.id) {
                    Text(duration)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.72), in: .capsule)
                        .foregroundStyle(.white)
                        .padding(8)
                        .padding(.bottom, (progress ?? 0) > 0.01 ? 4 : 0)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress, progress > 0.01 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.3))
                            Rectangle().fill(.red).frame(width: geo.size.width * progress)
                        }
                    }
                    .frame(height: 4)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .onAppear { if video.duration == nil { DurationStore.shared.request(video.id) } }
            .onDisappear { if video.duration == nil { DurationStore.shared.cancel(video.id) } }
    }
}

struct VideoContextMenu: View {
    let video: VideoSummary

    var body: some View {
        SaveMenuItems(video: video)
        Divider()
        if let channelId = video.channelId {
            NavigationLink(value: Route.channel(id: channelId, name: video.author)) {
                Label("Go to Channel", systemImage: "person.crop.square")
            }
        }
        #if !os(tvOS)
        ShareLink(item: video.watchURL) { Label("Share…", systemImage: "square.and.arrow.up") }
        Button("Copy Link", systemImage: "link") { copyToPasteboard(video.watchURL.absoluteString) }
        Link(destination: video.watchURL) { Label("Open in Browser", systemImage: "safari") }
        #endif
    }
}

#if !os(tvOS)

func copyToPasteboard(_ string: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
    #else
    UIPasteboard.general.string = string
    #endif
}
#endif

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
        .accessibilityHidden(true)
    }
}

/// The one prominent action on channel and watch pages. Prominent glass when not subscribed,
/// regular glass once subscribed (HIG: one primary action, tinted for focus).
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
            withAnimation(.smooth) {
                context.toggleSubscription(channelId: channelId, name: name, avatarURL: avatarURL)
            }
        } label: {
            Label(isSubscribed ? "Subscribed" : "Subscribe", systemImage: isSubscribed ? "checkmark" : "plus")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(SubscribeStyle(isSubscribed: isSubscribed))
        .controlSize(.large)
    }
}

private struct SubscribeStyle: PrimitiveButtonStyle {
    let isSubscribed: Bool
    func makeBody(configuration: Configuration) -> some View {
        if isSubscribed {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label }
                .buttonStyle(.glass)
        } else {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label }
                .buttonStyle(.glassProminent)
                .tint(.red)
        }
    }
}
