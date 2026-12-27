#if !os(tvOS)
import AVKit
import SwiftUI

/// MeTube's player on Mac and iPhone: the video with Liquid Glass controls floating over it.
/// Controls fade out while playing and come back on hover, tap or any key.
struct GlassPlayer: View {
    let session: PlaybackSession
    /// Shown in the speed section ("remembered for …").
    var channelName: String = ""
    var isFullScreen = false
    /// Full screen: the video's title along the top, with the channel under it.
    var title: String = ""
    /// Full screen: the screen's safe area. The picture runs edge to edge; controls, captions and notices
    /// stay inside it (clear of the Dynamic Island, the home indicator, a MacBook's camera notch).
    var safeInsets = EdgeInsets()
    var cornerRadius: CGFloat = 26
    /// The page's player, with the full-screen one over it.
    var isCovered = false
    /// The video being played (iPhone).
    var video: VideoSummary?
    /// Back out of the watch page from the player (iPhone, where the page has no navigation bar).
    var onClose: (() -> Void)?
    /// Leaves full screen (only when `isFullScreen`).
    var onExitFullScreen: (() -> Void)?
    /// Mac: the watch page owns theatre mode and full screen (same window, native animation).
    var isTheatre = false
    var onToggleTheatre: (() -> Void)?
    var onToggleFullScreen: (() -> Void)?
    /// Skips to what plays next (the queue, the playlist, or Autoplay's choice). Nil when nothing
    /// would follow this video: then there is no Next button.
    var onNext: (() -> Void)?
    /// Shows the chapters beside the video (where the page has a place for them).
    var onChapters: (() -> Void)?
    /// Back and Forward through the videos played (iPhone and iPad, which play the next video on the
    /// same page). Nil when there's nowhere to go: then that arrow isn't shown.
    var onBack: (() -> Void)?
    var onForward: (() -> Void)?

    /// The video's one picture layer, and this player's place for it.
    private var host: PlayerLayerHost { session.pictureHost }
    @State private var slot = PictureSlot(.page)
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    /// The wait to hide the controls ran out while paused: they go once the video plays again.
    @State private var heldForPause = false
    @State private var showingSettings = false
    /// A quick-choice menu (held quality or captions) is open: the controls stay up under it.
    @State private var choicesOpen = false
    @State private var showingShortcuts = false
    /// Where the video is shown is being chosen (see `screenButton`).
    @State private var choosingScreen = false
    /// Mac: the side of the picture the pointer is on (-1 or 1; 0 in the middle, or by the bar).
    @State private var pointerSide = 0
    /// Every chapter, over the picture (opened from the chapter line).
    @State private var showingChapters = false
    /// The control bar is too short for everything (small window): drop the total time and PiP.
    @State private var volumeOpen = false
    @State private var barWidth: CGFloat = 1000
    @State private var playerWidth: CGFloat = 0
    @State private var playerHeight: CGFloat = 0
    @State private var narrowBar = false
    /// The big play/pause (or ±10) symbol that pops in the middle after a click.
    @State private var flash: Flash?
    @FocusState private var focused: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// VoiceOver and Switch Control can't reach controls that have faded out: they stay up for both.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    /// The text size chosen in Settings, before the controls' cap: captions follow it.
    @Environment(\.dynamicTypeSize) private var chosenTypeSize
    /// Full screen, pinched out: the picture fills the screen (cropped).
    @State private var fillsScreen = false
    #if os(iOS)
    /// The vertical drag on the video, in points (negative is up).
    @State private var dragY: CGFloat = 0
    @State private var dragVertical: Bool?
    @GestureState private var touching = false
    /// Past the point where letting go completes it (a light tick when crossed).
    @State private var dragArmed = false
    private static let dragThreshold: CGFloat = 70

    private var dragDown: CGFloat { min(max(dragY, 0) / 300, 1) }
    private var dragUp: CGFloat { min(max(-dragY, 0) / 220, 1) }
    private var dragScale: CGFloat {
        if dragY < 0 { return 1 + dragUp * 0.12 }                  // growing toward full screen
        return 1 - dragDown * (isFullScreen ? 0.2 : 0.32)           // shrinking away
    }
    private var dragOffset: CGFloat { dragY > 0 ? dragY * (isFullScreen ? 0.55 : 0.6) : dragY * 0.15 }
    private var dragCorner: CGFloat { dragDown * 28 }
    #endif

    /// The safe area on the camera's side only: the sides in landscape, the top when upright.
    private var pictureInsets: EdgeInsets {
        if safeInsets.leading + safeInsets.trailing > safeInsets.top {
            return EdgeInsets(top: 0, leading: safeInsets.leading, bottom: 0, trailing: safeInsets.trailing)
        }
        return EdgeInsets(top: safeInsets.top, leading: 0, bottom: 0, trailing: 0)
    }

    /// The video's own picture is on screen: drawn, and neither Audio Only nor ended. Otherwise its artwork.
    private var showsPicture: Bool { host.hasPicture && !session.isAudioOnly && !session.hasEnded }
    /// Showing in another place (full screen over this page): the artwork, without a fade.
    private var elsewhere: Bool { !host.shows(in: slot) }

    var body: some View {
        ZStack {
            Color.black
                // Tells the session when it fills the screen: Auto quality asks for more then. Told
                // again when the video changes under a player that stays up (the next one in a queue).
                .onChange(of: ObjectIdentifier(session), initial: true) { if isFullScreen { session.isShownFullScreen = true } }
                .onDisappear { if isFullScreen { session.isShownFullScreen = false } }
                // Looks for AirPlay devices only while a player is up.
                .onPageShowing { $0 ? AirPlayRoutes.shared.playerAppeared() : AirPlayRoutes.shared.playerDisappeared() }
            // Until the first frame, while audio only, and once the video has ended (with Replay over
            // it): the video's thumbnail (what a page zooms out of), not a black box. The two trade
            // places softly: the artwork comes into focus as the picture goes, and leaves once the
            // first frame is drawn.
            ZStack {
                if !showsPicture || elsewhere {
                    // Laid out exactly where the picture is (the video's own shape, clear of the notch in
                    // full screen), and as an overlay so it can never be bigger than the player: left to
                    // size itself, a thumbnail filling a wide screen grew taller than the screen, took
                    // the whole player with it and left the controls off-centre.
                    let fitted = isFullScreen && !fillsScreen
                    Color.clear
                        // The picture's own shape when it's fitted; otherwise the whole player (no ratio
                        // at all: `nil` would mean square).
                        .modifier(PictureShape(ratio: fitted ? CGFloat(session.aspectRatio) : nil))
                        .overlay {
                            // YouTube's 16:9 picture first: the smaller sizes are 4:3 with black bars.
                            RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(session.videoId)/hq720.jpg"), maxPixels: isFullScreen ? 1280 : 720,
                                        fallback: video?.thumbnail.flatMap(URL.init(string:)),
                                        lastResort: URL(string: "https://i.ytimg.com/vi/\(session.videoId)/hqdefault.jpg")) { Color.black }
                        }
                        .clipped()
                        .padding(fitted ? pictureInsets : EdgeInsets())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.softFocus)
                }
                VideoSurface(host: host, slot: slot, rank: isFullScreen ? .fullScreen : .page)
                    // Fades in on its first frame (not the instant Audio Only is turned off, over nothing).
                    .opacity(showsPicture ? 1 : 0)
                    .scaleEffect(session.isAudioOnly ? 0.97 : 1)
                    // Full screen: the whole picture clear of the notch or Dynamic Island, unless pinched out to
                    // fill the screen. Only that edge: the home indicator sits over the picture rather than
                    // leaving a black band below it.
                    .padding(isFullScreen && !fillsScreen ? pictureInsets : EdgeInsets())
                    .animation(.soft, value: fillsScreen)
            }
            .animation(.soft, value: showsPicture)
            // The badge steps aside for iPhone's controls, whose middle is there (the quality button says "Audio" then).
            if session.isAudioOnly && !(controlsVisible && isCompact) {
                Label("Audio Only", systemImage: "headphones")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    // (A word to read, not a control: no glass.)
                    .background(.black.opacity(0.6), in: .capsule)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .allowsHitTesting(false)
            }
            // Taps on the picture land on this layer, *under* the controls, so buttons always get
            // their own taps first (a gesture on the whole player could take them from the buttons).
            Color.clear
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { value in tapped(at: value.location) })

            if session.isBuffering {
                ProgressView().controlSize(.large).tint(.white)
            }
            if session.isConnectionWeak {
                Label("Weak connection", systemImage: "wifi.exclamationmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.black.opacity(0.6), in: .capsule)
                    .environment(\.colorScheme, .dark)
                    .offset(y: 46)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
            if let caption = session.captionText ?? session.captionStatus {
                let style = CaptionStyle.shared
                Text(caption)
                    .font((isCompact ? Font.callout : .title3).weight(.semibold).scaled(by: style.scale))
                    .multilineTextAlignment(.center)
                    // A status ("Getting captions ready…") is quieter than a caption.
                    .foregroundStyle(session.captionText == nil ? .white.opacity(0.75) : style.text)
                    .shadow(color: .black.opacity(style.isOutlined ? 0.9 : 0), radius: 1)
                    .shadow(color: .black.opacity(style.isOutlined ? 0.7 : 0), radius: 3)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(session.captionText == nil ? .black.opacity(0.6) : style.background, in: .rect(cornerRadius: Corner.small, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.horizontal, 40)
                    .padding(.bottom, showControls ? controlsHeight + 16 : 28)
                    .padding(safeInsets)
                    .animation(.easeInOut(duration: 0.25), value: showControls)
                    .allowsHitTesting(false)
                    // (Words to be read, not a control: as large as text is set to be, short of filling the picture.)
                    .environment(\.dynamicTypeSize, min(chosenTypeSize, isCompact ? .accessibility1 : .accessibility3))
            }
            if let flash {
                FlashBadge(flash: flash)
                    .id(flash.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: flash.alignment)
                    .padding(.horizontal, 60)
                    .allowsHitTesting(false)
            }
            controls
                .opacity(showControls && !showingChapters ? 1 : 0)
                // Faded-out buttons mustn't catch taps meant for the picture.
                .allowsHitTesting(showControls && !showingChapters)
                .animation(.easeInOut(duration: 0.25), value: showControls)
                // (White on dark glass whatever the app's look: what's behind them is the video.)
                .environment(\.colorScheme, .dark)
            if showingChapters {
                ChapterPanel(session: session, compact: isCompact, insets: isFullScreen ? safeInsets : EdgeInsets(),
                             onPick: { chapter in
                                 session.jump(to: chapter)
                                 closeChapters()
                             },
                             onClose: closeChapters)
                    .transition(.opacity)
            }
            #if os(iOS)
            // A double tap with the controls hidden: that side's skip button alone, where it sits.
            if let echo = skipEcho, !showControls {
                skipEchoView(forward: echo.forward)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    .allowsHitTesting(false)
            }
            #endif
            if let note {
                Text(note)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(minHeight: 34)
                    .background(.black.opacity(0.6), in: .capsule)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, safeInsets.top + 16)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .allowsHitTesting(false)
            }
            // (Not over the chapter list, whose first chapters they would cover.)
            Group {
            SkipNotice(session: session)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.bottom, showControls ? controlsHeight : 0)
                .padding(safeInsets)
                .animation(.soft, value: session.lastSkip)
                .animation(.soft, value: session.jumpedFrom)
            TastePrompt(session: session, compact: isCompact && !isFullScreen)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.bottom, showControls ? controlsHeight : 0)
                .padding(safeInsets)
                .animation(.soft, value: showControls)
            }
            .environment(\.colorScheme, .dark)
            .opacity(noticesShow ? 1 : 0)
            .allowsHitTesting(noticesShow)
            .animation(.easeInOut(duration: 0.25), value: noticesShow)
        }
        .clipShape(.rect(cornerRadius: isFullScreen ? 0 : cornerRadius, style: .continuous))
        // The controls sit on the picture at a fixed scale: large text sizes mustn't push them into each other.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        #if os(iOS)
        // The video follows the finger: up grows it toward full screen; down shrinks it toward the mini
        // player (or out of full screen). Let go past the point and it goes; short of it, it springs back.
        .clipShape(.rect(cornerRadius: dragCorner, style: .continuous))
        .scaleEffect(dragScale, anchor: .top)
        .offset(y: dragOffset)
        .feels(.tick, trigger: dragArmed)
        .feels(.land, trigger: fillsScreen)
        .simultaneousGesture(MagnifyGesture().onEnded { value in
            guard isFullScreen else { return }
            if value.magnification > 1.1, !fillsScreen { fillsScreen = true; host.setFills(true, in: slot); show(note: "Zoomed to Fill") }
            else if value.magnification < 0.9, fillsScreen { fillsScreen = false; host.setFills(false, in: slot); show(note: "Original") }
        })
        .simultaneousGesture(DragGesture(minimumDistance: 10)
            .updating($touching) { _, on, _ in on = true }
            .onChanged { value in
                if dragVertical == nil {
                    dragVertical = abs(value.translation.height) > abs(value.translation.width) * 1.1
                }
                guard dragVertical == true else { return }
                let dy = value.translation.height
                // Only directions that do something move the video.
                if dy < 0, isFullScreen || onToggleFullScreen == nil { dragY = 0; return }
                if dy > 0, !isFullScreen, onClose == nil { dragY = 0; return }
                dragY = dy
                let armed = abs(dy) > Self.dragThreshold
                if armed != dragArmed { dragArmed = armed }
            }
            .onEnded { value in
                defer { dragVertical = nil; dragArmed = false }
                let dy = value.translation.height
                let predicted = value.predictedEndTranslation.height
                let goes = dragVertical == true && dy != 0
                    && max(abs(dy), abs(predicted) * 0.45) > Self.dragThreshold
                    && (dy > 0) == (predicted > 0 || abs(predicted) < abs(dy))
                if goes, dy > 0 {
                    if isFullScreen { onExitFullScreen?() } else { onClose?() }
                } else if goes, dy < 0, !isFullScreen {
                    onToggleFullScreen?()
                }
                withAnimation(.click) { dragY = 0 }
            },
            // The chapter list has the touches while it's up: going through it isn't dragging the video.
            // On iPad's page neither is swiping up over the video, which scrolls the page.
            including: showingChapters || !(isCompact || isFullScreen) ? .subviews : .all)
        .onInterruptedDrag(touching) {
            dragVertical = nil
            dragArmed = false
            if dragY != 0 { withAnimation(.click) { dragY = 0 } }
        }

        .feels(.tap, trigger: flash?.id)
        #endif
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { playerWidth = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { playerHeight = $0 }
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: .all) { press in
            if press.key == .escape, isFullScreen { if press.phase == .down { onExitFullScreen?() }; return .handled }
            let result = session.handle(press)
            if result == .handled, press.phase == .down { revealControls() }
            return result
        }
        // The bar stays up while an arrow key is held (the wait to hide checks), and for a moment after.
        .onChange(of: session.isKeyScrubbing || session.isKeyingVolume) { _, _ in revealControls(again: true) }
        // Pausing brings the controls up. They stay while paused, but a tap still hides them.
        // Playing again, ones left up go a moment later, as they did when the wait polled for it.
        .onChange(of: session.isPlaying) { _, playing in
            if !playing { revealControls(again: true) } else if heldForPause, controlsVisible { hide(after: .seconds(1)) }
        }
        #if os(macOS)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                revealControls()
                let width = max(playerWidth, 1), byBar = playerHeight > 0 && point.y > playerHeight - 110
                let side = byBar ? 0 : point.x < width * 0.27 ? -1 : point.x > width * 0.73 ? 1 : 0
                if pointerSide != side { pointerSide = side }
            // The pointer has gone elsewhere: the controls go soon after, as they do on their own.
            case .ended: hideSoon()
            }
        }
        // The pointer goes with the controls, and is back as it moves.
        .pointerVisibility(showControls || !session.isPlaying ? .automatic : .hidden)
        #endif
        .onAppear {
            // (Under full screen, the one on top has the keys and the commands.)
            if !isCovered {
                takeKeys()
                registerCommands()
            }
            revealControls()
            #if DEBUG && os(iOS)
            // `--demo-double-tap`: a double tap on the right half after 7 s, then the left after 9 s,
            // as two real taps in quick succession (for checking what shows).
            if CommandLine.arguments.contains("--demo-double-tap") {
                Task {
                    for (delay, x) in [(7.0, 0.8), (2.0, 0.2)] {
                        try? await Task.sleep(for: .seconds(delay))
                        let point = CGPoint(x: (playerWidth > 0 ? playerWidth : 400) * x, y: 80)
                        tapped(at: point)
                        try? await Task.sleep(for: .milliseconds(120))
                        tapped(at: point)
                    }
                }
            }
            #endif
        }
        .onDisappear { hideTask?.cancel() }
        // Back from full screen: the keys and the menus' commands are this player's again.
        .onChange(of: isCovered) { _, covered in
            guard !covered else { return }
            takeKeys()
            registerCommands()
            revealControls()
        }
        #if os(macOS)
        // Done with the search field: the keys are the player's again.
        .keysAfterSearch { if !isCovered { takeKeys() } }
        #endif
        // Another video in the same player (one that loads at once): the keys and menus are its now.
        .onChange(of: ObjectIdentifier(session)) { if !isCovered { registerCommands() } }
        .onDisappear { session.dropCommands(from: commandsId) }
        .sheet(isPresented: $showingShortcuts) { ShortcutsSheet() }
        #if os(iOS)
        .sheet(isPresented: $showingSettings) {
            PlaybackSettingsPanel(session: session, channelName: channelName)
                .presentationDetents([.medium, .large])
        }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Video player")
        // Escape from VoiceOver, Switch Control or the Exit command leaves full screen first (it would
        // otherwise go back a page).
        .accessibilityAction(.escape) { if isFullScreen { onExitFullScreen?() } }
        #if os(macOS)
        .onExitCommand { if isFullScreen { onExitFullScreen?() } }
        #endif
    }

    private var showControls: Bool {
        #if DEBUG
        if CommandLine.arguments.contains("--demo-scrub") { return true }
        #endif
        // (Under the full-screen player, nothing here is seen: its clock and bar needn't follow the video.)
        if isCovered { return false }
        return controlsVisible || showingSettings || choosingScreen || choicesOpen || voiceOver || switchControl
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact && !isFullScreen
        #else
        false
        #endif
    }

    private var hasSteps: Bool { onBack != nil || onForward != nil }

    private var hasRoomForSteps: Bool {
        #if os(macOS)
        !(volumeOpen && playerWidth < 600)
        #else
        playerWidth >= 540 || playerWidth == 0
        #endif
    }
    /// (The device has its own volume buttons, so mute gives way to captions.)
    private var hasRoomForVolume: Bool {
        #if os(macOS)
        true
        #else
        playerWidth >= 600 || playerWidth == 0 || (session.captionTracks.isEmpty && playerWidth >= 400)
        #endif
    }
    /// Picture in Picture and AirPlay: in full screen always, but for a screen or window as narrow as an
    /// iPhone held upright, where the bar would run past its edges and take Exit Full Screen with it.
    private var hasRoomForExtras: Bool {
        isFullScreen ? playerWidth >= 540 || playerWidth == 0 : !narrowBar
    }

    private var controlsHeight: CGFloat { isCompact ? 56 : 96 }

    /// A few words at the top of the picture, for a moment.
    @State private var note: String?
    private func show(note text: String, for seconds: Double = 1.2) {
        withAnimation(.press) { note = text }
        AccessibilityNotification.Announcement(text).post()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            withAnimation(.soft) { if note == text { note = nil } }
        }
    }

    /// The player's keys work from the start, unless something is being typed.
    private func takeKeys() {
        #if os(macOS)
        guard !WindowControl.isTyping else { return }
        #if DEBUG
        WindowControl.keysTakenFor = session.videoId
        #endif
        #endif
        focused = true
    }

    /// Into Picture in Picture or back, or why not.
    private func togglePictureInPicture() {
        if session.isAudioOnly { return show(note: "Picture in Picture needs the video. Audio Only is on.", for: 3) }
        if session.player.isExternalPlaybackActive { return show(note: "Picture in Picture isn't available during AirPlay.", for: 3) }
        let host = host
        Task {
            if await !host.togglePictureInPicture() { show(note: "Picture in Picture isn't available right now.", for: 3) }
        }
    }

    private static var isPhone: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    // MARK: Controls

    /// Whether "Skipped Sponsor" and "More like this?" have room. In the small player the skip and play
    /// buttons are where they'd be, so they come back as the controls go. (VoiceOver reads them either way.)
    private var noticesShow: Bool {
        if showingChapters { return false }
        return !(isCompact && !isFullScreen && showControls) || voiceOver
    }

    @ViewBuilder private var controls: some View {
        ZStack {
            // Dark by the chapter line, the first of the controls: white on a white picture is lost.
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.6), location: 0.6), .init(color: .black.opacity(0.7), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            if isFullScreen, !title.isEmpty {
                // Keeps the title readable over bright video.
                LinearGradient(stops: [.init(color: .black.opacity(0.65), location: 0), .init(color: .black.opacity(0.5), location: 0.15), .init(color: .clear, location: 0.35)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            } else {
                // The top bar's glass is clear, and needs the picture darkened behind it as the bottom's has.
                LinearGradient(stops: [.init(color: .black.opacity(0.6), location: 0), .init(color: .black.opacity(0.52), location: 0.18), .init(color: .clear, location: 0.42)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
            if isCompact { compactControls } else { regularControls.padding(safeInsets) }
            if !isCompact, !(isFullScreen && Self.isPhone), !session.isBuffering { sideSkips.padding(safeInsets) }
            #if os(iOS)
            if isFullScreen, Self.isPhone, !session.isBuffering {
                // As in YouTube's full screen: big back, play/pause and forward in the middle, within thumb reach.
                GlassEffectContainer(spacing: 2) {
                HStack(spacing: 56) {
                    circleButton("gobackward.10", "Back 10 seconds", size: 60, pulse: session.skipsBack) { session.skip(by: -10) }
                    circleButton(session.playSymbol, session.playLabel, size: 80) {
                        session.togglePlayPause()
                    }
                    circleButton("goforward.10", "Forward 10 seconds", size: 60, pulse: session.skipsAhead) { session.skip(by: 10) }
                }
                }
                .padding(safeInsets)
            }
            #endif
        }
        .foregroundStyle(.white)
    }

    /// Mac, iPad and full screen: chapter title, scrubber, and one glass bar.
    private var regularControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                if isFullScreen, !title.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.title3.weight(.semibold)).lineLimit(1)
                        if !channelName.isEmpty {
                            Text(channelName).font(.callout).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                    }
                    .padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 12)
                // The sleep timer counting down, at the top (only while one is set).
                SleepTimerRing(session: session, size: 32, action: { showingSettings = true; revealControls() }, active: showControls)
                    .glassEffect(.overVideo.interactive(), in: .circle)
                    .padding(.top, 6)
            }
            .animation(.soft, value: SleepTimer.shared.isActive)
            Spacer()
            PlayerScrubber(session: session, active: showControls, onScrub: { revealControls() })
                HStack(spacing: 2) {
                    // iPhone full screen has them big in the middle instead.
                    if !(isFullScreen && Self.isPhone) {
                        iconButton(session.playSymbol, session.playLabel, size: 21) {
                            session.togglePlayPause()
                        }
                    }
                    // Next sits with the transport, where every player keeps it. (On iPhone in full
                    // screen the transport is big in the middle, so it leads the bar instead.)
                    if let onNext { iconButton("forward.fill", "Next Video", action: onNext) }
                    if hasSteps, hasRoomForSteps {
                        // Both once there's somewhere to go; the one that can't be used dimmed.
                        iconButton("chevron.backward", "Back") { onBack?() }
                            .disabled(onBack == nil)
                            .opacity(onBack == nil ? 0.35 : 1)
                            .accessibilityHint("Plays the video you watched before this one")
                        iconButton("chevron.forward", "Forward") { onForward?() }
                            .disabled(onForward == nil)
                            .opacity(onForward == nil ? 0.35 : 1)
                            .accessibilityHint("Plays the video you went back from")
                    }
                    if hasRoomForVolume { VolumeControl(session: session, onChange: { revealControls() }, onOpen: { volumeOpen = $0 }) }
                    // The volume's slider takes the time's place where there isn't room for both: the bar
                    // (and the page with it) never grows for it.
                    if !volumeOpen || barWidth > 820 {
                        // With the video's length wherever that fits, else where it is alone. (Left out where
                        // there's no room at all: the bar never makes the player wider.)
                        ViewThatFits(in: .horizontal) {
                            if session.isLive {
                                liveBadge.padding(.leading, 8)
                            } else {
                                HStack(spacing: 12) {
                                    PlayerTimeLabel(session: session, active: showControls)
                                    chapterName(named: true)
                                }
                                .padding(.leading, 8)
                                HStack(spacing: 6) {
                                    PlayerTimeLabel(session: session, active: showControls)
                                    chapterName(named: false)
                                }
                                .padding(.leading, 8)
                                PlayerTimeLabel(session: session, active: showControls).padding(.leading, 8)
                                PlayerTimeLabel(session: session, short: true, active: showControls).padding(.leading, 8)
                            }
                            Color.clear.frame(width: 0, height: 1)
                        }
                        // (Offered all the room there is, before the gap after it.)
                        .layoutPriority(1)
                    }
                    Spacer(minLength: 4)
                    if !session.captionTracks.isEmpty {
                        captionsButton {
                            Image(systemName: session.selectedCaption == nil ? "captions.bubble" : "captions.bubble.fill")
                                .contentTransition(.symbolEffect(.replace))
                                .font(.system(size: 19, weight: .semibold))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .foregroundStyle(session.selectedCaption == nil ? Color.white : Color.metubeRed)
                    }
                    settingsButton(.symbol)
                    if isFullScreen {
                        if hasRoomForExtras {
                            if showsAirPlay { AirPlayButton(player: session.player, size: 44) }
                            iconButton("pip.enter", "Picture in Picture") { togglePictureInPicture() }
                        }
                        iconButton("arrow.down.right.and.arrow.up.left", "Exit Full Screen") { toggleFullScreen() }
                    } else {
                        screenButton
                    }
                }
                // (The symbols' own margins reach past the timeline's ends, so the two line up.)
                .padding(.horizontal, -10)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
                .onGeometryChange(for: Bool.self) { $0.size.width < 720 } action: { narrowBar = $0 }
                .onGeometryChange(for: CGFloat.self) { ($0.size.width / 20).rounded() * 20 } action: { barWidth = $0 }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 8)
    }

    /// Ten seconds back or forward, at the sides of the picture: on a Mac, the side the pointer is on.
    private var sideSkips: some View {
        HStack {
            if showsSide(-1) {
                circleButton("gobackward.10", "Back 10 seconds", size: 56, pulse: session.skipsBack) { session.skip(by: -10) }
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            Spacer()
            if showsSide(1) {
                circleButton("goforward.10", "Forward 10 seconds", size: 56, pulse: session.skipsAhead) { session.skip(by: 10) }
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 30)
        .animation(.click, value: pointerSide)
    }

    private func showsSide(_ side: Int) -> Bool {
        #if os(macOS)
        pointerSide == side || voiceOver || switchControl
        #else
        true
        #endif
    }

    /// One button for every way the video can be shown: in the page, theatre, full screen, Picture in Picture
    /// and on the TV.
    private var screenButton: some View {
        Button { choosingScreen.toggle() } label: {
            Image(systemName: isTheatre ? "rectangle.inset.filled" : "arrow.up.left.and.arrow.down.right")
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .accessibilityLabel("Screen")
        .help("Theatre, full screen, Picture in Picture and more")
        .popover(isPresented: $choosingScreen, arrowEdge: .bottom) {
            HStack(spacing: 4) {
                if let onToggleTheatre {
                    screenChoice("rectangle.split.2x1", "Page", isOn: !isTheatre) { if isTheatre { onToggleTheatre() } }
                    screenChoice("rectangle", "Theatre", isOn: isTheatre) { if !isTheatre { onToggleTheatre() } }
                }
                screenChoice("arrow.up.left.and.arrow.down.right", "Full Screen") { toggleFullScreen() }
                screenChoice("pip.enter", "Picture in Picture") { togglePictureInPicture() }
                if showsAirPlay {
                    VStack(spacing: 2) {
                        AirPlayButton(player: session.player, size: 34)
                        Text("On the TV").font(.caption).foregroundStyle(.muted)
                    }
                    .frame(width: 92, height: 66)
                }
            }
            .padding(8)
            .presentationCompactAdaptation(.popover)
        }
        .onChange(of: choosingScreen) { _, open in if !open { revealControls(again: true) } }
    }

    private func screenChoice(_ symbol: String, _ title: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            choosingScreen = false
            // (Once the choices have gone: they mustn't be what goes full screen.)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                action()
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(height: 24)
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.muted))
            .frame(width: 92, height: 66)
            .background(.primary.opacity(isOn ? 0.1 : 0), in: .rect(cornerRadius: Corner.picture, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// iPhone portrait: big centred transport, quality pill on top, scrubber along the bottom.
    private var compactControls: some View {
        ZStack {
            // While loading, the spinner has the middle to itself.
            if !session.isBuffering {
            GlassEffectContainer(spacing: 2) {
            HStack(spacing: 34) {
                circleButton("gobackward.10", "Back 10 seconds", size: 54, pulse: session.skipsBack) { session.skip(by: -10) }
                circleButton(session.playSymbol, session.playLabel, size: 72) {
                    session.togglePlayPause()
                }
                circleButton("goforward.10", "Forward 10 seconds", size: 54, pulse: session.skipsAhead) { session.skip(by: 10) }
            }
            }
            .transition(.opacity)
            }
            VStack {
                // (Glass beside glass: one container, so they're drawn as one surface.)
                GlassEffectContainer(spacing: 2) {
                // With everything there at once, more than an iPhone's width: the quality says less.
                ViewThatFits(in: .horizontal) {
                    compactTopRow(.full)
                    compactTopRow(.noBadge)
                    compactTopRow(.symbol)
                }
                }
                Spacer()
                VStack(spacing: 6) {
                    PlayerScrubber(session: session, compact: true, active: showControls, onScrub: { revealControls() })
                    HStack {
                        if session.isLive {
                            liveBadge
                        } else {
                            PlayerTimeLabel(session: session, compact: true, active: showControls)
                        }
                        Spacer()
                        if let onNext {
                            // Beside full screen, out of the way of the big transport: a skip is
                            // meant, never brushed on the way to pause.
                            Button { onNext() } label: {
                                Image(systemName: "forward.fill").font(.footnote.weight(.semibold))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.bouncy)
                            .padding(.vertical, -12)
                            .accessibilityLabel("Next Video")
                        }
                        Button { toggleFullScreen() } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.footnote.weight(.semibold))
                                .frame(width: 44, height: 44)  // a full-size touch target
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.bouncy)
                        // (Up and down only, as Next beside it: the two sit evenly, and don't overlap.)
                        .padding(.vertical, -12)
                        .accessibilityLabel("Full Screen")
                    }
                }
            }
            .padding(12)
        }
    }

    /// Along the top of the upright iPhone player, with as much of the quality as there is room for.
    private func compactTopRow(_ quality: SettingsDetail) -> some View {
        HStack(spacing: 8) {
            VideoStepBar(onClose: onClose, onBack: onBack, onForward: onForward, onUse: { revealControls() })
            Spacer()
            if showsAirPlay {
                AirPlayButton(player: session.player, size: 40)
                    .glassEffect(.overVideo.interactive(), in: .circle)
                    .transition(.scale.combined(with: .opacity))
            }
            if !session.captionTracks.isEmpty {
                // On/off at a glance: filled and red when captions are showing.
                captionsButton {
                    Image(systemName: session.selectedCaption == nil ? "captions.bubble" : "captions.bubble.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(session.selectedCaption == nil ? Color.white : Color.metubeRed)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle().inset(by: -2))
                        .glassEffect(.overVideo, in: .circle)
                }
            }
            // (30 and its margin: 40 across, as the buttons beside it.)
            SleepTimerRing(session: session, size: 30, action: { showingSettings = true; revealControls() }, active: showControls)
                .glassEffect(.overVideo.interactive(), in: .circle)
            settingsButton(quality)
                .padding(.horizontal, 2)
                .frame(height: 40)
                .glassEffect(.overVideo, in: .capsule)
        }
    }

    /// The chapter playing, beside the time. Pressed, every chapter: beside the video where the page has them, else
    /// over the picture.
    @ViewBuilder private func chapterName(named: Bool) -> some View {
        if let chapter = session.currentChapter, let index = session.chapters.firstIndex(of: chapter) {
            Button { if let onChapters, !isFullScreen { onChapters() } else { openChapters() } } label: {
                HStack(spacing: 4) {
                    // (Where its name doesn't fit, the way to the chapters is still there.)
                    if named {
                        Text(chapter.title).lineLimit(1)
                        Image(systemName: "chevron.forward").font(.caption2.weight(.bold)).opacity(0.7)
                    } else {
                        Image(systemName: "list.bullet").font(.system(size: 17, weight: .semibold)).frame(width: 36)
                    }
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: 240, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.chapters.count < 2)
            .accessibilityLabel("Chapter \(index + 1) of \(session.chapters.count), \(chapter.title)")
            .accessibilityHint("Shows every chapter.")
        }
    }

    /// The chapter list over the picture: the controls step aside and stay put meanwhile.
    private func openChapters() {
        hideTask?.cancel(); heldForPause = false
        withAnimation(.press) { showingChapters = true }
    }

    private func closeChapters() {
        withAnimation(.press) { showingChapters = false }
        revealControls(again: true)
    }

    /// Live streams: a red dot when at the live edge; tap to jump back to it when behind.
    private var liveBadge: some View {
        Button { session.goLive(); revealControls() } label: {
            HStack(spacing: 6) {
                Circle().fill(session.isAtLiveEdge ? Color.metubeRed : .white.opacity(0.5)).frame(width: 8, height: 8)
                Text("LIVE").font(.caption.weight(.heavy))
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .accessibilityLabel(session.isAtLiveEdge ? "Live" : "Go to live")
    }

    /// How much of the quality the settings button shows beside its gear.
    private enum SettingsDetail { case full, noBadge, symbol }

    private func settingsButton(_ detail: SettingsDetail) -> some View {
        // A tap opens the settings; held (iPhone, iPad) or right-clicked (Mac), just the qualities, to
        // switch in one go.
        #if os(iOS)
        HoldMenuButton(title: "Quality", choices: { qualityList }, action: { showingSettings.toggle() },
                       onMenu: choicesShown,
                       accessibilityLabel: "Playback settings, \(session.qualityLabel)",
                       accessibilityHint: "Hold for qualities") { settingsLabel(detail) }
        #else
        Button { showingSettings.toggle() } label: { settingsLabel(detail) }
            .buttonStyle(.bouncy)
            .accessibilityLabel("Playback settings, \(session.qualityLabel)")
            .help("Playing at \(session.qualityLabel). Quality, speed and more")
            .contextMenu { qualityChoices }
            .popover(isPresented: $showingSettings, arrowEdge: .bottom) {
                PlaybackSettingsPanel(session: session, channelName: channelName).frame(width: 320)
            }
        #endif
    }

    private func settingsLabel(_ detail: SettingsDetail) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isCompact ? "gearshape.fill" : "slider.horizontal.3").font(isCompact ? .callout : .system(size: 19)).fontWeight(.semibold)
            if detail != .symbol { Text(session.qualityLabel).monospacedDigit() }
            if session.isHD, detail == .full {
                Text("HD").font(.caption2.weight(.heavy))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Color.metubeRed, in: .rect(cornerRadius: 4))
            }
        }
        .lineLimit(1)
        .fixedSize()
        .font(.callout.weight(.semibold))
        .padding(.horizontal, 10)
        .frame(height: 40)
        .contentShape(Rectangle())
    }

    #if !os(iOS)
    /// The same choices as the settings' Quality, with the one playing ticked.
    @ViewBuilder private var qualityChoices: some View {
        Picker("Quality", selection: Binding(get: { session.isAudioOnly ? -1 : session.qualityCap == 0 ? 0 : session.pickedHeight },
                                             set: { height in
                                                 if height < 0 { session.setAudioOnly(true) } else { session.setQualityCap(height) }
                                                 revealControls()
                                             })) {
            Text("Auto").tag(0)
            ForEach(session.qualityOptions) { option in Text(option.label).tag(option.height) }
            Text("Audio Only").tag(-1)
        }
        .pickerStyle(.inline)
    }

    /// Captions off, or a language, with the one showing ticked.
    @ViewBuilder private var captionChoices: some View {
        Picker("Captions", selection: Binding(get: { session.selectedCaption },
                                              set: { track in
                                                  if track != nil { session.noteCaptions() }
                                                  session.selectCaption(track)
                                                  revealControls()
                                              })) {
            Text("Off").tag(CaptionTrack?.none)
            ForEach(session.captionTracks, id: \.self) { track in
                Text(track.name).tag(Optional(track))
            }
        }
        .pickerStyle(.inline)
    }

    #endif

    #if os(iOS)
    /// The qualities for a held quality button, the one playing ticked.
    private var qualityList: [HoldChoice] {
        let current = session.isAudioOnly ? -1 : session.qualityCap == 0 ? 0 : session.pickedHeight
        let pick = { (height: Int) in
            if height < 0 { session.setAudioOnly(true) } else { session.setQualityCap(height) }
        }
        return [HoldChoice(title: "Auto", chosen: current == 0) { pick(0) }]
            + session.qualityOptions.map { option in HoldChoice(title: option.label, chosen: current == option.height) { pick(option.height) } }
            + [HoldChoice(title: "Audio Only", chosen: current == -1) { pick(-1) }]
    }

    /// Captions off or a language for a held captions button, the one showing ticked.
    private var captionList: [HoldChoice] {
        [HoldChoice(title: "Off", chosen: session.selectedCaption == nil) { session.selectCaption(nil) }]
            + session.captionTracks.map { track in
                HoldChoice(title: track.name, chosen: session.selectedCaption == track) {
                    session.noteCaptions()
                    session.selectCaption(track)
                }
            }
    }

    /// A held button's menu opened or closed: the controls stay up while it's open, then wait as usual.
    private func choicesShown(_ open: Bool) {
        choicesOpen = open
        if open { hideTask?.cancel(); heldForPause = false } else { revealControls(again: true) }
    }
    #endif

    /// Captions on and off with a tap; held (iPhone, iPad) or right-clicked (Mac), the languages.
    @ViewBuilder private func captionsButton<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        #if os(iOS)
        HoldMenuButton(title: "Captions", choices: { captionList }, action: { session.toggleCaptions(); revealControls() },
                       onMenu: choicesShown,
                       accessibilityLabel: session.selectedCaption == nil ? "Turn captions on" : "Turn captions off",
                       accessibilityHint: "Hold for languages", label: label)
        #else
        Button(action: { session.toggleCaptions(); revealControls() }, label: label)
            .buttonStyle(.bouncy)
            .accessibilityLabel(session.selectedCaption == nil ? "Captions On (C)" : "Captions Off (C)")
            .help(session.selectedCaption == nil ? "Captions On (C)" : "Captions Off (C)")
            .contextMenu { captionChoices }
        #endif
    }

    private func iconButton(_ symbol: String, _ label: String, size: CGFloat = 18, pulse: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: { action(); revealControls() }) {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: size, weight: .semibold))
                .modifier(SkipTurn(symbol: symbol, pulse: pulse))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .accessibilityLabel(label)
        .help(label)
    }

    /// AirPlay, when there's a device to play to (or this is already playing on one).
    private var showsAirPlay: Bool { AirPlayRoutes.shared.available || session.player.isExternalPlaybackActive }

    private func circleButton(_ symbol: String, _ label: String, size: CGFloat, pulse: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: { action(); revealControls() }) {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: size * 0.4, weight: .semibold))
                .modifier(SkipTurn(symbol: symbol, pulse: pulse))
                // (A play triangle centred by its box looks left of centre: nudged to where the eye expects it.)
                .offset(x: symbol.hasPrefix("play") ? size * 0.03 : 0)
                .frame(width: size, height: size)
        }
        .buttonStyle(.bouncy)
        .glassEffect(.overPicture.interactive(), in: .circle)
        .accessibilityLabel(label)
    }

    // MARK: Behaviour

    @State private var lastTap: (time: Date, point: CGPoint)?
    /// The skip button shown by itself after a double tap while the controls are hidden.
    @State private var skipEcho: (forward: Bool, id: UUID)?
    /// A single tap waits this long in case it's the first of a double tap, so the controls don't
    /// flash up and away on the way to a skip.
    @State private var pendingTap: Task<Void, Never>?

    /// Mac: click plays or pauses; a double click goes full screen (and undoes the first click's pause).
    /// iPhone: tap shows or hides the controls; a double tap on either half skips 10 seconds.
    private func tapped(at point: CGPoint) {
        let now = Date.now
        let isDouble = lastTap.map { now.timeIntervalSince($0.time) < 0.3 && hypot($0.point.x - point.x, $0.point.y - point.y) < 40 } ?? false
        lastTap = isDouble ? nil : (now, point)
        #if os(macOS)
        // At its end a click on the picture does nothing by itself: replaying is the Replay button's
        // (and Space's) job, and a stray click mustn't count as watching it again.
        if isDouble {
            if !session.hasEnded { session.togglePlayPause() }  // put play/pause back as it was
            flash = nil
            toggleFullScreen()
        } else if !session.hasEnded {
            togglePlayback()
        }
        #else
        if isDouble {
            pendingTap?.cancel()
            pendingTap = nil
            doubleTap(at: point)
        } else {
            pendingTap?.cancel()
            pendingTap = Task {
                try? await Task.sleep(for: .milliseconds(280))
                guard !Task.isCancelled else { return }
                controlsVisible ? hideNow() : revealControls()
            }
        }
        #endif
    }

    private func togglePlayback() {
        session.togglePlayPause()
        showFlash(session.player.rate == 0 && !session.isAboutToPlay ? "pause.fill" : "play.fill", .center)
        revealControls()
    }

    #if os(iOS)
    /// Skips 10 seconds, and that side's skip button turns: in place when the controls are showing
    /// (they stay as they are), or by itself, where it sits, when they're hidden. Nothing else comes up.
    private func doubleTap(at point: CGPoint) {
        let forward = point.x > (playerWidth > 0 ? playerWidth : 400) / 2
        session.skip(by: forward ? 10 : -10)
        if showControls {
            revealControls()  // keeps them up a little longer
            return
        }
        let id = UUID()
        withAnimation(.press) { skipEcho = (forward, id) }
        Task {
            try? await Task.sleep(for: .seconds(0.75))
            guard skipEcho?.id == id else { return }
            withAnimation(.easeOut(duration: 0.25)) { skipEcho = nil }
        }
    }

    /// Where the skip buttons sit: their size and distance from the middle (as the transport lays
    /// them out), so the lone button appears exactly where the real one is.
    private var skipButtonPlace: (size: CGFloat, offset: CGFloat) {
        if isFullScreen && Self.isPhone { return (60, 40 + 56 + 30) }
        if isCompact { return (54, 36 + 34 + 27) }
        return (56, max(playerWidth / 2 - 30 - 28, 0))
    }

    private func skipEchoView(forward: Bool) -> some View {
        let place = skipButtonPlace
        return Image(systemName: forward ? "goforward.10" : "gobackward.10")
            .font(.system(size: place.size * 0.4, weight: .semibold))
            .foregroundStyle(.white)
            .modifier(SkipTurn(symbol: forward ? "goforward.10" : "gobackward.10", pulse: forward ? session.skipsAhead : session.skipsBack, onAppear: true))
            .frame(width: place.size, height: place.size)
            .background(.black.opacity(0.45), in: .circle)
            .offset(x: forward ? place.offset : -place.offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
    }
    #endif

    private func showFlash(_ symbol: String, _ alignment: Alignment) {
        flash = Flash(symbol: symbol, alignment: alignment)
        let id = flash?.id
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            if flash?.id == id { flash = nil }
        }
    }

    @State private var revealedAt = Date.distantPast

    /// Shows the controls, and hides them again 3 seconds after the last use. `again`: the wait
    /// starts over even if it only just did.
    private func revealControls(again: Bool = false) {
        // (The pointer moving sends this a hundred times a second: the wait to hide starts again twice a second at most.)
        if !again, controlsVisible, let hideTask, !hideTask.isCancelled, Date.now.timeIntervalSince(revealedAt) < 0.5 { return }
        revealedAt = .now
        controlsVisible = true
        hide(after: Self.hideWait)
    }

    /// How long the controls stay after the last use. `--demo-controls-wait <s>` (debug): longer, for
    /// checks driven slower than a hand.
    private static let hideWait: Duration = {
        #if DEBUG
        if let seconds = DemoLaunch.value("--demo-controls-wait").flatMap(Double.init) { return .seconds(seconds) }
        #endif
        return .seconds(3)
    }()

    /// Hides the controls after `wait`, or later if an arrow key is still being held or the video is paused then. Every
    /// way of showing them comes through here, so none can leave them up for good.
    private func hide(after wait: Duration) {
        hideTask?.cancel()
        heldForPause = false
        hideTask = Task {
            try? await Task.sleep(for: wait)
            while !Task.isCancelled, session.isKeyScrubbing || session.isKeyingVolume {
                try? await Task.sleep(for: .seconds(1))
            }
            // Paused, they stay up with nothing waking: playing again starts the wait afresh
            // (the `isPlaying` change below).
            guard !Task.isCancelled else { return }
            guard session.isPlaying else { heldForPause = true; return }
            controlsVisible = false
        }
    }

    #if os(macOS)
    /// The pointer has left the player: hidden in a moment rather than after the full wait.
    private func hideSoon() {
        guard controlsVisible else { return }
        revealedAt = .distantPast  // coming back in shows them again for the full wait at once
        hide(after: .seconds(1))
    }
    #endif

    private func hideNow() {
        hideTask?.cancel(); heldForPause = false
        controlsVisible = false
    }

    /// This player, to the video it gives its commands to.
    @State private var commandsId = UUID()

    private func registerCommands() {
        // The inline player owns full screen; the full-screen copy only exits it.
        guard !isFullScreen || onToggleFullScreen != nil else { return }
        session.take(PlayerCommands(
            toggleTheatre: { onToggleTheatre?() },
            toggleFullScreen: { toggleFullScreen() },
            togglePictureInPicture: { togglePictureInPicture() },
            showShortcuts: { showingShortcuts = true }
        ), from: commandsId)
    }

    /// The watch page owns full screen (it keeps the player, Up Next and the queue across videos).
    private func toggleFullScreen() {
        if let onToggleFullScreen { onToggleFullScreen() } else if isFullScreen { onExitFullScreen?() }
    }

}

/// A skip symbol's arrow turning, quickly, on every skip: clockwise forward, anticlockwise back.
/// `onAppear`: also as it appears (the lone button a double tap brings up arrives with the skip
/// already counted). Other symbols are left as they are.
struct SkipTurn: ViewModifier {
    let symbol: String
    let pulse: Int
    var onAppear = false
    @State private var turns = 0

    func body(content: Content) -> some View {
        turning(content)
            .onChange(of: pulse) { turns += 1 }
            .onAppear { if onAppear { turns += 1 } }
    }

    @ViewBuilder private func turning(_ content: Content) -> some View {
        if symbol.hasPrefix("goforward") {
            content.symbolEffect(.rotate.clockwise.byLayer, options: .speed(6), value: turns)
        } else if symbol.hasPrefix("gobackward") {
            content.symbolEffect(.rotate.counterClockwise.byLayer, options: .speed(6), value: turns)
        } else {
            content
        }
    }
}

struct Flash: Equatable {
    let id = UUID()
    let symbol: String
    let alignment: Alignment
}

/// The symbol that pops up and fades after a click or double tap.
struct FlashBadge: View {
    let flash: Flash
    @State private var shown = false

    var body: some View {
        Image(systemName: flash.symbol)
            .font(.system(size: 28, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 72, height: 72)
            // (It fades as it grows: glass doesn't fade, a plain dark disc does.)
            .background(.black.opacity(0.45), in: .circle)
            .scaleEffect(shown ? 1.15 : 0.7)
            .opacity(shown ? 0 : 1)
            .onAppear { withAnimation(.easeOut(duration: 0.55)) { shown = true } }
    }
}

// MARK: - Volume

/// A player whose sound can be changed: KoTube's, or YouTube's.
@MainActor protocol PlayerVolume: AnyObject {
    var isMuted: Bool { get }
    var volume: Float { get }
    /// Changed with the keys just now.
    var isKeyingVolume: Bool { get }
    func toggleMute()
    func setVolume(_ value: Float)
    func changeVolume(by delta: Float)
}

extension PlaybackSession: PlayerVolume {}

/// Mute button whose slider slides out while the pointer is over it (YouTube). Dragging to zero
/// mutes; dragging up unmutes. Scrolling over it changes the volume too.
struct VolumeControl: View {
    let session: any PlayerVolume
    /// The button's size and its symbol's, to match the buttons beside it (the player's bar, or the Mac's
    /// smaller mini player).
    var side: CGFloat = 44
    var symbolSize: CGFloat = 19
    var onChange: () -> Void = {}
    /// The slider has come out, or gone back in.
    var onOpen: (Bool) -> Void = { _ in }
    @State private var hovering = false
    @State private var dragging = false

    private var isOpen: Bool { hovering || dragging || session.isKeyingVolume }
    private var level: Float { session.isMuted ? 0 : session.volume }

    private var symbol: String {
        switch level {
        case 0: "speaker.slash.fill"
        case ..<0.34: "speaker.wave.1.fill"
        case ..<0.67: "speaker.wave.2.fill"
        default: "speaker.wave.3.fill"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Button { session.toggleMute(); onChange() } label: {
                Image(systemName: symbol)
                    .font(.system(size: symbolSize, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: side, height: side)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bouncy)
            .accessibilityLabel(level == 0 ? "Unmute" : "Mute")
            .help(level == 0 ? "Unmute (M)" : "Mute (M)")
            if isOpen {
                slider
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(.press) { hovering = inside } }
        .onChange(of: isOpen) { _, open in withAnimation(.press) { onOpen(open) } }
        .accessibilityElement(children: .contain)
    }

    private var slider: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3)).frame(height: 4)
                Capsule().fill(.white).frame(width: width * CGFloat(level), height: 4)
                Circle().fill(.white).frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .offset(x: width * CGFloat(level) - 6)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    dragging = true
                    session.setVolume(Float(value.location.x / width))
                    onChange()
                }
                .onEnded { _ in withAnimation(.press) { dragging = false } })
        }
        .frame(width: 72, height: 40)
        .padding(.trailing, 6)
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int(level * 100)) percent")
        .accessibilityAdjustableAction { direction in
            session.changeVolume(by: direction == .increment ? 0.1 : -0.1)
        }
    }
}

// MARK: - Scrubber

/// The progress bar: one segment per chapter, buffered range, SponsorBlock segments in green,
/// and a hover/drag time preview.
/// A fixed shape when there is one to keep, and none (fill what's offered) when there isn't.
private struct PictureShape: ViewModifier {
    let ratio: CGFloat?

    func body(content: Content) -> some View {
        if let ratio { content.aspectRatio(ratio, contentMode: .fit) } else { content }
    }
}

/// "9:22 / 27:55" (just "9:22" when short of room; with the chapter's name when compact).
///
/// A view of its own because the time changes four times a second: read in the player's body, as it
/// was, every one of those redrew the whole player (video, buttons, captions). While the controls
/// are hidden (`active` false) it doesn't follow the time at all.
struct PlayerTimeLabel: View {
    let session: PlaybackSession
    var short = false
    var compact = false
    var active = true

    var body: some View {
        // Hidden: the time as it stands, read without following it (never 0:00 on the way out).
        let now = formatDuration(Int(session.heldTime ?? (active ? session.time : session.currentPosition)))
        let length = formatDuration(Int(session.duration ?? 0))
        if compact {
            let base = "\(now) / \(length)"
            Text(session.currentChapter.map { "\(base) · \($0.title)" } ?? base)
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
        } else {
            let total = Text(short ? "" : " / \(length)").foregroundStyle(.white.opacity(0.6))
            Text("\(now)\(total)")
                .font(.callout.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
        }
    }
}

struct PlayerScrubber: View {
    let session: PlaybackSession
    var compact = false
    /// False while the controls are hidden: the bar then stops following the time (and redrawing
    /// four times a second where nobody can see it).
    var active = true
    var onScrub: () -> Void = {}

    @State private var dragTime: Double?
    @State private var hoverX: CGFloat?
    @GestureState private var touching = false
    #if os(iOS)
    @State private var ticks = ScrubTicks()
    /// Where the video was when the finger started moving it, and whether the finger's way is sideways
    /// (a scrub) or not (a drag of the player, or a slip): decided once, at the start.
    @State private var dragFrom: Double?
    @State private var dragSideways: Bool?
    #endif

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let duration = max(session.duration ?? 1, 1)
            let shown = dragTime ?? session.heldTime ?? (active ? session.time : session.currentPosition)
            let dragging = dragTime != nil || session.isKeyScrubbing
            // It swells under the pointer, and further while it's moved, the chapter it's in most of all.
            let barHeight: CGFloat = dragging ? (compact ? 11 : 13) : hoverX != nil ? 9 : (compact ? 5 : 6)
            let inHand: CGFloat = compact ? 16 : 20
            ZStack(alignment: .leading) {
                HStack(spacing: session.chapters.count > 1 ? 3 : 0) {
                    ForEach(segments(duration: duration), id: \.start) { segment in
                        let fraction = segment.length / duration
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.25))
                            Capsule().fill(.white.opacity(0.35))
                                .frame(width: fill(segment, until: active ? session.loadedUntil : session.currentLoadedUntil) * width * fraction)
                            Capsule().fill(.white)
                                .frame(width: fill(segment, until: shown) * width * fraction)
                        }
                        .frame(width: max(width * fraction - (session.chapters.count > 1 ? 3 : 0), 1),
                               height: dragging && shown >= segment.start && shown < segment.start + segment.length ? inHand : barHeight)
                    }
                }
                .frame(height: inHand)
                ForEach(session.skipSegments) { segment in
                    Capsule().fill(Color.sponsorGreen)
                        .frame(width: max(width * (segment.end - segment.start) / duration, 3), height: barHeight)
                        .offset(x: width * segment.start / duration)
                        .accessibilityHidden(true)
                }
                if let label = previewLabel(width: width, duration: duration) {
                    let size = bubbleSize
                    let half = size.width / 2 + 8
                    previewBubble(label, duration: duration)
                        .position(x: min(max(label.x, half), max(width - half, half)), y: -(size.height / 2) - 12)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            #if os(iOS)
            // A finger moves the video from where it is, only when it moves sideways: a touch, a tap or the
            // start of dragging the player down never jumps it to wherever the finger happened to land.
            .gesture(DragGesture(minimumDistance: 8)
                .updating($touching) { _, on, _ in on = true }
                .onChanged { value in
                    if dragSideways == nil { dragSideways = abs(value.translation.width) > abs(value.translation.height) }
                    guard dragSideways == true else { return }
                    let from = dragFrom ?? session.currentPosition
                    dragFrom = from
                    let time = min(max(from + Double(value.translation.width / width) * duration, 0), duration)
                    dragTime = time
                    session.beginScrub()
                    session.scrub(to: time)  // the picture follows the drag
                    onScrub()
                    ticks.update(time: time, duration: duration, chapters: session.chapters)
                }
                .onEnded { value in
                    defer {
                        dragSideways = nil
                        dragFrom = nil
                        dragTime = nil
                        ticks.reset()
                    }
                    guard dragSideways == true, let from = dragFrom else { return }
                    session.endScrub(at: min(max(from + Double(value.translation.width / width) * duration, 0), duration))
                })
            #else
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touching) { _, on, _ in on = true }
                .onChanged { value in
                    let time = min(max(value.location.x / width, 0), 1) * duration
                    dragTime = time
                    onScrub()
                    // Pressed, and not moved yet: a click, so far. (A hand rarely holds a mouse quite still.)
                    guard session.isScrubbing || abs(value.translation.width) >= 3 else { return }
                    session.beginScrub()
                    session.scrub(to: time)  // the picture follows the drag
                }
                .onEnded { value in
                    let time = min(max(value.location.x / width, 0), 1) * duration
                    if session.isScrubbing { session.endScrub(at: time) } else { session.jump(to: time) }
                    dragTime = nil
                })
            #endif
            // Taken over by the system part-way: the video goes back to where it was, and plays on (it's
            // paused while the bar is dragged, and would have stayed so).
            .onInterruptedDrag(touching) {
                guard dragTime != nil else { return }
                #if os(iOS)
                dragSideways = nil
                dragFrom = nil
                ticks.reset()
                #endif
                dragTime = nil
                session.cancelScrub()
            }
            #if os(macOS)
            .onContinuousHover { phase in
                if case .active(let point) = phase { hoverX = point.x } else { hoverX = nil }
            }
            #endif
        }
        // A tall strip to grab (a finger needn't land on the thin bar itself), laid out as if it
        // were only as tall as it looks.
        .frame(height: compact ? 40 : 32)
        .padding(.vertical, compact ? -12 : -6)
        .animation(.click, value: hoverX != nil)
        .animation(.click, value: dragTime != nil || session.isKeyScrubbing)
        #if DEBUG
        // `--demo-scrub`: hold the preview open at 40% (for checking its look).
        .onAppear {
            if CommandLine.arguments.contains("--demo-scrub") {
                Task { try? await Task.sleep(for: .seconds(6)); dragTime = (session.duration ?? 10) * 0.4 }
            }
        }
        #endif
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(formatDuration(Int(active ? session.time : session.currentPosition))) of \(formatDuration(Int(session.duration ?? 0)))")
        .accessibilityAdjustableAction { direction in
            session.skip(by: direction == .increment ? 10 : -10)
        }
    }

    private struct Segment { let start: Double; let length: Double }

    private func segments(duration: Double) -> [Segment] {
        // (Not one past the end, as every chapter is until the length is known: the bar would run off its box.)
        let later = session.chapters.map(\.start).filter { $0 > 0 && $0 < duration }
        guard session.chapters.count > 1, !later.isEmpty else { return [Segment(start: 0, length: duration)] }
        let starts = [0] + later
        return starts.enumerated().map { index, start in
            let end = index + 1 < starts.count ? starts[index + 1] : duration
            return Segment(start: start, length: max(end - start, 0.01))
        }
    }

    /// How much of `segment` is filled up to `time`, 0...1.
    private func fill(_ segment: Segment, until time: Double) -> CGFloat {
        CGFloat(min(max((time - segment.start) / segment.length, 0), 1))
    }

    private func previewLabel(width: CGFloat, duration: Double) -> (text: String, x: CGFloat, seconds: Double)? {
        let time: Double
        let x: CGFloat
        if let held = dragTime ?? session.heldTime { time = held; x = width * held / duration } else if let hoverX { time = Double(hoverX / width) * duration; x = hoverX } else { return nil }
        let chapter = session.chapters.last { $0.start <= time }
        return (formatDuration(Int(time)) + (chapter.map { " · \($0.title)" } ?? ""), x, time)
    }

    /// Width and height of the preview bubble (the frame, its time line and padding).
    private var bubbleSize: CGSize {
        guard let board = session.previewFrames?.storyboard else { return CGSize(width: 120, height: 30) }
        let width: CGFloat = compact ? 150 : 210
        return CGSize(width: width + 12, height: width * CGFloat(board.height) / CGFloat(board.width) + 12 + 30)
    }

    /// The frame under your finger (or pointer) with its time (and chapter), in glass over the video.
    private func previewBubble(_ label: (text: String, x: CGFloat, seconds: Double), duration: Double) -> some View {
        VStack(spacing: 6) {
            if let frames = session.previewFrames {
                let _ = frames.loaded  // redraw when another sheet arrives
                let width: CGFloat = compact ? 150 : 210
                let height = width * CGFloat(frames.storyboard.height) / CGFloat(frames.storyboard.width)
                Group {
                    if let image = frames.frame(at: label.seconds, duration: duration) {
                        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.black.opacity(0.45))
                    }
                }
                .frame(width: width, height: height)
                .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
            }
            Text(label.text)
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .padding(.horizontal, 6)
        }
        .padding(6)
        .frame(maxWidth: session.previewFrames == nil ? nil : bubbleSize.width)
        .glassEffect(.overVideo, in: .rect(cornerRadius: Corner.card, style: .continuous))
        .fixedSize()
    }
}

// MARK: - Settings panel

/// One choice of a row of them in the settings: filled when it's the one. All of it takes the press.
private struct PanelChip: View {
    let title: String
    let selected: Bool
    /// As wide as its share of the row.
    var fills = false

    var body: some View {
        Text(title)
            .font(.callout.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(fills ? 0.7 : 1)
            .fixedSize(horizontal: !fills, vertical: false)
            .padding(.horizontal, fills ? 4 : 14)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: 36)
            .foregroundStyle(selected ? AnyShapeStyle(.background) : AnyShapeStyle(.primary))
            .background(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.1)), in: .capsule)
            .contentShape(Rectangle().inset(by: -4))
    }
}

/// Quality, speed, audio, captions and sponsor skipping: a popover on the Mac, a sheet on iPhone.
struct PlaybackSettingsPanel: View {
    let session: PlaybackSession
    let channelName: String
    @AppStorage(PlaybackPreferences.sponsorBlockKey) private var skipSponsors = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                header("Quality")
                qualityRow("Auto", note: session.autoNote,
                           selected: !session.isAudioOnly && session.qualityCap == 0) { session.setQualityCap(0) }
                ForEach(session.qualityOptions) { option in
                    qualityRow(option.label, note: option.height >= 1440 ? "VP9" : nil,
                               selected: !session.isAudioOnly && session.pickedHeight == option.height) {
                        session.setQualityCap(option.height)
                    }
                }
                qualityRow("Audio Only", note: "No video, less data", selected: session.isAudioOnly) {
                    session.setAudioOnly(true)
                }
                Divider().padding(.vertical, 6)

                header(channelName.isEmpty ? "Speed" : "Speed · remembered for \(channelName)")
                HStack(spacing: 6) {
                    ForEach(PlaybackPreferences.speeds.filter { $0 >= 0.75 && $0 <= 2 }, id: \.self) { speed in
                        let selected = abs(session.speed - speed) < 0.01
                        Button { session.setSpeed(speed) } label: {
                            PanelChip(title: speed == 1 ? "1×" : speed.formatted(.number.precision(.fractionLength(0...2))),
                                      selected: selected, fills: true)
                        }
                        .buttonStyle(.bouncy)
                        .accessibilityLabel(speed == 1 ? "Normal speed" : "\(speed.formatted()) times speed")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 6)

                sleepTimer

                if !session.captionTracks.isEmpty {
                    // Rows with a checkmark, like Quality: it's obvious whether captions are on, and which.
                    Divider().padding(.vertical, 6)
                    header(session.selectedCaption == nil ? "Captions · Off" : "Captions · On")
                    qualityRow("Off", note: nil, selected: session.selectedCaption == nil) { session.selectCaption(nil) }
                    ForEach(session.captionTracks, id: \.self) { track in
                        qualityRow(track.name, note: DeviceCaptions.isDeviceTrack(track) ? "On this device" : track.isAuto ? "Auto-generated" : nil,
                                   selected: session.selectedCaption == track) {
                            session.noteCaptions()
                            session.selectCaption(track)
                        }
                    }
                }
                if session.audioOptions.count > 1 {
                    Divider().padding(.vertical, 6)
                    header("Audio")
                    ForEach(session.audioOptions, id: \.self) { option in
                        qualityRow(option.displayName, note: nil, selected: session.selectedAudio == option) { session.selectAudio(option) }
                    }
                }
                Divider().padding(.vertical, 6)
                Toggle("Loop this video", isOn: Binding(get: { session.loops }, set: { session.loops = $0 }))
                    .padding(.horizontal, 10)
                Toggle("Skip sponsors", isOn: $skipSponsors)
                    .padding(.horizontal, 10)
                    .tint(.green)
            }
            .padding(12)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// Off, 15–90 minutes, or the end of this video; counts down while set.
    private var sleepTimer: some View {
        let timer = SleepTimer.shared
        return VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 6)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                header(timer.remaining(at: context.date).map { "Sleep Timer · \($0)" } ?? "Sleep Timer")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip("Off", selected: timer.mode == .off) { timer.set(.off) }
                    ForEach(SleepTimer.choices, id: \.self) { minutes in
                        chip("\(minutes)m", selected: timer.mode == .minutes(minutes)) { timer.set(.minutes(minutes)) }
                    }
                    chip("End of Video", selected: timer.mode == .endOfVideo) { timer.set(.endOfVideo) }
                }
                .padding(.horizontal, 6)
            }
        }
        .feels(.tick, trigger: timer.mode)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { PanelChip(title: title, selected: selected) }
            .buttonStyle(.bouncy)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func header(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 4)
    }

    private static var rowHeight: CGFloat {
        #if os(iOS)
        44
        #else
        34
        #endif
    }

    private func qualityRow(_ title: String, note: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").font(.footnote.weight(.bold)).opacity(selected ? 1 : 0)
                Text(title).fontWeight(.semibold)
                Spacer()
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: Self.rowHeight)
            .background(selected ? AnyShapeStyle(.primary.opacity(0.1)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Corner.picture, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#endif

#if os(iOS)
import UIKit

/// Scrubbing haptics: a very light tick each time the drag passes 1% of the video (so a fast drag
/// purrs and a slow one ticks gently), and a firmer tap when it crosses into another chapter. Ticks
/// are at least 30 ms apart, so it never turns into a buzz.
@MainActor
final class ScrubTicks {
    private let tick = UISelectionFeedbackGenerator()
    private let chapterTap = UIImpactFeedbackGenerator(style: .light)
    private var lastStep: Int?
    private var lastChapter: Int?
    private var lastFired = Date.distantPast

    func update(time: Double, duration: Double, chapters: [Chapter]) {
        let step = Int(time / max(duration / 100, 0.001))
        let chapter = chapters.lastIndex { $0.start <= time }
        defer { lastStep = step; lastChapter = chapter }
        guard let lastStep else {  // drag just started: get the engine ready
            tick.prepare(); chapterTap.prepare()
            return
        }
        guard Date.now.timeIntervalSince(lastFired) > 0.03 else { return }
        if chapters.count > 1, chapter != lastChapter {
            chapterTap.impactOccurred(intensity: 0.7)
            lastFired = .now
        } else if step != lastStep {
            tick.selectionChanged()
            lastFired = .now
        }
    }

    func reset() { lastStep = nil; lastChapter = nil }
}
#endif

#if !os(tvOS)
/// The player's top left on iPhone, iPad and Mac: minimise (iPhone), then Back and Forward through the
/// videos played, as in a browser. Both arrows show once there's somewhere to go, the one that can't
/// be used dimmed. Also over a video that's loading or can't play, so there's always a way on.
struct VideoStepBar: View {
    var onClose: (() -> Void)?
    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    /// Any button used (the player keeps its controls up a little longer).
    var onUse: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            if let onClose {
                Button { onClose(); onUse() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 40, height: 40)
                        // (Drawn at 40, the size of the other round controls beside it; pressed anywhere in 44.)
                        .contentShape(Rectangle().inset(by: -2))
                }
                .buttonStyle(.bouncy)
                .glassEffect(.overVideo.interactive(), in: .circle)
                .accessibilityLabel("Close")
            }
            if onBack != nil || onForward != nil {
                HStack(spacing: 0) {
                    arrow("chevron.backward", "Back", hint: "Plays the video you watched before this one", action: onBack)
                    arrow("chevron.forward", "Forward", hint: "Plays the video you went back from", action: onForward)
                }
                .frame(height: 40)
                .glassEffect(.overVideo.interactive(), in: .capsule)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .foregroundStyle(.white)
        .animation(.press, value: onBack == nil)
        .animation(.press, value: onForward == nil)
    }

    private func arrow(_ symbol: String, _ label: String, hint: String, action: (() -> Void)?) -> some View {
        Button { action?(); onUse() } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle().inset(by: -2))
        }
        .buttonStyle(.bouncy)
        .disabled(action == nil)
        .opacity(action == nil ? 0.35 : 1)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }
}
#endif


