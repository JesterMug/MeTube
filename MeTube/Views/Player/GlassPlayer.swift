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
    var cornerRadius: CGFloat = 26
    /// For the SharePlay button over the video (iPhone).
    var video: VideoSummary?
    /// Back out of the watch page from the player (iPhone, where the page has no navigation bar).
    var onClose: (() -> Void)?
    /// Leaves full screen (only when `isFullScreen`).
    var onExitFullScreen: (() -> Void)?

    @State private var host = PlayerLayerHost()
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showingSettings = false
    @State private var showingShortcuts = false
    @State private var fullScreenRequested = false
    @FocusState private var focused: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ZStack {
            Color.black
            VideoSurface(host: host, player: session.player)
            if session.isBuffering {
                ProgressView().controlSize(.large).tint(.white)
            }
            if let caption = session.captionText {
                Text(caption)
                    .font(isCompact ? .callout.weight(.semibold) : .title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.black.opacity(0.6), in: .rect(cornerRadius: 8, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.horizontal, 40)
                    .padding(.bottom, showControls ? controlsHeight + 16 : 28)
                    .animation(.easeInOut(duration: 0.25), value: showControls)
                    .allowsHitTesting(false)
            }
            controls
                .opacity(showControls ? 1 : 0)
                .animation(.easeInOut(duration: 0.25), value: showControls)
            SkipNotice(session: session)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.bottom, showControls ? controlsHeight : 0)
                .animation(.smooth, value: session.lastSkip)
        }
        .clipShape(.rect(cornerRadius: isFullScreen ? 0 : cornerRadius, style: .continuous))
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: .down) { press in
            if press.key == .escape, isFullScreen { onExitFullScreen?(); return .handled }
            let result = session.handle(press)
            if result == .handled { revealControls() }
            return result
        }
        .onTapGesture { controlsVisible ? hideNow() : revealControls() }
        #if os(macOS)
        .onContinuousHover { phase in if case .active = phase { revealControls() } }
        #endif
        .onAppear {
            focused = true
            revealControls()
            registerCommands()
        }
        .onDisappear { hideTask?.cancel() }
        .sheet(isPresented: $showingShortcuts) { ShortcutsSheet() }
        #if os(iOS)
        .sheet(isPresented: $showingSettings) {
            PlaybackSettingsPanel(session: session, channelName: channelName)
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $fullScreenRequested) {
            GlassPlayer(session: session, channelName: channelName, isFullScreen: true,
                        onExitFullScreen: { fullScreenRequested = false })
                .ignoresSafeArea()
                .onAppear { setOrientation(.landscape) }
                .onDisappear { setOrientation(.portrait) }
        }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Video player")
    }

    private var showControls: Bool { controlsVisible || !session.isPlaying || showingSettings }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact && !isFullScreen
        #else
        false
        #endif
    }

    private var controlsHeight: CGFloat { isCompact ? 56 : 128 }

    // MARK: Controls

    @ViewBuilder private var controls: some View {
        ZStack {
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            if isCompact { compactControls } else { regularControls }
        }
        .foregroundStyle(.white)
    }

    /// Mac, iPad and full screen: chapter title, scrubber, and one glass bar.
    private var regularControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer()
            chapterLine
            PlayerScrubber(session: session, onScrub: revealControls)
            GlassEffectContainer {
                HStack(spacing: 2) {
                    iconButton(session.isPlaying ? "pause.fill" : "play.fill", session.isPlaying ? "Pause" : "Play", size: 20) {
                        session.togglePlayPause()
                    }
                    iconButton("gobackward.10", "Back 10 seconds") { session.skip(by: -10) }
                    iconButton("goforward.10", "Forward 10 seconds") { session.skip(by: 10) }
                    iconButton(session.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", session.isMuted ? "Unmute" : "Mute") {
                        session.toggleMute()
                    }
                    timeLabel.padding(.leading, 8)
                    Spacer(minLength: 12)
                    if !session.captionTracks.isEmpty {
                        iconButton(session.selectedCaption == nil ? "captions.bubble" : "captions.bubble.fill", "Captions") {
                            session.toggleCaptions()
                        }
                    }
                    settingsButton
                    iconButton("pip.enter", "Picture in Picture") { host.togglePictureInPicture() }
                    iconButton(isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                               isFullScreen ? "Exit Full Screen" : "Full Screen") { toggleFullScreen() }
                }
                .padding(.horizontal, 8)
                .frame(height: 52)
                .glassEffect(.regular, in: .capsule)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
    }

    /// iPhone portrait: big centred transport, quality pill on top, scrubber along the bottom.
    private var compactControls: some View {
        ZStack {
            HStack(spacing: 34) {
                circleButton("gobackward.10", "Back 10 seconds", size: 48) { session.skip(by: -10) }
                circleButton(session.isPlaying ? "pause.fill" : "play.fill", session.isPlaying ? "Pause" : "Play", size: 64) {
                    session.togglePlayPause()
                }
                circleButton("goforward.10", "Forward 10 seconds", size: 48) { session.skip(by: 10) }
            }
            VStack {
                HStack(spacing: 8) {
                    if let onClose {
                        circleButton("chevron.down", "Close", size: 36, action: onClose)
                    }
                    Spacer()
                    if let video {
                        SharePlayButton(video: video)
                            .labelStyle(.iconOnly)
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    settingsButton
                        .padding(.horizontal, 2)
                        .frame(height: 36)
                        .glassEffect(.regular, in: .capsule)
                }
                Spacer()
                VStack(spacing: 6) {
                    PlayerScrubber(session: session, compact: true, onScrub: revealControls)
                    HStack {
                        Text(compactTimeText).font(.caption.weight(.semibold).monospacedDigit())
                        Spacer()
                        Button { toggleFullScreen() } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Full Screen")
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder private var chapterLine: some View {
        if let chapter = session.currentChapter, let index = session.chapters.firstIndex(of: chapter) {
            HStack {
                Text(chapter.title).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer()
                Text("Chapter \(index + 1) of \(session.chapters.count)").font(.callout).foregroundStyle(.white.opacity(0.65))
            }
        }
    }

    private var timeLabel: some View {
        let total = Text(" / \(formatDuration(Int(session.duration ?? 0)))").foregroundStyle(.white.opacity(0.6))
        return Text("\(formatDuration(Int(session.time)))\(total)")
            .font(.callout.weight(.semibold).monospacedDigit())
    }

    private var compactTimeText: String {
        let base = "\(formatDuration(Int(session.time))) / \(formatDuration(Int(session.duration ?? 0)))"
        return session.currentChapter.map { "\(base) · \($0.title)" } ?? base
    }

    private var settingsButton: some View {
        Button { showingSettings.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "gearshape.fill")
                Text(session.qualityLabel).monospacedDigit()
                if session.isHD {
                    Text("HD").font(.caption2.weight(.heavy))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(.red, in: .rect(cornerRadius: 4))
                }
            }
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 10)
            .frame(height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Playback settings, \(session.qualityLabel)")
        #if os(macOS)
        .popover(isPresented: $showingSettings, arrowEdge: .bottom) {
            PlaybackSettingsPanel(session: session, channelName: channelName).frame(width: 320)
        }
        #endif
    }

    private func iconButton(_ symbol: String, _ label: String, size: CGFloat = 17, action: @escaping () -> Void) -> some View {
        Button(action: { action(); revealControls() }) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private func circleButton(_ symbol: String, _ label: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: { action(); revealControls() }) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }

    // MARK: Behaviour

    private func revealControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            controlsVisible = false
        }
    }

    private func hideNow() {
        hideTask?.cancel()
        controlsVisible = false
    }

    private func registerCommands() {
        // The inline player owns full screen; the full-screen copy only exits it.
        guard !isFullScreen else { return }
        session.commands = PlayerCommands(
            toggleFullScreen: { toggleFullScreen() },
            togglePictureInPicture: { host.togglePictureInPicture() },
            showShortcuts: { showingShortcuts = true }
        )
    }

    private func toggleFullScreen() {
        if isFullScreen { onExitFullScreen?(); return }
        #if os(macOS)
        FullScreenPlayerWindow.present(session: session, channelName: channelName)
        #else
        fullScreenRequested = true
        #endif
    }

    #if os(iOS)
    private func setOrientation(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
    #endif
}

// MARK: - Scrubber

/// The progress bar: one segment per chapter, buffered range, SponsorBlock segments in green,
/// and a hover/drag time preview.
struct PlayerScrubber: View {
    let session: PlaybackSession
    var compact = false
    var onScrub: () -> Void = {}

    @State private var dragTime: Double?
    @State private var hoverX: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let duration = max(session.duration ?? 1, 1)
            let shown = dragTime ?? session.time
            let barHeight: CGFloat = compact ? 4 : (dragTime != nil || hoverX != nil ? 8 : 6)
            ZStack(alignment: .leading) {
                HStack(spacing: session.chapters.count > 1 ? 3 : 0) {
                    ForEach(segments(duration: duration), id: \.start) { segment in
                        let fraction = segment.length / duration
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.25))
                            Capsule().fill(.white.opacity(0.35))
                                .frame(width: fill(segment, until: session.loadedUntil) * width * fraction)
                            Capsule().fill(.white)
                                .frame(width: fill(segment, until: shown) * width * fraction)
                        }
                        .frame(width: max(width * fraction - (session.chapters.count > 1 ? 3 : 0), 1))
                    }
                }
                .frame(height: barHeight)
                ForEach(session.skipSegments) { segment in
                    Capsule().fill(Color.sponsorGreen)
                        .frame(width: max(width * (segment.end - segment.start) / duration, 3), height: barHeight)
                        .offset(x: width * segment.start / duration)
                        .accessibilityHidden(true)
                }
                Circle().fill(.white)
                    .frame(width: compact ? 12 : 16, height: compact ? 12 : 16)
                    .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                    .offset(x: width * shown / duration - (compact ? 6 : 8))
                if let label = previewLabel(width: width, duration: duration) {
                    Text(label.text)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .glassEffect(.regular, in: .capsule)
                        .fixedSize()
                        .position(x: min(max(label.x, 50), width - 50), y: -18)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    dragTime = min(max(value.location.x / width, 0), 1) * duration
                    onScrub()
                }
                .onEnded { value in
                    session.seek(to: min(max(value.location.x / width, 0), 1) * duration)
                    dragTime = nil
                })
            #if os(macOS)
            .onContinuousHover { phase in
                if case .active(let point) = phase { hoverX = point.x } else { hoverX = nil }
            }
            #endif
        }
        .frame(height: compact ? 16 : 20)
        .animation(.easeOut(duration: 0.15), value: hoverX != nil)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(formatDuration(Int(session.time))) of \(formatDuration(Int(session.duration ?? 0)))")
        .accessibilityAdjustableAction { direction in
            session.skip(by: direction == .increment ? 10 : -10)
        }
    }

    private struct Segment { let start: Double; let length: Double }

    private func segments(duration: Double) -> [Segment] {
        guard session.chapters.count > 1 else { return [Segment(start: 0, length: duration)] }
        let starts = session.chapters.map(\.start)
        return starts.enumerated().map { index, start in
            let end = index + 1 < starts.count ? starts[index + 1] : duration
            return Segment(start: start, length: max(end - start, 0.01))
        }
    }

    /// How much of `segment` is filled up to `time`, 0...1.
    private func fill(_ segment: Segment, until time: Double) -> CGFloat {
        CGFloat(min(max((time - segment.start) / segment.length, 0), 1))
    }

    private func previewLabel(width: CGFloat, duration: Double) -> (text: String, x: CGFloat)? {
        if let dragTime { return (formatDuration(Int(dragTime)), width * dragTime / duration) }
        guard let hoverX else { return nil }
        let time = Double(hoverX / width) * duration
        let chapter = session.chapters.last { $0.start <= time }
        let text = formatDuration(Int(time)) + (chapter.map { " · \($0.title)" } ?? "")
        return (text, hoverX)
    }
}

// MARK: - Settings panel

/// Quality, speed, audio, captions and sponsor skipping: a popover on the Mac, a sheet on iPhone.
struct PlaybackSettingsPanel: View {
    let session: PlaybackSession
    let channelName: String
    @AppStorage(PlaybackPreferences.sponsorBlockKey) private var skipSponsors = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                header("Quality")
                qualityRow("Auto", note: session.qualityCap == 0 && session.playingHeight > 0 ? "now \(session.qualityLabel)" : nil,
                           selected: session.qualityCap == 0) { session.setQualityCap(0) }
                ForEach(session.qualityOptions) { option in
                    qualityRow(option.label, note: option.height >= 1440 ? "VP9" : nil, selected: session.qualityCap == option.height) {
                        session.setQualityCap(option.height)
                    }
                }
                Divider().padding(.vertical, 6)

                header(channelName.isEmpty ? "Speed" : "Speed · remembered for \(channelName)")
                HStack(spacing: 6) {
                    ForEach(PlaybackPreferences.speeds.filter { $0 >= 0.75 && $0 <= 2 }, id: \.self) { speed in
                        Button(speed == 1 ? "1×" : speed.formatted(.number.precision(.fractionLength(0...2)))) {
                            session.setSpeed(speed)
                        }
                        .buttonStyle(.plain)
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(abs(session.speed - speed) < 0.01 ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.1)),
                                    in: .capsule)
                        .foregroundStyle(abs(session.speed - speed) < 0.01 ? .black : .white)
                    }
                }
                .padding(.horizontal, 6)
                Divider().padding(.vertical, 6)

                if session.audioOptions.count > 1 {
                    Picker("Audio", selection: Binding(get: { session.selectedAudio }, set: { if let option = $0 { session.selectAudio(option) } })) {
                        ForEach(session.audioOptions, id: \.self) { Text($0.displayName).tag(Optional($0)) }
                    }
                    .padding(.horizontal, 10)
                }
                if !session.captionTracks.isEmpty {
                    Picker("Captions", selection: Binding(get: { session.selectedCaption }, set: { session.selectCaption($0) })) {
                        Text("Off").tag(CaptionTrack?.none)
                        ForEach(session.captionTracks, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }
                    .padding(.horizontal, 10)
                }
                Toggle("Skip sponsors", isOn: $skipSponsors)
                    .padding(.horizontal, 10)
                    .tint(.green)
            }
            .padding(12)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func header(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 4)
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
            .frame(height: 34)
            .background(selected ? AnyShapeStyle(.white.opacity(0.12)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Mac full screen

#if os(macOS)
/// Full screen on the Mac: the player alone in its own full-screen window, closed when you leave it.
@MainActor
enum FullScreenPlayerWindow {
    private static var window: NSWindow?
    private static var observer: NSObjectProtocol?

    static func present(session: PlaybackSession, channelName: String) {
        guard window == nil, let screen = NSScreen.main else { return }
        let window = NSWindow(contentRect: screen.frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView:
            GlassPlayer(session: session, channelName: channelName, isFullScreen: true, onExitFullScreen: { dismiss() })
                .ignoresSafeArea()
                .preferredColorScheme(.dark))
        self.window = window
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { close() }
        }
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
    }

    static func dismiss() {
        guard let window else { return }
        if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) } else { close() }
    }

    private static func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        window?.orderOut(nil)
        window = nil
    }
}
#endif
#endif
