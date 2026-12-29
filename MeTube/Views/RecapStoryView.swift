import AVFoundation
import SwiftUI

/// Whose recap it is, for the first and last cards.
struct RecapOwner {
    let name: String
    let photo: Data?
    let color: Color

    init(_ profile: Profile?) {
        name = profile?.name ?? Profiles.mainDefaultName
        photo = profile?.photo
        color = profile?.color ?? Profiles.color(0)
    }
}

/// The cards of a recap, in the order they're told. Cards with nothing to say are left out.
enum RecapCard: Int, CaseIterable, Identifiable {
    case intro, time, topChannel, channels, videos, interests, music, podcasts, noListening, clock, rhythm, binge, finish, koTube, discoveries, moments, personality, summary

    var id: Int { rawValue }

    static func cards(for recap: Recap) -> [RecapCard] {
        allCases.filter { card in
            switch card {
            case .topChannel: !recap.topChannels.isEmpty
            case .channels: recap.topChannels.count >= 3
            case .videos: !recap.topVideos.isEmpty
            case .interests: !recap.interests.isEmpty
            case .music: recap.music != nil
            case .podcasts: recap.podcasts != nil
            // Neither: one short card says so, rather than the story passing over it.
            case .noListening: recap.music == nil && recap.podcasts == nil
            case .binge: recap.binge != nil
            case .clock: recap.sittings >= 5
            case .rhythm: recap.totalSeconds > 0
            case .finish: recap.finishRate != nil || recap.longestSitting != nil
            case .discoveries: !recap.newChannels.isEmpty || recap.likes > 0 || recap.watchLaterAdded > 0
            // Two moments at least, or it's not much of a card.
            case .moments: RecapLines.moments(recap).count >= 2
            // What KoTube spared you, so only when something was watched in it.
            case .koTube: recap.appViewings > 0
            default: true
            }
        }
    }

    /// How long the card stays before moving on by itself.
    var duration: TimeInterval {
        switch self {
        case .intro, .noListening: 5
        case .channels, .videos, .interests, .music, .podcasts, .clock, .moments, .personality: 9
        default: 7
        }
    }

    /// What Select plays on Apple TV (elsewhere every video on a card can be tapped).
    func featuredVideo(in recap: Recap) -> RecapVideo? {
        switch self {
        case .videos: recap.topVideos.first
        case .music: recap.music?.topSongs.first
        case .podcasts: recap.podcasts?.longest
        case .finish: recap.longestSitting
        default: nil
        }
    }

    var theme: RecapTheme {
        switch self {
        case .intro: RecapTheme(1, 0.27, 0.23, 0.55, 0.1, 0.45, 0.12, 0.05, 0.25)
        case .time: RecapTheme(0.1, 0.35, 0.95, 0.1, 0.65, 0.75, 0.05, 0.1, 0.35)
        case .topChannel: RecapTheme(1, 0.55, 0.15, 0.95, 0.25, 0.45, 0.35, 0.05, 0.25)
        case .channels: RecapTheme(0.55, 0.3, 0.95, 0.25, 0.2, 0.75, 0.08, 0.06, 0.3)
        case .videos: RecapTheme(0.95, 0.2, 0.25, 0.95, 0.5, 0.15, 0.3, 0.05, 0.1)
        case .interests: RecapTheme(0.2, 0.45, 0.95, 0.5, 0.2, 0.7, 0.07, 0.05, 0.25)
        case .music: RecapTheme(0.1, 0.8, 0.45, 0.05, 0.45, 0.55, 0.02, 0.1, 0.14)
        case .podcasts: RecapTheme(0.95, 0.5, 0.15, 0.6, 0.2, 0.55, 0.14, 0.05, 0.22)
        case .noListening: RecapTheme(0.3, 0.42, 0.55, 0.16, 0.22, 0.4, 0.05, 0.07, 0.16)
        case .binge: RecapTheme(0.98, 0.3, 0.35, 0.75, 0.15, 0.5, 0.2, 0.04, 0.16)
        case .clock: RecapTheme(0.2, 0.2, 0.6, 0.45, 0.25, 0.85, 0.05, 0.05, 0.2)
        case .rhythm: RecapTheme(0.1, 0.7, 0.45, 0.1, 0.5, 0.6, 0.03, 0.2, 0.2)
        case .finish: RecapTheme(0.1, 0.6, 0.8, 0.2, 0.35, 0.9, 0.04, 0.12, 0.3)
        case .koTube: RecapTheme(1, 0.27, 0.23, 0.45, 0.05, 0.08, 0.08, 0.02, 0.04)
        case .discoveries: RecapTheme(0.95, 0.35, 0.65, 0.6, 0.25, 0.9, 0.2, 0.05, 0.3)
        case .moments: RecapTheme(0.25, 0.55, 0.95, 0.85, 0.45, 0.25, 0.05, 0.1, 0.25)
        case .personality: RecapTheme(1, 0.75, 0.2, 0.95, 0.35, 0.3, 0.4, 0.1, 0.35)
        case .summary: RecapTheme(0.3, 0.12, 0.35, 0.12, 0.12, 0.3, 0.05, 0.03, 0.1)
        }
    }
}

/// A recap, told as full-screen cards: they move on by themselves, tap (or click, or press →) to go
/// on, tap the left edge to go back, hold to pause, swipe down to close. A video or channel on a card
/// opens over the story when tapped (the story waits), and closing it carries the story on.
struct RecapStoryView: View {
    let period: RecapPeriod
    let owner: RecapOwner
    /// How to close when it isn't a sheet or cover (the Mac shows it over the whole window).
    var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var recap: Recap?
    @State private var captions: RecapCaptions?
    @State private var cards: [RecapCard] = []
    @State private var index = 0
    /// A finger (or the mouse button) held down on the card.
    @GestureState private var pressing = false
    /// Paused with Space on the Mac or Play/Pause on the Apple TV remote.
    @State private var pausedByUser = false
    /// How long the card showing has been up. It names the card it is for: read for any other card
    /// (in the instant after a move, before it has been started afresh) it counts as nothing, so a
    /// card skipped near its end can never hand its "nearly over" to the next one.
    @State private var timing = CardTiming(index: 0, elapsed: 0, runStart: .now)
    private var shownSoFar: TimeInterval { timing.index == index ? timing.elapsed : 0 }
    private var runStart: Date { timing.index == index ? timing.runStart : .now }
    @State private var restarts = 0
    #if os(macOS) || os(tvOS)
    @FocusState private var focused: Bool
    #endif

    private var card: RecapCard? { cards.indices.contains(index) ? cards[index] : nil }
    /// Which way the last move went, so cards slide in from that side.
    @State private var forward = true
    /// The top bar's height (progress, title and close), which the cards start below.
    @State private var barHeight: CGFloat = 0
    /// A touch that has stayed down long enough to be a hold (a pause), not a tap.
    @State private var held = false
    /// The card that was showing when the finger now (or last) on the screen went down, and whether
    /// that touch became a hold. See `touched(forward:)`.
    @State private var touchIndex: Int?
    @State private var touchWasHold = false
    /// The sheet saying why the personality is what it is (the story waits while it's up).
    @State private var showingPersonality = false
    /// What each card is about, quietly, under the cards.
    @State private var soundtrack = RecapSoundtrack()
    @AppStorage(RecapSoundtrack.enabledKey) private var soundtrackOn = true
    /// KoTube videos that were playing when the story opened: paused for it, and carried on when it
    /// closes (unless a video was picked from it, which plays instead).
    @State private var heldVideos: [any VideoTransport] = []
    /// The room below the card's words (see `RecapPictureRoom`).
    @State private var pictureRoom: CGFloat?
    /// A video or channel picked on a card, open over the story.
    @State private var opened: RecapOpened?
    @State private var channelOpener = RecapChannelOpener()
    /// The floating video: the corner it was dragged to (-1: never moved) and the height it was pinched to (0: never).
    @AppStorage("recap.window.corner") private var windowPlace = -1
    @AppStorage("recap.window.height") private var windowHeight = 0.0
    @State private var windowHeld = false
    @Namespace private var windowSpace

    /// Not moving on: held, in the background, with VoiceOver (it reads at its own pace), or at the end.
    private var paused: Bool {
        pressing || windowHeld || pausedByUser || showingPersonality || opened != nil || scenePhase != .active || voiceOver || card == nil || card == .summary
    }

    /// The card showing, its background, the bar over it and the soundtrack's picture.
    private var stage: some View {
        GeometryReader { geometry in
            ZStack {
                // To the very edges of the display; each card's colours cross-fade into the next. It never
                // moves: only the card slides, so nothing behind the story can show at its edges.
                RecapBackground(theme: card?.theme ?? RecapCard.intro.theme, paused: paused)
                    .id(card)
                    .transition(.opacity)
                    .ignoresSafeArea()
                // The card alone slides, inside the safe area, clipped to it: one that asks for more room
                // is fitted or clipped, never allowed past the edges.
                content
                    .frame(maxWidth: RecapMetrics.columnWidth)
                    .padding(.horizontal, RecapMetrics.sidePadding)
                    // Clear of the progress bar and title, whatever their size on this device.
                    .padding(.top, max(RecapMetrics.topPadding, barHeight + RecapMetrics.barGap))
                    .padding(.bottom, RecapMetrics.bottomPadding)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            // The bar belongs to the story, not a card: it stays put while cards change.
            .overlay(alignment: .top) {
                topBar.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
            }
            // A video on the soundtrack is seen too: a small picture floating in the corner below the
            // card's words, as large as the room there allows; with too little room, in the top bar
            // where its name is. Under the gestures, so a tap on it still turns the card.
            #if os(tvOS)
            .overlay(alignment: .bottomTrailing) {
                if let height = floatingHeight, let playing = soundtrack.playing {
                    RecapMiniPicture(pick: playing, height: height)
                        .id(playing.videoId)
                        .padding(.trailing, RecapMetrics.sidePadding - 6)
                        .padding(.bottom, RecapMetrics.miniPictureBottom)
                        .transition(.scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            #endif
            .onPreferenceChange(RecapPictureRoom.self) { pictureRoom = $0 }
            .animation(.smooth(duration: 0.45), value: soundtrack.playing?.videoId)
            .contentShape(Rectangle())
            #if !os(tvOS)
            .storyGestures(width: geometry.size.width, pressing: $pressing,
                           tap: { touched(forward: $0, isTap: true) }, swipe: { touched(forward: $0, isTap: false) }, close: close)
            // Over the story's own gestures: it's dragged to any corner, pinched larger or smaller, and
            // stays where it was put on every card.
            .overlay {
                if let height = floatingHeight, let playing = soundtrack.playing {
                    RecapFloatingWindow(pick: playing, height: height, top: barHeight + RecapMetrics.barGap, held: $windowHeld,
                                        place: $windowPlace, customHeight: $windowHeight, namespace: windowSpace) { openWindow(playing) }
                        .transition(.scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            #endif
        }
    }

    var body: some View {
        stage
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .background(.black)
            #if os(iOS)
            .statusBarHidden()
            #endif
            .task { await load() }
            // The story has the stage: a KoTube video that was playing (on a page, in the mini player, in
            // Picture in Picture) pauses while it's open.
            .onAppear {
                heldVideos = PlaybackSession.pauseEverything()
                channelOpener.open = { channel in opened = .channel(channel) }
            }
            .environment(soundtrack)
            .environment(\.recapChannelOpener, channelOpener)
            #if os(tvOS)
            .fullScreenCover(item: $opened, onDismiss: backToStory) { RecapOpenedPage(opened: $0) }
            #else
            .sheet(item: $opened, onDismiss: backToStory) { page in
                RecapOpenedPage(opened: page).modifier(GrowsFromWindow(opened: page, namespace: windowSpace))
            }
            .onChange(of: opened?.id) { old, new in if new == nil, let old { backToWindow(old) } }
            #endif
            #if os(tvOS)
            // The whole screen on Apple TV, like the story it comes from.
            .fullScreenCover(isPresented: $showingPersonality) {
                if let recap { RecapPersonalityDetails(recap: recap) }
            }
            #else
            .sheet(isPresented: $showingPersonality) {
                if let recap { RecapPersonalityDetails(recap: recap) }
            }
            #endif
            .task(id: AdvanceKey(index: index, paused: paused, restarts: restarts)) { await autoAdvance() }
            .onChange(of: paused) { _, nowPaused in
                var current = timing.index == index ? timing : CardTiming(index: index, elapsed: 0, runStart: .now)
                if nowPaused { current.elapsed += Date.now.timeIntervalSince(current.runStart) } else { current.runStart = .now }
                timing = current
            }
            // Three fingers turn the cards, and the new card is what's read next.
            .accessibilityScrollAction { edge in
                switch edge {
                case .leading, .top: previous()
                case .trailing, .bottom: next()
                }
            }
            .onChange(of: index) {
                if voiceOver {
                    Task {
                        // (Once the card before has gone.)
                        try? await Task.sleep(for: .milliseconds(600))
                        AccessibilityNotification.ScreenChanged().post()
                    }
                }
                timing = CardTiming(index: index, elapsed: 0, runStart: .now)
            }
            .storyHaptics(index: index, held: held)
            .task(id: pressing) { await noteHold() }
            .onChange(of: pressing) { _, down in
                if down { touchIndex = index; touchWasHold = false }
            }
            .onChange(of: held) { _, isHeld in if isHeld { touchWasHold = true } }
            #if os(macOS) || os(tvOS)
            // Back from the details: the keys (and the remote) are the story's again.
            .onChange(of: showingPersonality || opened != nil) { _, showing in if !showing { focused = true } }
            #endif
            // The soundtrack rests while the story is held or out of sight, and ends with it.
            .onChange(of: held || pausedByUser || opened != nil || scenePhase != .active) { _, resting in soundtrack.setPaused(resting) }
            .onChange(of: soundtrackOn) { _, on in
                if on { followSoundtrack() } else { soundtrack.stop() }
            }
            .onChange(of: index) { followSoundtrack() }
            // The story plays by itself: the device stays awake for it, unless it's been paused.
            .onChange(of: pausedByUser, initial: true) { _, resting in StayAwake.shared.set(!resting, for: soundtrack) }
            .onDisappear {
                StayAwake.shared.set(false, for: soundtrack)
                let carryOn = heldVideos.filter { !$0.isOver }
                heldVideos = []
                if carryOn.isEmpty {
                    soundtrack.stop()
                } else {
                    // Silent at once, not fading out under the video coming back.
                    soundtrack.stopNow()
                    carryOn.forEach { $0.resume() }
                }
            }
            #if os(macOS)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.rightArrow) { next(); return .handled }
            .onKeyPress(.leftArrow) { previous(); return .handled }
            .onKeyPress(.space) { pausedByUser.toggle(); return .handled }
            .onAppear { focused = true }
            #elseif os(tvOS)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onMoveCommand { direction in
                switch direction {
                case .left: previous()
                case .right: next()
                default: break
                }
            }
            .onPlayPauseCommand { pausedByUser.toggle() }
            .onExitCommand { close() }
            .onTapGesture { select() }
            .onAppear { focused = true }
            #endif
    }

    @ViewBuilder private var content: some View {
        if let recap, let captions, let card {
            if recap.hasEnough {
                RecapCardView(card: card, recap: recap, captions: captions, owner: owner,
                              onPlay: play, onReplay: replay, onDone: close, onPersonality: { showingPersonality = true })
                    .id(card)
                    // Slides the way the story is going (on to the next card, or back), cross-fading,
                    // so one card hands over to the next rather than vanishing and reappearing.
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: forward ? 44 : -44)),
                                            removal: .opacity.combined(with: .offset(x: forward ? -44 : 44))))
            } else {
                NotEnoughCard(period: period, onDone: close)
            }
        } else {
            ProgressView().controlSize(.large).tint(.white)
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        VStack(spacing: 12) {
            if cards.count > 1, recap?.hasEnough == true {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: paused)) { context in
                    StoryProgress(count: cards.count, index: index, fraction: fraction(at: context.date))
                }
                // VoiceOver's way through the story: swipe up or down on it, like any other adjustable thing.
                .accessibilityElement()
                .accessibilityLabel("Recap Card")
                .accessibilityValue("\(index + 1) of \(cards.count)")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: next()
                    case .decrement: previous()
                    @unknown default: break
                    }
                }
            }
            #if !os(tvOS)
            HStack(spacing: 4) {
                if recap?.hasEnough == true {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(period.isYear ? "\(period.title) Recap" : period.title)
                            .font(.subheadline.weight(.semibold))
                            .opacity(0.85)
                        if let playing = soundtrack.playing {
                            RecapNowPlaying(pick: playing, live: floatingHeight == nil)
                                .id(playing)
                                .transition(.opacity)
                        }
                    }
                    .animation(.smooth(duration: 0.5), value: soundtrack.playing)
                }
                Spacer(minLength: 8)
                if recap?.hasEnough == true {
                    RecapBarButton(symbol: soundtrackOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                                   label: soundtrackOn ? "Turn Soundtrack Off" : "Turn Soundtrack On") { soundtrackOn.toggle() }
                }
                RecapBarButton(symbol: "xmark", label: "Close", action: close)
                    .keyboardShortcut(.cancelAction)
            }
            #else
            // Apple TV has no bar buttons: what's playing sits alone under the progress bar.
            if let playing = soundtrack.playing {
                RecapNowPlaying(pick: playing, live: floatingHeight == nil)
                    .id(playing)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
                    .animation(.smooth(duration: 0.5), value: soundtrack.playing)
            }
            #endif
        }
        .padding(.horizontal, RecapMetrics.barPadding)
        .padding(.top, RecapMetrics.barTop)
    }

    private func fraction(at date: Date) -> Double {
        guard let card else { return 0 }
        if card == .summary { return 1 }
        let shown = shownSoFar + (paused ? 0 : date.timeIntervalSince(runStart))
        return min(1, max(0, shown / card.duration))
    }

    // MARK: Moving between cards

    private struct CardTiming {
        var index: Int
        /// Time shown before the latest pause.
        var elapsed: TimeInterval
        /// When it last started (or resumed) running.
        var runStart: Date
    }

    private struct AdvanceKey: Equatable {
        let index: Int
        let paused: Bool
        /// Bumped when the card showing starts over (back, at the first card): its timer starts over too.
        let restarts: Int
    }

    private func load() async {
        guard recap == nil else { return }
        let built = await LibraryMaintenance.background().recap(for: period, profile: Profiles.currentId)
        captions = .rules(for: built)
        cards = RecapCard.cards(for: built)
        #if DEBUG
        // (A number, or a card's name: `--demo-recap-card moments`.)
        let named = DemoLaunch.value("--demo-recap-card").flatMap { name in cards.firstIndex { String(describing: $0) == name } }
        if let card = named ?? DemoLaunch.value("--demo-recap-card").flatMap(Int.init) {
            index = min(max(card, 0), cards.count - 1)
            // Held still for a screenshot, unless `--demo-recap-run` lets it play on.
            pausedByUser = !CommandLine.arguments.contains("--demo-recap-run")
        }
        // `--demo-personality`: straight to why the personality is what it is.
        if CommandLine.arguments.contains("--demo-personality") {
            Task { try? await Task.sleep(for: .seconds(1.5)); showingPersonality = true }
        }
        #endif
        withAnimation(.smooth(duration: 0.4)) { recap = built }
        timing = CardTiming(index: index, elapsed: 0, runStart: .now)
        followSoundtrack()
        // Apple Intelligence's wording (saved, or written now) replaces the rules' as it arrives.
        guard AppleIntelligence.isEnabled,
              let written = await RecapWriter.shared.captions(for: built, profile: Profiles.currentId)
        else { return }
        withAnimation(.smooth(duration: 0.6)) { captions = written }
    }

    /// The soundtrack's video, seen: floating bottom-right below the card's words, as tall as the room
    /// there allows (within limits). Nil when there's no video, or too little room: then it plays small
    /// in the top bar beside its name instead (see `RecapNowPlaying`). Only ever one of the two.
    private var floatingHeight: CGFloat? {
        guard recap?.hasEnough == true, soundtrack.playing?.showsPicture == true else { return nil }
        #if !os(tvOS)
        // Always a window of its own here, at the size it was pinched to or the room there is.
        return windowHeight > 0 ? windowHeight : min(RecapMiniPicture.maxHeight, max(RecapMiniPicture.minHeight, pictureRoom ?? 0))
        #else
        let height = min(RecapMiniPicture.maxHeight, pictureRoom ?? 0)
        return height >= RecapMiniPicture.minHeight ? height : nil
        #endif
    }

    /// The card showing decides what plays (and the one after is fetched ahead).
    private func followSoundtrack() {
        guard soundtrackOn, let recap, recap.hasEnough, let card else { return }
        soundtrack.show(card, next: cards.indices.contains(index + 1) ? cards[index + 1] : nil, in: recap)
    }

    private func autoAdvance() async {
        guard !paused, let card, recap?.hasEnough == true else { return }
        let showing = index
        // Resuming after a touch, the card stays at least a moment longer: a tap made in a card's
        // last instant is still on its way here, and it must arrive before the timer runs out.
        let already = shownSoFar
        try? await Task.sleep(for: .seconds(max(already > 0 ? 0.45 : 0.05, card.duration - already)))
        // Still on the card this was timing: a tap in the card's last moment has already moved the
        // story on, and moving on again here would skip a card.
        guard !Task.isCancelled, index == showing else { return }
        next()
    }

    /// A touch counts as a hold once it has stayed down a third of a second; a tap never does.
    private func noteHold() async {
        guard pressing else { held = false; return }
        try? await Task.sleep(for: .seconds(0.3))
        if !Task.isCancelled { held = true }
    }

    /// A tap or swipe to move on or back.
    ///
    /// Touching the card pauses it, so a tap near a card's end used to skip two: the timer, resumed
    /// as the finger lifted with almost nothing left, moved the story on, and then the tap arrived and
    /// moved it on again. A touch only counts for the card it began on; if the story has moved by
    /// itself since the finger went down, that already was the move. Letting go of a hold (a pause)
    /// isn't a tap either.
    private func touched(forward: Bool, isTap: Bool) {
        defer { touchIndex = nil; touchWasHold = false }
        if let began = touchIndex, began != index { return }
        // (A swipe that began as a pause is still a swipe.)
        if isTap, touchWasHold { return }
        forward ? next() : previous()
    }

    private func next() {
        guard index < cards.count - 1 else { return }
        forward = true
        withAnimation(.smooth(duration: 0.5)) { index += 1 }
    }

    private func previous() {
        guard index > 0 else {
            // At the first card: start it again.
            timing = CardTiming(index: index, elapsed: 0, runStart: .now)
            restarts += 1
            return
        }
        forward = false
        withAnimation(.smooth(duration: 0.5)) { index -= 1 }
    }

    private func replay() {
        forward = false
        withAnimation(.smooth(duration: 0.6)) { index = 0 }
    }

    /// A video on a card: its page opens over the story, which waits (its sound too).
    private func play(_ video: RecapVideo) {
        opened = .video(video)
    }

    /// Back from a video or channel opened over the story: whatever it left playing stops (the story
    /// has the stage again), and the story's own sound carries on.
    private func backToStory() {
        _ = PlaybackSession.pauseEverything()
    }

    #if !os(tvOS)
    /// The floating video, opened: it carries on in its own page from this moment.
    private func openWindow(_ pick: RecapSoundtrack.Pick) {
        PlaybackSession.nextStart = soundtrack.place(of: pick.videoId).map { (pick.videoId, $0, .now) }
        opened = .window(VideoSummary(id: pick.videoId, title: pick.title, author: pick.byline, channelId: nil, duration: nil,
                                      thumbnail: thumbnailURL(for: pick.videoId), views: nil, published: nil))
    }

    /// Its page is closing: the window carries on from where the page got to.
    private func backToWindow(_ closed: String) {
        PlaybackSession.nextStart = nil
        guard closed.hasPrefix("window:") else { return }
        let id = String(closed.dropFirst("window:".count))
        if let session = PlaybackSession.current ?? NowPlaying.shared.model?.playback, session.videoId == id {
            let place = session.currentPosition
            session.pause()
            soundtrack.move(id, to: place)
        } else if let embedded = EmbeddedPlayback.current, embedded.videoId == id, embedded.position > 0 {
            let place = embedded.position
            embedded.pause()
            soundtrack.move(id, to: place)
        }
    }
    #endif

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    #if os(tvOS)
    /// Apple TV's Select: plays the card's video, closes at the end, otherwise moves on.
    private func select() {
        guard let recap, let card else { return }
        if card == .personality, recap.hasEnough {
            showingPersonality = true
        } else if let video = card.featuredVideo(in: recap) {
            play(video)
        } else if card == .summary || !recap.hasEnough {
            close()
        } else {
            next()
        }
    }
    #endif
}

#if !os(tvOS)
private extension View {
    /// Tap the right two-thirds to go on, the left third to go back; hold to pause; swipe sideways to
    /// move, down to close. Buttons on the cards (videos, Share) take their own taps first, and the
    /// hold resets itself however the touch ends.
    func storyGestures(width: CGFloat, pressing: GestureState<Bool>, tap: @escaping (_ forward: Bool) -> Void,
                       swipe: @escaping (_ forward: Bool) -> Void, close: @escaping () -> Void) -> some View {
        onTapGesture(coordinateSpace: .local) { location in
            tap(location.x >= width / 3)
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: .infinity, maximumDistance: 24)
                .updating(pressing) { isPressing, state, _ in state = isPressing }
        )
        // Ahead of the cards' buttons, so a swipe that ends on a video moves on instead of playing it.
        .highPriorityGesture(
            DragGesture(minimumDistance: 30).onEnded { value in
                let dx = value.translation.width, dy = value.translation.height
                if abs(dx) > 60, abs(dx) > abs(dy) {
                    swipe(dx < 0)
                } else if dy > 120, dy > abs(dx) {
                    close()
                }
            }
        )
    }
}
#endif

private extension View {
    /// The story's own haptics (iPhone): a soft tap as it opens, a slightly firmer one as each card
    /// arrives (lighter going back), and a click when a hold pauses it and when it lets go.
    @ViewBuilder func storyHaptics(index: Int, held: Bool) -> some View {
        #if os(iOS)
        sensoryFeedback(trigger: index) { old, new in
            .impact(flexibility: .soft, intensity: new > old ? 0.75 : 0.45)
        }
        .sensoryFeedback(trigger: held) { _, now in
            now ? .impact(flexibility: .rigid, intensity: 0.55) : .impact(flexibility: .soft, intensity: 0.35)
        }
        .haptic(.impact(weight: .medium, intensity: 0.7), after: 0.05)
        #else
        self
        #endif
    }

    /// Plays `feedback` once, `delay` seconds after the view appears: timed to the moment a number
    /// stops counting or a bar finishes growing. Nothing plays if the view has gone by then.
    @ViewBuilder func haptic(_ feedback: SensoryFeedback, after delay: Double) -> some View {
        #if os(iOS)
        modifier(TimedHaptic(feedback: feedback, delay: delay))
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct TimedHaptic: ViewModifier {
    let feedback: SensoryFeedback
    let delay: Double
    @State private var due = false

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(feedback, trigger: due) { _, now in now }
            .task {
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled { due = true }
            }
    }
}
#endif

/// The segmented bar along the top: one segment per card, the current one filling up.
private struct StoryProgress: View {
    let count: Int
    let index: Int
    let fraction: Double

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { segment in
                Capsule()
                    .fill(.white.opacity(0.28))
                    .overlay(alignment: .leading) {
                        GeometryReader { geometry in
                            Capsule()
                                .fill(.white)
                                .frame(width: geometry.size.width * fill(segment))
                        }
                    }
                    .clipShape(.capsule)
            }
        }
        .frame(height: RecapMetrics.progressHeight)
    }

    private func fill(_ segment: Int) -> Double {
        segment < index ? 1 : segment == index ? fraction : 0
    }
}

// MARK: Look

/// Sizes that read on a phone, in a Mac sheet, and across the room.
/// What the soundtrack is playing: its artwork, its name and whose it is, so the sound under a card
/// is never a mystery.
private struct RecapNowPlaying: View {
    let pick: RecapSoundtrack.Pick
    /// The video's picture plays here (it has no room to float below the card's words).
    var live = false

    private static let rowHeight: CGFloat = 36 * RecapMetrics.scale

    var body: some View {
        HStack(spacing: 8 * RecapMetrics.scale) {
            RemoteImage(url: URL(string: thumbnailURL(for: pick.videoId)), maxPixels: 240) {
                Rectangle().fill(.white.opacity(0.15))
            }
            .frame(width: (live ? 64 : 36) * RecapMetrics.scale, height: live ? Self.rowHeight : 20.25 * RecapMetrics.scale)
            .recapLivePicture(live ? pick.videoId : "")
            .clipShape(.rect(cornerRadius: (live ? 7 : 4) * RecapMetrics.scale, style: .continuous))
            Image(systemName: "waveform")
                .font(RecapMetrics.font(11, .bold))
                .symbolEffect(.variableColor.iterative, options: .repeating)
                .accessibilityHidden(true)
            Text(pick.byline.map { "\(pick.title) · \($0)" } ?? pick.title)
                .font(RecapMetrics.font(12, .medium))
                .lineLimit(1)
        }
        // One height whatever it shows, so the bar (and the cards below it) never shift as the
        // picture moves between here and the corner.
        .frame(height: Self.rowHeight)
        .opacity(0.8)
        .animation(.smooth(duration: 0.35), value: live)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Playing \(pick.title)\(pick.byline.map { " by \($0)" } ?? "")")
    }
}

/// The video on the soundtrack, playing in a corner of the story: big enough to watch, small enough
/// to leave the card alone. Its thumbnail holds the place until the first frame.
private struct RecapMiniPicture: View {
    let pick: RecapSoundtrack.Pick
    /// As tall as the room below the card's words allows, between `minHeight` and `maxHeight`.
    let height: CGFloat

    static let maxHeight: CGFloat = 156 * 9 / 16 * RecapMetrics.scale
    /// Smaller than this it would be a postage stamp: it goes to the top bar instead.
    static let minHeight: CGFloat = 60 * RecapMetrics.scale
    private static let corner: CGFloat = 14 * RecapMetrics.scale

    var body: some View {
        RemoteImage(url: URL(string: thumbnailURL(for: pick.videoId)), maxPixels: 480) {
            Rectangle().fill(.black)
        }
        .frame(width: height * 16 / 9, height: height)
        .animation(.smooth(duration: 0.35), value: height)
        .recapLivePicture(pick.videoId)
        .clipShape(.rect(cornerRadius: Self.corner, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Self.corner, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 1) }
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
        #if os(tvOS)
        .allowsHitTesting(false)
        #endif
        .accessibilityHidden(true)
    }
}

#if !os(tvOS)
/// The floating video's page grows out of it, and folds back into it (iPhone and iPad).
private struct GrowsFromWindow: ViewModifier {
    let opened: RecapOpened
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        #if os(iOS)
        if case .window = opened {
            content.navigationTransition(.zoom(sourceID: "recap.window", in: namespace))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// The soundtrack's video in a floating window of its own, as Picture in Picture is: dragged (or
/// flicked) to a corner, pinched to a size, and out of the way of the cards' words wherever it's put.
private struct RecapFloatingWindow: View {
    let pick: RecapSoundtrack.Pick
    let height: CGFloat
    /// Below the story's bar.
    let top: CGFloat
    @Binding var held: Bool
    @Binding var place: Int
    @Binding var customHeight: Double
    let namespace: Namespace.ID
    let onOpen: () -> Void
    /// Back to nothing by themselves when a gesture ends, or is cut off (a call, another finger).
    @GestureState private var moving: CGSize?
    @GestureState private var pinching: CGFloat?
    private var drag: CGSize { moving ?? .zero }
    private var pinch: CGFloat { pinching ?? 1 }
    #if os(macOS)
    @State private var hovering = false
    #endif

    private static let smallest: CGFloat = 60 * RecapMetrics.scale
    private static let largest: CGFloat = 220 * RecapMetrics.scale

    var body: some View {
        GeometryReader { geometry in
            let most = min(Self.largest, (geometry.size.width - 32) * 9 / 16)
            let shown = min(max(height * pinch, Self.smallest), most)
            let size = CGSize(width: shown * 16 / 9, height: shown)
            let home = centre(of: place < 0 ? 3 : place, size: size, in: geometry.size)
            RecapMiniPicture(pick: pick, height: shown)
                .id(pick.videoId)
                .contentShape(.rect)
                .scaleEffect(held ? 1.03 : 1)
                .position(x: home.x + drag.width, y: home.y + drag.height)
                .gesture(DragGesture(minimumDistance: 4)
                    .updating($moving) { value, moving, _ in moving = value.translation }
                    .onEnded { value in
                        // Where it was going, as Picture in Picture lands: the nearest corner to that.
                        let end = CGPoint(x: home.x + value.predictedEndTranslation.width, y: home.y + value.predictedEndTranslation.height)
                        place = (end.x < geometry.size.width / 2 ? 0 : 1) + (end.y < geometry.size.height / 2 ? 0 : 2)
                    })
                .simultaneousGesture(MagnifyGesture()
                    .updating($pinching) { value, pinching, _ in pinching = value.magnification }
                    .onEnded { value in customHeight = min(max(height * value.magnification, Self.smallest), most) })
                .animation(.spring(response: 0.38, dampingFraction: 0.82), value: place)
                .animation(moving == nil ? .spring(response: 0.38, dampingFraction: 0.82) : nil, value: moving == nil)
                .animation(.smooth(duration: 0.25), value: customHeight)
                #if os(iOS)
                .matchedTransitionSource(id: "recap.window", in: namespace) { $0.clipShape(.rect(cornerRadius: 14, style: .continuous)) }
                #endif
                .onTapGesture(count: 2) {
                    // Larger and smaller, as a double tap does to Picture in Picture.
                    withAnimation(.smooth(duration: 0.3)) { customHeight = shown < most * 0.8 ? most : RecapMiniPicture.maxHeight * 0.8 }
                }
                .onTapGesture(perform: onOpen)
                #if os(macOS)
                .onHover { hovering = $0 }
                .pointerStyle(hovering ? .grabIdle : nil)
                #endif
                .accessibilityElement()
                .accessibilityLabel("Video: \(pick.title)")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, onOpen)
                .accessibilityAction(named: "Move to Top Left") { place = 0 }
                .accessibilityAction(named: "Move to Top Right") { place = 1 }
                .accessibilityAction(named: "Move to Bottom Left") { place = 2 }
                .accessibilityAction(named: "Move to Bottom Right") { place = 3 }
        }
        .onChange(of: moving != nil || pinching != nil) { _, busy in held = busy }
        .onDisappear { held = false }
    }

    /// The window's centre in a corner: 0 top left, 1 top right, 2 bottom left, 3 bottom right.
    private func centre(of corner: Int, size: CGSize, in room: CGSize) -> CGPoint {
        let side = max(RecapMetrics.sidePadding - 6, 12)
        let x = corner % 2 == 0 ? side + size.width / 2 : room.width - side - size.width / 2
        let y = corner < 2 ? top + size.height / 2 : room.height - RecapMetrics.miniPictureBottom - size.height / 2
        return CGPoint(x: x, y: y)
    }
}
#endif

#if !os(tvOS)
/// The story's close button: a small frosted circle with a crisp white cross, the same on every card
/// whatever its colours. (Apple TV closes with Menu/Back.)
private struct RecapBarButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32)
                .glassEffect(.regular.tint(.black.opacity(0.18)).interactive(), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)  // a full-size target around the smaller circle
        .contentShape(.rect)
        .accessibilityLabel(label)
        .help(label)
    }
}
#endif

enum RecapMetrics {
    /// How far the floating picture sits from the bottom: lower than the cards' own text ends.
    #if os(iOS)
    static let miniPictureBottom: CGFloat = 6
    #else
    static let miniPictureBottom: CGFloat = 24
    #endif
    #if os(tvOS)
    /// Read from across the room: as large as the fullest card (five videos and a caption) allows.
    static let scale: CGFloat = 1.65
    static let columnWidth: CGFloat = 1320
    static let sidePadding: CGFloat = 80
    // Inside the TV's own safe area (already a generous margin).
    static let topPadding: CGFloat = 40
    static let bottomPadding: CGFloat = 10
    static let barPadding: CGFloat = 90
    static let barTop: CGFloat = 0
    static let progressHeight: CGFloat = 6
    #elseif os(iOS)
    /// iPad's bigger screen gets bigger cards; iPhone stays at 1.
    static let scale: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 1.3 : 1
    static let columnWidth: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 860 : 520
    static let sidePadding: CGFloat = 26
    static let topPadding: CGFloat = 96
    static let bottomPadding: CGFloat = 36
    static let barPadding: CGFloat = 16
    static let barTop: CGFloat = 8
    static let progressHeight: CGFloat = 3
    #else
    /// The Mac shows the story over the whole window: a little larger, with the bar clear of the
    /// window's close, minimise and zoom buttons.
    static let scale: CGFloat = 1.15
    static let columnWidth: CGFloat = 600
    static let sidePadding: CGFloat = 40
    static let topPadding: CGFloat = 120
    static let bottomPadding: CGFloat = 48
    static let barPadding: CGFloat = 20
    static let barTop: CGFloat = 40
    static let progressHeight: CGFloat = 4
    #endif

    /// Between the top bar and a card's first line.
    static let barGap: CGFloat = 28 * scale

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular, rounded: Bool = false) -> Font {
        .system(size: size * scale, weight: weight, design: rounded ? .rounded : .default)
    }
}

/// Three colours, from bright to deep, for a card's background.
struct RecapTheme: Hashable {
    let bright: Color
    let middle: Color
    let deep: Color

    init(_ r1: Double, _ g1: Double, _ b1: Double, _ r2: Double, _ g2: Double, _ b2: Double, _ r3: Double, _ g3: Double, _ b3: Double) {
        bright = Color(red: r1, green: g1, blue: b1)
        middle = Color(red: r2, green: g2, blue: b2)
        deep = Color(red: r3, green: g3, blue: b3)
    }

    var linear: LinearGradient {
        LinearGradient(colors: [bright, middle, deep], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// A slowly drifting mesh of the card's colours (still with Reduce Motion, or when `animated` is off).
struct RecapBackground: View {
    let theme: RecapTheme
    var animated = true
    /// Held still: the story is paused, or something is open over it.
    var paused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if animated, !reduceMotion {
                // (Thirty full-screen frames a second, only while there's someone watching them move.)
                TimelineView(.animation(minimumInterval: 1 / 30, paused: paused || scenePhase != .active)) { context in
                    mesh(at: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                mesh(at: 0)
            }
        }
    }

    private func mesh(at time: Double) -> some View {
        let t = Float(time * 0.35)
        let points: [SIMD2<Float>] = [
            [0, 0], [0.5 + 0.12 * sin(t), 0], [1, 0],
            [0, 0.5 + 0.1 * cos(t * 0.8)], [0.5 + 0.14 * sin(t * 1.3), 0.5 + 0.14 * cos(t)], [1, 0.5 + 0.1 * sin(t * 0.9)],
            [0, 1], [0.5 + 0.12 * cos(t * 1.1), 1], [1, 1],
        ]
        let colors = [theme.bright, theme.bright, theme.middle,
                      theme.bright, theme.middle, theme.deep,
                      theme.middle, theme.deep, theme.deep]
        return MeshGradient(width: 3, height: 3, points: points, colors: colors)
            .overlay(.black.opacity(0.12))
    }
}

// MARK: Shared pieces

/// Fades and rises into place, in order, as a card arrives.
private struct Entrance: ViewModifier {
    let order: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .blur(radius: shown || reduceMotion ? 0 : 5)
            .onAppear {
                // Begins with the card's own slide in, so the card never arrives empty; later pieces
                // follow close behind.
                withAnimation(.smooth(duration: 0.55).delay(0.04 + 0.07 * Double(order))) { shown = true }
            }
    }
}

extension View {
    fileprivate func entrance(_ order: Int) -> some View { modifier(Entrance(order: order)) }
}

/// A number that counts up to its value when animated.
private struct CountingText: View, Animatable {
    var value: Double
    var format: (Double) -> String

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(format(value)).monospacedDigit()
    }
}

/// Counts from zero to `target` once the card is up.
private struct CountUp: View {
    let target: Double
    var delay: Double = 0.35
    var format: (Double) -> String = { Int($0.rounded()).formatted() }
    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CountingText(value: shown, format: format)
            .accessibilityLabel(format(target))
            .onAppear {
                if reduceMotion { shown = target; return }
                withAnimation(.easeOut(duration: 1.3).delay(delay)) { shown = target }
            }
            // As the number stops on its value.
            .haptic(.impact(flexibility: .solid, intensity: 0.85), after: reduceMotion ? 0.3 : delay + 1.2)
    }
}

/// A bar that fills `fraction` of its track from the leading edge. It is laid out at its full length
/// from the start and slid into view, so nothing changes size while it animates and it can't pass
/// its length.
private struct RecapBar: View {
    /// 0...1 of the track.
    let fraction: Double
    /// Its place in a list: later bars start a little after earlier ones.
    var order = 0
    var opacity = 1.0
    /// In points, before the device's scale.
    var height: CGFloat = 6
    /// Draws the faint track behind the bar.
    var track = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var grown = false

    private static let duration = 0.8
    private static func delay(order: Int) -> Double { 0.4 + 0.08 * Double(order) }
    /// When the bar at `order` has all but arrived (for a haptic timed to it).
    static func landing(order: Int) -> Double { delay(order: max(0, order)) + duration * 0.8 }

    var body: some View {
        let clamped = min(1, max(0, fraction))
        Capsule()
            .fill(.white.opacity(track ? 0.2 : 0))
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(.white.opacity(opacity))
                        .frame(width: clamped > 0 ? max(height * RecapMetrics.scale, geometry.size.width * clamped) : 0)
                        .revealed(grown, from: .leading)
                        .animation(reduceMotion ? nil : .easeOut(duration: Self.duration).delay(Self.delay(order: order)),
                                   value: grown)
                }
            }
            .frame(height: height * RecapMetrics.scale)
            .accessibilityHidden(true)
            .growsOnceShown($grown)
    }
}

/// Slides a view in from one edge of its own frame, which clips it: a bar appears to grow from that
/// edge without its size, or anything around it, changing. Progress outside 0...1 is ignored, so
/// however the animation is driven the view never travels past its place.
private struct Reveal: ViewModifier, Animatable {
    /// 0 hidden beyond the edge, 1 in place.
    var progress: Double
    let edge: Edge

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let hidden = 1 - min(1, max(0, progress))
        let edge = edge
        content
            .visualEffect { view, proxy in
                view.offset(x: edge == .leading ? -proxy.size.width * hidden : 0,
                            y: edge == .bottom ? proxy.size.height * hidden : 0)
            }
            .clipped()
    }
}

extension View {
    /// In place when `shown`, otherwise out of sight beyond `edge` of its own (clipping) frame.
    fileprivate func revealed(_ shown: Bool, from edge: Edge) -> some View {
        modifier(Reveal(progress: shown ? 1 : 0, edge: edge))
    }
}

extension View {
    /// Sets `grown` just after the view is first on screen, on its own, so the growth it starts is
    /// driven by that view's animation alone. Set as the view appears, the change also rode the
    /// card's arrival animation, and the two together carried bars past their size before settling.
    fileprivate func growsOnceShown(_ grown: Binding<Bool>) -> some View {
        task { grown.wrappedValue = true }
    }
}

/// The height free below the card's words, down to where the floating picture sits: where the
/// soundtrack's video can be shown without covering anything.
struct RecapPictureRoom: PreferenceKey {
    static var defaultValue: CGFloat? { nil }

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        // Two cards on screen for a moment (one sliding in, one out): the tighter one decides.
        if let next = nextValue() { value = min(value ?? next, next) }
    }
}

/// Eyebrow, the card's own content, then its caption.
private struct CardLayout<Content: View>: View {
    let eyebrow: String
    let caption: String
    var hint: String? = nil
    @ViewBuilder var content: Content

    /// The card's own height, and its content's natural height: content taller than the room it has
    /// (a long caption, a small screen, large text) is scaled down to fit rather than running up under
    /// the progress bar.
    @State private var room: CGFloat = 0
    @State private var natural: CGFloat = 0
    @State private var hintHeight: CGFloat = 0
    /// Where the words end, from the card's top.
    @State private var wordsEnd: CGFloat = 0
    private static var space: String { "recapCard" }

    /// The height free below the words for the story's floating picture: the rest of the card, the
    /// story's own margin under it, less the picture's margin and a gap.
    private var pictureRoom: CGFloat? {
        guard room > 0, wordsEnd > 0 else { return nil }
        return room - wordsEnd + RecapMetrics.bottomPadding - RecapMetrics.miniPictureBottom - 10 * RecapMetrics.scale
    }

    private var spacing: CGFloat { 22 * RecapMetrics.scale }

    private var fit: CGFloat {
        #if os(tvOS)
        let available = room  // the hint is part of the content there
        #else
        let available = room - (hint == nil ? 0 : hintHeight + spacing)
        #endif
        guard natural > 0, available > 0, natural > available else { return 1 }
        return max(0.5, available / natural)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: spacing) {
                Text(eyebrow.uppercased())
                    .font(RecapMetrics.font(13, .bold))
                    .tracking(1.6)
                    .opacity(0.78)
                    .entrance(0)
                    .accessibilityAddTraits(.isHeader)
                content
                if !caption.isEmpty {
                    Text(caption)
                        .font(RecapMetrics.font(20, .semibold))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                        .entrance(6)
                }
                #if os(tvOS)
                // Right under the words: the card's foot is at the screen's edge on a TV.
                if let hint {
                    Text(hint)
                        .font(RecapMetrics.font(13, .medium))
                        .opacity(0.75)
                        .entrance(8)
                }
                #endif
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { natural = $0 }
            // Fitted at once: the measurement arrives a moment after the card does, and animating
            // that would show the card too large and then shrinking.
            .animation(nil) { content in
                content
                    .scaleEffect(fit, anchor: .topLeading)
                    .frame(height: natural > 0 ? natural * fit : nil, alignment: .topLeading)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).maxY } action: { wordsEnd = $0 }
            Spacer(minLength: 0)
            // The hint's room, kept clear at the foot (the hint itself is pinned there below, so tall
            // content can never push it off the card).
            #if !os(tvOS)
            if hint != nil { Color.clear.frame(height: hintHeight) }
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .bottomLeading) {
            #if !os(tvOS)
            if let hint {
                // Left-aligned like the rest of the card, so it's beside a picture floating in the
                // trailing corner, never under it.
                Text(hint)
                    .font(RecapMetrics.font(13, .medium))
                    .opacity(0.75)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { hintHeight = $0 }
                    .entrance(8)
            }
            #endif
        }
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
        .preference(key: RecapPictureRoom.self, value: pictureRoom)
    }
}

/// A video's thumbnail, title and detail; tapping it plays the video (Apple TV plays with Select).
private struct RecapVideoRow: View {
    let video: RecapVideo
    let detail: String
    var rank: Int? = nil
    let onPlay: (RecapVideo) -> Void

    /// Only the picture plays the video. The words beside it are part of the card, so a tap there
    /// moves the story on like a tap anywhere else (a whole row that played was too easy to hit).
    var body: some View {
        HStack(spacing: 14 * RecapMetrics.scale) {
            if let rank {
                Text("\(rank)")
                    .font(RecapMetrics.font(17, .heavy, rounded: true))
                    .frame(width: 20 * RecapMetrics.scale)
                    .opacity(0.7)
            }
            #if os(tvOS)
            thumbnail
            #else
            Button { onPlay(video) } label: { thumbnail }
                .buttonStyle(.plain)
                .accessibilityLabel("Play \(video.title)")
            #endif
            VStack(alignment: .leading, spacing: 3) {
                Text(video.title)
                    .font(RecapMetrics.font(15, .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(RecapMetrics.font(13))
                    .opacity(0.75)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        #if !os(tvOS)
        // One stop for VoiceOver, as the row was when all of it played: the title and its figures,
        // and activating it plays the video (not the story's tap underneath).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(rank.map { "\($0). " } ?? "")\(video.title), \(detail)")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Plays the video")
        .accessibilityAction { onPlay(video) }
        #endif
    }

    private var thumbnail: some View {
        // Bars baked into the picture (a 4:3 video in a wide frame) are cut away, then it fills the frame.
        RemoteImage(url: URL(string: thumbnailURL(for: video.id)), maxPixels: 360, trimsBars: true) {
            Rectangle().fill(.white.opacity(0.12))
        }
        .scaledToFill()
        .frame(width: 112 * RecapMetrics.scale, height: 63 * RecapMetrics.scale)
        // (Still: the video on the soundtrack plays in the floating picture alone. One player draws
        // in one layer at a time.)
        .clipShape(.rect(cornerRadius: 10 * RecapMetrics.scale, style: .continuous))
        .overlay(alignment: .center) {
            Image(systemName: "play.fill")
                .font(RecapMetrics.font(14, .bold))
                .padding(8 * RecapMetrics.scale)
                .background(.black.opacity(0.35), in: .circle)
        }
        .contentShape(.rect)
    }
}

private struct StatTile: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(RecapMetrics.font(24, .heavy, rounded: true)).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(RecapMetrics.font(12, .semibold)).opacity(0.75).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14 * RecapMetrics.scale)
        .background(.white.opacity(0.12), in: .rect(cornerRadius: 16 * RecapMetrics.scale, style: .continuous))
    }
}

private var continueHint: String {
    #if os(tvOS)
    "Swipe right to continue"
    #elseif os(macOS)
    "Click or press → to continue"
    #else
    "Tap to continue · Hold to pause"
    #endif
}

// MARK: Cards

private struct RecapCardView: View {
    let card: RecapCard
    let recap: Recap
    let captions: RecapCaptions
    let owner: RecapOwner
    let onPlay: (RecapVideo) -> Void
    let onReplay: () -> Void
    let onDone: () -> Void
    let onPersonality: () -> Void

    var body: some View {
        switch card {
        case .intro: IntroCard(recap: recap, captions: captions, owner: owner)
        case .time: TimeCard(recap: recap, caption: captions.time)
        case .topChannel: TopChannelCard(recap: recap, caption: captions.topChannel)
        case .channels: ChannelsCard(recap: recap, caption: captions.channels)
        case .videos: VideosCard(recap: recap, caption: captions.videos, onPlay: onPlay)
        case .interests: InterestsCard(recap: recap)
        case .music: MusicCard(recap: recap, caption: captions.music, onPlay: onPlay)
        case .podcasts: PodcastsCard(recap: recap, caption: captions.podcasts, onPlay: onPlay)
        case .noListening: NoListeningCard(recap: recap, caption: captions.listening)
        case .binge: BingeCard(recap: recap, caption: captions.binge)
        case .clock: ClockCard(recap: recap, caption: captions.clock)
        case .rhythm: RhythmCard(recap: recap, caption: captions.rhythm)
        case .finish: FinishCard(recap: recap, caption: captions.finish, onPlay: onPlay)
        case .koTube: KoTubeCard(recap: recap, caption: captions.koTube)
        case .discoveries: DiscoveriesCard(recap: recap, caption: captions.discoveries)
        case .moments: MomentsCard(recap: recap)
        case .personality: PersonalityCard(recap: recap, caption: captions.personality, onDetails: onPersonality)
        case .summary: SummaryCard(recap: recap, captions: captions, owner: owner, onPlay: onPlay, onReplay: onReplay, onDone: onDone)
        }
    }
}

private struct IntroCard: View {
    let recap: Recap
    let captions: RecapCaptions
    let owner: RecapOwner

    var body: some View {
        CardLayout(eyebrow: "KoTube Recap", caption: captions.intro, hint: continueHint) {
            HStack(spacing: 10) {
                ProfileAvatar(photo: owner.photo, color: owner.color, name: owner.name, size: 34 * RecapMetrics.scale)
                Text(owner.name).font(RecapMetrics.font(17, .semibold))
            }
            .entrance(1)
            VStack(alignment: .leading, spacing: 0) {
                Text("Your").font(RecapMetrics.font(40, .bold))
                Text(recap.period.isYear ? recap.period.title : recap.period.shortTitle)
                    .font(RecapMetrics.font(recap.period.isYear ? 120 : 72, .black, rounded: true))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if !recap.period.isYear {
                    Text(String(recap.period.year)).font(RecapMetrics.font(40, .bold)).opacity(0.8)
                }
            }
            .entrance(2)
            if let theme = captions.theme {
                Text(theme)
                    .font(RecapMetrics.font(24, .heavy))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.white.opacity(0.16), in: .capsule)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            if captions.isWritten {
                Label("Written with Apple Intelligence", systemImage: "apple.intelligence")
                    .font(RecapMetrics.font(12, .semibold))
                    .opacity(0.75)
                    .transition(.opacity)
            }
        }
    }
}

private struct TimeCard: View {
    let recap: Recap
    let caption: String

    var body: some View {
        let headline = RecapFormat.headline(recap.totalSeconds)
        CardLayout(eyebrow: "Time watched", caption: caption) {
            Text(recap.isMostlyEstimated ? "You watched about" : "You watched").font(RecapMetrics.font(30, .bold)).entrance(1)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                CountUp(target: headline.value) { RecapFormat.number($0, digits: headline.digits) }
                    .font(RecapMetrics.font(110, .black, rounded: true))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                Text(headline.unit).font(RecapMetrics.font(34, .heavy)).fixedSize()
            }
            .entrance(2)
            if recap.hasImported {
                Text(sourceLine)
                    .font(RecapMetrics.font(15, .semibold))
                    .opacity(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .entrance(3)
            }
            if let change = recap.change, abs(change) >= 0.05 {
                Label(changeText(change), systemImage: change > 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(RecapMetrics.font(15, .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.white.opacity(0.16), in: .capsule)
                    .entrance(3)
            }
            HStack(spacing: 10) {
                StatTile(value: recap.videoCount.formatted(), label: recap.videoCount == 1 ? "video" : "videos")
                StatTile(value: recap.channelCount.formatted(), label: recap.channelCount == 1 ? "channel" : "channels")
                StatTile(value: recap.daysWatched.formatted(), label: recap.daysWatched == 1 ? "day" : "days")
            }
            .entrance(4)
        }
    }

    /// "3 hr in KoTube · 412 videos from your YouTube history"
    private var sourceLine: String {
        // Time watched, in hours even past two days ("4 days in KoTube" read as days of use).
        let watched = recap.appSeconds >= 2 * 86_400
            ? RecapFormat.count(Int((recap.appSeconds / 3600).rounded()), "hour")
            : RecapFormat.duration(recap.appSeconds)
        let app = recap.appSeconds >= 60 ? "\(watched) watched in KoTube" : "Nothing watched in KoTube yet"
        let imported = "\(RecapFormat.count(recap.importedVideos, "video")) from your imported history"
        // Google's history says what was watched, not for how long: that time is estimated from each video's length.
        return recap.isMostlyEstimated ? "\(app) · \(imported), timed from their lengths" : "\(app) · \(imported)"
    }

    private func changeText(_ change: Double) -> String {
        let previous = recap.period.previous
        let name = previous.isYear ? previous.title : previous.shortTitle
        return "\(RecapFormat.percent(abs(change))) \(change > 0 ? "more" : "less") than \(name)"
    }
}

private struct TopChannelCard: View {
    let recap: Recap
    let caption: String

    /// Time when it's known; otherwise (watched mostly on YouTube) how often.
    private func detail(_ channel: RecapChannel) -> String {
        var parts: [String] = []
        if channel.seconds >= 60 { parts.append(RecapFormat.duration(channel.seconds)) }
        parts.append(RecapFormat.count(channel.videos, "video"))
        if channel.days >= 2 { parts.append("\(channel.days) days") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        if let top = recap.topChannels.first {
            CardLayout(eyebrow: "Your number one", caption: caption) {
                AvatarView(url: top.avatarURL, name: top.name, size: 150 * RecapMetrics.scale)
                    .recapChannelLink(top)
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
                    .entrance(1)
                Text(top.name)
                    .font(RecapMetrics.font(44, .black))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .entrance(2)
                Text(detail(top))
                    .font(RecapMetrics.font(18, .semibold))
                    .opacity(0.85)
                    .entrance(3)
            }
        }
    }
}

private struct ChannelsCard: View {
    let recap: Recap
    let caption: String

    var body: some View {
        let most = max(recap.topChannels.first?.weight ?? 1, 1)
        CardLayout(eyebrow: "Top channels", caption: caption) {
            VStack(alignment: .leading, spacing: 16 * RecapMetrics.scale) {
                ForEach(Array(recap.topChannels.enumerated()), id: \.element.id) { offset, channel in
                    HStack(spacing: 12 * RecapMetrics.scale) {
                        Text("\(offset + 1)")
                            .font(RecapMetrics.font(17, .heavy, rounded: true))
                            .frame(width: 20 * RecapMetrics.scale)
                            .opacity(0.7)
                        AvatarView(url: channel.avatarURL, name: channel.name, size: 44 * RecapMetrics.scale)
                            .recapChannelLink(channel)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(channel.name).font(RecapMetrics.font(16, .semibold)).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(channel.seconds >= 60 ? RecapFormat.duration(channel.seconds) : RecapFormat.count(channel.videos, "video"))
                                    .font(RecapMetrics.font(13, .semibold)).opacity(0.8).fixedSize()
                            }
                            RecapBar(fraction: channel.weight / most, order: offset,
                                     opacity: offset == 0 ? 0.95 : 0.55, height: 6)
                        }
                    }
                    .entrance(offset + 1)
                }
            }
        }
        // As the last bar settles.
        .haptic(.impact(weight: .light, intensity: 0.8),
                after: RecapBar.landing(order: recap.topChannels.count - 1))
    }
}

private struct InterestsCard: View {
    let recap: Recap

    var body: some View {
        CardLayout(eyebrow: "What you were into", caption: RecapLines.interestsCaption(recap)) {
            VStack(alignment: .leading, spacing: 18 * RecapMetrics.scale) {
                ForEach(Array(recap.interests.enumerated()), id: \.element) { offset, interest in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(interest.name).font(RecapMetrics.font(offset == 0 ? 30 : 20, .heavy)).lineLimit(1).minimumScaleFactor(0.7)
                        RecapBar(fraction: interest.weight, order: offset, opacity: offset == 0 ? 0.95 : 0.55, height: 6)
                        if !interest.video.isEmpty {
                            Text(interest.video).font(RecapMetrics.font(13, .semibold)).opacity(0.8).lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .entrance(offset + 1)
                }
            }
        }
        .haptic(.impact(weight: .light, intensity: 0.8), after: RecapBar.landing(order: recap.interests.count - 1))
    }
}

private struct VideosCard: View {
    let recap: Recap
    let caption: String
    let onPlay: (RecapVideo) -> Void

    var body: some View {
        CardLayout(eyebrow: "Most watched", caption: caption, hint: hint) {
            VStack(alignment: .leading, spacing: 14 * RecapMetrics.scale) {
                ForEach(Array(recap.topVideos.enumerated()), id: \.element.id) { offset, video in
                    RecapVideoRow(video: video, detail: detail(video), rank: offset + 1, onPlay: onPlay)
                        .entrance(offset + 1)
                }
            }
        }
    }

    private func detail(_ video: RecapVideo) -> String {
        var parts: [String] = []
        if let channel = video.channelName { parts.append(channel) }
        if video.sittings > 1 { parts.append("\(video.sittings)×") }
        if video.seconds >= 60 { parts.append(RecapFormat.duration(video.seconds)) }
        return parts.joined(separator: " · ")
    }

    private var hint: String {
        #if os(tvOS)
        "Press Select to play the top one"
        #elseif os(macOS)
        "Click a video to play it"
        #else
        "Tap a picture to play it"
        #endif
    }
}

/// The period's music: time listened (when KoTube measured any) or plays, the songs played most, and
/// who made them.
private struct MusicCard: View {
    let recap: Recap
    let caption: String
    let onPlay: (RecapVideo) -> Void

    var body: some View {
        if let music = recap.music {
            let timed = music.seconds >= 600
            CardLayout(eyebrow: "Your music", caption: caption) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    if timed {
                        let headline = RecapFormat.headline(music.seconds)
                        CountUp(target: headline.value) { RecapFormat.number($0, digits: headline.digits) }
                            .font(RecapMetrics.font(84, .black, rounded: true))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text("\(headline.unit) of music").font(RecapMetrics.font(24, .heavy)).lineLimit(1).minimumScaleFactor(0.6)
                    } else {
                        CountUp(target: Double(music.plays)).font(RecapMetrics.font(84, .black, rounded: true))
                        Text(music.plays == 1 ? "play" : "plays").font(RecapMetrics.font(30, .heavy))
                    }
                }
                .entrance(1)
                HStack(spacing: 10) {
                    if timed { StatTile(value: music.plays.formatted(), label: music.plays == 1 ? "play" : "plays") }
                    StatTile(value: music.songs.formatted(), label: music.songs == 1 ? "song" : "songs")
                    StatTile(value: music.topArtists.first?.name ?? "–", label: "top artist")
                }
                .entrance(2)
                VStack(alignment: .leading, spacing: 12 * RecapMetrics.scale) {
                    ForEach(Array(music.topSongs.prefix(3).enumerated()), id: \.element.id) { offset, song in
                        RecapVideoRow(video: named(song), detail: detail(song), rank: offset + 1, onPlay: onPlay)
                            .entrance(offset + 3)
                    }
                }
                if recap.podcasts == nil {
                    RecapAbsence(text: "No podcasts \(recap.periodPhrase).").entrance(6)
                }
            }
        }
    }

    /// The song under its own name: "Bohemian Rhapsody", not "Queen – Bohemian Rhapsody (Official Video)".
    private func named(_ song: RecapVideo) -> RecapVideo {
        let artist = WatchKind.artistName(fromChannel: song.channelName ?? "")
        return RecapVideo(id: song.id, title: WatchKind.songTitle(song.title, artist: artist), channelName: song.channelName,
                          seconds: song.seconds, sittings: song.sittings, lengthSeconds: song.lengthSeconds, weight: song.weight)
    }

    private func detail(_ song: RecapVideo) -> String {
        var parts: [String] = []
        let artist = WatchKind.artistName(fromChannel: song.channelName ?? "")
        if !artist.isEmpty { parts.append(artist) }
        parts.append(RecapFormat.count(song.sittings, "play"))
        return parts.joined(separator: " · ")
    }
}

/// A quiet line for what a period didn't have ("No podcasts this year"): said, not skipped.
private struct RecapAbsence: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "minus.circle")
            .font(RecapMetrics.font(13, .semibold))
            .opacity(0.7)
    }
}

/// A period with neither music nor podcasts: one short card that says so.
private struct NoListeningCard: View {
    let recap: Recap
    let caption: String

    var body: some View {
        CardLayout(eyebrow: "Music and podcasts", caption: caption) {
            Image(systemName: "headphones")
                .font(.system(size: 64 * RecapMetrics.scale, weight: .bold))
                .symbolRenderingMode(.hierarchical)
                .opacity(0.85)
                .entrance(1)
                .accessibilityHidden(true)
            Text("None").font(RecapMetrics.font(96, .black, rounded: true)).entrance(2)
            HStack(spacing: 10) {
                StatTile(value: "0", label: "songs")
                StatTile(value: "0", label: "podcast episodes")
                StatTile(value: recap.videoCount.formatted(), label: recap.videoCount == 1 ? "video" : "videos")
            }
            .entrance(3)
        }
    }
}

/// The period's podcasts: time with them, the shows listened to most, and the longest listen.
private struct PodcastsCard: View {
    let recap: Recap
    let caption: String
    let onPlay: (RecapVideo) -> Void

    var body: some View {
        if let podcasts = recap.podcasts {
            let most = max(podcasts.topShows.first?.weight ?? 1, 1)
            CardLayout(eyebrow: "Podcasts", caption: caption) {
                headline(podcasts).entrance(1)
                VStack(alignment: .leading, spacing: 14 * RecapMetrics.scale) {
                    ForEach(Array(podcasts.topShows.enumerated()), id: \.element.id) { offset, show in
                        HStack(spacing: 12 * RecapMetrics.scale) {
                            AvatarView(url: show.avatarURL, name: show.name, size: 40 * RecapMetrics.scale)
                                .recapChannelLink(show)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(show.name).font(RecapMetrics.font(16, .semibold)).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(show.seconds >= 60 ? RecapFormat.duration(show.seconds) : RecapFormat.count(show.videos, "episode"))
                                        .font(RecapMetrics.font(13, .semibold)).opacity(0.8).fixedSize()
                                }
                                RecapBar(fraction: show.weight / most, order: offset, opacity: offset == 0 ? 0.95 : 0.55, height: 6)
                            }
                        }
                        .entrance(offset + 2)
                    }
                }
                if let longest = podcasts.longest {
                    RecapVideoRow(video: longest, detail: "Your longest listen · \(RecapFormat.duration(longest.seconds))", onPlay: onPlay)
                        .entrance(5)
                }
                if recap.music == nil {
                    RecapAbsence(text: "No music \(recap.periodPhrase).").entrance(6)
                }
            }
        }
    }

    /// Time when there's any measured, otherwise how many episodes.
    @ViewBuilder private func headline(_ podcasts: RecapPodcasts) -> some View {
        if podcasts.seconds >= 60 {
            let headline = RecapFormat.headline(podcasts.seconds)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                CountUp(target: headline.value) { RecapFormat.number($0, digits: headline.digits) }
                    .font(RecapMetrics.font(84, .black, rounded: true))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text("\(headline.unit) of podcasts").font(RecapMetrics.font(24, .heavy)).lineLimit(1).minimumScaleFactor(0.6)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                CountUp(target: Double(podcasts.episodes)).font(RecapMetrics.font(84, .black, rounded: true))
                Text(podcasts.episodes == 1 ? "episode" : "episodes").font(RecapMetrics.font(30, .heavy))
            }
        }
    }
}

/// The day one channel got the most of your attention.
private struct BingeCard: View {
    let recap: Recap
    let caption: String

    var body: some View {
        if let binge = recap.binge {
            CardLayout(eyebrow: "Biggest binge", caption: caption) {
                AvatarView(url: binge.channel.avatarURL, name: binge.channel.name, size: 96 * RecapMetrics.scale)
                    .recapChannelLink(binge.channel)
                    .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
                    .entrance(1)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    CountUp(target: Double(binge.videos)).font(RecapMetrics.font(96, .black, rounded: true))
                    Text("videos in a day").font(RecapMetrics.font(28, .heavy)).lineLimit(1).minimumScaleFactor(0.6)
                }
                .entrance(2)
                Text(binge.channel.name)
                    .font(RecapMetrics.font(34, .black))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .entrance(3)
                HStack(spacing: 10) {
                    StatTile(value: binge.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)), label: "the day")
                    if binge.seconds >= 60 {
                        // This channel's time that day (the day's whole time is on the month card).
                        StatTile(value: RecapFormat.duration(binge.seconds), label: "on this channel")
                    }
                }
                .entrance(4)
            }
        }
    }
}

private struct ClockCard: View {
    let recap: Recap
    let caption: String
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Weekdays in the order this calendar starts its week.
    private var weekdays: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    var body: some View {
        let most = Double(max(recap.clock.max() ?? 1, 1))
        CardLayout(eyebrow: "When you watch", caption: caption) {
            if let peak = recap.peakMoment {
                VStack(alignment: .leading, spacing: 0) {
                    Text(RecapFormat.weekdayPlural(peak.weekday)).font(RecapMetrics.font(46, .black))
                    Text("around \(RecapFormat.hour(peak.hour))").font(RecapMetrics.font(30, .bold)).opacity(0.85)
                }
                .entrance(1)
            }
            Grid(horizontalSpacing: 2.5 * RecapMetrics.scale, verticalSpacing: 2.5 * RecapMetrics.scale) {
                ForEach(weekdays, id: \.self) { weekday in
                    GridRow {
                        Text(RecapFormat.weekdayInitial(weekday))
                            .font(RecapMetrics.font(10, .bold))
                            .opacity(0.7)
                            .frame(width: 14 * RecapMetrics.scale)
                        ForEach(0..<24, id: \.self) { hour in
                            let level = Double(recap.clock[(weekday - 1) * 24 + hour]) / most
                            RoundedRectangle(cornerRadius: 2.5 * RecapMetrics.scale, style: .continuous)
                                .fill(.white.opacity(level > 0 ? 0.22 + 0.78 * level : 0.08))
                                .aspectRatio(1, contentMode: .fit)
                                .opacity(shown ? 1 : 0)
                                .scaleEffect(shown ? 1 : 0.3)
                                .animation(reduceMotion ? nil : .smooth(duration: 0.5).delay(0.3 + Double(hour) * 0.025), value: shown)
                        }
                    }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    ForEach([0, 6, 12, 18], id: \.self) { hour in
                        Text(RecapFormat.hour(hour))
                            .font(RecapMetrics.font(10, .semibold))
                            .opacity(0.7)
                            .gridCellColumns(6)
                            .gridCellAnchor(.leading)
                    }
                }
            }
            .accessibilityElement()
            .accessibilityLabel("A grid of when you started videos, by weekday and hour")
        }
        .growsOnceShown($shown)
    }
}

private struct RhythmCard: View {
    let recap: Recap
    let caption: String
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let most = max(recap.buckets.map(\.seconds).max() ?? 1, 1)
        let busiest = recap.buckets.max { $0.seconds < $1.seconds }?.id
        CardLayout(eyebrow: recap.period.isYear ? "Month by month" : "Day by day", caption: caption) {
            HStack(alignment: .bottom, spacing: (recap.period.isYear ? 6 : 2.5) * RecapMetrics.scale) {
                ForEach(recap.buckets) { bucket in
                    VStack(spacing: 6) {
                        // Laid out at its full height from the start and slid up into view, so the chart
                        // never changes size while it animates and no bar can pass its height.
                        Capsule()
                            .fill(.white.opacity(bucket.id == busiest ? 1 : 0.5))
                            .frame(height: max(4, 170 * RecapMetrics.scale * bucket.seconds / most))
                            .revealed(grown, from: .bottom)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.7)
                                .delay(0.3 + Double(bucket.id) * (recap.period.isYear ? 0.05 : 0.018)), value: grown)
                        // Every month; every fifth day (the rest keep the row's height).
                        // Centred under its bar without widening it (two-digit days are wider than a bar).
                        Text(bucket.label)
                            .font(RecapMetrics.font(10, .bold))
                            .opacity(recap.period.isYear || bucket.id % 5 == 0 ? 0.75 : 0)
                            .fixedSize()
                            .frame(width: 1)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 200 * RecapMetrics.scale, alignment: .bottom)
            .entrance(1)
            .accessibilityElement()
            .accessibilityLabel("A chart of your watching across \(recap.period.isYear ? "the year" : "the month")")
            HStack(spacing: 10) {
                StatTile(value: recap.longestStreak == 1 ? "1 day" : "\(recap.longestStreak) days", label: "longest streak")
                if let day = recap.biggestDay, day.seconds > 0 {
                    StatTile(value: day.date.formatted(.dateTime.month(.abbreviated).day()),
                             label: "biggest day · \(RecapFormat.duration(day.seconds))")
                }
            }
            .entrance(2)
        }
        .growsOnceShown($grown)
        // As the last bar reaches its height.
        .haptic(.impact(weight: .light, intensity: 0.8),
                after: 1.0 + Double(recap.buckets.count) * (recap.period.isYear ? 0.05 : 0.018))
    }
}

private struct FinishCard: View {
    let recap: Recap
    let caption: String
    let onPlay: (RecapVideo) -> Void
    @State private var filled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CardLayout(eyebrow: "Seeing it through", caption: caption, hint: tvHint) {
            if let rate = recap.finishRate {
                ZStack {
                    Circle().stroke(.white.opacity(0.18), lineWidth: 18 * RecapMetrics.scale)
                    Circle()
                        .trim(from: 0, to: filled ? rate : 0)
                        .stroke(.white, style: StrokeStyle(lineWidth: 18 * RecapMetrics.scale, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        CountUp(target: rate * 100, delay: 0.4) { "\(Int($0.rounded()))%" }
                            .font(RecapMetrics.font(50, .black, rounded: true))
                        Text("finished").font(RecapMetrics.font(14, .semibold)).opacity(0.8)
                    }
                }
                .frame(width: 190 * RecapMetrics.scale, height: 190 * RecapMetrics.scale)
                .frame(maxWidth: .infinity)
                .entrance(1)
            }
            if let longest = recap.longestSitting {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Longest sitting · \(RecapFormat.duration(longest.seconds))")
                        .font(RecapMetrics.font(15, .bold))
                        .opacity(0.85)
                    RecapVideoRow(video: longest, detail: longest.channelName ?? "", onPlay: onPlay)
                }
                .entrance(2)
            }
        }
        .onAppear {
            if reduceMotion { filled = true; return }
            withAnimation(.easeOut(duration: 1.3).delay(0.4)) { filled = true }
        }
    }

    private var tvHint: String? {
        #if os(tvOS)
        recap.longestSitting == nil ? nil : "Press Select to play your longest sitting"
        #else
        nil
        #endif
    }
}

private struct KoTubeCard: View {
    let recap: Recap
    let caption: String

    var body: some View {
        CardLayout(eyebrow: "Only on KoTube", caption: caption) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("0").font(RecapMetrics.font(120, .black, rounded: true))
                Text("ads watched").font(RecapMetrics.font(30, .heavy))
            }
            .entrance(1)
            VStack(spacing: 10) {
                if recap.estimatedAds > 0 {
                    row("xmark.octagon.fill", "About \(recap.estimatedAds.formatted()) ads",
                        "you'd likely have seen watching the same on YouTube", order: 2)
                }
                if recap.skippedSeconds >= 60 {
                    row("forward.end.fill", RecapFormat.duration(recap.skippedSeconds), "of sponsor segments skipped for you", order: 3)
                }
                if recap.hasImported {
                    whereYouWatched.entrance(4)
                } else if recap.shortsHidden {
                    row("rectangle.portrait.slash", "No Shorts", "only what you chose to watch", order: 4)
                }
            }
        }
        // As the zero lands.
        .haptic(.impact(weight: .heavy, intensity: 0.8), after: 0.45)
    }

    /// How the period's viewings split between KoTube and the history you imported (which was watched
    /// on YouTube, so none of it counts above).
    private var whereYouWatched: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(RecapFormat.percent(recap.appShare)) in KoTube").font(RecapMetrics.font(17, .bold))
                Spacer(minLength: 8)
                Text("the rest on YouTube").font(RecapMetrics.font(13)).opacity(0.75)
            }
            RecapBar(fraction: recap.appShare, order: 2, height: 8, track: true)
            Text("Imported history counts toward your favourites, not toward what KoTube saved you.")
                .font(RecapMetrics.font(12)).opacity(0.7)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14 * RecapMetrics.scale)
        .background(.white.opacity(0.1), in: .rect(cornerRadius: 16 * RecapMetrics.scale, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, order: Int) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(RecapMetrics.font(20, .semibold))
                .frame(width: 30 * RecapMetrics.scale)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(RecapMetrics.font(17, .bold))
                Text(detail).font(RecapMetrics.font(13)).opacity(0.75).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14 * RecapMetrics.scale)
        .background(.white.opacity(0.1), in: .rect(cornerRadius: 16 * RecapMetrics.scale, style: .continuous))
        .entrance(order)
    }
}

private struct DiscoveriesCard: View {
    let recap: Recap
    let caption: String

    var body: some View {
        CardLayout(eyebrow: "New finds", caption: caption) {
            if !recap.newChannels.isEmpty {
                // As many faces as the width takes (seven at most), then a "+N" for the rest.
                ViewThatFits(in: .horizontal) {
                    ForEach([7, 6, 5, 4, 3], id: \.self) { shown in avatars(shown) }
                }
                .entrance(1)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    CountUp(target: Double(recap.newChannels.count)).font(RecapMetrics.font(84, .black, rounded: true))
                    Text(recap.newChannels.count == 1 ? "new channel" : "new channels").font(RecapMetrics.font(26, .heavy))
                }
                .entrance(2)
            }
            HStack(spacing: 10) {
                if recap.likes > 0 {
                    StatTile(value: recap.likes.formatted(), label: "liked")
                }
                if recap.watchLaterAdded > 0 {
                    StatTile(value: recap.watchLaterAdded.formatted(), label: "saved for later")
                }
                if recap.watchLaterBacklog > 0 {
                    StatTile(value: recap.watchLaterBacklog.formatted(), label: "still waiting")
                }
            }
            .entrance(3)
        }
    }

    private func avatars(_ limit: Int) -> some View {
        let size = 58 * RecapMetrics.scale
        let rest = recap.newChannels.count - min(limit, recap.newChannels.count)
        return HStack(spacing: -14 * RecapMetrics.scale) {
            ForEach(Array(recap.newChannels.prefix(limit))) { channel in
                AvatarView(url: channel.avatarURL, name: channel.name, size: size)
                    .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 2.5))
                    .recapChannelLink(channel)
            }
            if rest > 0 {
                Text("+\(rest)")
                    .font(RecapMetrics.font(16, .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: size, height: size)
                    .background(.white.opacity(0.2), in: .circle)
                    .padding(.leading, 20 * RecapMetrics.scale)
            }
        }
        .fixedSize()
    }
}

/// Moments from the wider history: where the period began, a favourite from long before, the period
/// before's favourite, and the longest video seen through.
private struct MomentsCard: View {
    let recap: Recap

    var body: some View {
        let lines = RecapLines.moments(recap)
        CardLayout(eyebrow: "Moments", caption: RecapLines.momentsCaption(recap)) {
            VStack(alignment: .leading, spacing: 22 * RecapMetrics.scale) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    HStack(alignment: .firstTextBaseline, spacing: 16 * RecapMetrics.scale) {
                        Image(systemName: line.symbol)
                            .font(RecapMetrics.font(20, .bold))
                            .frame(width: 30 * RecapMetrics.scale)
                            .accessibilityHidden(true)
                        Text(line.text)
                            .font(RecapMetrics.font(21, .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .entrance(index + 1)
                }
            }
        }
    }
}

private struct PersonalityCard: View {
    #if os(tvOS)
    private static let hint: String? = "Press to see why"
    #else
    private static let hint: String? = nil
    #endif
    let recap: Recap
    let caption: String
    /// Opens the details: why this personality.
    let onDetails: () -> Void
    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CardLayout(eyebrow: "Your viewing personality", caption: caption, hint: Self.hint) {
            // The badge and the title each open the details (a tap anywhere else on the card moves the
            // story on or back, as on every card: the buttons are no bigger than what they show).
            // On Apple TV, Select does it (see `select()`), and nothing here takes the focus.
            tappable {
                ZStack {
                    Circle()
                        .fill(.white.opacity(0.16))
                        .frame(width: 190 * RecapMetrics.scale, height: 190 * RecapMetrics.scale)
                        .scaleEffect(revealed ? 1 : 0.6)
                    Circle()
                        .fill(.white.opacity(0.1))
                        .frame(width: 250 * RecapMetrics.scale, height: 250 * RecapMetrics.scale)
                        .scaleEffect(revealed ? 1 : 0.4)
                        .opacity(revealed ? 1 : 0)
                    Image(systemName: recap.personality.symbol)
                        .font(.system(size: 84 * RecapMetrics.scale, weight: .bold))
                        .symbolRenderingMode(.hierarchical)
                        .scaleEffect(revealed ? 1 : 0.3)
                        .rotationEffect(.degrees(revealed || reduceMotion ? 0 : -25))
                        .blur(radius: revealed ? 0 : 12)
                }
                .contentShape(.circle)
            }
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
            tappable {
                Text(recap.personalityTitle)
                    .font(RecapMetrics.font(42, .black))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .entrance(4)
            .accessibilityHint("Shows why")
            #if !os(tvOS)
            Button(action: onDetails) {
                HStack(spacing: 6) {
                    Text("See Why")
                    Image(systemName: "chevron.forward").imageScale(.small)
                }
                    .font(RecapMetrics.font(15, .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.white.opacity(0.22), in: .capsule)
            }
            .buttonStyle(.plain)
            .entrance(5)
            #endif
            // The second trait is in the title; a third, when there is one, is named here.
            if let also = recap.alsoTrait {
                Text("with \(also.trait)")
                    .font(RecapMetrics.font(15, .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.white.opacity(0.16), in: .capsule)
                    .entrance(5)
            }
        }
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.3) : .spring(duration: 1.1, bounce: 0.35).delay(0.35)) { revealed = true }
        }
        // As the badge springs up to full size.
        .haptic(.success, after: reduceMotion ? 0.2 : 0.7)
    }
}

private extension PersonalityCard {
    /// A button for the details on iPhone, iPad and Mac; just the content on Apple TV.
    @ViewBuilder func tappable<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        #if os(tvOS)
        content()
        #else
        Button(action: onDetails, label: content).buttonStyle(.plain)
        #endif
    }
}

private struct SummaryCard: View {
    let recap: Recap
    let captions: RecapCaptions
    let owner: RecapOwner
    let onPlay: (RecapVideo) -> Void
    let onReplay: () -> Void
    let onDone: () -> Void
    #if !os(tvOS)
    @State private var shareImage: Image?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 18 * RecapMetrics.scale) {
            Spacer(minLength: 0)
            RecapSummaryContent(recap: recap, owner: owner, theme: captions.theme, showsThumbnails: true)
                .entrance(0)
            if let video = recap.topVideos.first {
                RecapVideoRow(video: video, detail: "Your most-watched video", onPlay: onPlay)
                    .entrance(1)
            }
            Spacer(minLength: 0)
            actions.entrance(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        #if !os(tvOS)
        .task(id: captions) { shareImage = RecapShareImage.render(recap: recap, owner: owner, captions: captions) }
        #endif
    }

    @ViewBuilder private var actions: some View {
        #if os(tvOS)
        Text("Press Select to finish · ◀︎ to look back")
            .font(RecapMetrics.font(13, .medium))
            .opacity(0.6)
            .frame(maxWidth: .infinity)
        #else
        VStack(spacing: 10) {
            if let shareImage {
                ShareLink(item: shareImage, preview: SharePreview("My \(recap.period.title) on KoTube", image: shareImage)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(.white.opacity(0.25))
            }
            // (The same height as Share above them; side by side while both fit whole.)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { recapEndButtons }
                VStack(spacing: 10) { recapEndButtons }
            }
            .font(.headline)
            .buttonStyle(.glass)
        }
        #endif
    }

    #if !os(tvOS)
    @ViewBuilder private var recapEndButtons: some View {
        Button { onReplay() } label: {
            Label("Watch Again", systemImage: "arrow.counterclockwise").noSquish().frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        Button { onDone() } label: {
            Text("Done").noSquish().frame(maxWidth: .infinity).padding(.vertical, 6)
        }
    }
    #endif
}

/// The recap at a glance: on the last card, and (without remote pictures) in the shared image.
struct RecapSummaryContent: View {
    let recap: Recap
    let owner: RecapOwner
    /// Apple Intelligence's title for the stretch, when it wrote one.
    var theme: String? = nil
    /// Channel pictures load from the network, which a rendered image can't wait for.
    let showsThumbnails: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14 * RecapMetrics.scale) {
            HStack(spacing: 12) {
                ProfileAvatar(photo: owner.photo, color: owner.color, name: owner.name, size: 46 * RecapMetrics.scale)
                VStack(alignment: .leading, spacing: 0) {
                    Text(recap.period.isYear ? "\(recap.period.title) Recap" : "\(recap.period.title)")
                        .font(RecapMetrics.font(26, .black))
                    Text(theme ?? "\(owner.name) on KoTube").font(RecapMetrics.font(14, .semibold)).opacity(0.8)
                }
            }
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    tile("Watched") {
                        let headline = RecapFormat.headline(recap.totalSeconds)
                        Text("\(RecapFormat.number(headline.value, digits: headline.digits)) \(headline.unit)")
                    }
                    tile("Personality") {
                        // Both traits ("Binging Gamer"), on two lines if it needs them.
                        Label(recap.personalityName, systemImage: recap.personality.symbol)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                    }
                }
                GridRow {
                    tile("Top channel") {
                        HStack(spacing: 8) {
                            if showsThumbnails, let top = recap.topChannels.first {
                                AvatarView(url: top.avatarURL, name: top.name, size: 24 * RecapMetrics.scale)
                            }
                            Text(recap.topChannels.first?.name ?? "—")
                        }
                    }
                    tile("Prime time") {
                        if let peak = recap.peakMoment {
                            Text("\(Calendar.current.shortWeekdaySymbols[(peak.weekday - 1) % 7]) \(RecapFormat.hour(peak.hour))")
                        } else {
                            Text("—")
                        }
                    }
                }
                GridRow {
                    if let artist = recap.music?.topArtists.first {
                        tile("Top artist") { Text(artist.name) }
                    } else {
                        tile("Videos") { Text(recap.videoCount.formatted()) }
                    }
                    tile("Ads watched") { Text("0") }
                }
            }
            // Its own height, not the card's: the tiles fill their rows, not the space left over.
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tile<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased()).font(RecapMetrics.font(11, .bold)).tracking(1).opacity(0.7)
            value()
                .font(RecapMetrics.font(18, .heavy))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        // Each row's tiles the same height, read from the top: a name on two lines ("Bingeing
        // Gamer") makes its row taller without putting the tiles out of line.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14 * RecapMetrics.scale)
        .background(.white.opacity(0.12), in: .rect(cornerRadius: 16 * RecapMetrics.scale, style: .continuous))
    }
}

#if !os(tvOS)
/// The picture shared from the last card: a 1080 × 1920 story-sized card.
enum RecapShareImage {
    @MainActor
    static func render(recap: Recap, owner: RecapOwner, captions: RecapCaptions) -> Image? {
        let card = ZStack {
            RecapCard.summary.theme.linear
            VStack(alignment: .leading, spacing: 22) {
                Spacer(minLength: 0)
                RecapSummaryContent(recap: recap, owner: owner, theme: captions.theme, showsThumbnails: false)
                Text(captions.personality)
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Image(systemName: "play.rectangle.fill")
                    Text("KoTube").fontWeight(.bold)
                }
                .font(.system(size: 14))
                .opacity(0.8)
                .frame(maxWidth: .infinity)
            }
            .padding(26)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .frame(width: 360, height: 640)

        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        guard let image = renderer.cgImage else { return nil }
        return Image(decorative: image, scale: 3)
    }
}
#endif

/// Too little logged yet for a story.
private struct NotEnoughCard: View {
    let period: RecapPeriod
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "sparkles").font(.system(size: 64 * RecapMetrics.scale, weight: .semibold))
            Text("Not Much to Recap Yet").font(RecapMetrics.font(28, .heavy)).multilineTextAlignment(.center)
            Text("Your recap for \(period.title) fills in as you watch. Come back after a few more videos.")
                .font(RecapMetrics.font(17, .medium))
                .multilineTextAlignment(.center)
                .opacity(0.85)
            Spacer()
            #if !os(tvOS)
            Button("Done") { onDone() }
                .font(.headline)
                .buttonStyle(.glass)
            #endif
        }
    }
}

// MARK: - A video's picture, playing

private extension View {
    /// Where a video's thumbnail is: its picture, playing, while the story's soundtrack is on that
    /// video (the thumbnail shows until the first frame, and whenever it isn't).
    func recapLivePicture(_ videoId: String) -> some View { overlay { RecapLivePicture(videoId: videoId) } }
}

private struct RecapLivePicture: View {
    let videoId: String
    @Environment(RecapSoundtrack.self) private var soundtrack: RecapSoundtrack?

    var body: some View {
        if let player = soundtrack?.picture(for: videoId) {
            PlayerPicture(player: player)
                .transition(.opacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A player's picture, filling its frame. Nothing else: no controls, and it never takes a tap.
#if os(macOS)
private struct PlayerPicture: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}
#else
private struct PlayerPicture: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}
#endif

// MARK: - Opening a video or channel over the story

/// What a card opened: a video's page, or a channel's.
enum RecapOpened: Identifiable {
    case video(RecapVideo)
    /// The floating video, carrying on from where it is.
    case window(VideoSummary)
    case channel(RecapChannel)

    var id: String {
        switch self {
        case .video(let video): "video:\(video.id)"
        case .window(let video): "window:\(video.id)"
        case .channel(let channel): "channel:\(channel.id)"
        }
    }
}

/// The story's way to open a channel, handed to the cards. A class, so the environment value stays
/// the same object (a closure there would redraw every card whenever the story redraws).
final class RecapChannelOpener {
    var open: (RecapChannel) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var recapChannelOpener: RecapChannelOpener? = nil
}

private extension View {
    /// A channel's picture on a card: tapping it opens the channel over the story. (Apple TV moves
    /// through the story with the remote; its cards' pictures aren't stops on the way.)
    @ViewBuilder func recapChannelLink(_ channel: RecapChannel) -> some View {
        #if os(tvOS)
        self
        #else
        modifier(RecapChannelLink(channel: channel))
        #endif
    }
}

#if !os(tvOS)
private struct RecapChannelLink: ViewModifier {
    let channel: RecapChannel
    @Environment(\.recapChannelOpener) private var opener

    func body(content: Content) -> some View {
        Button { opener?.open(channel) } label: { content.contentShape(Circle()) }
            .buttonStyle(.plain)
            .accessibilityLabel("\(channel.name)'s channel")
            .help("Go to \(channel.name)")
    }
}
#endif

/// A video's or channel's page over the story, in a stack of its own (a channel's videos open there
/// too). Done closes it and the story carries on.
private struct RecapOpenedPage: View {
    let opened: RecapOpened
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch opened {
                case .video(let video): WatchView(summary: video.summary)
                case .window(let video): WatchView(summary: video)
                case .channel(let channel): ChannelView(channelId: channel.id, fallbackName: channel.name)
                }
            }
            .withRoutes()
            #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            #endif
        }
        // Its own page, not the app's: the player's close button closes this, and nothing zooms
        // out of the app's thumbnails.
        .environment(\.minimizeVideo, nil)
        .environment(\.videoTransition, nil)
        #if os(macOS)
        .frame(minWidth: 960, idealWidth: 1100, minHeight: 680, idealHeight: 780)
        #endif
    }
}
