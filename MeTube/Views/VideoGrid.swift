import SwiftData
import SwiftUI

/// Responsive grid of video cards. Cards push `Route.video` onto the enclosing NavigationStack.
struct VideoGrid: View {
    let videos: [VideoSummary]
    /// Called when the last card appears, to load another page.
    var onReachEnd: (() -> Void)? = nil

    @Environment(\.watchProgress) private var progress

    var body: some View {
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
    @Environment(\.channelAvatars) private var avatars
    #if os(iOS)
    @Environment(\.videoTransition) private var transition
    #endif

    var body: some View {
        #if os(tvOS)
        // tvOS: only the artwork is the focusable card; the text below rides along (system pattern).
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: Route.video(video)) { VideoThumbnail(video: video, progress: progress) }
                .buttonStyle(.card)
                .contextMenu { VideoContextMenu(video: video) }
            captions
        }
        #elseif os(iOS)
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: Route.video(video)) {
                VideoThumbnail(video: video, progress: progress)
                    .zoomSource(id: video.id, in: transition)
                    .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { VideoContextMenu(video: video) }
            HStack(alignment: .top, spacing: 12) {
                NavigationLink(value: Route.video(video)) {
                    HStack(alignment: .top, spacing: 12) {
                        if hasChannel {
                            AvatarView(url: video.channelId.flatMap { avatars[$0] }, name: video.author ?? "", size: 36)
                        }
                        captions
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Menu {
                    VideoContextMenu(video: video)
                } label: {
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(90))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("More actions")
            }
        }
        #else
        NavigationLink(value: Route.video(video)) {
            VStack(alignment: .leading, spacing: 14) {
                VideoThumbnail(video: video, progress: progress)
                    .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                    .hoverLift()
                HStack(alignment: .top, spacing: 12) {
                    if hasChannel {
                            AvatarView(url: video.channelId.flatMap { avatars[$0] }, name: video.author ?? "", size: 36)
                        }
                    captions
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { VideoContextMenu(video: video) }
        #endif
    }

    /// Videos listed on their own channel's page carry no channel; skip the avatar there.
    private var hasChannel: Bool {
        video.channelId.flatMap { avatars[$0] } != nil || !(video.author ?? "").isEmpty
    }

    private var captions: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(video.title)
                #if os(iOS)
                .font(.system(size: 15.5, weight: .semibold))
                .lineSpacing(2.5)
                #else
                .font(.headline)
                #endif
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(video.metadataLine)
                #if os(iOS)
                .font(.system(size: 13))
                #else
                .font(.subheadline)
                #endif
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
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
    var showsDuration = true

    #if os(tvOS)
    private static let maxPixels = 1000
    #else
    private static let maxPixels = 720
    #endif

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                RemoteImage(url: video.thumbnail.flatMap(URL.init(string:)), maxPixels: Self.maxPixels) {
                    Rectangle().fill(.quaternary)
                }
            }
            #if !os(tvOS)
            .overlay(alignment: .topTrailing) { DownloadedBadge(id: video.id) }
            #endif
            .overlay(alignment: .bottomTrailing) {
                if showsDuration, let duration = video.duration ?? DurationStore.shared.text(for: video.id) {
                    Text(duration)
                        #if os(iOS)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.black.opacity(0.55), in: .rect(cornerRadius: 9, style: .continuous))
                        #else
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: .capsule)
                        #endif
                        .foregroundStyle(.white)
                        .padding(10)
                        .padding(.bottom, (progress ?? 0) > 0.01 ? 4 : 0)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress, progress > 0.01 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.3))
                            Rectangle().fill(Color.metubeRed).frame(width: geo.size.width * progress)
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
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { PlayQueue.shared.playNext(video) }
        Button(PlayQueue.shared.contains(video.id) ? "In Queue" : "Add to Queue", systemImage: "text.badge.plus.ltr") {
            PlayQueue.shared.add(video)
        }
        .disabled(PlayQueue.shared.contains(video.id))
        Divider()
        SaveMenuItems(video: video)
        #if !os(tvOS)
        DownloadMenuItems(video: video)
        #endif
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
        .animation(.smooth, value: isSubscribed)
        .sensoryFeedback(.success, trigger: isSubscribed) { _, now in now }
        .fontWeight(.semibold)
        #if os(iOS)
        // Same height and type size as the action pills beside it on iPhone.
        .controlSize(.regular)
        .font(.system(size: 14.5, weight: .semibold))
        #elseif os(macOS)
        .controlSize(.large)
        #endif
    }
}

private struct SubscribeStyle: PrimitiveButtonStyle {
    let isSubscribed: Bool
    func makeBody(configuration: Configuration) -> some View {
        if isSubscribed {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label }
                .buttonStyle(.glass)
                .tint(.primary)  // a neutral pill once subscribed; red is for the call to action
        } else {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label }
                .buttonStyle(.glassProminent)
                .tint(.metubeRed)
        }
    }
}

#if os(iOS)
extension View {
    /// The thumbnail a watch page zooms out of (and back into) on iPhone.
    @ViewBuilder func zoomSource(id: String, in namespace: Namespace.ID?) -> some View {
        if let namespace { matchedTransitionSource(id: id, in: namespace) } else { self }
    }

    /// The watch page's side of the zoom transition.
    @ViewBuilder func zoomDestination(id: String, in namespace: Namespace.ID?) -> some View {
        if let namespace { navigationTransition(.zoom(sourceID: id, in: namespace)) } else { self }
    }
}
#endif
