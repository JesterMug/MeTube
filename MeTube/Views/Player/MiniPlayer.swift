#if !os(tvOS)
import AVKit
import SwiftUI

/// The playing video, small: above the tab bar on iPhone and iPad (the tab view's bottom accessory),
/// and a glass bar along the bottom of the Mac window. Tap to open the video, swipe sideways to stop.
struct MiniPlayer: View {
    /// Opens the video's page.
    let onOpen: () -> Void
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
                MiniVideo(player: session.player)
                    .frame(width: Self.videoSize.width, height: Self.videoSize.height)
                    // While the page's video is flying in, this slot stays empty: it's the same picture.
                    .opacity(nowPlaying.minimizing ? 0 : 1)
                    #if os(iOS)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        if nowPlaying.minimizing { nowPlaying.miniVideoFrame = frame }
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
        .clipShape(Self.shape)
        .glassEffect(.regular, in: Self.shape)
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
/// The video travelling from the watch page's player to the mini player's video, over everything,
/// while a page minimises: the picture itself shrinks into place.
struct MinimizeFlight: View {
    private let nowPlaying = NowPlaying.shared

    var body: some View {
        if nowPlaying.minimizing, let player = nowPlaying.model?.playback?.player {
            let from = nowPlaying.playerFrame
            let to = nowPlaying.miniVideoFrame == .zero ? from : nowPlaying.miniVideoFrame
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
            if NowPlaying.shared.showsMiniPlayer {
                MiniPlayer(onOpen: open)
                    .padding(.horizontal, 16)
                    .padding(.bottom, MiniPlayer.bottomGap)
                    .opacity(NowPlaying.shared.minimizing && !NowPlaying.shared.collapsed ? 0 : 1)
                    .animation(.easeOut(duration: 0.3), value: NowPlaying.shared.collapsed)
                    .transition(NowPlaying.shared.minimizing ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: NowPlaying.shared.showsMiniPlayer)
    }
}
#endif
#endif
