#if !os(tvOS)
import AVKit
import SwiftUI

/// The playing video, small: above the tab bar on iPhone and iPad (the tab view's bottom accessory),
/// and a glass bar along the bottom of the Mac window. Tap to open the video, swipe sideways to stop.
struct MiniPlayer: View {
    /// Opens the video's page.
    let onOpen: () -> Void
    /// Drawn inside the tab bar's accessory, which supplies the glass and the shape.
    var insideAccessory = false
    private let nowPlaying = NowPlaying.shared
    @State private var dragX: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(iOS)
    @Environment(\.videoTransition) private var transition
    #endif

    var body: some View {
        if let model = nowPlaying.model, let session = model.playback {
            content(model, session)
                #if os(iOS)
                // The video page zooms out of the mini player, and swiping it down zooms back in.
                .zoomSource(id: model.summary.id, in: transition)
                #endif
                .offset(x: dragX)
                .opacity(1 - min(abs(dragX) / 220, 0.6))
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)
                .gesture(DragGesture(minimumDistance: 20)
                    .onChanged { value in
                        // Sideways only; vertical drags belong to the page.
                        if abs(value.translation.width) > abs(value.translation.height) { dragX = value.translation.width }
                    }
                    .onEnded { value in
                        if abs(value.translation.width) > 110 {
                            withAnimation(.smooth(duration: 0.25)) { dragX = value.translation.width > 0 ? 500 : -500 }
                            Task {
                                try? await Task.sleep(for: .milliseconds(220))
                                nowPlaying.stop()
                                dragX = 0
                            }
                        } else {
                            withAnimation(.smooth) { dragX = 0 }
                        }
                    })
                .contextMenu {
                    Button("Open Video", systemImage: "arrow.up.left.and.arrow.down.right", action: onOpen)
                    if model.upNext != nil {
                        Button("Play Next Video", systemImage: "forward.end.fill") { nowPlaying.playNext() }
                    }
                    Button("Stop", systemImage: "xmark", role: .destructive) { nowPlaying.stop() }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Now playing: \(model.title)")
                .accessibilityAction(named: "Open Video", onOpen)
        }
    }

    private var isInline: Bool { false }

    /// The video's slot: 16:9, as tall as the bar.
    static let videoSize = CGSize(width: 139, height: 78)
    /// Space between the bar and the floating tab bar below it.
    static let bottomGap: CGFloat = 12
    static let cornerRadius: CGFloat = 26
    /// Rounded on the right, straight on the left where the video sits flush.
    static let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                              bottomTrailingRadius: cornerRadius, topTrailingRadius: cornerRadius,
                                              style: .continuous)

    @ViewBuilder
    private func content(_ model: WatchModel, _ session: PlaybackSession) -> some View {
        HStack(spacing: 12) {
            if !isInline {
                // The video is the point of the mini player: it fills the bar's whole left end, edge to
                // edge, and the bar's rounded corners trim it.
                Group {
                    // An AVPlayer shows its picture in only its newest layer: while the zoomed page is
                    // open (prototype), the mini player shows the thumbnail so the page keeps the video.
                    if nowPlaying.playerCoverShown {
                        RemoteImage(url: model.summary.thumbnail.flatMap(URL.init(string:)), maxPixels: 300) { Color.black }
                    } else {
                        MiniVideo(player: session.player)
                    }
                }
                    .frame(width: Self.videoSize.width, height: Self.videoSize.height)
                    .clipped()
                    // While the page's video is flying in, this slot stays empty: it's the same picture.
                    .opacity(nowPlaying.minimizing || nowPlaying.expanding ? 0 : 1)
                    #if os(iOS)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        nowPlaying.miniVideoFrame = frame
                    }
                    #endif
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                if !isInline, !model.author.isEmpty {
                    Text(model.author).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { session.togglePlayPause() } label: {
                Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bouncy)
            .accessibilityLabel(session.isPlaying ? "Pause" : "Play")
            // Next fits where there's room (iPad); on iPhone it's in the context menu and on the lock screen.
            if sizeClass == .regular, model.upNext != nil {
                Button { nowPlaying.playNext() } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bouncy)
                .accessibilityLabel("Next video")
            }
            // Close: stops the video and dismisses the mini player (swiping it sideways does the same).
            Button { withAnimation(.smooth(duration: 0.3)) { nowPlaying.stop() } } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(.quaternary, in: .circle)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bouncy)
            .accessibilityLabel("Close")
        }
        .padding(.trailing, 4)
        .frame(height: Self.videoSize.height)
        #if os(iOS)
        .modifier(MiniChrome(insideAccessory: insideAccessory))
        #endif
        .overlay(alignment: .bottom) { progress(session) }
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: session.isPlaying)
        #endif
    }

    /// The thin red line along the bottom edge.
    private func progress(_ session: PlaybackSession) -> some View {
        GeometryReader { geo in
            let fraction = session.isLive ? 1 : min(max(session.time / max(session.duration ?? 1, 1), 0), 1)
            Capsule().fill(Color.metubeRed)
                .frame(width: geo.size.width * fraction, height: 2)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: 2)
        .padding(.horizontal, 14)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Mac: the mini player as a floating glass bar, with time, volume, Open and close.
#if os(macOS)
struct MacMiniPlayerBar: View {
    let onOpen: () -> Void
    private let nowPlaying = NowPlaying.shared

    var body: some View {
        if let model = nowPlaying.model, let session = model.playback {
            HStack(spacing: 14) {
                MiniVideo(player: session.player)
                    .frame(width: 142, height: 80)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Text(model.author).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: 360, alignment: .leading)
                barButton(session.isPlaying ? "pause.fill" : "play.fill", session.isPlaying ? "Pause" : "Play") {
                    session.togglePlayPause()
                }
                if model.upNext != nil {
                    barButton("forward.end.fill", "Next video") { nowPlaying.playNext() }
                }
                Group {
                    if session.isLive {
                        Text("LIVE").font(.caption.weight(.heavy)).foregroundStyle(Color.metubeRed)
                    } else {
                        Text("\(formatDuration(Int(session.time))) / \(formatDuration(Int(session.duration ?? 0)))")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize()
                Spacer(minLength: 8)
                VolumeControl(session: session)
                Button(action: onOpen) {
                    Label("Open", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.glass)
                .help("Back to the video")
                barButton("xmark", "Stop") { nowPlaying.stop() }
            }
            .padding(.trailing, 12)
            .frame(height: 80)
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .overlay(alignment: .bottom) {
                GeometryReader { geo in
                    let fraction = session.isLive ? 1 : min(max(session.time / max(session.duration ?? 1, 1), 0), 1)
                    Capsule().fill(Color.metubeRed).frame(width: geo.size.width * fraction, height: 2)
                }
                .frame(height: 2)
                .padding(.horizontal, 18)
                .allowsHitTesting(false)
            }
            .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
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

/// A small live view of the player (a second layer on the same AVPlayer; no PiP of its own).
struct MiniVideo: View {
    let player: AVPlayer

    var body: some View {
        Representable(player: player).background(.black)
    }

    #if os(macOS)
    private struct Representable: NSViewRepresentable {
        let player: AVPlayer
        func makeNSView(context: Context) -> NSView {
            let view = LayerView()
            view.wantsLayer = true
            view.layer = CALayer()
            view.playerLayer.videoGravity = .resizeAspectFill
            view.layer?.addSublayer(view.playerLayer)
            view.playerLayer.player = player
            return view
        }
        func updateNSView(_ view: NSView, context: Context) {
            if let view = view as? LayerView, view.playerLayer.player !== player { view.playerLayer.player = player }
        }
        final class LayerView: NSView {
            let playerLayer = AVPlayerLayer()
            override func layout() {
                super.layout()
                CATransaction.begin(); CATransaction.setDisableActions(true)
                playerLayer.frame = bounds
                CATransaction.commit()
            }
        }
    }
    #else
    private struct Representable: UIViewRepresentable {
        let player: AVPlayer
        func makeUIView(context: Context) -> LayerView {
            let view = LayerView()
            view.playerLayer.videoGravity = .resizeAspectFill
            view.playerLayer.player = player
            return view
        }
        func updateUIView(_ view: LayerView, context: Context) {
            if view.playerLayer.player !== player { view.playerLayer.player = player }
        }
        final class LayerView: UIView {
            override static var layerClass: AnyClass { AVPlayerLayer.self }
            var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        }
    }
    #endif
}
#if os(iOS)
private struct MiniChrome: ViewModifier {
    let insideAccessory: Bool
    func body(content: Content) -> some View {
        if insideAccessory {
            content.clipShape(.capsule)
        } else {
            content.clipShape(MiniPlayer.shape).glassEffect(.regular, in: MiniPlayer.shape)
        }
    }
}

/// The mini player as the tab bar's own accessory, used while the bar is collapsed (the list is scrolled
/// down): the system puts it inline, between the current tab and the search button. With the bar full
/// size the big mini player is drawn over the content instead.
struct MiniPlayerAccessory: View {
    let onOpen: () -> Void
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    private let nowPlaying = NowPlaying.shared

    var body: some View {
        if placement == .inline, let model = nowPlaying.model, let session = model.playback {
            // The collapsed bar is slim: just what's playing and play/pause (the video is in the full-size one).
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if !model.author.isEmpty {
                        Text(model.author).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { session.togglePlayPause() } label: {
                    Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bouncy)
                .accessibilityLabel(session.isPlaying ? "Pause" : "Play")
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
        } else if let model = nowPlaying.model, model.playback != nil {
            // The system's size for the bar didn't match what scrolling suggested: still show it.
            MiniPlayer(onOpen: onOpen, insideAccessory: true)
        }
    }
}

/// Follows list scrolling to know when the tab bar collapses (down) and expands (up, or back at the top).
struct TabBarCollapseTracker: ViewModifier {
    func body(content: Content) -> some View {
        // Like the system bar: collapsed by scrolling down, and it stays that way until the top is reached.
        content.onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { old, new in
            let now = NowPlaying.shared
            if new <= 4 {
                if now.tabBarCollapsed { now.tabBarCollapsed = false }
            } else if new - old > 8, !now.tabBarCollapsed {
                now.tabBarCollapsed = true
            }
        }
    }
}

/// The video travelling from the watch page's player to the mini player's video, over everything,
/// while a page minimises: the picture itself shrinks into place.
struct MinimizeFlight: View {
    private let nowPlaying = NowPlaying.shared

    var body: some View {
        if nowPlaying.minimizing || nowPlaying.expanding, let player = nowPlaying.model?.playback?.player {
            let page = nowPlaying.playerFrame
            let mini = nowPlaying.miniVideoFrame == .zero ? page : nowPlaying.miniVideoFrame
            // Minimising: page → mini. Opening: mini → page.
            let from = nowPlaying.expanding ? mini : page
            let to = nowPlaying.expanding ? page : mini
            let frame = nowPlaying.collapsed ? to : from
            MiniVideo(player: player)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .ignoresSafeArea()
                .animation(.smooth(duration: 0.45), value: nowPlaying.collapsed)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// Draws the mini player just above the tab bar (iPhone and iPad) while a video is playing and no
    /// watch page is showing. Part of the tab's content, so it moves with the bar and above its safe area.
    func miniPlayerInset(open: @escaping () -> Void) -> some View {
        // Content makes room for the mini player...
        safeAreaInset(edge: .bottom, spacing: 8) {
            if NowPlaying.shared.reservesMiniSpace {
                Color.clear.frame(height: MiniPlayer.videoSize.height + MiniPlayer.bottomGap)
            }
        }
        // ...which is drawn over it, always as this same view: while a page shrinks into it, and after,
        // so the video never has a second copy to hand over to (which showed as a snap).
        .overlay(alignment: .bottom) {
            if NowPlaying.shared.showsMiniPlayer, !NowPlaying.shared.tabBarCollapsed || NowPlaying.shared.minimizing || NowPlaying.shared.expanding {
                MiniPlayer(onOpen: open)
                    .padding(.horizontal, 16)
                    .padding(.bottom, MiniPlayer.bottomGap)
                    // Fades in as a page shrinks into it, and out as one grows out of it.
                    .opacity(NowPlaying.shared.minimizing ? (NowPlaying.shared.collapsed ? 1 : 0)
                             : NowPlaying.shared.expanding ? (NowPlaying.shared.collapsed ? 0 : 1) : 1)
                    .animation(.easeOut(duration: 0.3), value: NowPlaying.shared.collapsed)
                    // Appears and leaves in place when a page comes or goes; slides when it just starts or stops.
                    .transition(NowPlaying.shared.minimizing || NowPlaying.shared.expanding || NowPlaying.shared.visiblePages > 0
                                ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: NowPlaying.shared.showsMiniPlayer)
    }
}
#endif
#endif
