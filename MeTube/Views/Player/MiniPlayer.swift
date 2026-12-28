#if !os(tvOS)
import AVKit
import SwiftUI

/// Names and timings shared by the mini player's pieces: the player bar (the tab bar's accessory),
/// the floating video over the page (iPhone and iPad), and the Mac's bar.
enum MiniPlayer {
    /// The floating video's name as a zoom source (see `zoomSource`): the video page zooms out of it,
    /// and closing the page zooms back into it.
    static let zoomID = "now-playing"
    /// The tab bar collapsing or opening out, and the floating video moving with it.
    static var barChange: Animation { .soft }
}

/// Mac: the mini player as a floating glass bar, with time, volume, Open and close.
#if os(macOS)
struct MacMiniPlayerBar: View {
    let onOpen: () -> Void
    private let nowPlaying = NowPlaying.shared

    var body: some View {
        if let model = nowPlaying.model {
            let video = model.miniTransport
            HStack(spacing: 14) {
                Group {
                    if let embedded = model.embedded {
                        EmbeddedTileVideo(playback: embedded)
                    } else if let session = model.playback {
                        MiniVideo(session: session)
                    } else {
                        MiniLoading(videoId: model.summary.id, failed: model.problem != nil)
                    }
                }
                .frame(width: 142, height: 80)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { VideoFlight.current?.small = $0 }
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title).font(.body.weight(.semibold)).lineLimit(1)
                    Text(model.problem?.title ?? model.author).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: 360, alignment: .leading)
                if let video {
                    barButton(video.playSymbol, video.playLabel) { video.togglePlayPause() }
                } else if model.problem?.canRetry == true {
                    barButton("arrow.clockwise", "Try again") { nowPlaying.tryAgain() }
                }
                if model.upNext != nil {
                    barButton("forward.fill", "Next video") { nowPlaying.playNext() }
                }
                Group {
                    if let embedded = model.embedded {
                        EmbeddedTimeLabel(playback: embedded).foregroundStyle(.secondary)
                    } else if let session = model.playback {
                        if session.isLive {
                            Text("LIVE").font(.caption.weight(.heavy)).foregroundStyle(Color.metubeRed)
                        } else {
                            MiniTime(session: session)
                        }
                    }
                }
                .fixedSize()
                Spacer(minLength: 8)
                if let session = model.embedded as (any PlayerVolume)? ?? model.playback { VolumeControl(session: session, side: 34, symbolSize: 15) }
                // (A symbol button as the others on the bar: one size and one style along it.)
                barButton("arrow.up.left.and.arrow.down.right", "Back to the video", action: onOpen)
                barButton("xmark", "Stop") { nowPlaying.stop() }
            }
            .padding(.trailing, 12)
            .frame(height: 80)
            .clipShape(.rect(cornerRadius: Corner.card, style: .continuous))
            .overlay(alignment: .bottom) {
                Group {
                    if let embedded = model.embedded {
                        EmbeddedLine(playback: embedded)
                    } else if let session = model.playback {
                        PlaybackLine(session: session)
                    }
                }
                .padding(.horizontal, 18)
            }
            .glassEffect(.regular, in: .rect(cornerRadius: Corner.card, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onOpen)
            .padding(16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func barButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .accessibilityLabel(label)
        .help(label)
    }
}
#endif

extension View {
    /// Runs `reset` when a drag stops without ending: the system took the touch over, and the gesture's
    /// own `onEnded` is never called. `touching` is the drag's `GestureState`, which is always put back.
    /// `reset` runs a moment after, so that a drag that did end has had its say (it has nothing left to undo).
    func onInterruptedDrag(_ touching: Bool, reset: @escaping @MainActor () -> Void) -> some View {
        modifier(InterruptedDrag(touching: touching, reset: reset))
    }
}

private struct InterruptedDrag: ViewModifier {
    let touching: Bool
    let reset: @MainActor () -> Void
    @State private var wait: Task<Void, Never>?

    func body(content: Content) -> some View {
        content.onChange(of: touching) { _, on in
            wait?.cancel()
            guard !on else { return }
            wait = Task {
                try? await Task.sleep(for: .milliseconds(60))
                if !Task.isCancelled { reset() }
            }
        }
    }
}

/// A small live view of the player: a second layer on the same AVPlayer, with its own Picture in
/// Picture, so going home with a video minimised carries on in PiP, and expanding PiP comes back.
/// The thin red line of how far the video has got, on its own so the player's four ticks a second
/// redraw just the line, not the mini player around it.
struct PlaybackLine: View {
    let session: PlaybackSession

    var body: some View {
        let fraction = session.isLive ? 1 : min(max(session.time / max(session.duration ?? 1, 1), 0), 1)
        Capsule().fill(Color.metubeRed)
            .frame(height: 2)
            .scaleEffect(x: fraction, anchor: .leading)
            .frame(height: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The bar's clock, on its own so each tick of it redraws nothing else in the bar.
private struct MiniTime: View {
    let session: PlaybackSession

    var body: some View {
        Text("\(formatDuration(Int(session.time))) / \(formatDuration(Int(session.duration ?? 0)))")
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

/// In the picture's place while the next video loads: its artwork.
struct MiniLoading: View {
    let videoId: String
    var failed = false

    var body: some View {
        Color.black
            .overlay {
                RemoteImage(url: URL(string: thumbnailURL(for: videoId)), maxPixels: 320, trimsBars: true) { Color.black }
                    .scaledToFill()
                    .opacity(failed ? 0.4 : 0.7)
            }
            .overlay {
                if failed {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.white)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

struct MiniVideo: View {
    let session: PlaybackSession
    @State private var slot = PictureSlot(.mini)

    private var host: PlayerLayerHost { session.pictureHost }
    private var showsPicture: Bool { host.hasPicture && !session.isAudioOnly && !session.hasEnded }

    var body: some View {
        VideoSurface(host: host, slot: slot, rank: .mini)
            .opacity(showsPicture ? 1 : 0)
            .background {
                // Audio only, ended, not drawn yet, or the picture shown elsewhere (the video page over
                // this): the artwork. Coming into focus as the picture goes and leaving as its first
                // frame shows. A picture handed back from a page is there at once, with no fade.
                ZStack {
                    Color.black
                    // The video page over this has the picture: a recent frame of it (what the page
                    // closes into), not the artwork.
                    if showsPicture, !host.shows(in: slot), let still = host.still {
                        Image(decorative: still, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else if !showsPicture || !host.shows(in: slot) {
                        RemoteImage(url: URL(string: thumbnailURL(for: session.videoId)), maxPixels: 320, trimsBars: true) { Color.black }
                            .scaledToFill()
                            .transition(.softFocus)
                    }
                }
            }
            .clipped()
            .animation(.press, value: showsPicture)
    }
}
#if os(iOS)
extension WatchModel {
    /// Collapsed, the video floats over the page in its own window. Not for a song (the player bar
    /// is enough) or sound alone (there's no picture).
    /// While the next one loads, as the one before it did.
    var floatsVideo: Bool {
        guard hasPlayer else { return problem == nil && NowPlaying.shared.model === self && NowPlaying.shared.carriesOn && NowPlaying.shared.keepsFloating }
        return embedded != nil || (playback.map { !$0.isAudioOnly } == true && !isMusic)
    }
}

/// The player bar: the tab bar's own accessory, above the tabs, and between them once the tab bar
/// collapses as a page is scrolled down. What's playing and its controls. The picture is in the
/// floating video above it (see `FloatingVideo`).
struct MiniPlayerAccessory: View {
    let onOpen: () -> Void
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.videoTransition) private var transition
    private let nowPlaying = NowPlaying.shared

    private var isInline: Bool { placement == .inline }

    var body: some View {
        Group {
            if let model = nowPlaying.model {
                bar(model, model.miniTransport)
                    // With no floating video (a song, or sound only), the video page zooms out of the bar instead.
                    .zoomSource(id: MiniPlayer.zoomID, in: model.floatsVideo ? nil : transition)
            }
        }
        // The floating video follows the bar down into the tab bar and back up.
        .onChange(of: placement, initial: true) { _, new in
            let collapsed = new == .inline
            if nowPlaying.tabBarCollapsed != collapsed {
                withAnimation(MiniPlayer.barChange) { nowPlaying.tabBarCollapsed = collapsed }
            }
        }
    }

    /// `session` is nil while the next video loads, and when it can't play.
    private func bar(_ model: WatchModel, _ session: (any VideoTransport)?) -> some View {
        HStack(spacing: 10) {
            // (Between the tabs too: coming in as the bar opened, it was there before the title had moved
            // out of its way, one over the other.)
            RemoteImage(url: URL(string: thumbnailURL(for: model.summary.id)), maxPixels: 120, trimsBars: true) { Color.secondary.opacity(0.2) }
                .scaledToFill()
                .frame(width: 32, height: 32)
                .clipShape(.rect(cornerRadius: Corner.small, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.title).font(.footnote.weight(.semibold)).lineLimit(1)
                if let line = model.problem?.title ?? (model.author.isEmpty ? nil : model.author) {
                    Text(line).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            // (The bar is the system's height, whatever the text size.)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let session {
                control(session.playSymbol, size: 17, label: session.playLabel) { session.togglePlayPause() }
                    .contentTransition(.symbolEffect(.replace))
            } else if let problem = model.problem {
                if problem.canRetry { control("arrow.clockwise", size: 16, label: "Try Again") { nowPlaying.tryAgain() } }
            } else {
                ProgressView().frame(width: 44, height: 44).accessibilityLabel("Loading")
            }
            if !isInline {
                if model.upNext != nil {
                    control("forward.fill", size: 17, label: "Next video") { nowPlaying.playNext() }
                }
                // Stops the video, and the bar and the floating video go.
                control("xmark", size: 13, label: "Close") { withAnimation(.soft) { nowPlaying.stop() } }
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .contextMenu { NowPlayingMenu(model: model, onOpen: onOpen) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now playing: \(model.title)")
        .accessibilityAction(named: "Open Video", onOpen)
        .feels(.tap, trigger: session?.isPlaying)
    }

    private func control(_ symbol: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .accessibilityLabel(label)
    }
}

/// Open, Next, Leave Playlist and Stop: the player bar's and the floating video's menu.
private struct NowPlayingMenu: View {
    let model: WatchModel
    let onOpen: () -> Void
    @Environment(AppState.self) private var appState

    var body: some View {
        Button("Open Video", systemImage: "arrow.up.left.and.arrow.down.right", action: onOpen)
        if model.upNext != nil {
            Button("Play Next Video", systemImage: "forward.fill") { NowPlaying.shared.playNext() }
        }
        if let list = PlayQueue.shared.list {
            Button("Leave “\(list.name)”", systemImage: "list.and.film") {
                PlayQueue.shared.leaveList(playing: model.summary.id)
                appState.announce("Left “\(list.name)”")
            }
        }
        Button("Stop", systemImage: "xmark", role: .destructive) { NowPlaying.shared.stop() }
    }
}

/// The playing video, floating over the page in the corner you choose: drag it to another and it
/// stays there. Just above the player bar at the bottom (and down with it as the tab bar collapses),
/// or under the navigation bar at the top. Tap to open the video. Its own layer on the player, so
/// leaving the app turns it into Picture in Picture.
struct FloatingVideo: View {
    let onOpen: () -> Void
    private let nowPlaying = NowPlaying.shared
    @AppStorage(Self.cornerKey) private var corner = Corner.bottomTrailing
    /// Where the tile's middle is while a finger moves it, and as it settles (nil: in its corner).
    @State private var dragged: CGPoint?
    @GestureState private var touching = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.videoTransition) private var transition

    enum Corner: String, CaseIterable, Identifiable {
        case topLeading, topTrailing, bottomLeading, bottomTrailing
        var id: Self { self }
        init(top: Bool, leading: Bool) {
            self = top ? (leading ? .topLeading : .topTrailing) : (leading ? .bottomLeading : .bottomTrailing)
        }
        var isTop: Bool { self == .topLeading || self == .topTrailing }
        var isLeading: Bool { self == .topLeading || self == .bottomLeading }
        var alignment: Alignment { isTop ? (isLeading ? .topLeading : .topTrailing) : (isLeading ? .bottomLeading : .bottomTrailing) }
        var name: String { (isTop ? "Top " : "Bottom ") + (isLeading ? "Left" : "Right") }
    }

    static let cornerKey = "floatingVideo.corner"
    static func size(compact: Bool) -> CGSize { compact ? CGSize(width: 184, height: 103.5) : CGSize(width: 320, height: 180) }
    private var width: CGFloat { Self.size(compact: sizeClass != .regular).width }
    private var height: CGFloat { Self.size(compact: sizeClass != .regular).height }
    private static let radius: CGFloat = 16
    /// In line with the player bar's ends, and just above it.
    private static let side: CGFloat = 20
    private static let gap: CGFloat = 12
    /// Clear of the navigation bar's buttons, in a top corner.
    private static let topClearance: CGFloat = 60

    var body: some View {
        if let model = nowPlaying.model, model.floatsVideo {
            GeometryReader { area in
                // One position, followed by the finger and then sprung to a corner: a flick carries
                // its speed into the settling, and nothing jumps as the corner changes.
                tile(model)
                    .frame(width: width, height: height)
                    .position(dragged ?? point(of: corner, in: area.size))
                    .simultaneousGesture(move(in: area.size))
                    // A drag the system took over (a notification pulled down, the app switcher) says
                    // nothing of ending: it settles where it was, not left in the middle of the page.
                    .onInterruptedDrag(touching) { if dragged != nil { settle(at: corner) } }
            }
            .padding(.top, Self.topClearance)
            .padding(.horizontal, Self.side)
            .padding(.bottom, Self.gap)
            .transition(.scale(scale: 0.8).combined(with: .opacity))
        }
    }

    private func tile(_ model: WatchModel) -> some View {
        ZStack(alignment: .bottom) {
            if let embedded = model.embedded {
                EmbeddedTileVideo(playback: embedded)
                EmbeddedLine(playback: embedded)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            } else if let session = model.playback {
                MiniVideo(session: session)
                PlaybackLine(session: session)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            } else {
                MiniLoading(videoId: model.summary.id)
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: Self.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
        }
        // (A plain shape's shadow: the picture's own was worked out again for every frame.)
        .background {
            RoundedRectangle(cornerRadius: Self.radius, style: .continuous).fill(.black)
                .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        }
        .zoomSource(id: MiniPlayer.zoomID, in: transition)
        .contentShape(.rect(cornerRadius: Self.radius, style: .continuous))
        .onTapGesture(perform: onOpen)
        .contextMenu { NowPlayingMenu(model: model, onOpen: onOpen) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Video: \(model.title)")
        .accessibilityHint("Opens the video. Drag it to move it to another corner.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .accessibilityActions {
            ForEach(Corner.allCases.filter { $0 != corner }) { place in
                Button("Move to \(place.name)") { settle(at: place) }
            }
        }
        .feels(.tick, trigger: corner)
    }

    /// The tile's middle when it's in a corner.
    private func point(of place: Corner, in area: CGSize) -> CGPoint {
        CGPoint(x: place.isLeading ? width / 2 : area.width - width / 2,
                y: place.isTop ? height / 2 : area.height - height / 2)
    }

    /// Follows the finger, then settles in the corner nearest where a flick would have carried it,
    /// moving off at the flick's own speed.
    private func move(in area: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($touching) { _, on, _ in on = true }
            .onChanged { value in
                let start = point(of: corner, in: area)
                var moved = Transaction()
                moved.disablesAnimations = true
                withTransaction(moved) {
                    dragged = CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height)
                }
            }
            .onEnded { value in
                let start = point(of: corner, in: area)
                let thrown = CGPoint(x: start.x + value.predictedEndTranslation.width, y: start.y + value.predictedEndTranslation.height)
                let place = Corner(top: thrown.y < area.height / 2, leading: thrown.x < area.width / 2)
                // The flick's speed toward the corner, as a share of the way still to go per second.
                let now = dragged ?? start, to = point(of: place, in: area)
                let gap = CGVector(dx: to.x - now.x, dy: to.y - now.y)
                let distance = max(hypot(gap.dx, gap.dy), 1)
                let speed = (value.velocity.width * gap.dx + value.velocity.height * gap.dy) / distance
                settle(at: place, speed: max(0, speed / distance))
            }
    }

    private func settle(at place: Corner, speed: Double = 0) {
        let animation: Animation = reduceMotion
            ? .easeOut(duration: 0.2)
            : .interpolatingSpring(duration: 0.45, bounce: 0.12, initialVelocity: speed)
        withAnimation(animation) {
            corner = place
            dragged = nil
        }
    }
}

extension View {
    /// The floating video over a tab's pages (iPhone and iPad), while a video is playing and no watch
    /// page is showing.
    func floatingVideo(open: @escaping () -> Void) -> some View {
        overlay { FloatingVideoPlace(open: open) }
    }
}

/// (A view of its own: the tab bar closes up as a page is scrolled, and following that redrew every tab.)
private struct FloatingVideoPlace: View {
    let open: () -> Void

    var body: some View {
        // The animations stay on the floating video: on the whole page they also caught the
        // status bar coming back as a video page closed, and the page's title was left under it.
        ZStack {
            if NowPlaying.shared.showsMiniPlayer {
                FloatingVideo(onOpen: open)
            }
        }
        .animation(.soft, value: NowPlaying.shared.showsMiniPlayer)
        .animation(MiniPlayer.barChange, value: NowPlaying.shared.tabBarCollapsed)
    }
}
#endif
#endif
