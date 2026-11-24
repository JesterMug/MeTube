import AVKit
import SwiftData
import SwiftUI

/// Loads a video's streams and extras; shared by the per-platform watch pages.
@MainActor @Observable
final class WatchModel {
    let summary: VideoSummary
    private(set) var details: VideoDetails?
    private(set) var extras: WatchExtras?
    private(set) var playback: PlaybackSession?
    private(set) var errorMessage: String?

    init(summary: VideoSummary) { self.summary = summary }

    var title: String { details?.title ?? summary.title }
    var author: String { details?.author ?? summary.author ?? "" }
    var channelId: String? { details?.channelId ?? summary.channelId }
    var stats: String {
        [details?.viewCount.map { "\($0.formatted()) views" }, extras?.published].compactMap { $0 }.joined(separator: " · ")
    }

    func load(context: ModelContext, autoplay: Bool) async {
        guard details == nil else { return }
        async let extrasTask = try? YouTubeEngine.shared.watchExtras(summary.id)
        do {
            let details = try await YouTubeEngine.shared.video(summary.id)
            let quality = PlaybackPreferences.quality
            let source = try HLSSource(details: details, startHeight: quality == .auto ? 1080 : quality.rawValue)
            self.details = details
            playback = PlaybackSession(source: source, details: details, context: context, autoplay: autoplay)
        } catch {
            errorMessage = error.localizedDescription
        }
        extras = await extrasTask
        if let extras {
            playback?.setInfo(description: extras.description)
            playback?.setChapters(extras.chapters)
        }
        // Collaboration videos come without an owner avatar; use the saved one for followed channels.
        if let channelId, let saved = context.subscription(for: channelId) { fallbackAvatar = saved.avatarURL }
    }

    /// The summary with the loaded title filled in (deep links and SharePlay joins start without one).
    var shareSummary: VideoSummary {
        VideoSummary(id: summary.id, title: title, author: author.isEmpty ? nil : author, channelId: channelId,
                     duration: summary.duration, thumbnail: summary.thumbnail, views: summary.views, published: summary.published)
    }

    private(set) var fallbackAvatar: String?
    var channelAvatar: String? { extras?.channelAvatar ?? fallbackAvatar }
}

#if os(tvOS)

/// tvOS (HIG: Playing video): start playback immediately in full screen; when the viewer exits,
/// show a detail page for this video with an option to resume.
struct WatchView: View {
    let summary: VideoSummary

    @Environment(\.modelContext) private var context
    @State private var model: WatchModel
    @State private var showPlayer = true

    init(summary: VideoSummary) {
        self.summary = summary
        _model = State(initialValue: WatchModel(summary: summary))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                Spacer(minLength: 240)
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.title).font(.title2.weight(.bold)).lineLimit(2)
                    Text([model.author, model.stats].filter { !$0.isEmpty }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 28) {
                    Button { play(fromStart: false) } label: { Label(resumeTitle, systemImage: "play.fill") }
                        .buttonStyle(.glassProminent)
                    Button { play(fromStart: true) } label: { Label("Play from Beginning", systemImage: "backward.end.fill") }
                        .buttonStyle(.glass)
                    WatchLaterButton(video: model.shareSummary)
                        .buttonStyle(.glass)
                    SharePlayButton(video: model.shareSummary)
                        .buttonStyle(.glass)
                    if let channelId = model.channelId {
                        SubscribeButton(channelId: channelId, name: model.author, avatarURL: model.channelAvatar)
                    }
                }
                if let description = model.extras?.description, !description.isEmpty {
                    Text(description).lineLimit(3).foregroundStyle(.secondary).frame(maxWidth: 1200, alignment: .leading)
                }
                if let related = model.extras?.related, !related.isEmpty {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Up Next").font(.title3.weight(.semibold))
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 48) {
                                ForEach(related) { VideoCard(video: $0).frame(width: 400) }
                            }
                            .padding(.vertical, 30)
                        }
                        .scrollClipDisabled()
                    }
                }
            }
            .padding(.horizontal, Layout.pagePadding)
            .padding(.bottom, 60)
        }
        .background {
            // Content-layer backdrop: the video's artwork, softened so text stays legible.
            AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(summary.id)/maxresdefault.jpg")) { $0.resizable().aspectRatio(contentMode: .fill) }
                placeholder: { Color.black }
                .overlay(LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showPlayer, onDismiss: { model.playback?.pause() }) {
            ZStack {
                Color.black.ignoresSafeArea()
                if let playback = model.playback {
                    PlayerView(session: playback).ignoresSafeArea()
                } else if let error = model.errorMessage {
                    ContentUnavailableView("Can't Play This Video", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    ProgressView()  // black screen + centered spinner (HIG)
                }
            }
        }
        .task { await model.load(context: context, autoplay: true) }
        .onDisappear { model.playback?.stop() }
    }

    private var resumeTitle: String {
        guard let playback = model.playback, playback.currentPosition > 5 else { return "Play" }
        return "Resume from \(formatDuration(Int(playback.currentPosition)))"
    }

    private func play(fromStart: Bool) {
        if fromStart { model.playback?.restart() } else { model.playback?.resume() }
        showPlayer = true
    }
}

#else

struct WatchView: View {
    let summary: VideoSummary

    @Environment(\.modelContext) private var context
    @State private var model: WatchModel
    #if os(iOS)
    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    init(summary: VideoSummary) {
        self.summary = summary
        _model = State(initialValue: WatchModel(summary: summary))
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                if geo.size.width > 1100 {
                    HStack(alignment: .top, spacing: 32) {
                        mainColumn
                        relatedColumn.frame(width: 360)
                    }
                    .padding(Layout.pagePadding)
                } else {
                    VStack(alignment: .leading, spacing: 28) {
                        mainColumn
                        relatedColumn.padding(.horizontal, isCompact ? Layout.pagePadding : 0)
                    }
                    .padding(isCompact ? 0 : Layout.pagePadding)
                }
            }
        }
        #if os(iOS)
        // The video and its title are the page; keep the bars out of the way.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { appState.immersiveScreens += 1 }
        .onDisappear { appState.immersiveScreens -= 1 }
        #else
        .navigationTitle(model.title)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu { SaveMenuItems(video: model.shareSummary) } label: { Label("Save", systemImage: "bookmark") }
            }
            ToolbarItem(placement: .primaryAction) {
                SharePlayButton(video: model.shareSummary)
            }
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: summary.watchURL) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
        // Player keys also work while focus is elsewhere on the page (but not while typing).
        .onKeyPress(phases: .down) { press in model.playback?.handle(press) ?? .ignored }
        .background(alignment: .top) { ambientGlow }
        .task { await model.load(context: context, autoplay: true) }
        .onDisappear { model.playback?.stop() }
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            player
            VStack(alignment: .leading, spacing: 18) {
                Text(model.title)
                    .font(.title2.weight(.bold))
                    .selectableText()
                channelRow
                if let playback = model.playback { ChaptersRow(session: playback) }
                DescriptionBox(stats: model.stats, text: model.extras?.description ?? model.details?.description)
                CommentsSection(videoId: summary.id)
            }
            .frame(maxWidth: Layout.readableWidth + 200, alignment: .leading)
            .padding(.horizontal, isCompact ? Layout.pagePadding : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var player: some View {
        ZStack {
            if let playback = model.playback {
                GlassPlayer(session: playback, channelName: model.author, cornerRadius: isCompact ? 0 : 26)
            } else {
                Rectangle().fill(.black)
                if let error = model.errorMessage {
                    ContentUnavailableView("Can't Play This Video", systemImage: "exclamationmark.triangle", description: Text(error))
                        .foregroundStyle(.white)
                } else {
                    ProgressView().controlSize(.large).tint(.white)
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(.rect(cornerRadius: isCompact ? 0 : 26, style: .continuous))
        .shadow(color: .black.opacity(isCompact ? 0 : 0.5), radius: 40, y: 20)
    }

    /// The video's artwork, heavily blurred, glowing behind the player (content layer, not glass).
    private var ambientGlow: some View {
        AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(summary.id)/hqdefault.jpg")) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            Color.clear
        }
        .frame(height: 520)
        .blur(radius: 90)
        .opacity(0.45)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var channelRow: some View {
        HStack(spacing: 14) {
            if let channelId = model.channelId {
                NavigationLink(value: Route.channel(id: channelId, name: model.author)) {
                    HStack(spacing: 12) {
                        AvatarView(url: model.channelAvatar, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.author).font(.headline).lineLimit(1)
                            if let subs = model.extras?.subscriberCount {
                                Text(subs).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                SubscribeButton(channelId: channelId, name: model.author, avatarURL: model.channelAvatar)
            }
        }
    }

    private var relatedColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Up Next").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let related = model.extras?.related {
                ForEach(related) { RelatedRow(video: $0) }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }
}

struct DescriptionBox: View {
    let stats: String
    let text: String?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !stats.isEmpty { Text(stats).font(.subheadline.weight(.semibold)) }
            if let text, !text.isEmpty {
                Text(text)
                    .lineLimit(expanded ? nil : 3)
                    .selectableText()
                Button(expanded ? "Show Less" : "Show More") { withAnimation(.smooth) { expanded.toggle() } }
                    .buttonStyle(.borderless)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Content layer: a quiet fill, not glass (HIG: Materials).
        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 18, style: .continuous))
    }
}

struct RelatedRow: View {
    let video: VideoSummary

    var body: some View {
        NavigationLink(value: Route.video(video)) {
            HStack(alignment: .top, spacing: 12) {
                VideoThumbnail(video: video, cornerRadius: 10).frame(width: 168)
                VStack(alignment: .leading, spacing: 4) {
                    Text(video.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(video.metadataLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverLift()
        .contextMenu { VideoContextMenu(video: video) }
    }
}

struct CommentsSection: View {
    let videoId: String
    @State private var comments: [Comment] = []
    @State private var next: String?
    @State private var isLoading = false
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Comments").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            ForEach(comments) { CommentRow(comment: $0) }
            if isLoading {
                ProgressView().frame(maxWidth: .infinity)
            } else if failed {
                Text("Comments couldn't be loaded.").foregroundStyle(.secondary)
            } else if loaded && comments.isEmpty {
                Text("No comments.").foregroundStyle(.secondary)
            } else if next != nil {
                Button("Show More Comments") { Task { await load() } }
                    .buttonStyle(.glass)
            }
        }
        .padding(.top, 8)
        .task(id: videoId) { if !loaded { await load() } }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false; loaded = true }
        do {
            let page = try await YouTubeEngine.shared.comments(videoId, continuation: next)
            comments += page.comments
            next = page.next
        } catch {
            failed = comments.isEmpty
        }
    }
}

struct CommentRow: View {
    let comment: Comment

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(url: comment.avatar, size: 34)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(comment.author)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, comment.isOwner ? 8 : 0)
                        .padding(.vertical, comment.isOwner ? 2 : 0)
                        .background(comment.isOwner ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .capsule)
                    if let published = comment.published {
                        Text(published).font(.caption).foregroundStyle(.secondary)
                    }
                    if comment.isPinned {
                        Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Pinned")
                    }
                }
                Text(comment.text).selectableText()
                HStack(spacing: 16) {
                    if let likes = comment.likes { Label(likes, systemImage: "hand.thumbsup") }
                    if let replies = comment.replies { Label("\(replies) replies", systemImage: "bubble.left") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

#endif
