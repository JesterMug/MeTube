#if os(iOS)
import SwiftUI

/// KoTube's controls over YouTube's embedded player (see `EmbeddedPlayback`), on the video page and
/// full screen: play and pause, 10 seconds back and forward, the time and a bar to move through it,
/// Next, Picture in Picture and full screen. Tap to show or hide them, double tap a side to skip.
struct EmbeddedControls: View {
    let playback: EmbeddedPlayback
    var isFullScreen = false
    /// Full screen: the video's title along the top.
    var title: String = ""
    var onClose: (() -> Void)?
    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    var onNext: (() -> Void)?
    var onToggleFullScreen: (() -> Void)?

    @State private var visible = true
    @State private var hideTask: Task<Void, Never>?
    /// Where the finger has the bar, while it's moved.
    @State private var dragTime: Double?
    /// The skip shown by itself after a double tap while the controls are hidden.
    @State private var echo: (forward: Bool, id: UUID)?

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    /// (Always there for VoiceOver and Switch Control, which can't reach controls that have gone.)
    private var showControls: Bool { visible || voiceOver || switchControl || !playback.isPlaying || dragTime != nil }

    var body: some View {
        ZStack {
            // Catches the taps over YouTube's player (which takes none of its own).
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2, coordinateSpace: .local) { point in doubleTap(at: point) }
                .onTapGesture { toggleControls() }
                .accessibilityHidden(true)
            if showControls {
                Color.black.opacity(0.28)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                controls
                    .transition(.opacity)
            } else if let echo {
                skipEcho(forward: echo.forward)
                    .id(echo.id)
                    .transition(.opacity)
            }
            if playback.isBuffering, !playback.hasEnded {
                ProgressView().controlSize(.large).tint(.white)
                    .allowsHitTesting(false)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .modifier(TakesPlayerKeys())
        // (For which half a double tap was on.)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { playerWidth = $0 }
        .animation(.easeOut(duration: 0.2), value: showControls)
        .onAppear { hideSoon() }
        .onChange(of: playback.isPlaying) { _, playing in if playing { hideSoon() } }
        .onDisappear { hideTask?.cancel() }
    }

    private var controls: some View {
        ZStack {
            if !playback.isBuffering || playback.hasEnded {
                GlassEffectContainer(spacing: 2) {
                    HStack(spacing: isFullScreen ? 48 : 34) {
                        circleButton("gobackward.10", "Back 10 seconds", size: 54, pulse: playback.skipsBack) { playback.skip(by: -10) }
                        circleButton(playback.playSymbol, playback.playLabel, size: 72) { playback.togglePlayPause() }
                        circleButton("goforward.10", "Forward 10 seconds", size: 54, pulse: playback.skipsAhead) { playback.skip(by: 10) }
                    }
                }
                .transition(.opacity)
            }
            VStack(spacing: 0) {
                GlassEffectContainer(spacing: 2) {
                    HStack(alignment: .top, spacing: 8) {
                        VideoStepBar(onClose: onClose, onBack: onBack, onForward: onForward, onUse: { revealControls() })
                        if isFullScreen, !title.isEmpty {
                            Text(title)
                                .font(.headline)
                                .lineLimit(2)
                                .shadow(color: .black.opacity(0.4), radius: 6)
                                .padding(.top, 8)
                                .padding(.leading, 6)
                        }
                        Spacer(minLength: 8)
                        if playback.canPictureInPicture {
                            Button { playback.togglePictureInPicture(); revealControls() } label: {
                                Image(systemName: playback.isInPictureInPicture ? "pip.exit" : "pip.enter")
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(width: 40, height: 40)
                                    .contentShape(Rectangle().inset(by: -2))
                            }
                            .buttonStyle(.bouncy)
                            .glassEffect(.overVideo.interactive(), in: .circle)
                            .accessibilityLabel(playback.isInPictureInPicture ? "Exit Picture in Picture" : "Picture in Picture")
                        }
                    }
                }
                Spacer()
                VStack(spacing: 6) {
                    EmbeddedScrubber(playback: playback, dragTime: $dragTime, onScrub: { revealControls() })
                    HStack {
                        EmbeddedTimeLabel(playback: playback, dragTime: dragTime)
                        Spacer()
                        if let onNext {
                            smallButton("forward.fill", "Next Video", action: onNext)
                        }
                        if let onToggleFullScreen {
                            smallButton(isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                        isFullScreen ? "Exit Full Screen" : "Full Screen", action: onToggleFullScreen)
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func circleButton(_ symbol: String, _ label: String, size: CGFloat, pulse: Int = 0, action: @escaping () -> Void) -> some View {
        Button { action(); revealControls() } label: {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: size * 0.4, weight: .semibold))
                .symbolEffect(.rotate.byLayer, value: pulse)
                .offset(x: symbol.hasPrefix("play") ? size * 0.03 : 0)
                .frame(width: size, height: size)
        }
        .buttonStyle(.bouncy)
        .glassEffect(.overPicture.interactive(), in: .circle)
        .accessibilityLabel(label)
    }

    private func smallButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button { action(); revealControls() } label: {
            Image(systemName: symbol).font(.footnote.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .padding(.vertical, -12)
        .accessibilityLabel(label)
    }

    private func skipEcho(forward: Bool) -> some View {
        Image(systemName: forward ? "goforward.10" : "gobackward.10")
            .font(.system(size: 22, weight: .semibold))
            .frame(width: 54, height: 54)
            .glassEffect(.overPicture, in: .circle)
            .frame(maxWidth: .infinity, alignment: forward ? .trailing : .leading)
            .padding(.horizontal, 40)
            .allowsHitTesting(false)
    }

    // MARK: Behaviour

    private func toggleControls() {
        if visible {
            hideTask?.cancel()
            visible = false
        } else {
            revealControls()
        }
    }

    private func doubleTap(at point: CGPoint) {
        // (The tap area is the whole player: its middle splits back from forward.)
        let forward = point.x > playerWidth / 2
        playback.skip(by: forward ? 10 : -10)
        if visible {
            revealControls()
        } else {
            let id = UUID()
            echo = (forward, id)
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                if echo?.id == id { echo = nil }
            }
        }
    }

    @State private var playerWidth: CGFloat = 0

    private func revealControls() {
        visible = true
        hideSoon()
    }

    /// How long the controls stay after the last use (`--demo-controls-wait <s>` in debug: longer).
    private static var controlsWait: Duration {
        #if DEBUG
        if let seconds = DemoLaunch.value("--demo-controls-wait").flatMap(Double.init) { return .seconds(seconds) }
        #endif
        return .seconds(3)
    }

    /// While it plays, the controls go after a few seconds untouched.
    private func hideSoon() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: Self.controlsWait)
            guard !Task.isCancelled, playback.isPlaying, dragTime == nil else { return }
            visible = false
        }
    }
}

#endif

#if !os(tvOS)
import SwiftUI

/// The time so far and the length, under the bar.
struct EmbeddedTimeLabel: View {
    let playback: EmbeddedPlayback
    var dragTime: Double?

    var body: some View {
        Text("\(formatDuration(Int(dragTime ?? playback.time))) / \(formatDuration(Int(playback.duration ?? 0)))")
            .font(.caption.weight(.semibold).monospacedDigit())
            .accessibilityHidden(true)
    }
}

/// The bar to move through the video: drag along it, or swipe up and down on it with VoiceOver.
struct EmbeddedScrubber: View {
    let playback: EmbeddedPlayback
    @Binding var dragTime: Double?
    var onScrub: () -> Void = {}
    @GestureState private var touching = false

    var body: some View {
        GeometryReader { geo in
            let length = max(playback.duration ?? 0, 1)
            let fraction = min(max((dragTime ?? playback.time) / length, 0), 1)
            let height: CGFloat = dragTime == nil ? 4 : 8
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(Color.metubeRed)
                    .frame(width: max(height, geo.size.width * fraction))
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, on, _ in on = true }
                    .onChanged { value in
                        dragTime = min(max(value.location.x / max(geo.size.width, 1), 0), 1) * length
                        onScrub()
                    }
                    .onEnded { value in
                        playback.seek(to: min(max(value.location.x / max(geo.size.width, 1), 0), 1) * length)
                        dragTime = nil
                        onScrub()
                    }
            )
            .onInterruptedDrag(touching) { dragTime = nil }
            .animation(.smooth(duration: 0.2), value: dragTime == nil)
        }
        // (Pressed anywhere in 40, in the space of 24.)
        .frame(height: 40)
        .padding(.vertical, -8)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(formatDuration(Int(playback.time))) of \(formatDuration(Int(playback.duration ?? 0)))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: playback.skip(by: 10)
            case .decrement: playback.skip(by: -10)
            @unknown default: break
            }
        }
    }
}

/// The mini player's picture for a video in YouTube's player: its web view while it's here, and
/// the video's artwork while a page over it has it.
struct EmbeddedTileVideo: View {
    let playback: EmbeddedPlayback

    @ViewBuilder private var picture: some View {
        #if os(macOS)
        // Drawn larger and shrunk: the Mac's has YouTube's own controls on it, which keep their size
        // whatever its, and covered a picture this small.
        GeometryReader { area in
            EmbeddedPlayerView(playback: playback, rank: .mini)
                .frame(width: area.size.width * 3, height: area.size.height * 3)
                .scaleEffect(1.0 / 3, anchor: .topLeading)
        }
        #else
        EmbeddedPlayerView(playback: playback, rank: .mini)
        #endif
    }

    var body: some View {
        ZStack {
            Color.black
            RemoteImage(url: URL(string: thumbnailURL(for: playback.videoId)), maxPixels: 320, trimsBars: true) { Color.black }
                .scaledToFill()
            // Just the picture: the tile's own taps and drags go to the tile.
            picture
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .clipped()
    }
}

/// The thin red line of how far a video in YouTube's player has got (the floating video's).
struct EmbeddedLine: View {
    let playback: EmbeddedPlayback

    var body: some View {
        let fraction = min(max(playback.time / max(playback.duration ?? 1, 1), 0), 1)
        Capsule().fill(Color.metubeRed)
            .frame(height: 2)
            .scaleEffect(x: fraction, anchor: .leading)
            .frame(height: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
#endif

#if !os(tvOS)
extension WatchModel {
    /// The player the mini player controls: YouTube's, when the video is in it, or KoTube's.
    var miniTransport: (any VideoTransport)? {
        if let embedded { return embedded }
        return playback
    }
}
#endif
