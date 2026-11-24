import AVKit
import SwiftData
import SwiftUI

struct WatchView: View {
    let summary: VideoSummary

    @Environment(\.modelContext) private var context
    @State private var details: VideoDetails?
    @State private var extras: WatchExtras?
    @State private var playback: PlaybackSession?
    @State private var errorMessage: String?

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                if geo.size.width > 1100 {
                    HStack(alignment: .top, spacing: 24) {
                        mainColumn
                        relatedColumn.frame(width: 360)
                    }
                    .padding(24)
                } else {
                    VStack(alignment: .leading, spacing: 24) {
                        mainColumn
                        relatedColumn
                    }
                    .padding(24)
                }
            }
        }
        .navigationTitle(details?.title ?? summary.title)
        .task(id: summary.id) { await load() }
        .onDisappear { playback?.stop() }
    }

    // MARK: Columns

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            ZStack {
                Rectangle().fill(.black)
                if let playback {
                    PlayerView(player: playback.player)
                } else if let errorMessage {
                    ContentUnavailableView("Can't play this video", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                        .foregroundStyle(.white)
                } else {
                    ProgressView().controlSize(.large).tint(.white)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text(details?.title ?? summary.title)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)

            channelRow

            DescriptionBox(
                stats: [details?.viewCount.map { "\($0.formatted()) views" }, extras?.published].compactMap { $0 }.joined(separator: " · "),
                text: extras?.description ?? details?.description
            )

            CommentsSection(videoId: summary.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var channelRow: some View {
        let channelId = details?.channelId ?? summary.channelId
        let name = details?.author ?? summary.author ?? ""
        HStack(spacing: 12) {
            if let channelId {
                NavigationLink(value: Route.channel(id: channelId, name: name)) {
                    HStack(spacing: 12) {
                        AvatarView(url: extras?.channelAvatar, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(.headline)
                            if let subs = extras?.subscriberCount {
                                Text(subs).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                SubscribeButton(channelId: channelId, name: name, avatarURL: extras?.channelAvatar)
                    .padding(.leading, 8)
            }
            Spacer()
            ShareLink(item: summary.watchURL) { Label("Share", systemImage: "square.and.arrow.up") }
                .controlSize(.large)
        }
    }

    private var relatedColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Up next").font(.title3.weight(.semibold))
            if let related = extras?.related {
                ForEach(related) { RelatedRow(video: $0) }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: Loading

    private func load() async {
        async let extrasTask = try? YouTubeEngine.shared.watchExtras(summary.id)
        do {
            let details = try await YouTubeEngine.shared.video(summary.id)
            let source = try HLSSource(details: details)
            self.details = details
            playback = PlaybackSession(source: source, details: details, summary: summary, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
        extras = await extrasTask
    }
}

/// Owns the player for one watch page and keeps the video's WatchRecord up to date.
@MainActor
final class PlaybackSession {
    let player: AVPlayer
    private let source: HLSSource  // keeps the resource-loader delegate alive
    private let record: WatchRecord
    private let context: ModelContext
    private var timeObserver: Any?

    init(source: HLSSource, details: VideoDetails, summary: VideoSummary, context: ModelContext) {
        self.source = source
        self.context = context
        player = AVPlayer(playerItem: source.makePlayerItem())

        let record = context.watchRecord(for: details.id) ?? {
            let new = WatchRecord(videoId: details.id, title: details.title, author: details.author,
                                  channelId: details.channelId, lengthSeconds: details.lengthSeconds)
            context.insert(new)
            return new
        }()
        record.lastWatched = .now
        record.title = details.title
        record.lengthSeconds = details.lengthSeconds ?? record.lengthSeconds
        self.record = record
        try? context.save()

        // Resume unless the video was (nearly) finished last time.
        if let length = details.lengthSeconds, record.position > 5, record.position < Double(length) - 15 {
            player.seek(to: CMTime(seconds: record.position, preferredTimescale: 600))
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 1), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.savePosition(time.seconds) }
        }
        player.play()
    }

    private func savePosition(_ seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        record.position = seconds
        record.lastWatched = .now
        try? context.save()
    }

    func stop() {
        savePosition(player.currentTime().seconds)
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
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
                    .textSelection(.enabled)
                Button(expanded ? "Show less" : "Show more") { withAnimation { expanded.toggle() } }
                    .buttonStyle(.link)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct RelatedRow: View {
    let video: VideoSummary

    var body: some View {
        NavigationLink(value: Route.video(video)) {
            HStack(alignment: .top, spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    AsyncImage(url: video.thumbnail.flatMap(URL.init(string:))) { $0.resizable().aspectRatio(contentMode: .fill) }
                        placeholder: { Rectangle().fill(.quaternary) }
                        .frame(width: 160, height: 90)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    if let duration = video.duration {
                        Text(duration)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 3))
                            .foregroundStyle(.white)
                            .padding(4)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(video.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text([video.author, video.views, video.published].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
        VStack(alignment: .leading, spacing: 16) {
            Text("Comments").font(.title3.weight(.semibold))
            ForEach(comments) { CommentRow(comment: $0) }
            if isLoading {
                ProgressView().frame(maxWidth: .infinity)
            } else if failed {
                Text("Comments couldn't be loaded.").foregroundStyle(.secondary)
            } else if loaded && comments.isEmpty {
                Text("No comments.").foregroundStyle(.secondary)
            } else if next != nil {
                Button("Show more comments") { Task { await load() } }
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
            AvatarView(url: comment.avatar, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(comment.author)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, comment.isOwner ? 6 : 0)
                        .background(comment.isOwner ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: Capsule())
                    if let published = comment.published {
                        Text(published).font(.caption).foregroundStyle(.secondary)
                    }
                    if comment.isPinned {
                        Label("Pinned", systemImage: "pin.fill").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(comment.text).textSelection(.enabled)
                HStack(spacing: 14) {
                    if let likes = comment.likes { Label(likes, systemImage: "hand.thumbsup") }
                    if let replies = comment.replies { Label("\(replies) replies", systemImage: "bubble.left") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// AppKit's AVPlayerView: native controls, Picture in Picture, full screen, AirPlay.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = true
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
