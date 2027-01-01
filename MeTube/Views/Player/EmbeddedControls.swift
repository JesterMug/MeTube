#if os(iOS)
import SwiftUI

/// KoTube's controls over YouTube's embedded player (see `EmbeddedPlayback`), on the video page and
/// full screen: play and pause, 10 seconds back and forward, the time and a bar to move through it,
/// Next, Picture in Picture and full screen. Tap to show or hide them, double tap a side to skip.
struct EmbeddedControls: View {
    let playback: EmbeddedPlayback
    let video: VideoSummary
    var isFullScreen = false
    /// The page's, while full screen is over it.
    var isCovered = false
    /// Kept clear of by the buttons (full screen). The shading goes to the edges.
    var safeInsets = EdgeInsets()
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
    /// The languages are open: the controls stay for them.
    @State private var choosingCaptions = false
    @State private var choosingSettings = false
    /// Who's watching together is showing.
    @State private var sharePlayOpen = false
    /// YouTube's own title, logo and links have gone from the picture.
    @State private var isClear = false

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    /// (Always there for VoiceOver and Switch Control, which can't reach controls that have gone.)
    private var showControls: Bool { visible || choosingCaptions || choosingSettings || sharePlayOpen || voiceOver || switchControl || !playback.isPlaying || dragTime != nil }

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
                    .padding(toEdges)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                if !isClear {
                    // YouTube has a title over the picture, and a logo and links at its foot, where KoTube's buttons are.
                    LinearGradient(stops: [.init(color: .black.opacity(0.9), location: 0), .init(color: .black.opacity(0.8), location: 0.2), .init(color: .clear, location: 0.42),
                                           .init(color: .clear, location: 0.7), .init(color: .black.opacity(0.92), location: 0.83), .init(color: .black.opacity(0.94), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .padding(toEdges)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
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
        .modifier(NoticesYouTubesOwn(playback: playback, isClear: $isClear))
        .onChange(of: showControls && playback.caption != nil, initial: true) { _, isUp in if !isCovered { playback.liftCaptions(isUp, inset: safeInsets.bottom) } }
        .onChange(of: safeInsets.bottom) { _, inset in if !isCovered { playback.liftCaptions(showControls && playback.caption != nil, inset: inset) } }
        .onChange(of: isCovered) { _, covered in if !covered { playback.liftCaptions(showControls && playback.caption != nil) } }
        .padding(safeInsets)
        // (For which half a double tap was on.)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { playerWidth = $0 }
        .animation(.easeOut(duration: 0.2), value: showControls)
        .onAppear { hideSoon() }
        .onChange(of: sharePlayOpen) { _, open in if !open { revealControls() } }
        .onChange(of: playback.isPlaying) { _, playing in if playing { hideSoon() } }
        .sheet(isPresented: $choosingSettings, onDismiss: { revealControls() }) {
            EmbeddedSettingsPanel(playback: playback, channelName: playback.author ?? "").panelSheet()
        }
        // (In the small player there's nothing for its captions to stand clear of.)
        .onDisappear { hideTask?.cancel(); if !isFullScreen { playback.liftCaptions(false) } }
    }

    private var toEdges: EdgeInsets {
        EdgeInsets(top: -safeInsets.top, leading: -safeInsets.leading, bottom: -safeInsets.bottom, trailing: -safeInsets.trailing)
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
                        if !playback.captions.isEmpty { captionsButton }
                        Button { choosingSettings = true } label: {
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle().inset(by: -2))
                        }
                        .buttonStyle(.bouncy)
                        .glassEffect(.overVideo.interactive(), in: .circle)
                        .accessibilityLabel("Speed and Sleep Timer")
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
                        SharePlayButton(video: video, isOpen: $sharePlayOpen, size: 15).padding(.vertical, -12)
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

    /// Captions on and off with a tap; held, the languages.
    private var captionsButton: some View {
        HoldMenuButton(title: "Captions", choices: {
            [HoldChoice(title: "Off", chosen: playback.caption == nil) { playback.showCaption(nil) }]
                + playback.captions.map { each in HoldChoice(title: each.name, chosen: playback.caption == each.id) { playback.showCaption(each.id) } }
        }, action: { playback.toggleCaptions(); revealControls() }, onMenu: { open in
            choosingCaptions = open
            if !open { revealControls() }
        }, accessibilityLabel: playback.caption == nil ? "Turn captions on" : "Turn captions off", accessibilityHint: "Hold for languages") {
            Image(systemName: playback.caption == nil ? "captions.bubble" : "captions.bubble.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(playback.caption == nil ? Color.white : Color.metubeRed)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle().inset(by: -2))
                .glassEffect(.overVideo, in: .circle)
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

    /// While it plays, the controls go after a few seconds untouched.
    private func hideSoon() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: EmbeddedPlayback.controlsWait)
            guard !Task.isCancelled, playback.isPlaying, dragTime == nil else { return }
            visible = false
        }
    }
}

#endif

#if os(macOS)
import SwiftUI

/// KoTube's controls over YouTube's embedded player on the Mac, as `GlassPlayer` has them: they come with the
/// pointer and go with it. A click plays or pauses, a double click goes full screen, and the side of the picture
/// the pointer is on has its ten seconds back or forward.
struct EmbeddedMacControls: View {
    let playback: EmbeddedPlayback
    let video: VideoSummary
    var isFullScreen = false
    /// Full screen: the video's title along the top, and its channel's name.
    var title = ""
    var channelName = ""
    var safeInsets = EdgeInsets()
    /// The page's, while full screen is over it.
    var isCovered = false
    var isTheatre = false
    var onToggleTheatre: (() -> Void)?
    var onToggleFullScreen: () -> Void = {}
    var onNext: (() -> Void)?
    var onBack: (() -> Void)?
    var onForward: (() -> Void)?

    @State private var visible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var revealedAt = Date.distantPast
    @State private var dragTime: Double?
    /// The side of the picture the pointer is on: -1, 0 or 1.
    @State private var pointerSide = 0
    @State private var size = CGSize.zero
    @State private var lastClick: (time: Date, point: CGPoint)?
    @State private var flash: Flash?
    @State private var volumeOpen = false
    @State private var choosingScreen = false
    @State private var choosingSettings = false
    /// Who's watching together is showing.
    @State private var sharePlayOpen = false
    /// YouTube's own title, logo and links have gone from the picture.
    @State private var isClear = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    private var showControls: Bool {
        if isCovered { return false }
        return visible || !playback.isPlaying || dragTime != nil || choosingScreen || choosingSettings || sharePlayOpen || voiceOver || switchControl
    }

    var body: some View {
        ZStack {
            // Clicks on the picture land here, under the controls, so the buttons get theirs first.
            Color.clear
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { clicked(at: $0.location) })
                .accessibilityHidden(true)
            if playback.isBuffering, !playback.hasEnded {
                ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
            }
            if let flash { FlashBadge(flash: flash).id(flash.id).allowsHitTesting(false) }
            controls
                .opacity(showControls ? 1 : 0)
                .allowsHitTesting(showControls)
                .animation(.easeInOut(duration: 0.25), value: showControls)
        }
        .foregroundStyle(.white)
        // (White on dark whatever the app's look: what's behind is the video.)
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .modifier(TakesPlayerKeys(isCovered: isCovered))
        .onChange(of: isCovered) { _, covered in if !covered { reveal(again: true) } }
        .onChange(of: showControls && playback.caption != nil, initial: true) { _, isUp in if !isCovered { playback.liftCaptions(isUp, inset: safeInsets.bottom) } }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                reveal()
                let byBar = size.height > 0 && point.y > size.height - 110, width = max(size.width, 1)
                let side = byBar ? 0 : point.x < width * 0.27 ? -1 : point.x > width * 0.73 ? 1 : 0
                if pointerSide != side { pointerSide = side }
            // Gone elsewhere: the controls go soon after.
            case .ended:
                guard visible else { return }
                revealedAt = .distantPast
                hide(after: .seconds(1))
            }
        }
        // The pointer goes with the controls, and is back as it moves.
        .pointerVisibility(showControls ? .automatic : .hidden)
        .onAppear { reveal() }
        // (In the small player there's nothing for its captions to stand clear of.)
        .onDisappear { hideTask?.cancel(); if !isFullScreen { playback.liftCaptions(false) } }
        .onChange(of: playback.isPlaying) { reveal(again: true) }
        .modifier(NoticesYouTubesOwn(playback: playback, isClear: $isClear))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Video player")
        .accessibilityAction(.escape) { if isFullScreen { onToggleFullScreen() } }
        .onExitCommand { if isFullScreen { onToggleFullScreen() } }
    }

    private var controls: some View {
        ZStack {
            // (Darker while YouTube has a logo and links of its own there: when it isn't playing, and a moment after.)
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.6), location: 0.6), .init(color: .black.opacity(isClear ? 0.7 : 0.92), location: isClear ? 1 : 0.84)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            if isFullScreen, !title.isEmpty {
                // Keeps the title readable over bright video.
                LinearGradient(stops: [.init(color: .black.opacity(isClear ? 0.65 : 0.95), location: 0), .init(color: .black.opacity(isClear ? 0.5 : 0.9), location: 0.15), .init(color: .clear, location: 0.35)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 10) {
                if isFullScreen, !title.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.title3.weight(.semibold)).lineLimit(1)
                        if !channelName.isEmpty { Text(channelName).font(.callout).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
                    }
                    .padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)
                }
                Spacer()
                EmbeddedScrubber(playback: playback, dragTime: $dragTime, onScrub: { reveal() })
                bar
            }
            .padding(.horizontal, 22).padding(.bottom, 8)
            .padding(safeInsets)
            if !playback.isBuffering { sideSkips.padding(safeInsets) }
        }
    }

    private var bar: some View {
        HStack(spacing: 2) {
            button(playback.playSymbol, playback.playLabel, size: 21) { playback.togglePlayPause() }
            if let onNext { button("forward.fill", "Next Video", action: onNext) }
            if onBack != nil || onForward != nil, !(volumeOpen && size.width < 600) {
                button("chevron.backward", "Back") { onBack?() }.disabled(onBack == nil).opacity(onBack == nil ? 0.35 : 1)
                    .accessibilityHint("Plays the video you watched before this one")
                button("chevron.forward", "Forward") { onForward?() }.disabled(onForward == nil).opacity(onForward == nil ? 0.35 : 1)
                    .accessibilityHint("Plays the video you went back from")
            }
            VolumeControl(session: playback, onChange: { reveal() }, onOpen: { volumeOpen = $0 })
            if !volumeOpen || size.width > 560 {
                ViewThatFits(in: .horizontal) {
                    EmbeddedTimeLabel(playback: playback, dragTime: dragTime, font: .callout).padding(.leading, 8)
                    Color.clear.frame(width: 0, height: 1)
                }
                .layoutPriority(1)
            }
            Spacer(minLength: 4)
            if !playback.captions.isEmpty {
                button(playback.caption == nil ? "captions.bubble" : "captions.bubble.fill", "Captions") { playback.toggleCaptions() }
                    .foregroundStyle(playback.caption == nil ? Color.white : Color.metubeRed)
            }
            SharePlayButton(video: video, isOpen: $sharePlayOpen)
            button("slider.horizontal.3", "Speed, Sleep Timer and Captions") { choosingSettings.toggle() }
                .popover(isPresented: $choosingSettings, arrowEdge: .bottom) {
                    EmbeddedSettingsPanel(playback: playback, channelName: channelName).frame(width: 320)
                }
            if isFullScreen {
                if playback.canPictureInPicture { button("pip.enter", "Picture in Picture") { playback.togglePictureInPicture() } }
                button("arrow.down.right.and.arrow.up.left", "Exit Full Screen", action: onToggleFullScreen)
            } else {
                button(isTheatre ? "rectangle.inset.filled" : "arrow.up.left.and.arrow.down.right", "Screen") { choosingScreen.toggle() }
                    .popover(isPresented: $choosingScreen, arrowEdge: .bottom) { screens }
            }
        }
        // (The symbols' own margins reach past the bar's ends, so the two line up.)
        .padding(.horizontal, -10)
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        .onChange(of: choosingScreen || choosingSettings || sharePlayOpen) { _, open in if !open { reveal(again: true) } }
    }

    private var screens: some View {
        HStack(spacing: 4) {
            if let onToggleTheatre {
                screen("rectangle.split.2x1", "Page", isOn: !isTheatre) { if isTheatre { onToggleTheatre() } }
                screen("rectangle", "Theatre", isOn: isTheatre) { if !isTheatre { onToggleTheatre() } }
            }
            screen("arrow.up.left.and.arrow.down.right", "Full Screen", action: onToggleFullScreen)
            if playback.canPictureInPicture { screen("pip.enter", "Picture in Picture") { playback.togglePictureInPicture() } }
        }
        .padding(8)
    }

    private func screen(_ symbol: String, _ name: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            choosingScreen = false
            // (Once the choices have gone: they mustn't be what goes full screen.)
            Task { @MainActor in try? await Task.sleep(for: .milliseconds(80)); action() }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(height: 24)
                Text(name).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.muted))
            .frame(width: 92, height: 66)
            .background(.primary.opacity(isOn ? 0.1 : 0), in: .rect(cornerRadius: Corner.picture, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var sideSkips: some View {
        HStack {
            if pointerSide == -1 || voiceOver || switchControl {
                skip("gobackward.10", "Back 10 seconds", pulse: playback.skipsBack) { playback.skip(by: -10) }
            }
            Spacer()
            if pointerSide == 1 || voiceOver || switchControl {
                skip("goforward.10", "Forward 10 seconds", pulse: playback.skipsAhead) { playback.skip(by: 10) }
            }
        }
        .padding(.horizontal, 30)
        .animation(.click, value: pointerSide)
    }

    private func skip(_ symbol: String, _ label: String, pulse: Int, action: @escaping () -> Void) -> some View {
        Button { action(); reveal() } label: {
            Image(systemName: symbol).font(.system(size: 22, weight: .semibold)).modifier(SkipTurn(symbol: symbol, pulse: pulse)).frame(width: 56, height: 56)
        }
        .buttonStyle(.bouncy)
        .glassEffect(.overPicture.interactive(), in: .circle)
        .accessibilityLabel(label)
        .transition(.scale(scale: 0.8).combined(with: .opacity))
    }

    private func button(_ symbol: String, _ label: String, size: CGFloat = 18, action: @escaping () -> Void) -> some View {
        Button { action(); reveal() } label: {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: size, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .accessibilityLabel(label)
        .help(label)
    }

    // MARK: Behaviour

    /// Plays or pauses. The second of two goes full screen instead, and puts back what the first did.
    private func clicked(at point: CGPoint) {
        let now = Date.now
        let isDouble = lastClick.map { now.timeIntervalSince($0.time) < 0.3 && hypot($0.point.x - point.x, $0.point.y - point.y) < 40 } ?? false
        lastClick = isDouble ? nil : (now, point)
        // (At its end a click on the picture does nothing by itself: replaying is the Replay button's.)
        if isDouble {
            if !playback.hasEnded { playback.togglePlayPause() }
            flash = nil
            onToggleFullScreen()
        } else if !playback.hasEnded {
            playback.togglePlayPause()
            let shown = Flash(symbol: playback.isPlaying ? "play.fill" : "pause.fill", alignment: .center)
            flash = shown
            Task { try? await Task.sleep(for: .seconds(0.6)); if flash == shown { flash = nil } }
            reveal()
        }
    }

    /// Shows the controls, and hides them three seconds after the last use. (The pointer says it moved many times a
    /// second: the wait starts over at most twice in one. `again`: at once.)
    private func reveal(again: Bool = false) {
        if !visible { visible = true }
        guard again || Date.now.timeIntervalSince(revealedAt) > 0.5 else { return }
        revealedAt = .now
        hide(after: EmbeddedPlayback.controlsWait)
    }

    private func hide(after wait: Duration) {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, playback.isPlaying, dragTime == nil else { return }
            visible = false
        }
    }
}
#endif

#if !os(tvOS)
import SwiftUI

/// While it isn't playing, and for a moment after it starts, YouTube shows a title, a logo and links of its own.
struct NoticesYouTubesOwn: ViewModifier {
    let playback: EmbeddedPlayback
    @Binding var isClear: Bool

    func body(content: Content) -> some View {
        content.task(id: playback.isPlaying) {
            isClear = false
            guard playback.isPlaying else { return }
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.4)) { isClear = true } }
        }
    }
}

/// The time so far and the length, under the bar.
struct EmbeddedTimeLabel: View {
    let playback: EmbeddedPlayback
    var dragTime: Double?
    var font = Font.caption

    var body: some View {
        Text("\(formatDuration(Int(dragTime ?? playback.time))) / \(formatDuration(Int(playback.duration ?? 0)))")
            .font(font.weight(.semibold).monospacedDigit())
            .lineLimit(1).fixedSize()
            .accessibilityHidden(true)
    }
}

/// The bar to move through the video: drag along it, or swipe up and down on it with VoiceOver.
struct EmbeddedScrubber: View {
    let playback: EmbeddedPlayback
    @Binding var dragTime: Double?
    var onScrub: () -> Void = {}
    @GestureState private var touching = false
    /// The pointer over it (Mac): the time there is shown.
    @State private var hoverX: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let length = max(playback.duration ?? 0, 1)
            let fraction = min(max((dragTime ?? playback.time) / length, 0), 1)
            let height: CGFloat = dragTime == nil && hoverX == nil ? 4 : 8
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
            #if os(macOS)
            .onContinuousHover { phase in
                if case .active(let point) = phase { hoverX = point.x } else { hoverX = nil }
            }
            .overlay(alignment: .topLeading) {
                if let x = dragTime.map({ geo.size.width * $0 / length }) ?? hoverX, playback.duration != nil {
                    Text(formatDuration(Int(min(max(x / max(geo.size.width, 1), 0), 1) * length)))
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(.black.opacity(0.6), in: .capsule)
                        .fixedSize()
                        .frame(width: 80)
                        .offset(x: min(max(x - 40, 0), geo.size.width - 80), y: -26)
                        .allowsHitTesting(false)
                }
            }
            .animation(.press, value: hoverX == nil)
            #endif
            .animation(.press, value: dragTime == nil)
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

/// The mini player's picture for a video in YouTube's player: its web view while it's here and playing, and
/// the video's artwork while a page over it has it, or it's paused (YouTube puts its own title and buttons over a
/// paused one, which are no use this small).
struct EmbeddedTileVideo: View {
    let playback: EmbeddedPlayback

    var body: some View {
        ZStack {
            Color.black
            artwork
            // Just the picture: the tile's own taps and drags go to the tile.
            EmbeddedPlayerView(playback: playback, rank: .mini)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if !playback.isPlaying, !playback.isBuffering { artwork.transition(.opacity) }
        }
        .animation(.soft, value: playback.isPlaying)
        .clipped()
    }

    private var artwork: some View {
        RemoteImage(url: URL(string: thumbnailURL(for: playback.videoId)), maxPixels: 320, trimsBars: true) { Color.black }
            .scaledToFill()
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
extension EmbeddedPlayback {
    /// How long the controls stay after the last use (`--demo-controls-wait <s>` in debug: longer).
    static var controlsWait: Duration {
        #if DEBUG
        if let seconds = DemoLaunch.value("--demo-controls-wait").flatMap(Double.init) { return .seconds(seconds) }
        #endif
        return .seconds(3)
    }
}

extension WatchModel {
    /// The player the mini player controls: YouTube's, when the video is in it, or KoTube's.
    var miniTransport: (any VideoTransport)? {
        if let embedded { return embedded }
        return playback
    }
}
#endif
