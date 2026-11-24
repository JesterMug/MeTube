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
    /// False once the page is covered or gone: a video that finishes loading then must not start.
    var isVisible = true
    /// Playing when the page was covered, so coming back picks it up again.
    var wasPlayingWhenHidden = false

    init(summary: VideoSummary) { self.summary = summary }

    func hide() {
        isVisible = false
        wasPlayingWhenHidden = (playback?.player.rate ?? 0) != 0
        playback?.leave()
    }

    func show() {
        isVisible = true
        if wasPlayingWhenHidden { playback?.resume() } else { playback?.activate() }
        wasPlayingWhenHidden = false
    }

    /// The video to follow this one: the queue, then (with Autoplay) the first of Up Next.
    var upNext: VideoSummary? { PlayQueue.shared.next(after: summary.id, related: extras?.related ?? []) }

    var title: String { details?.title ?? summary.title }
    var author: String { details?.author ?? summary.author ?? "" }
    var channelId: String? { details?.channelId ?? summary.channelId }
    var stats: String {
        [details?.viewCount.map { "\($0.formatted()) views" }, extras?.published].compactMap { $0 }.joined(separator: " · ")
    }

    /// Under the channel name: "16.9M subscribers · 3.1M views · Nov 19, 2026".
    var channelMeta: String {
        [extras?.subscriberCount, details?.viewCount.map(compactViews), extras?.published].compactMap { $0 }.joined(separator: " · ")
    }

    func load(context: ModelContext, autoplay: Bool) async {
        guard details == nil else { return }
        async let extrasTask = try? YouTubeEngine.shared.watchExtras(summary.id)
        do {
            let details = try await YouTubeEngine.shared.video(summary.id)
            let quality = PlaybackPreferences.quality
            let source = try HLSSource(details: details, startHeight: quality == .auto ? 1080 : quality.rawValue)
            self.details = details
            playback = PlaybackSession(source: source, details: details, context: context, autoplay: autoplay && isVisible)
            PlayQueue.shared.started(summary.id)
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
    #if DEBUG
    /// `--demo-detail` opens the detail page without the player (for checking the page itself).
    @State private var showPlayer = !CommandLine.arguments.contains("--demo-detail")
    #else
    @State private var showPlayer = true
    #endif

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
                    Group {
                        Button { play(fromStart: true) } label: { Label("Play from Beginning", systemImage: "backward.end.fill") }
                        WatchLaterButton(video: model.shareSummary)
                        SharePlayButton(video: model.shareSummary)
                    }
                    .buttonStyle(.glass)
                    .tint(.white)
                    if let channelId = model.channelId {
                        SubscribeButton(channelId: channelId, name: model.author, avatarURL: model.channelAvatar)
                    }
                }
                if let description = model.extras?.description, !description.isEmpty {
                    Text(description).lineLimit(3).foregroundStyle(.secondary).frame(maxWidth: 1200, alignment: .leading)
                }
                TVCommentsShelf(videoId: model.summary.id).id(model.summary.id)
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
            AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(model.summary.id)/maxresdefault.jpg")) { $0.resizable().aspectRatio(contentMode: .fill) }
                placeholder: { Color.black }
                .overlay(LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                // Darker behind the text column, so artwork with its own lettering never competes.
                .overlay(LinearGradient(colors: [.black.opacity(0.75), .black.opacity(0.1)], startPoint: .leading, endPoint: .trailing))
                .blur(radius: 6)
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
        .task(id: model.summary.id) { await model.load(context: context, autoplay: true) }
        .onChange(of: model.playback?.finishedCount) { _, count in
            // Straight on to the queue (or Up Next with Autoplay), as the system player expects.
            guard (count ?? 0) > 0, let next = model.upNext else { return }
            model.playback?.stop()
            model = WatchModel(summary: next)
        }
        .onDisappear { model.playback?.leave() }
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
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var model: WatchModel
    @State private var showUpNext = false
    private let queue = PlayQueue.shared
    #if os(macOS)
    @State private var isOnScreen = false
    #endif
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.videoTransition) private var videoTransition
    #endif

    init(summary: VideoSummary) {
        self.summary = summary
        _model = State(initialValue: WatchModel(summary: summary))
    }

    var body: some View {
        Group {
            #if os(macOS)
            if appState.playerFullScreen, isOnScreen, let playback = model.playback {
                // Full screen: the window itself goes full screen (native animation) showing only the player.
                GlassPlayer(session: playback, channelName: model.author, isFullScreen: true,
                            onExitFullScreen: { setFullScreen(false) }, onToggleFullScreen: { setFullScreen(false) })
                    .overlay { upNextOverlay }
                    .ignoresSafeArea()
                    .transition(.opacity)
            } else {
                page
            }
            #else
            page
            #endif
        }
        #if os(iOS)
        // The video and its title are the page: no bars. Back, SharePlay and quality float over the video.
        .toolbar(.hidden, for: .navigationBar)
        .zoomDestination(id: summary.id, in: videoTransition)
        .onAppear { appState.immersiveScreens += 1 }
        .onDisappear { appState.immersiveScreens -= 1 }
        #else
        .navigationTitle(model.title)
        .toolbar(appState.playerFullScreen && isOnScreen ? .hidden : .automatic, for: .windowToolbar)
        .onAppear {
            isOnScreen = true
            if appState.theatreMode { WindowControl.setSidebarCollapsed(true) }
        }
        .onDisappear {
            isOnScreen = false
            if appState.playerFullScreen { setFullScreen(false) }
            if appState.theatreMode { WindowControl.setSidebarCollapsed(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            // The green button or ⌃⌘F while a video is on screen also means "watch full screen".
            guard isOnScreen, model.playback != nil else { return }
            withAnimation(.smooth(duration: 0.3)) { appState.playerFullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            guard appState.playerFullScreen else { return }
            withAnimation(.smooth(duration: 0.3)) { appState.playerFullScreen = false }
            if !appState.theatreMode { WindowControl.setSidebarCollapsed(false) }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu { SaveMenuItems(video: model.shareSummary) } label: { Label("Save", systemImage: "bookmark") }
                SharePlayButton(video: model.shareSummary)
                ShareLink(item: model.summary.watchURL) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
        .labelStyle(.titleAndIcon)
        #endif
        // Player keys also work while focus is elsewhere on the page (but not while typing).
        .onKeyPress(phases: .down) { press in model.playback?.handle(press) ?? .ignored }
        .onAppear { model.show() }
        .background(alignment: .top) { ambientGlow }
        .task(id: model.summary.id) { await model.load(context: context, autoplay: true) }
        .onDisappear { model.hide() }
        .onChange(of: model.playback?.finishedCount) { _, count in
            guard (count ?? 0) > 0, model.upNext != nil else { return }
            withAnimation(.smooth) { showUpNext = true }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: model.summary.id)
        .sensoryFeedback(.success, trigger: queue.revision)
    }

    /// Plays `video` on this same page (queue, autoplay, Play Now), like YouTube: no pile of pages.
    private func play(_ video: VideoSummary) {
        showUpNext = false
        model.playback?.stop()
        withAnimation(.smooth(duration: 0.35)) { model = WatchModel(summary: video) }
    }

    private var page: some View {
        GeometryReader { geo in
            ScrollView {
                if isTheatre {
                    // Theatre: the player spans the window; details and Up Next sit side by side below.
                    VStack(alignment: .leading, spacing: 24) {
                        player.frame(maxHeight: geo.size.height - 40)
                            .frame(maxWidth: .infinity)
                        HStack(alignment: .top, spacing: 40) {
                            infoColumn
                            relatedColumn.frame(width: 360)
                        }
                        .padding(.horizontal, Layout.pagePadding)
                    }
                    .padding(.vertical, 16)
                } else if geo.size.width > 1100 {
                    HStack(alignment: .top, spacing: 40) {
                        mainColumn
                        relatedColumn.frame(width: 352)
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
    }

    private var isTheatre: Bool {
        #if os(macOS)
        appState.theatreMode
        #else
        false
        #endif
    }

    #if os(macOS)
    private func toggleTheatre() {
        withAnimation(.smooth(duration: 0.35)) { appState.theatreMode.toggle() }
        WindowControl.setSidebarCollapsed(appState.theatreMode)
    }

    private func setFullScreen(_ on: Bool) {
        if on {
            withAnimation(.smooth(duration: 0.3)) { appState.playerFullScreen = true }
            WindowControl.setFullScreen(true)
        } else if WindowControl.isFullScreen {
            WindowControl.setFullScreen(false)  // the exit notification restores the page
        } else {
            withAnimation(.smooth(duration: 0.3)) { appState.playerFullScreen = false }
        }
    }
    #endif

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
            infoColumn
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var infoColumn: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text(model.title)
                    .font(.system(size: isCompact ? 19 : 24, weight: .bold))
                    .selectableText()
                channelRow
                #if os(iOS)
                actionPills
                #else
                shortcutHints
                #endif
                if let playback = model.playback { ChaptersRow(session: playback) }
                DescriptionBox(stats: model.stats, text: model.extras?.description ?? model.details?.description)
                if isCompact {
                    CommentsPreview(videoId: model.summary.id).id(model.summary.id)
                } else {
                    CommentsSection(videoId: model.summary.id).id(model.summary.id)
                }
            }
            .frame(maxWidth: Layout.readableWidth + 200, alignment: .leading)
            .padding(.horizontal, isCompact ? Layout.pagePadding : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var player: some View {
        ZStack {
            if let playback = model.playback {
                #if os(macOS)
                GlassPlayer(session: playback, channelName: model.author, cornerRadius: isTheatre ? 0 : 26,
                            isTheatre: isTheatre, onToggleTheatre: { toggleTheatre() }, onToggleFullScreen: { setFullScreen(true) })
                #else
                GlassPlayer(session: playback, channelName: model.author, cornerRadius: isCompact ? 0 : 26,
                            video: model.shareSummary, onClose: isCompact ? { dismiss() } : nil)
                #endif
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
        .overlay { upNextOverlay }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(.rect(cornerRadius: isCompact || isTheatre ? 0 : 26, style: .continuous))
        .shadow(color: .black.opacity(isCompact || isTheatre ? 0 : 0.5), radius: 40, y: 20)
    }

    /// The video's artwork, heavily blurred, glowing behind the player (content layer, not glass).
    /// It fades out downward so there's never an edge, and runs up under the title bar.
    private var ambientGlow: some View {
        AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(model.summary.id)/hqdefault.jpg")) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            Color.clear
        }
        .frame(height: 640)
        .blur(radius: 120)
        .opacity(0.35)
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.35),
                                     .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var channelRow: some View {
        HStack(spacing: 14) {
            if let channelId = model.channelId {
                NavigationLink(value: Route.channel(id: channelId, name: model.author)) {
                    HStack(spacing: 14) {
                        AvatarView(url: model.channelAvatar, name: model.author, size: isCompact ? 38 : 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.author).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                            if !model.channelMeta.isEmpty {
                                Text(isCompact ? (model.extras?.subscriberCount ?? "") : model.channelMeta)
                                    .font(.system(size: isCompact ? 12.5 : 13)).foregroundStyle(.secondary).lineLimit(1)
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

    #if os(iOS)
    /// Save, SharePlay and Share as pills under the channel (the iPhone page has no toolbar).
    private var actionPills: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Menu { SaveMenuItems(video: model.shareSummary) } label: { Label("Save", systemImage: "bookmark") }
                    .modifier(ActionPill())
                SharePlayButton(video: model.shareSummary).modifier(ActionPill())
                ShareLink(item: model.summary.watchURL) { Label("Share", systemImage: "square.and.arrow.up") }
                    .modifier(ActionPill())
            }
        }
        .scrollIndicators(.hidden)
    }
    #else
    /// A quiet reminder of the main player keys (all of them: ? or Playback › Keyboard Shortcuts).
    private var shortcutHints: some View {
        HStack(spacing: 8) {
            Text("Shortcuts")
            hint(["K"], "play")
            hint(["J", "L"], "10s")
            hint(["←", "→"], "5s")
            hint(["F"], "full screen")
            hint(["<", ">"], "speed")
            hint(["?"], "all")
        }
        .font(.system(size: 12.5))
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func hint(_ keys: [String], _ action: String) -> some View {
        HStack(spacing: 3) {
            ForEach(keys, id: \.self) { key in
                Text(key).font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(.white.opacity(0.12), in: .rect(cornerRadius: 6, style: .continuous))
                    .foregroundStyle(.white.opacity(0.85))
            }
            Text(action).padding(.leading, 2)
        }
    }
    #endif

    @ViewBuilder private var upNextOverlay: some View {
        if showUpNext, let next = model.upNext {
            UpNextOverlay(video: next, compact: isCompact, onPlay: { play(next) },
                          onCancel: { withAnimation(.smooth) { showUpNext = false } })
        }
    }

    private var relatedColumn: some View {
        @Bindable var queue = queue
        return VStack(alignment: .leading, spacing: 18) {
            if !queue.isEmpty {
                QueueSection(onPlay: play)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            HStack {
                Text("Up Next").font(.system(size: 19, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                #if os(macOS)
                Toggle("Autoplay", isOn: $queue.autoplay)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                #else
                // A small capsule on iPhone: a full-size switch would outweigh the heading.
                Button { queue.autoplay.toggle() } label: {
                    Label("Autoplay", systemImage: queue.autoplay ? "play.circle.fill" : "play.circle")
                        .contentTransition(.symbolEffect(.replace))
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(queue.autoplay ? Color.white : .secondary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(queue.autoplay ? AnyShapeStyle(Color.metubeRed.opacity(0.85)) : AnyShapeStyle(.white.opacity(0.1)),
                            in: .capsule)
                .buttonStyle(.plain)
                .sensoryFeedback(.selection, trigger: queue.autoplay)
                .accessibilityAddTraits(queue.autoplay ? .isSelected : [])
                #endif
            }
            if let related = model.extras?.related {
                ForEach(related) { RelatedRow(video: $0) }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .animation(.smooth, value: queue.revision)
    }
}

struct DescriptionBox: View {
    let stats: String
    let text: String?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !stats.isEmpty { Text(stats).font(.subheadline.weight(.semibold)) }
            if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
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
            HStack(alignment: .top, spacing: 14) {
                VideoThumbnail(video: video, cornerRadius: 14).frame(width: 168)
                VStack(alignment: .leading, spacing: 5) {
                    Text(video.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    Text(video.metadataLine).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(2)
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

#endif

#if os(iOS)
/// The iPhone watch page's action pills: 38 pt capsules on a quiet fill.
private struct ActionPill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .labelStyle(.titleAndIcon)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 15)
            .frame(height: 38)
            .background(.white.opacity(0.1), in: .capsule)
            .buttonStyle(.plain)
    }
}
#endif
