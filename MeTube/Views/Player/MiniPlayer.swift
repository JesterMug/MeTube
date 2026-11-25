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

    @ViewBuilder
    private func content(_ model: WatchModel, _ session: PlaybackSession) -> some View {
        HStack(spacing: 12) {
            if !isInline {
                // The video is the point of the mini player: as large as the bar allows.
                MiniVideo(player: session.player)
                    .frame(width: 112, height: 63)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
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
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bouncy)
            .accessibilityLabel(session.isPlaying ? "Pause" : "Play")
            if !isInline, model.upNext != nil {
                Button { nowPlaying.playNext() } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bouncy)
                .accessibilityLabel("Next video")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: 78)
        #if os(iOS)
        .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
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
                    .frame(width: 112, height: 63)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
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
            .padding(.horizontal, 12)
            .frame(height: 80)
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
extension View {
    /// Draws the mini player just above the tab bar (iPhone and iPad) while a video is playing and no
    /// watch page is showing. Part of the tab's content, so it moves with the bar and above its safe area.
    func miniPlayerInset(open: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom, spacing: 8) {
            if NowPlaying.shared.showsMiniPlayer {
                MiniPlayer(onOpen: open)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: NowPlaying.shared.showsMiniPlayer)
    }
}
#endif
#endif
