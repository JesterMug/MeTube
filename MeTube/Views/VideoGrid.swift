import SwiftData
import SwiftUI

/// Responsive grid of video cards. Cards push `Route.video` onto the enclosing NavigationStack.
struct VideoGrid: View {
    let videos: [VideoSummary]
    /// Called when the last card appears, to load another page.
    var onReachEnd: (() -> Void)? = nil
    /// The ones that stand out (nil: all of them).
    var lit: Set<String>? = nil

    @Environment(\.watchProgress) private var progress
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.gridMinimum(for: typeSize)), spacing: Layout.gridSpacing, alignment: .top)],
                  alignment: .leading, spacing: Layout.gridSpacing * 1.4) {
            ForEach(videos) { video in
                VideoCard(video: video, progress: progress[video.id])
                    .opacity(lit?.contains(video.id) == false ? 0.36 : 1)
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
    @Environment(\.showsVideoChannel) private var showsChannel
    #if os(iOS)
    @Environment(\.videoTransition) private var transition
    /// The card's words follow the text size chosen in Settings (to a point: the cards sit in rows).
    @ScaledMetric(relativeTo: .subheadline) private var textScale: CGFloat = 1
    private var wordScale: CGFloat { min(textScale, 1.45) }
    #endif
    #if os(tvOS)
    @FocusState private var focused: Bool
    #else
    @Environment(\.cardPlace) private var place
    private var isLead: Bool { place == .lead }
    #endif
    #if os(macOS)
    @State private var isOver = false
    #endif

    var body: some View {
        #if os(tvOS)
        card
        #else
        if place == .beside { row } else { card }
        #endif
    }

    #if !os(tvOS)
    /// Beside the big card: as tall as it's given, its picture filling that, its words next to it.
    private var row: some View {
        HStack(spacing: 14) {
            NavigationLink(value: Route.video(video)) {
                VideoThumbnail(video: video, progress: progress, cornerRadius: Corner.picture, maxPixels: 640)
                    #if os(iOS)
                    .zoomSource(id: video.id, in: NowPlaying.shared.model?.summary.id == video.id ? nil : transition)
                    #endif
                    .cardShadow(cornerRadius: Corner.picture)
                    .hoverLift()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .overlay(alignment: .topTrailing) {
                if isOver { WatchLaterButton(video: video).buttonStyle(QuickButtonStyle()).padding(7).transition(.opacity) }
            }
            .animation(.press, value: isOver)
            .onHover { isOver = $0 }
            #endif
            .layoutPriority(1)
            // (The words beside it open the same video, and say which it is.)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                NavigationLink(value: Route.video(video)) {
                    title.lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .speaksMarks(of: video)
                HStack(spacing: 8) {
                    if hasChannel { ChannelAvatarLink(video: video, size: 28) }
                    facts
                }
            }
            .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
            #if os(iOS)
            more
            #endif
        }
        .videoMenu(video)
    }
    #endif

    @ViewBuilder private var card: some View {
        #if os(tvOS)
        // tvOS: only the artwork is the focusable card; the text below rides along (system pattern).
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: Route.video(video)) { VideoThumbnail(video: video, progress: progress) }
                .buttonStyle(.card)
                .accessibilityLabel(video.spokenName)
                .speaksMarks(of: video)
                .focused($focused)
                .lightsRoom(.video(video.id))
                .videoMenu(video)
            captions
        }
        #elseif os(iOS)
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: Route.video(video)) {
                VideoThumbnail(video: video, progress: progress, cornerRadius: isLead ? Corner.panel : Corner.card, maxPixels: isLead ? 1280 : VideoThumbnail.fullWidth)
                    .zoomSource(id: video.id, in: NowPlaying.shared.model?.summary.id == video.id ? nil : transition)
                    .cardShadow(cornerRadius: isLead ? Corner.panel : Corner.card)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .videoMenu(video)
            // (The words below open the same video, and say which it is.)
            .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 12) {
                channelAvatar
                NavigationLink(value: Route.video(video)) {
                    HStack(alignment: .top, spacing: 12) {
                        captions
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .speaksMarks(of: video)
                more
            }
        }
        #else
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: Route.video(video)) {
                VideoThumbnail(video: video, progress: progress, cornerRadius: isLead ? Corner.panel : Corner.card, maxPixels: isLead ? 1280 : VideoThumbnail.fullWidth)
                    .cardShadow(cornerRadius: isLead ? Corner.panel : Corner.card)
                    .hoverLift()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Pointed at: Watch Later, on the picture. (Made only then: it looks up whether the video is saved.)
            .overlay(alignment: .topTrailing) {
                if isOver {
                    WatchLaterButton(video: video).buttonStyle(QuickButtonStyle()).padding(9).transition(.opacity)
                }
            }
            .animation(.press, value: isOver)
            .onHover { isOver = $0 }
            // (The words below open the same video, and say which it is.)
            .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 12) {
                channelAvatar
                NavigationLink(value: Route.video(video)) {
                    captions
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .speaksMarks(of: video)
            }
        }
        .videoMenu(video)
        #endif
    }

    #if os(iOS)
    private var more: some View {
        Menu {
            VideoContextMenu(video: video)
        } label: {
            Image(systemName: "ellipsis")
                .rotationEffect(.degrees(90))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                // (Drawn small at the card's corner, pressed anywhere in 44.)
                .contentShape(Rectangle().inset(by: -8))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("More actions")
    }
    #endif

    #if !os(tvOS)
    /// The channel's picture (a card on the channel's own page doesn't show one).
    @ViewBuilder private var channelAvatar: some View {
        if hasChannel { ChannelAvatarLink(video: video) }
    }
    #endif

    /// Videos listed on their own channel's page carry no channel; skip the avatar there.
    private var hasChannel: Bool {
        showsChannel && (video.channelId.flatMap { avatars[$0] } != nil || !(video.author ?? "").isEmpty)
    }

    private var captions: some View {
        VStack(alignment: .leading, spacing: 5) {
            #if os(tvOS)
            // Two lines at most, always the same height, so every card's picture is the same size; the
            // focused card's title slides along to show the rest.
            TVCardTitle(text: video.displayTitle, isFocused: focused)
            #else
            title.lineLimit(3)
            #endif
            facts
        }
    }

    #if !os(tvOS)
    private var title: some View {
        Text(video.displayTitle)
            #if os(iOS)
            .font(.system(size: 15.5 * wordScale, weight: .semibold))
            .lineSpacing(2.5)
            #elseif os(macOS)
            .font(isLead ? .title2.weight(.semibold) : .headline)
            #endif
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
    #endif

    /// Channel, then views and age: each on one line, never broken mid-phrase.
    private var facts: some View {
        VStack(alignment: .leading, spacing: 1) {
            if showsChannel, let author = video.author { Text(author).lineLimit(1) }
            let stats = [video.views, video.age].compactMap { $0 }.joined(separator: " · ")
            if !stats.isEmpty { Text(stats).lineLimit(1) }
        }
        #if os(iOS)
        .font(.system(size: 13 * wordScale))
        #elseif os(tvOS)
        .font(.caption)
        #else
        .font(.subheadline)
        #endif
        .foregroundStyle(.muted)
    }
}

#if os(tvOS)
/// A card's title on Apple TV: two lines, always taking two lines' height. When its card is focused and
/// the title doesn't fit, it becomes one line that slides along to its end and back (as Apple's TV
/// apps do), after a moment's pause so a quick pass over the cards doesn't set it going.
struct TVCardTitle: View {
    let text: String
    let isFocused: Bool
    var font: Font = .body.weight(.semibold)

    /// Whether two lines cut it short, and how far the one-line form runs past the box.
    @State private var cutShort = false
    @State private var overrun: CGFloat = 0
    @State private var offset: CGFloat = 0

    var body: some View {
        let sliding = isFocused && cutShort
        // The two lines' height, kept whatever is shown.
        Text(verbatim: "A\nA").font(font).lineLimit(2).hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                Text(text).font(font).lineLimit(2).multilineTextAlignment(.leading)
                    .opacity(sliding ? 0 : 1)
            }
            .overlay(alignment: .topLeading) {
                if sliding {
                    GeometryReader { box in
                        Text(text).font(font).lineLimit(1).fixedSize()
                            .offset(x: offset)
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { overrun = max(0, $0 - box.size.width) }
                    }
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.92),
                                                 .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
                    .transition(.opacity)
                }
            }
            // Measured once: the whole title, unwrapped, against what two lines hold.
            .background {
                ViewThatFits(in: .vertical) {
                    Text(text).font(font).fixedSize(horizontal: false, vertical: true).hidden()
                        .onAppear { cutShort = false }
                    Color.clear.onAppear { cutShort = true }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .animation(.easeInOut(duration: 0.25), value: sliding)
            .task(id: sliding) {
                offset = 0
                guard sliding else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1.2))
                    guard !Task.isCancelled, overrun > 0 else { continue }
                    let duration = Double(overrun) / 60  // 60 points a second: readable on a TV
                    withAnimation(.linear(duration: duration)) { offset = -overrun - 24 }
                    try? await Task.sleep(for: .seconds(duration + 1.6))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.3)) { offset = 0 }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }
}
#endif

#if os(macOS)
/// A small round button on a picture.
struct QuickButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(.black.opacity(0.55), in: .circle)
            .contentShape(.circle)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.pop, value: configuration.isPressed)
    }
}
#endif

/// How much of a video has been watched, on its picture.
struct ProgressLine: View {
    let progress: Double

    var body: some View {
        GeometryReader { space in
            Capsule().fill(.white.opacity(0.34))
            Capsule().fill(Color.metubeRed).frame(width: max(space.size.height, space.size.width * min(1, progress)))
        }
        .accessibilityHidden(true)
    }
}

/// The playlist a video was last played in, and plays in again when it's opened: said wherever a video is listed
/// as played before, with its place while that playlist is playing (see `PlayedLists`).
struct PlayingListNote: View {
    let videoId: String
    /// Only the playlist's name, where there isn't room for the place in it.
    var isShort = false
    private let queue = PlayQueue.shared

    var body: some View {
        if let note = queue.listNote(for: videoId) {
            HStack(spacing: 5) {
                Image(systemName: "list.and.film").imageScale(.small)
                Text(isShort ? queue.played.names[videoId] ?? note : note).lineLimit(1).monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Plays in \(note)")
        }
    }
}

struct VideoThumbnail: View {
    let video: VideoSummary
    var progress: Double? = nil
    var cornerRadius: CGFloat = Layout.thumbnailRadius
    var showsDuration = true
    /// The widest the picture is drawn, in pixels: small cards say so, and are decoded (and kept in
    /// memory) at that size rather than a full-width card's.
    var maxPixels = VideoThumbnail.fullWidth
    /// A still from the video near this point (0…1) instead of its thumbnail (Continue Watching).
    var stillAt: Double? = nil
    /// False where the picture stands for something else (a playlist's cover): that thing is named instead.
    var namesVideo = true

    #if os(tvOS)
    static let fullWidth = 1000
    #elseif os(iOS)
    /// A full-width card on iPhone, at 3×. On iPad, where they sit side by side at 2×, as wide as one gets there:
    /// about 385 points on most, 485 on the largest held upright.
    static let fullWidth: Int = {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return 1100 }
        let screen = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first?.screen.bounds.size
        return min(screen?.width ?? 1024, screen?.height ?? 1024) < 1000 ? 800 : 980
    }()
    #else
    static let fullWidth = 720
    #endif

    /// YouTube's 1280×720 thumbnail; the one the list gave (often 320×180) if a video has none.
    private var sharp: URL? { video.isShort == true ? nil : URL(string: "https://i.ytimg.com/vi/\(video.id)/hq720.jpg") }
    private var given: URL? { video.thumbnail.flatMap(URL.init(string:)) ?? sure }
    /// The size every video has: the last resort when the list's own address has stopped working.
    private var sure: URL? { URL(string: "https://i.ytimg.com/vi/\(video.id)/hqdefault.jpg") }

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                let original = RemoteImage(url: sharp ?? given, maxPixels: maxPixels, fallback: sharp == nil ? nil : given, lastResort: given == sure ? nil : sure) {
                    ThumbnailPlaceholder(name: video.author ?? video.title)
                }
                if let stillAt {
                    let still = HeroPicture.still(video.id, progress: stillAt)
                    // Only the still is drawn larger (to lose its bars), not the thumbnail under it.
                    original
                        .overlay {
                            RemoteImage(url: still.url, maxPixels: maxPixels, fallback: still.fallback, lastResort: still.lastResort) { Color.clear }
                                .scaleEffect(HeroPicture.stillZoom)
                        }
                        .clipped()
                } else if let better = DeArrow.shared.thumbnail(id: video.id) {
                    // DeArrow's frame when there is one (YouTube's shows until it has loaded).
                    RemoteImage(url: better, maxPixels: maxPixels) { original }
                        .transition(.opacity)
                } else {
                    original
                }
            }
            #if !os(tvOS)
            .overlay(alignment: .topTrailing) { DownloadedBadge(id: video.id) }
            #endif
            // Every card and row draws this, so here is where a video in a list is named to Siri.
            .onScreenItem(video: namesVideo ? video.id : "")
            // Found private or removed when it was opened: dimmed, and said so in the corner.
            .overlay(alignment: .topLeading) { UnavailableBadge(videoId: video.id, small: maxPixels < 300) }
            .overlay(alignment: .bottomTrailing) {
                if showsDuration, let duration = video.duration ?? DurationStore.shared.text(for: video.id) {
                    // A small picture (a list row's) gets a smaller badge, tucked into its corner.
                    let small = maxPixels < 300
                    Text(duration)
                        #if os(iOS)
                        .font(.system(size: small ? 10 : 12, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, small ? 5 : 8).padding(.vertical, small ? 1.5 : 3)
                        .background(.black.opacity(0.55), in: .rect(cornerRadius: small ? 6 : 9, style: .continuous))
                        #else
                        .font((small ? Font.caption2 : .caption).monospacedDigit().weight(.semibold))
                        .padding(.horizontal, small ? 4 : 7).padding(.vertical, small ? 1.5 : 3)
                        .background(.black.opacity(0.6), in: .capsule)
                        #endif
                        .foregroundStyle(.white)
                        .padding(small ? 4 : 10)
                        .padding(.bottom, (progress ?? 0) > 0.01 ? (small ? 2 : 4) : 0)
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
            #if os(macOS)
            .flightCard(video.id) {
                [sharp, given, sure].compactMap { $0 }.lazy.compactMap { ImageCache.shared.cached($0, maxPixels: maxPixels) }.first
            }
            #endif
            // Its length, if the list didn't give one: asked for once the card has stayed on screen a
            // moment, so scrolling quickly past a hundred cards asks about none of them.
            .task(id: video.id) {
                guard showsDuration, video.duration == nil else { return }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                DurationStore.shared.request(video.id)
            }
            .onDisappear { if video.duration == nil { DurationStore.shared.cancel(video.id) } }
    }
}

extension View {
    /// A video's menu. On iPhone and iPad, holding down also lifts a larger card that shows what the
    /// small one cuts short: the whole title, who made it, and (where there is one) why it's here.
    func videoMenu<Extra: View>(_ video: VideoSummary, note: String? = nil, @ViewBuilder extra: () -> Extra = { EmptyView() }) -> some View {
        #if os(iOS)
        contextMenu {
            extra()
            VideoContextMenu(video: video, note: note)
        } preview: {
            VideoPreviewCard(video: video, note: note)
        }
        #else
        contextMenu {
            extra()
            VideoContextMenu(video: video, note: note)
        }
        #endif
    }

    /// The same for a card that shares its row of a `List` with others. A list on the Mac opens the menu of the first thing in
    /// the row wherever in it was clicked, so there each card has an area of its own.
    func cardMenu<Extra: View>(_ video: VideoSummary, @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) -> some View {
        #if os(macOS)
        overlay {
            CardMenuArea(id: video.id) {
                extra()
                VideoContextMenu(video: video, isOnItsOwn: true)
            }
        }
        #else
        videoMenu(video, extra: extra)
        #endif
    }
}

#if os(macOS)
/// Opens a menu over what it covers, with a right-click or a Control-click. Every other click goes to what's under it.
struct CardMenuArea<Items: View>: NSViewRepresentable {
    let id: String
    @ViewBuilder let items: () -> Items

    func makeNSView(context: Context) -> CardMenuView { CardMenuView() }

    func updateNSView(_ view: CardMenuView, context: Context) {
        let environment = context.environment, items = items
        view.id = id
        view.makeMenu = { NSHostingMenu(rootView: items().environment(\.self, environment)) }
    }
}

final class CardMenuView: NSView {
    var id = ""
    var makeMenu: (() -> NSMenu)?
    /// (Kept: what's chosen is done after the menu has closed.)
    private var shown: NSMenu?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent,
              event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return nil }
        return super.hitTest(point)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        shown = makeMenu?()
        return shown
    }
}
#endif

#if os(iOS)
/// What lifts off the page when a video is held down: its picture, and everything about it in full.
struct VideoPreviewCard: View {
    let video: VideoSummary
    let note: String?
    /// How far in it's been watched (0...1), for one that's been started.
    var progress: Double?

    /// (No wider on iPad: there the system holds a lifted card to about this width, and a wider one
    /// loses its edges, the start of its title with them.)
    private static let width: CGFloat = 340

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.black
                .frame(width: Self.width, height: Self.width * 9 / 16)
                .overlay {
                    RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(video.id)/hq720.jpg"), maxPixels: 1080,
                                fallback: URL(string: thumbnailURL(for: video.id))) { Color.black }
                }
                .clipped()
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0 {
                        Rectangle().fill(.white.opacity(0.3)).frame(height: 4)
                            .overlay(alignment: .leading) { Rectangle().fill(Color.metubeRed).frame(width: Self.width * min(progress, 1)) }
                    }
                }
            VStack(alignment: .leading, spacing: 6) {
                if let note, !note.isEmpty {
                    Label(note, systemImage: "sparkles")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // (A saved video YouTube no longer gives a title for: deleted, or made private.)
                Text(video.displayTitle.isEmpty ? "Video Unavailable" : video.displayTitle)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                // (Feed videos arrive without a length; the one looked up for the card is used.)
                let details = [video.author, video.duration ?? DurationStore.shared.text(for: video.id)].compactMap { $0 }.filter { !$0.isEmpty }
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(width: Self.width, alignment: .leading)
        }
        .background(.background)
        .accessibilityElement(children: .combine)
    }
}
#endif

/// "More Like This" and "Less Like This": said to have been heard, and the record rebuilt.
@MainActor
enum TasteFeedback {
    /// What was said of a video last: more, less, or nothing.
    static func said(_ id: String) -> Bool? { TasteSignals.load(Profiles.currentId).said.last { $0.videoId == id }?.more }

    /// Said from a button that shows what was said: the same again takes it back.
    static func toggle(more: Bool, _ video: VideoSummary, was said: Bool?, appState: AppState?) -> Bool? {
        guard said == more else {
            say(more: more, video, appState: appState)
            return more
        }
        takeBack(video.id)
        appState?.announce(more ? "No Longer More Like This" : "No Longer Less Like This")
        return nil
    }

    /// As if nothing had been said of it.
    static func takeBack(_ videoId: String) {
        let profile = Profiles.currentId
        TasteSignals.unsay(videoId, profile: profile)
        Task { await GetToKnow.shared.rebuild(profile) }
    }

    static func say(more: Bool, _ video: VideoSummary, appState: AppState?) {
        TasteSignals.say(more: more, video)
        appState?.announce(more ? "You'll See More Like This" : "You'll See Less Like This")
        let profile = Profiles.currentId
        Task {
            #if !os(tvOS)
            if AppleIntelligence.isReady, VideoNotes.of(video.id) == nil, let note = await VideoNotes.read(video.id, title: video.title) {
                VideoNotes.add(note, for: video.id)
                VideoNotes.save()
            }
            #endif
            await GetToKnow.shared.rebuild(profile)
        }
    }
}

struct VideoContextMenu: View {
    let video: VideoSummary
    /// Why it was picked, for one that was.
    var note: String?
    /// Outside the page's own navigation, where a link does nothing (see `CardMenuArea`).
    var isOnItsOwn = false
    @Environment(AppState.self) private var appState

    var body: some View {
        let _ = SpeedLog.count("video menus built")
        // In a playlist or mix (its page on screen, or being played), opening a video plays the list from it: this
        // plays it by itself.
        let plays = PlayQueue.shared.opensWithList(video.id) || PlayQueue.shared.isInList(video.id) || (video.asPlayed == true && PlayQueue.shared.listNote(for: video.id) != nil)
        if plays {
            Button("Play Just This", systemImage: "play") {
                PlayQueue.shared.openAlone(video.id, playing: NowPlaying.shared.model?.summary.id)
                DeepLinkRouter.shared.open(.video(id: video.id, title: video.title))
            }
        }
        // Next and the queue only mean something while a video is playing or paused.
        if NowPlaying.shared.model != nil {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { PlayQueue.shared.playNext(video); appState.announce("Plays Next") }
            Button(PlayQueue.shared.contains(video.id) ? "In Queue" : "Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") {
                PlayQueue.shared.add(video)
                appState.announce("Added to Queue")
            }
            .disabled(PlayQueue.shared.contains(video.id))
        }
        // (With nothing over it, it would double the line under what the page adds of its own.)
        if plays || NowPlaying.shared.model != nil { Divider() }
        LikeMenuItem(video: video)
        SaveMenuItems(video: video)
        #if !os(tvOS)
        DownloadMenuItems(video: video)
        #endif
        if TasteProfile.isEnabled {
            Divider()
            Button("More Like This", systemImage: "plus.circle") { TasteFeedback.say(more: true, video, appState: appState) }
            Button("Less Like This", systemImage: "minus.circle") { TasteFeedback.say(more: false, video, appState: appState) }
            // Only for what was picked: what's simply new, saved or searched for needs no reason.
            if let note {
                Button("Why This?", systemImage: "questionmark.circle") {
                    appState.whyThis = WhyThis(video: video, note: note, others: TasteProfile.current().reasons(for: video))
                }
            }
        }
        Divider()
        if let channelId = video.channelId {
            if isOnItsOwn {
                Button("Go to Channel", systemImage: "person.crop.square") { DeepLinkRouter.shared.open(.channel(id: channelId, name: video.author)) }
            } else {
                NavigationLink(value: Route.channel(id: channelId, name: video.author)) {
                    Label("Go to Channel", systemImage: "person.crop.square")
                }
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

/// Unsubscribe, in the menu of a channel wherever it's listed. (Also the only way to let go of one YouTube has taken down,
/// whose page has nothing on it.)
struct UnsubscribeButton: View {
    let channelId: String
    let name: String
    let avatarURL: String?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState

    init(channelId: String, name: String, avatarURL: String?) {
        (self.channelId, self.name, self.avatarURL) = (channelId, name, avatarURL)
    }

    init(_ sub: Subscription) { self.init(channelId: sub.channelId, name: sub.name, avatarURL: sub.avatarURL) }

    var body: some View {
        Button("Unsubscribe", systemImage: "person.badge.minus", role: .destructive) {
            guard let before = context.subscription(for: channelId) else { return }
            // (Copies: by the time of an Undo the subscription itself is gone.)
            let (context, id, name, avatar, since, origin) = (context, channelId, name, avatarURL, before.subscribedAt, before.origin)
            withAnimation(.soft) { context.toggleSubscription(channelId: id, name: name, avatarURL: avatar) }
            appState.announce("Unsubscribed from \(name)") {
                // (As it was followed before, not as a channel found today.)
                withAnimation(.soft) { LibraryActions.followAgain(channelId: id, name: name, avatarURL: avatar, since: since, origin: origin, in: context) }
            }
        }
    }
}

/// A channel's page with nothing to show: try again, and Unsubscribe while it's followed.
struct LostChannelActions: View {
    let isGone: Bool
    let retry: () -> Void
    @Query private var matches: [Subscription]

    init(channelId: String, isGone: Bool, retry: @escaping () -> Void) {
        self.isGone = isGone
        self.retry = retry
        let profile = Profiles.currentId
        _matches = Query(filter: #Predicate<Subscription> { $0.channelId == channelId && $0.profileId == profile })
    }

    var body: some View {
        // (Taken down, it won't come back by asking: what's left to do leads.)
        Group {
            if let sub = matches.first, isGone { UnsubscribeButton(sub).labelStyle(.titleOnly).actionButtonStyle(prominent: .metubeRed) }
            Button("Try Again", action: retry).actionButtonStyle(prominent: isGone && !matches.isEmpty ? nil : .metubeRed)
            if let sub = matches.first, !isGone { UnsubscribeButton(sub).labelStyle(.titleOnly).actionButtonStyle() }
        }
        #if !os(tvOS)
        .buttonBorderShape(.capsule)
        #endif
        #if os(macOS)
        .controlSize(.extraLarge)
        #elseif os(iOS)
        .controlSize(.large)
        #endif
    }

    /// YouTube says there's no such channel any more, rather than that it couldn't be reached.
    static func isGone(_ message: String) -> Bool {
        message.range(of: "terminated|does not exist|doesn.t exist|no longer available|has been (removed|closed|deleted)", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// The one prominent action on channel and watch pages. Not subscribed: a red "Subscribe" (HIG: one
/// primary action, tinted for focus). Subscribed: "🔔 Subscribed ⌄" in regular glass: the
/// bell says whether new videos are announced, and the menu turns that on or off, or unsubscribes.
struct SubscribeButton: View {
    let channelId: String
    let name: String
    let avatarURL: String?
    /// The page's ink rather than the accent (the watch page, where the video leads).
    private var isPlain = false

    @Environment(\.modelContext) private var context
    @Query private var matches: [Subscription]
    #if !os(tvOS)
    @Query private var settings: [ChannelSettings]
    @AppStorage private var allChannels: Bool
    @State private var notificationsDenied = false
    #endif

    init(channelId: String, name: String, avatarURL: String?, isPlain: Bool = false) {
        self.isPlain = isPlain
        self.channelId = channelId
        self.name = name
        self.avatarURL = avatarURL
        let profile = Profiles.currentId
        _matches = Query(filter: #Predicate<Subscription> { $0.channelId == channelId && $0.profileId == profile })
        #if !os(tvOS)
        _settings = Query(filter: #Predicate<ChannelSettings> { $0.channelId == channelId && $0.profileId == profile })
        _allChannels = AppStorage(wrappedValue: false, UploadNotifier.allChannelsKeyForProfile)
        #endif
    }

    private var isSubscribed: Bool { !matches.isEmpty }

    var body: some View {
        Group {
            #if os(tvOS)
            Button(action: toggleSubscription) {
                Label(isSubscribed ? "Subscribed" : "Subscribe", systemImage: isSubscribed ? "checkmark" : "plus")
            }
            .actionButtonStyle(prominent: isSubscribed ? nil : .metubeRed)
            #else
            // (One piece of glass changing, not one swapped for another.)
            GlassEffectContainer {
                if isSubscribed { subscribedMenu } else { subscribeButton }
            }
            #endif
        }
        .animation(.morph, value: isSubscribed)
        .feels(.done, trigger: isSubscribed) { _, now in now }
    }

    private func toggleSubscription() {
        withAnimation(.morph) {
            context.toggleSubscription(channelId: channelId, name: name, avatarURL: avatarURL)
        }
    }

    #if !os(tvOS)
    @Namespace private var glassSpace
    /// The words follow the text size chosen in Settings, to a point: the channel's name is beside them.
    @ScaledMetric(relativeTo: .footnote) private var textScale: CGFloat = 1
    private var pillScale: CGFloat { max(1, min(textScale, 1.3)) }
    @State private var urgent = false
    private var notifies: Bool { allChannels || settings.first?.notifies == true }

    private var subscribeButton: some View {
        Button(action: toggleSubscription) {
            if isPlain {
                pill { Text("Subscribe") }
                    .foregroundStyle(.background)
                    .background(.primary, in: .capsule)
            } else {
                pill {
                    Image(systemName: "plus")
                    Text("Subscribe")
                }
                .foregroundStyle(.white)
                .glassCapsule(tint: Color.accentFill)
                .glassEffectID("subscribe", in: glassSpace)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Subscribe to \(name)")
    }

    private var subscribedMenu: some View {
        Menu {
            if allChannels {
                Text("Notifying for all subscriptions")
            } else {
                Toggle("Notifications", systemImage: "bell",
                       isOn: Binding(get: { notifies }, set: { setNotifies($0) }))
            }
            if notifies {
                Toggle("Time Sensitive", systemImage: "clock.badge.exclamationmark",
                       isOn: Binding(get: { urgent }, set: { on in
                           UploadNotifier.setUrgent(on, channelId)
                           urgent = on
                       }))
            }
            Divider()
            Button("Unsubscribe", systemImage: "person.badge.minus", role: .destructive, action: toggleSubscription)
        } label: {
            pill {
                Image(systemName: notifies ? "bell.fill" : "bell")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.wiggle, value: notifies)
                Text("Subscribed")
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .glassCapsule(tint: nil)
            .glassEffectID("subscribe", in: glassSpace)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Subscribed to \(name)")
        .task(id: channelId) { urgent = UploadNotifier.isUrgent(channelId) }
        .accessibilityValue(notifies ? "Notifications on" : "Notifications off")
        .feels(.tick, trigger: notifies)
        .alert("Notifications Are Off", isPresented: $notificationsDenied) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Allow notifications for KoTube in \(AppleIntelligence.settingsName) to hear about new videos.")
        }
    }

    /// The capsule both states share, so changing state reads as the same piece of glass changing.
    private func pill<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
            .font(.system(size: 14.5 * pillScale, weight: .semibold))
            .noSquish()
            .padding(.horizontal, isPlain ? 20 : 16)
            .frame(height: (isPlain ? 44 : 38) * pillScale)
            .contentShape(Capsule())
    }

    /// Notifications for this channel; asks for permission the first time.
    private func setNotifies(_ on: Bool) {
        Task {
            if on {
                guard await UploadNotifier.shared.requestPermission() else {
                    notificationsDenied = true
                    return
                }
            }
            // Every copy (two devices can each have made one before iCloud folds them together): the
            // fold keeps a bell rung on either, so one left on would ring it again.
            if settings.isEmpty {
                let new = ChannelSettings(channelId: channelId)
                new.notifies = on
                context.insert(new)
            }
            for record in settings { record.notifies = on }
            context.saveOrLog()
            if on {
                UploadNotifier.shared.startWatching(channelId)
                #if os(iOS)
                UploadNotifier.shared.scheduleBackgroundCheck()
                #endif
            }
        }
    }
    #endif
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

/// Shorts as tall cards: vertical artwork, title over a quiet line of views.
struct ShortsGrid: View {
    let videos: [VideoSummary]
    var onReachEnd: (() -> Void)? = nil

    #if os(tvOS)
    private static let minimum: CGFloat = 240
    @Environment(\.dynamicTypeSize) private var typeSize
    private var narrowest: CGFloat { typeSize.isAccessibilitySize ? 360 : Self.minimum }
    #elseif os(iOS)
    private static let minimum: CGFloat = 150
    private var narrowest: CGFloat { Self.minimum }
    #else
    private static let minimum: CGFloat = 170
    private var narrowest: CGFloat { Self.minimum }
    #endif

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: narrowest), spacing: Layout.gridSpacing * 0.6, alignment: .top)],
                  alignment: .leading, spacing: Layout.gridSpacing) {
            ForEach(videos) { video in
                ShortCard(video: video)
                    .onAppear { if video.id == videos.last?.id { onReachEnd?() } }
            }
        }
    }
}

struct ShortCard: View {
    let video: VideoSummary

    var body: some View {
        NavigationLink(value: Route.video(video)) {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear
                    .aspectRatio(9.0 / 16.0, contentMode: .fit)
                    .overlay {
                        RemoteImage(url: video.thumbnail.flatMap(URL.init(string:)), maxPixels: 500) {
                            Rectangle().fill(.quaternary)
                        }
                        .scaledToFill()
                    }
                    .clipShape(.rect(cornerRadius: Layout.thumbnailRadius * 0.8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(video.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let views = video.views { Text(views).font(.caption).foregroundStyle(.muted).lineLimit(1) }
                }
            }
            .contentShape(Rectangle())
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        .hoverLift()
        #endif
        .videoMenu(video)
    }
}

#if !os(tvOS)
/// A video's channel picture, wherever a video is listed: it opens the channel, never the video
/// (a picture of a person is a way to them). Only a picture when the channel isn't known.
struct ChannelAvatarLink: View {
    let video: VideoSummary
    var size: CGFloat = 36
    @Environment(\.channelAvatars) private var avatars

    var body: some View {
        let avatar = AvatarView(url: video.channelId.flatMap { avatars[$0] }, name: video.author ?? "", size: size)
        if let channelId = video.channelId, !channelId.isEmpty {
            NavigationLink(value: Route.channel(id: channelId, name: video.author)) { avatar.contentShape(Circle()) }
                .buttonStyle(.plain)
                .accessibilityLabel(video.author.map { "\($0)'s channel" } ?? "Channel")
                .help(video.author.map { "Go to \($0)" } ?? "Go to channel")
        } else {
            avatar
        }
    }
}
#endif

/// Over a video's picture once it was found private or removed (see `UnavailableVideos`).
private struct UnavailableBadge: View {
    let videoId: String
    let small: Bool

    var body: some View {
        if let label = UnavailableVideos.shared.label(for: videoId) {
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.5)
                // Symbol and word side by side, as written (a Label can drop its word in a list row).
                HStack(spacing: 4) {
                    Image(systemName: label == "Private" ? "lock.fill" : "video.slash.fill")
                    Text(label).lineLimit(1)
                }
                #if os(tvOS)
                .font(.caption2.weight(.semibold))
                #else
                .font(.system(size: small ? 10 : 12, weight: .semibold))
                #endif
                .foregroundStyle(.white)
                .fixedSize()
                .accessibilityElement(children: .combine)
                    .padding(.horizontal, small ? 6 : 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.6), in: .capsule)
                    .padding(small ? 4 : 8)
            }
            .allowsHitTesting(false)
        }
    }
}

/// At the foot of a list whose next page didn't arrive.
struct MoreFailedNote: View {
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Label("Couldn't load more.", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.muted)
            Button("Try Again", action: retry).actionButtonStyle()
        }
        .frame(maxWidth: .infinity)
    }
}

extension VideoSummary {
    /// What a picture alone can't tell VoiceOver: the title and the channel. (`speaksMarks` has the rest.)
    @MainActor var spokenName: String { [displayTitle, author].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") }
}

/// What's drawn on a video's picture, for VoiceOver: its length, whether it can still be watched, and its
/// download. Worked out only while VoiceOver is on.
private struct SpokenMarks: ViewModifier {
    let video: VideoSummary
    @Environment(\.accessibilityVoiceOverEnabled) private var isOn

    func body(content: Content) -> some View {
        content.accessibilityValue(isOn ? words : "")
    }

    private var words: String {
        var parts = [UnavailableVideos.shared.label(for: video.id), video.duration ?? DurationStore.shared.text(for: video.id)]
        #if !os(tvOS)
        switch DownloadManager.shared.mark(for: video.id).state {
        case .queued?: parts.append("Waiting to download")
        case .preparing?, .downloading?: parts.append("Downloading")
        case .paused?: parts.append("Download paused")
        case .finished?: parts.append("Downloaded")
        default: break
        }
        #endif
        return parts.compactMap { $0 }.joined(separator: ", ")
    }
}

extension View {
    func speaksMarks(of video: VideoSummary) -> some View { modifier(SpokenMarks(video: video)) }
}
