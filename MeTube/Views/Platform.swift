import AVKit
import SwiftData
import SwiftUI

// Small adapters so shared views read the same on macOS, iOS and tvOS.

extension View {
    /// Selectable text where the platform supports it (not tvOS).
    @ViewBuilder func selectableText() -> some View {
        #if os(tvOS)
        self
        #else
        textSelection(.enabled)
        #endif
    }

    /// A horizontal row whose cards run on past its edges. On the Mac the row also reaches back to the
    /// window's edge, under the sidebar's glass: a card scrolled left stays drawn there instead of being
    /// let go at the row's own edge, which made the row look as if it ended there.
    @ViewBuilder func shelfScrolling() -> some View {
        #if os(macOS)
        modifier(ShelfReach())
        #else
        scrollClipDisabled()
        #endif
    }

    /// Subtle lift under the pointer on macOS/iPadOS. tvOS uses focus instead (see `CardLink`).
    @ViewBuilder func hoverLift() -> some View {
        #if os(tvOS)
        self
        #else
        modifier(HoverLift())
        #endif
    }

    /// Shared navigation destinations for every tab's NavigationStack.
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { route in
            Group {
                switch route {
                case .video(let video): WatchView(summary: video)
                case .channel(let id, let name): ChannelView(channelId: id, fallbackName: name)
                case .playlist(MusicMix.id): MusicMixPage()
                case .playlist(MusicMix.otherId): MusicMixPage(mixId: MusicMix.otherId)
                case .playlist(let id): PlaylistView(playlistId: id)
                case .sharedPlaylist(let id): SharedPlaylistView(id: id)
                case .playlists:
                    #if os(tvOS)
                    LibraryView()
                    #else
                    AllPlaylistsView()
                    #endif
                case .history: HistoryView()
                case .settings: SettingsView()
                case .search(let query): SearchView(initialQuery: query).id(query)
                case .playAll(let id, let shuffled): PlayAllView(playlistId: id, shuffled: shuffled)
                case .recap: RecapHubView()
                case .browse(let destination): BrowsePage(destination: destination)
                case .youtubePlaylist(let id, let title): YouTubePlaylistView(playlistId: id, title: title)
                case .downloads:
                    #if os(tvOS)
                    EmptyView()
                    #else
                    DownloadsView()
                    #endif
                case .downloadsOf(let music):
                    #if os(tvOS)
                    EmptyView()
                    #else
                    DownloadsView(music: music)
                    #endif
                }
            }
            .returnsOnCollapse()
            #if os(macOS)
            // The window's own Back and Forward (in the toolbar) take its place.
            .navigationBarBackButtonHidden(true)
            .windowSearchButtons()
            .environment(\.pageRoute, route)
            .modifier(MacMiniPlayer(route: route))
            .besideFloatingSidebar()
            .modifier(KeepsWindowHistory())
            #endif
        }
    }
}

/// Library › Refresh (⌘R) reloads the page showing: this page's own reload, run only while it's the
/// one on screen (pages covered by another in the stack stay as they are).
private struct ReloadsOnRequest: ViewModifier {
    let reload: () async -> Void
    @Environment(AppState.self) private var appState
    @State private var onScreen = false
    #if os(macOS)
    @Environment(\.pageRoute) private var route
    @Environment(\.windowHistory) private var windowHistory
    #endif

    func body(content: Content) -> some View {
        content
            .onAppear { onScreen = true }
            .onDisappear { onScreen = false }
            .onChange(of: appState.feedRefreshRequests) { if onScreen, !isCovered { Task { await reload() } } }
    }

    private var isCovered: Bool {
        #if os(macOS)
        // (A page opened over another doesn't make it disappear.)
        guard let history = windowHistory ?? WindowHistory.current else { return false }
        return history.front != route
        #else
        false
        #endif
    }
}

extension View {
    func reloadsOnRequest(_ reload: @escaping () async -> Void) -> some View {
        modifier(ReloadsOnRequest(reload: reload))
    }
}

/// Play All / Shuffle: fills the queue once from the playlist, then shows the first video's watch page.
private struct PlayAllView: View {
    let playlistId: String
    let shuffled: Bool
    @Environment(\.modelContext) private var context
    #if os(macOS)
    @Environment(\.windowHistory) private var windowHistory
    #endif
    @State private var first: VideoSummary?
    @State private var isEmpty = false

    var body: some View {
        Group {
            if let first {
                WatchView(summary: first)
            } else if isEmpty {
                ContentUnavailableView("Nothing to Play", systemImage: "list.and.film", description: Text("This playlist has no videos."))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard first == nil else { return }
            #if os(macOS)
            // Come back to with the window's Back: the list goes on from where it is, not from its start.
            if (windowHistory ?? WindowHistory.current)?.returningTo == .playAll(playlistId: playlistId, shuffled: shuffled),
               PlayQueue.shared.list?.playlistId == playlistId, let playing = NowPlaying.shared.model?.summary, PlayQueue.shared.isInList(playing.id) {
                first = playing
                return
            }
            #endif
            let playlist = context.playable(playlistId)
            first = PlayQueue.shared.play(list: playlistId, name: playlist.name, videos: playlist.videos, shuffled: shuffled)
            isEmpty = first == nil
        }
    }
}

#if !os(tvOS)
private struct HoverLift: ViewModifier {
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering ? 1.015 : 1)
            .shadow(color: .black.opacity(hovering ? 0.18 : 0), radius: hovering ? 14 : 0, y: hovering ? 6 : 0)
            .animation(.press, value: hovering)
            .onHover { hovering = $0 }
    }
}
#endif

#if os(iOS)
/// Switches keep KoTube's red when the rest of the controls are neutral (a white switch on a dark
/// background would hide its knob).
struct AccentSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(.metubeRed)
    }
}
#endif

#if os(tvOS)
/// A whole row as one focusable item on Apple TV: when focused it's a light plate with dark words, instead of
/// the default effect landing on one image inside it.
struct TVRowButtonStyle: ButtonStyle {
    /// A plate under it when the remote is elsewhere too.
    var isPlated = false

    func makeBody(configuration: Configuration) -> some View {
        TVRow(label: configuration.label, pressed: configuration.isPressed, isPlated: isPlated)
    }

    private struct TVRow<Label: View>: View {
        let label: Label
        let pressed: Bool
        let isPlated: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            label
                // (Its words follow the plate: dark on light.)
                .foregroundStyle(.primary)
                .environment(\.colorScheme, focused ? .light : .dark)
                .padding(.horizontal, 27)
                .padding(.vertical, 16)
                .background(.white.opacity(focused ? 0.93 : isPlated ? 0.1 : 0), in: .rect(cornerRadius: 33, style: .continuous))
                .scaleEffect(pressed ? 0.99 : focused ? 1.02 : 1)
                .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 18, y: 10)
                .animation(.press, value: focused)
                .animation(.press, value: pressed)
        }
    }
}

/// Apple TV's action buttons (Resume, Subscribe, Watch Later, Continue…): a plate that turns white
/// with dark words when focused. The system's glass buttons take the app's white tint for their words
/// and their focused plate alike, which left white words on a white button.
struct TVActionButtonStyle: ButtonStyle {
    /// The plate's colour while not focused (red for the main action); nil for a quiet frosted one.
    var fill: Color?
    /// A chip (the feed's filters): smaller, in the label's own font.
    var compact = false
    /// A round button: the symbol alone, in a circle the height of the others.
    var round = false

    func makeBody(configuration: Configuration) -> some View {
        Plate(label: configuration.label, pressed: configuration.isPressed, fill: fill, compact: compact, round: round)
    }

    private struct Plate<Label: View>: View {
        let label: Label
        let pressed: Bool
        let fill: Color?
        let compact: Bool
        let round: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            label
                .font(.body.weight(.semibold))
                .foregroundStyle(focused || fill == .white ? Color.black : .white)
                .modifier(PlateShape(compact: compact, round: round))
                .background(focused ? AnyShapeStyle(.white) : fill.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.white.opacity(0.16)), in: .capsule)
                .scaleEffect(pressed ? 0.97 : focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 20, y: 10)
                .opacity(enabled ? 1 : 0.45)
                .animation(.press, value: focused)
                .animation(.press, value: pressed)
        }
    }
}

/// The plate's size: padded around the label, or (round) a fixed circle.
private struct PlateShape: ViewModifier {
    let compact: Bool
    let round: Bool
    /// With its symbol, which follows the text size.
    @ScaledMetric(relativeTo: .body) private var circle: CGFloat = 80

    func body(content: Content) -> some View {
        if round {
            content.labelStyle(.iconOnly).frame(width: circle, height: circle)
        } else {
            content.padding(.horizontal, compact ? 30 : 38).frame(minHeight: compact ? circle * 0.86 : circle)
        }
    }
}

extension ButtonStyle where Self == TVRowButtonStyle {
    static var tvRow: TVRowButtonStyle { TVRowButtonStyle() }
}

/// A channel picture with its name on Apple TV: focus lifts and enlarges the whole item and brightens
/// the name, with no plate behind it (round pictures look wrong on a square one).
struct TVAvatarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TVAvatar(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct TVAvatar<Label: View>: View {
        let label: Label
        let pressed: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            label
                .foregroundStyle(.white.opacity(focused ? 1 : 0.84))
                .scaleEffect(pressed ? 1.04 : focused ? 1.14 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 20, y: 12)
                .animation(.press, value: focused)
                .animation(.press, value: pressed)
        }
    }
}

/// A tile that draws its own rounded shape (Recap, Library, Browse) on Apple TV: focus lifts and
/// enlarges the tile itself. The system's card style puts a plate of its own behind it, whose
/// different corners showed as a grey rim around the tile's.
struct TVTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TVTile(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct TVTile<Label: View>: View {
        let label: Label
        let pressed: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            label
                .scaleEffect(pressed ? 1.02 : focused ? 1.06 : 1)
                .shadow(color: .black.opacity(focused ? 0.45 : 0.15), radius: focused ? 28 : 8, y: focused ? 18 : 4)
                .brightness(focused ? 0.04 : 0)
                .animation(.press, value: focused)
                .animation(.press, value: pressed)
        }
    }
}

extension ButtonStyle where Self == TVTileButtonStyle {
    static var tvTile: TVTileButtonStyle { TVTileButtonStyle() }
}

extension ButtonStyle where Self == TVAvatarButtonStyle {
    static var tvAvatar: TVAvatarButtonStyle { TVAvatarButtonStyle() }
}
#endif

extension View {
    /// The symbol bounces when `selected` turns on, never when it turns off: picking one of a set
    /// (chips, sidebar rows) animates only the one picked, not the one it replaces.
    func bounceWhenSelected(_ selected: Bool) -> some View { modifier(BounceWhenSelected(selected: selected)) }
}

private struct BounceWhenSelected: ViewModifier {
    let selected: Bool
    @State private var bounces = 0

    func body(content: Content) -> some View {
        content
            .symbolEffect(.bounce, value: bounces)
            .onChange(of: selected) { _, now in if now { bounces += 1 } }
    }
}

extension Color {
    /// KoTube's own red: the accent of a profile whose colour is red (every library starts so).
    static let brandRed = Color(red: 1.0, green: 0.27, blue: 0.23)
    /// The app's accent (selected tabs, progress, prominent actions): the colour of the profile
    /// showing. Read in a view's body, so a view follows the profile's colour as it changes.
    @MainActor static var metubeRed: Color { ProfileState.shared.accent }
    /// The accent behind white words: a prominent button, a picked row.
    @MainActor static var accentFill: Color { ProfileState.shared.deepAccent }
    /// SponsorBlock segments on the scrubber.
    static let sponsorGreen = Color(red: 0.19, green: 0.82, blue: 0.35)
}

/// The accent as small words or a small symbol: deeper on a light page and lighter on a dark one, so they
/// can be read (4.5 to 1).
struct AccentWords: ShapeStyle {
    let onLight: Color, onDark: Color
    func resolve(in environment: EnvironmentValues) -> Color { environment.colorScheme == .dark ? onDark : onLight }
}

extension ShapeStyle where Self == AccentWords {
    @MainActor static var accentWords: AccentWords {
        let index = ProfileState.shared.shownIndex
        return AccentWords(onLight: Profiles.wordsOnLight[index], onDark: Profiles.wordsOnDark[index])
    }
}

extension View {
    /// Play, first and solid, beside Shuffle and the rest, which are quiet.
    func leadsPlayRow() -> some View {
        buttonStyle(.borderedProminent).tint(.accentFill).foregroundStyle(.white)
    }
}

extension ButtonRole {
    /// A destructive button in a list row: red, except on Apple TV, where red words go pale pink on the
    /// focused row's white plate. (The question that follows still asks in red.)
    static var destructiveRow: ButtonRole? {
        #if os(tvOS)
        nil
        #else
        .destructive
        #endif
    }
}

/// A sidebar page's title: none on Apple TV, where the sidebar's folded pill already names the page
/// (an empty bar still keeps the page clear of the pill). Elsewhere the title as given.
func tvUntitled(_ title: String) -> String {
    #if os(tvOS)
    ""
    #else
    title
    #endif
}

/// Four corners, for everything drawn with one.
enum Corner {
    /// Badges, tiny pictures.
    static let small: CGFloat = 7
    /// A picture in a row.
    static let picture: CGFloat = 12
    /// Cards, and the rows of a panel.
    static let card: CGFloat = 18
    /// Panels, the video, the big cards.
    static let panel: CGFloat = 26
}

enum Layout {
    #if os(tvOS)
    static let gridMinimum: CGFloat = 380
    static let gridSpacing: CGFloat = 48
    static let pagePadding: CGFloat = 80
    static let sectionSpacing: CGFloat = 56
    static let thumbnailRadius: CGFloat = 20
    #elseif os(iOS)
    static let gridMinimum: CGFloat = 320
    static let gridSpacing: CGFloat = 24
    /// (An iPad's page is wider, and so are its margins.)
    static let pagePadding: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 32 : 20
    static let sectionSpacing: CGFloat = 32
    static let thumbnailRadius: CGFloat = 20
    #else
    static let gridMinimum: CGFloat = 230
    static let gridSpacing: CGFloat = 22
    static let pagePadding: CGFloat = 36
    static let sectionSpacing: CGFloat = 34
    static let thumbnailRadius: CGFloat = 18
    #endif
    /// A page's side margins, beyond the screen's own. Apple TV's safe area is a margin already (Home, whose
    /// hero runs to the edges, has `pagePadding` in its place).
    #if os(tvOS)
    static let sidePadding: CGFloat = 0
    #else
    static let sidePadding = pagePadding
    #endif
    /// The quiet cards words and controls sit on, and the pictures in a list's rows.
    static let cardRadius = Corner.card
    #if os(tvOS)
    static let rowPictureRadius = Corner.picture
    #else
    static let rowPictureRadius = Corner.picture
    #endif
    /// Comfortable reading width for descriptions and comments.
    static let readableWidth: CGFloat = 820

    /// The narrowest a video's card gets in a grid. Apple TV's cards are wider, so fewer across, at the
    /// accessibility text sizes: two words to a line is no way to read a title.
    static func gridMinimum(for size: DynamicTypeSize) -> CGFloat {
        #if os(tvOS)
        size.isAccessibilitySize ? 500 : gridMinimum
        #else
        gridMinimum
        #endif
    }
}

#if os(tvOS)
/// Words in a size of the app's own that still follow Apple TV's Text Size setting, as the system's text
/// styles do. `most` is the most they grow, where there's only so much room.
private struct ScaledTVFont: ViewModifier {
    @ScaledMetric private var scale: CGFloat
    let size: CGFloat
    let weight: Font.Weight
    let most: CGFloat

    init(size: CGFloat, weight: Font.Weight, style: Font.TextStyle, most: CGFloat) {
        _scale = ScaledMetric(wrappedValue: 1, relativeTo: style)
        self.size = size
        self.weight = weight
        self.most = most
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size * min(scale, most), weight: weight))
    }
}

extension View {
    func tvFont(_ size: CGFloat, weight: Font.Weight = .regular, like style: Font.TextStyle = .body, most: CGFloat = 2) -> some View {
        modifier(ScaledTVFont(size: size, weight: weight, style: style, most: most))
    }
}
#endif

/// Apple TV plays through the system player (HIG: tvOS playback); Mac and iPhone use `GlassPlayer`.
#if os(tvOS)
/// A tab of the player's info panel, drawn only while it's on screen: the player keeps it laid out
/// just below the picture, and its text showed through the blurred edge at the foot of the screen.
final class TVInfoPanelHost<Content: View>: UIHostingController<Content> {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.alpha = 0
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.alpha = 1
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        view.alpha = 0
    }
}

#if os(tvOS)
/// The sleep timer's ring in the top right corner of the video, inside the screen's safe margins.
struct SleepTimerCorner: View {
    let session: PlaybackSession

    var body: some View {
        SleepTimerRing(session: session, size: 52)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .animation(.soft, value: SleepTimer.shared.isActive)
    }
}
#endif

#if os(tvOS)
/// The player, answering Back itself. A Back it leaves alone carries on to the full screen page around
/// it, which closes (and the video with it) even with the bar up or a menu of it just chosen from.
final class TVPlayerController: AVPlayerViewController {
    /// Back that the player's own controls didn't take: true when it was answered here.
    var onBack: (() -> Bool)?
    private var answered: Set<UIPress> = []

    private func isBack(_ press: UIPress) -> Bool {
        press.type == .menu || press.key?.keyCode == .keyboardEscape
    }

    /// The bar was taken down by turning the controls off. They stay off until the remote is used
    /// again: turned on straight away, they can bring the bar straight back.
    func hideBar() {
        showsPlaybackControls = false
        barHeld = true
    }
    private var barHeld = false

    /// Something was chosen in the panel, which the player shows as a screen of its own over the video. (Only that goes: with
    /// the controls turned off as well, the remote no longer reached the bar's buttons afterwards.)
    func closePanel() {
        if presentedViewController != nil { dismiss(animated: true) }
    }

    private func releaseBar() {
        guard barHeld else { return }
        barHeld = false
        showsPlaybackControls = true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        releaseBar()
        super.touchesBegan(touches, with: event)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { !isBack($0) }) { releaseBar() }
        let back = presses.filter(isBack)
        if !back.isEmpty, onBack?() == true {
            answered.formUnion(back)
            let rest = presses.subtracting(back)
            if !rest.isEmpty { super.pressesBegan(rest, with: event) }
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.subtracting(answered)
        answered.subtract(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.subtracting(answered)
        answered.subtract(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}
#endif

struct PlayerView: UIViewControllerRepresentable {
    let session: PlaybackSession
    #if os(tvOS)
    /// Back/Menu on the remote: the page that shows the player closes it, so SwiftUI knows the player
    /// is gone. (Left to itself, the player dismisses its own screen behind SwiftUI's back, which can
    /// leave an empty black cover in its place.)
    var onClose: (() -> Void)? = nil
    /// The first frame is on screen (the page's artwork, shown until then, goes: black behind a
    /// picture that doesn't fill the screen, not blurred artwork).
    var onFirstFrame: (() -> Void)? = nil
    #endif

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        #if os(tvOS)
        let controller = TVPlayerController()
        #else
        let controller = AVPlayerViewController()
        #endif
        controller.player = session.player
        #if os(tvOS)
        controller.delegate = context.coordinator
        // Clear until the first frame, so what's behind (the artwork) shows instead of black.
        controller.view.backgroundColor = .clear
        // No switching the TV's picture mode to each video's frame rate and range (Settings › Video and
        // Audio › Match Content): every switch blanks the screen for a second or two, on the way into a
        // video, out of it and back to the app. YouTube's videos are almost all SDR; the TV's own mode
        // shows them as they are.
        controller.appliesPreferredDisplayCriteriaAutomatically = false
        // Swipe down while playing: the system's Info, and beside it what's next, the chapters and the comments.
        context.coordinator.showPanel(of: session, in: controller)
        // The sleep timer, while one is set: a small ring at the top right, under the player's own
        // controls and panels.
        if let overlay = controller.contentOverlayView {
            let ring = UIHostingController(rootView: SleepTimerCorner(session: session))
            ring.view.backgroundColor = .clear
            ring.view.isUserInteractionEnabled = false
            ring.view.translatesAutoresizingMaskIntoConstraints = false
            overlay.addSubview(ring.view)
            NSLayoutConstraint.activate([
                ring.view.topAnchor.constraint(equalTo: overlay.topAnchor),
                ring.view.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
                ring.view.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
                ring.view.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            ])
            context.coordinator.sleepRing = ring
        }
        context.coordinator.session = session
        context.coordinator.onFirstFrame = onFirstFrame
        controller.onBack = { [weak coordinator = context.coordinator, weak controller] in
            guard let coordinator, let controller else { return false }
            coordinator.back(in: controller)
            return true
        }
        context.coordinator.readiness = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak coordinator = context.coordinator] controller, _ in
            guard controller.isReadyForDisplay else { return }
            Task { @MainActor in coordinator?.firstFrameShown() }
        }
        #endif
        session.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== session.player {
            controller.player = session.player
            #if os(tvOS)
            // Another video in the same player (the next one, Back, Forward): its menus take over the bar.
            context.coordinator.session = session
            context.coordinator.sleepRing?.rootView = SleepTimerCorner(session: session)
            context.coordinator.showPanel(of: session, in: controller)
            session.attach(controller)
            #endif
        }
        #if os(tvOS)
        context.coordinator.onClose = onClose
        #endif
    }

    #if os(tvOS)
    func makeCoordinator() -> Coordinator { Coordinator(onClose: onClose) }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.stopWatching()
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
        var onClose: (() -> Void)?
        weak var session: PlaybackSession?
        /// The player, kept while it plays in Picture in Picture (the page that showed it is gone).
        private var kept: AVPlayerViewController?
        /// Full screen was chosen from Picture in Picture: the video's page is coming back.
        private var restoring = false
        init(onClose: (() -> Void)?) { self.onClose = onClose }

        var onFirstFrame: (() -> Void)?
        var readiness: NSKeyValueObservation?
        var sleepRing: UIHostingController<SleepTimerCorner>?

        /// The panel's tabs, for the video in the player. (Again when its chapters come, a moment after it starts, though not
        /// while the panel is open: the tab in focus would go from under the remote.)
        func showPanel(of session: PlaybackSession, in controller: AVPlayerViewController) {
            var hasChapters = !session.chapters.isEmpty
            controller.customInfoViewControllers = TVPlayerPanel.tabs(for: session)
            session.panelChanged = { [weak self, weak controller, weak session] in
                self?.panelUpdate?.cancel()
                self?.panelUpdate = Task {
                    while controller?.presentedViewController != nil { try? await Task.sleep(for: .seconds(1)); if Task.isCancelled { return } }
                    guard let controller, let session, hasChapters == session.chapters.isEmpty else { return }
                    hasChapters.toggle()
                    controller.customInfoViewControllers = TVPlayerPanel.tabs(for: session)
                }
            }
        }
        private var panelUpdate: Task<Void, Never>?

        /// The player isn't watched past its first frame, nor once it's gone: one let go while still
        /// being observed brings the app down.
        func stopWatching() {
            readiness?.invalidate()
            readiness = nil
            panelUpdate?.cancel()
        }

        /// Once per player: the artwork behind it is no longer needed.
        func firstFrameShown() {
            stopWatching()
            guard let onFirstFrame else { return }
            self.onFirstFrame = nil
            onFirstFrame()
        }

        /// The next video, in the Picture in Picture window already open.
        func carryOn(with next: PlaybackSession) {
            guard let kept else { return }
            kept.player = next.player
            session = next
            next.attach(kept)
        }

        /// The player's bar (and any of its menus) is up, or was until a moment ago.
        private var barShowing = false
        private var barHiddenAt = Date.distantPast

        func playerViewController(_ playerViewController: AVPlayerViewController, willTransitionToVisibilityOfTransportBar visible: Bool,
                                  with coordinator: any AVPlayerViewControllerAnimationCoordinator) {
            barShowing = visible
            if !visible { barHiddenAt = .now }
        }

        /// When Back was last kept from leaving: a second press straight after leaves all the same.
        private var heldBackAt = Date.distantPast

        /// Back that reached the player: the bar comes down if it's up, otherwise the video closes.
        func back(in player: AVPlayerViewController) {
            if closesBar(in: player) { return }
            // Just chosen in one of the bar's menus, which took the bar down: the menu is what Back was for.
            if let chose = session?.choseInBarAt, Date.now.timeIntervalSince(chose) < 4, Date.now.timeIntervalSince(heldBackAt) > 1 {
                heldBackAt = .now
                return
            }
            onClose?()
        }

        /// With the bar up (or a menu of it, or just after one took it down: choosing a sleep time does),
        /// Back takes the bar down. True when it did.
        private func closesBar(in player: AVPlayerViewController) -> Bool {
            let now = Date.now
            guard barShowing || now.timeIntervalSince(barHiddenAt) < 1.5, now.timeIntervalSince(heldBackAt) > 1 else { return false }
            heldBackAt = now
            if barShowing {
                // (No call to take the bar down: the controls are turned off until the remote is used
                // again. The player doesn't say the bar has gone then, so it's noted here.)
                (player as? TVPlayerController)?.hideBar()
                barShowing = false
                barHiddenAt = .distantPast
            }
            return true
        }

        func playerViewControllerShouldDismiss(_ playerViewController: AVPlayerViewController) -> Bool {
            if closesBar(in: playerViewController) { return false }
            guard let onClose else { return true }
            onClose()
            return false
        }

        // Picture in Picture: the video carries on in the corner while you browse.
        func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            kept = playerViewController
            session?.setPictureInPicture(true, keeping: self)
        }

        /// Full screen from Picture in Picture: the video's page opens again with the same player.
        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
            restoring = true
            NowPlaying.shared.restoreFromPictureInPicture?()
            // Once the page and its player are up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { completion(true) }
        }

        func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            let session = session
            session?.setPictureInPicture(false, keeping: self)
            // Closed from the corner rather than brought back: it stops there, remembered where it was.
            if !restoring { session?.leave() }
            NowPlaying.shared.pictureInPictureEnded(restored: restoring)
            restoring = false
            kept = nil
        }

        // MARK: Up next

        /// Near the end: the video shrinks into a corner beside what's next and a countdown.
        func playerViewController(_ playerViewController: AVPlayerViewController, shouldPresent proposal: AVContentProposal) -> Bool {
            // (Asked again as the video ends and the next one is already on its way: a second countdown, over it.)
            guard let session, !session.handingOver, let upNext = session.upNext else { return false }
            playerViewController.contentProposalViewController = TVUpNextProposal(upNext: upNext, answer: session.mayAskTaste ? { [weak session] more in session?.answerTaste(more: more) } : nil, remaining: { [weak session] in
                session.flatMap { session in session.duration.map { max(0, $0 - session.currentPosition) } }
            }, leave: { [weak self] in self?.onClose?() }) { [weak session] in
                session?.declineUpNext()
            }
            session.proposalShowing = true
            return true
        }

        /// The countdown ran out, or Play Now: the next video, in this same player.
        func playerViewController(_ playerViewController: AVPlayerViewController, didAccept proposal: AVContentProposal) {
            session?.proposalShowing = false
            guard let session, let upNext = session.upNext else { return }
            // Stopped where it is, so it can't start over from the beginning while the next one loads.
            session.handOverToNext()
            upNext.play(upNext.video)
        }

        func playerViewController(_ playerViewController: AVPlayerViewController, didReject proposal: AVContentProposal) {
            session?.proposalShowing = false
        }
    }
    #endif
}

#if os(tvOS)
/// What plays next, as the TV app offers it: the video goes small in the top corner and keeps
/// playing, and beside it the next video with a countdown, Play Now and Cancel; under them, other
/// videos to choose instead. Cancel lets this one finish and stop there.
final class TVUpNextProposal: AVContentProposalViewController {
    private let upNext: PlaybackSession.UpNext
    private let onCancel: () -> Void
    /// More (or less) like the video playing; nil when that's been said.
    private let answer: ((Bool) -> Void)?
    /// Seconds left of the video playing.
    private let remaining: () -> Double?
    /// Closes the video and its page.
    private let leave: () -> Void

    init(upNext: PlaybackSession.UpNext, answer: ((Bool) -> Void)?, remaining: @escaping () -> Double?,
         leave: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.upNext = upNext
        self.leave = leave
        self.answer = answer
        self.remaining = remaining
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The video playing on, small, in the top leading corner (asked for before this view has a size:
    /// worked out from the screen's, 1920 × 1080 points on every Apple TV).
    override var preferredPlayerViewFrame: CGRect {
        let screen = view.window?.bounds.size ?? CGSize(width: 1920, height: 1080)
        let width = (screen.width * 0.42).rounded()
        return CGRect(x: 80, y: 80, width: width, height: (width * 9 / 16).rounded())
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Clear, so the video shows through in its corner.
        view.backgroundColor = .clear
        let content = TVUpNextScreen(upNext: upNext, playerFrame: preferredPlayerViewFrame, answer: answer,
                                     acceptsAt: { [weak self] in
                                         // When it plays by itself, or when this video ends if that's sooner.
                                         guard let self, let accepts = self.dateOfAutomaticAcceptance else { return nil }
                                         guard let left = self.remaining() else { return accepts }
                                         return min(accepts, Date.now.addingTimeInterval(left))
                                     },
                                     playNow: { [weak self] in self?.dismissContentProposal(for: .accept, animated: true) },
                                     cancel: { [weak self] in
                                         guard let self else { return }
                                         self.upNext.closed()
                                         self.onCancel()
                                         // Once the video has ended the screen can't be closed back into it:
                                         // the video is left instead, as Back at its end does.
                                         if (self.remaining() ?? 0) < 0.5 {
                                             self.leave()
                                         } else {
                                             self.dismissContentProposal(for: .defer, animated: true)
                                         }
                                     },
                                     pick: { [weak self] video in
                                         guard let self else { return }
                                         // This video's own end mustn't play the suggestion meanwhile; and
                                         // the dismissal doesn't say when it's done, so it isn't waited for.
                                         let play = self.upNext.play
                                         self.upNext.closed()
                                         self.onCancel()
                                         self.dismissContentProposal(for: .reject, animated: true)
                                         Task { @MainActor in
                                             try? await Task.sleep(for: .milliseconds(350))
                                             play(video)
                                         }
                                     })
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        self.host = host
    }

    private weak var host: UIViewController?
    override var preferredFocusEnvironments: [UIFocusEnvironment] { host.map { [$0] } ?? super.preferredFocusEnvironments }
}

private struct TVUpNextScreen: View {
    let upNext: PlaybackSession.UpNext
    let playerFrame: CGRect
    let answer: ((Bool) -> Void)?
    let acceptsAt: () -> Date?
    let playNow: () -> Void
    let cancel: () -> Void
    let pick: (VideoSummary) -> Void
    @FocusState private var onPlayNow: Bool
    @State private var answered: Bool?

    /// About the video playing on above it.
    @ViewBuilder private var taste: some View {
        if let answer {
            HStack(spacing: 20) {
                Text(answered.map { $0 ? "You'll See More Like This" : "You'll See Less Like This" } ?? "More like this?")
                    .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                ForEach([true, false], id: \.self) { more in
                    Button { answer(more); withAnimation(.soft) { answered = more } } label: {
                        Label(more ? "More Like This" : "Less Like This",
                              systemImage: (more ? "plus.circle" : "minus.circle") + (answered == more ? ".fill" : ""))
                    }
                    .labelStyle(.iconOnly)
                    .actionButtonStyle()
                }
            }
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Dark everywhere but where the video plays on.
            Color.black.opacity(0.94)
                .mask {
                    Rectangle()
                        .overlay(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: Corner.picture, style: .continuous)
                                .frame(width: playerFrame.width, height: playerFrame.height)
                                .offset(x: playerFrame.minX, y: playerFrame.minY)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                }
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 50) {
                HStack(alignment: .top, spacing: 60) {
                    // Room for the video playing on, which the player draws here.
                    VStack(alignment: .leading, spacing: 24) {
                        Color.clear.frame(width: playerFrame.width, height: playerFrame.height)
                        taste
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let left = acceptsAt().map { max(0, Int(ceil($0.timeIntervalSince(context.date)))) }
                            Text(left.map { "Up next in \($0)" } ?? "Up Next")
                                .font(.headline).foregroundStyle(Color.metubeRed)
                                .contentTransition(.numericText(countsDown: true))
                        }
                        VideoThumbnail(video: upNext.video, cornerRadius: Corner.card)
                            .frame(width: 360, height: 203)
                        Text(upNext.video.displayTitle)
                            .font(.title3.weight(.bold)).lineLimit(2)
                            .frame(maxWidth: 760, alignment: .leading)
                        if let author = upNext.video.author {
                            Text(author).font(.callout).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 24) {
                            Button(action: playNow) { Label("Play Now", systemImage: "play.fill") }
                                .actionButtonStyle(prominent: .metubeRed)
                                .focused($onPlayNow)
                            // (Nothing's counting down when it's only a suggestion: there's nothing to cancel.)
                            Button(action: cancel) { Text(upNext.autoplays ? "Cancel" : "Close") }
                                .actionButtonStyle()
                        }
                        .padding(.top, 8)
                    }
                }
                if !upNext.others.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("More to Watch").font(.headline)
                        HStack(alignment: .top, spacing: 40) {
                            ForEach(upNext.others.prefix(4)) { video in
                                Button { pick(video) } label: {
                                    VStack(alignment: .leading, spacing: 10) {
                                        VideoThumbnail(video: video, cornerRadius: Corner.picture)
                                            .frame(width: 320, height: 180)
                                        Text(video.displayTitle).font(.callout.weight(.semibold)).lineLimit(2)
                                    }
                                    .frame(width: 320, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.top, playerFrame.minY)
            .padding(.leading, playerFrame.minX)
            .padding(.trailing, 80)
        }
        .defaultFocus($onPlayNow, true)
        // Play Now has focus as it appears, not the first of the other videos below it.
        .onAppear { onPlayNow = true }
        .task { try? await Task.sleep(for: .milliseconds(150)); onPlayNow = true }
        // Back does what Close does.
        .onExitCommand(perform: cancel)
    }
}
#endif
#endif

// MARK: - Legible secondary text

#if os(tvOS)
/// (Dark on the light plate of a row in focus.)
private let mutedWords = Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? UIColor(white: 0, alpha: 0.66) : UIColor(white: 1, alpha: 0.78) })

extension ShapeStyle where Self == Color {
    /// Secondary text: on Apple TV, seen from across the room over artwork, the system's grey is too
    /// dim, so it's brighter.
    static var muted: Color { mutedWords }

}
#else
extension ShapeStyle where Self == Color {
    /// Secondary text. A shade firmer than the system's grey, which is hard to read over a page tinted by its
    /// video's or playlist's picture.
    static var muted: Color { Color.primary.opacity(0.64) }
}
#endif

/// A thumbnail-beside-text row that stacks (thumbnail on top) at accessibility text sizes, so the text
/// gets the full width instead of being squeezed into a narrow column.
struct ThumbnailRowLayout {
    let isStacked: Bool
    init(_ size: DynamicTypeSize) { isStacked = size.isAccessibilitySize }
    var layout: AnyLayout {
        isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                  : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
    }
}


/// The search every list of videos shares (History, Liked Videos, Watch Later, playlists, Downloads):
/// one field, matching the title or the channel the way Spotlight would (case, accents and width
/// don't matter).
enum ListSearch {
    static func matches(_ query: String, title: String, author: String?) -> Bool {
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || title.localizedStandardContains(text) || (author ?? "").localizedStandardContains(text)
    }
}

/// A list under its first letters, "#" last for the rest.
enum Letters {
    static func sections<Item>(_ items: [Item], by name: (Item) -> String) -> [(letter: String, items: [Item])] {
        let grouped = Dictionary(grouping: items) { item -> String in
            guard let first = name(item).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).first,
                  first.isLetter, first.isASCII else { return "#" }
            return String(first).uppercased()
        }
        return grouped.keys.sorted { a, b in a == "#" ? false : b == "#" ? true : a < b }.map { ($0, grouped[$0] ?? []) }
    }
}

extension View {
    /// The list's search field (Apple TV has none: its lists are browsed, and searched from Search).
    /// `name`: the list's, "History" say. The Mac searches it from the window's own field, under that name.
    @ViewBuilder func listSearch(_ query: Binding<String>, in name: String) -> some View {
        #if os(tvOS)
        self
        #elseif os(macOS)
        pageSearch(name, text: query)
        #else
        searchable(text: query, placement: .toolbar, prompt: "Search \(name)")
            .searchToolbarBehavior(.minimize)
            .toolbar { DefaultToolbarItem(kind: .search, placement: .topBarTrailing) }
        #endif
    }
}

/// "1 video", "12 videos"
func videoCount(_ count: Int) -> String { count == 1 ? "1 video" : "\(count.formatted()) videos" }

#if !os(tvOS)
extension ControlSize {
    /// How tall the app's own buttons are.
    fileprivate var buttonHeight: CGFloat {
        switch self {
        case .mini: 26
        case .small: 30
        case .regular: 36
        #if os(macOS)
        case .large: 42
        default: 46
        #else
        default: 50
        #endif
        }
    }
}

extension Color {
    /// The strongest thing on a page, and what's written on it: white on dark pages, near black on light ones.
    static let ink = adapting(light: Color(red: 0.09, green: 0.08, blue: 0.11), dark: .white)
    static let onInk = adapting(light: .white, dark: Color(red: 0.067, green: 0.067, blue: 0.067))

    private static func adapting(light: Color, dark: Color) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(dark) : NSColor(light) })
        #else
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        #endif
    }
}

/// A page's one main button: solid in the page's ink, so the video's own picture brings the colour. (Solid rather than
/// the system's prominent glass, which goes grey in a window that isn't in front.)
struct InkButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric(relativeTo: .headline) private var scale: CGFloat = 1

    func makeBody(configuration: Configuration) -> some View {
        let height = size.buttonHeight * max(1, min(scale, 1.4))
        configuration.label
            .font(.headline)
            .foregroundStyle(Color.onInk)
            .padding(.horizontal, height * 0.46)
            .frame(minHeight: height)
            .background(Color.ink.opacity(isEnabled ? 1 : 0.35), in: .capsule)
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.pop, value: configuration.isPressed)
    }
}

/// The round glass buttons beside it, as tall as it is. (Several together go in one `GlassEffectContainer`.)
struct RoundGlassStyle: ButtonStyle {
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric(relativeTo: .headline) private var scale: CGFloat = 1

    func makeBody(configuration: Configuration) -> some View {
        let side = size.buttonHeight * max(1, min(scale, 1.4))
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: side * 0.38, weight: .semibold))
            .foregroundStyle(.primary.opacity(isEnabled ? 1 : 0.4))
            .frame(width: side, height: side)
            .contentShape(.circle)
            // (Interactive glass gives under the finger by itself.)
            .glassEffect(.regular.interactive(isEnabled), in: .circle)
    }
}

/// Large tiles (Browse, Library, Recap): they give a little under the finger, springing back on release.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.pop, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static var pressable: PressableButtonStyle { PressableButtonStyle() }
}
#endif

#if os(iOS)
extension View {
    /// The title of a tab's own page: large, on the leading side, in the navigation bar itself, on the
    /// same row as its buttons, rather than in a band of its own below them.
    func tabPageTitle(hasSearch: Bool = false) -> some View {
        modifier(TabPageTitle(hasSearch: hasSearch))
    }
}

private struct TabPageTitle: ViewModifier {
    let hasSearch: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        // (At the accessibility text sizes iOS leaves a search field under this title blank until the page
        // is first scrolled: there the title has its own row.)
        content.toolbarTitleDisplayMode(hasSearch && typeSize.isAccessibilitySize ? .large : .inlineLarge)
    }
}
#endif

extension View {
    /// The app's action buttons: Liquid Glass on iPhone, iPad and Mac (prominent, in `tint`, when one
    /// is given); on Apple TV a plate that reads clearly focused or not (see `TVActionButtonStyle`).
    @ViewBuilder func actionButtonStyle(prominent tint: Color? = nil) -> some View {
        #if os(tvOS)
        // (The one in focus is the light one, so the rest are all quiet.)
        buttonStyle(TVActionButtonStyle(fill: tint == .metubeRed ? nil : tint))
        #else
        if let tint {
            if tint == .metubeRed { buttonStyle(InkButtonStyle()) } else { buttonStyle(.glassProminent).tint(tint) }
        } else {
            buttonStyle(.glass)
        }
        #endif
    }
}

#if os(tvOS)
/// Back with the sidebar open closes it, and Back on Home leaves for the Home Screen (it would open the
/// sidebar, so there'd be no way out). The sidebar, which opens as KoTube does, is closed again. Neither
/// SwiftUI nor UIKit says on tvOS whether the sidebar is open, but focus does: the sidebar is a narrow
/// list the height of the screen, and focus inside one is focus in the sidebar. Back is caught then.
struct TVSidebarBackHook: UIViewRepresentable {
    /// The section showing: its group in the sidebar, its row there, and how many rows the group has.
    let showing: (group: Int, row: Int, count: Int)
    /// Home itself, with nothing opened from it.
    let isHome: Bool

    func makeUIView(context: Context) -> Hook { Hook() }
    func updateUIView(_ view: Hook, context: Context) {
        view.showing = showing
        view.isHome = isHome
    }

    final class Hook: UIView, UIGestureRecognizerDelegate {
        var showing: (group: Int, row: Int, count: Int)?
        var isHome = false
        private var opening: Task<Void, Never>?
        private weak var back: UITapGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, back == nil else { return }
            let back = UITapGestureRecognizer(target: self, action: #selector(pressed))
            // (The rest only so they're heard of.)
            back.allowedPressTypes = [UIPress.PressType.menu, .upArrow, .downArrow, .leftArrow, .rightArrow, .select, .playPause].map { NSNumber(value: $0.rawValue) }
            back.delegate = self
            window.addGestureRecognizer(back)
            self.back = back
            openOnThePage()
            NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: UIApplication.willEnterForegroundNotification, object: nil)
        }

        /// KoTube opens on its page: the sidebar takes focus first, and is closed as soon as it has, behind
        /// the launch screen's black. Not once a button is pressed: then it was asked for.
        private func openOnThePage() {
            guard let window, !Self.opened else { return }
            Self.opened = true
            let cover = UIView(frame: window.bounds)
            cover.backgroundColor = .black
            cover.isUserInteractionEnabled = false
            window.addSubview(cover)
            opening = Task { @MainActor [weak self] in
                var tries = 0, clear = 0
                for _ in 0..<60 {
                    try? await Task.sleep(for: .milliseconds(40))
                    guard !Task.isCancelled, let self else { break }
                    window.bringSubviewToFront(cover)
                    if self.sidebar != nil {
                        clear = 0
                        // (Asked again only after a while: each asking starts its closing over.)
                        if tries % 10 == 0 { UIView.performWithoutAnimation { self.pressed() } }
                        tries += 1
                    } else if UIFocusSystem.focusSystem(for: window)?.focusedItem != nil {
                        clear += 1
                        if clear >= 3 { break }
                    }
                }
                UIView.animate(withDuration: 0.25, animations: { cover.alpha = 0 }, completion: { _ in cover.removeFromSuperview() })
            }
        }
        private static var opened = false

        @objc private func cameBack() {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                if self?.sidebar != nil { self?.pressed() }
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
            guard gestureRecognizer === back else { return true }
            opening?.cancel()
            guard press.type == .menu else { return false }
            if isHome, sidebar == nil, let window, window.rootViewController?.presentedViewController == nil { letThrough(from: window) }
            return true
        }

        /// This press is for the system: what would open the sidebar with it doesn't hear it.
        private func letThrough(from window: UIWindow) {
            var held: [UIGestureRecognizer] = []
            func look(in view: UIView) {
                for recognizer in view.gestureRecognizers ?? [] where recognizer !== back && recognizer.isEnabled
                    && recognizer.allowedPressTypes.contains(NSNumber(value: UIPress.PressType.menu.rawValue)) { held.append(recognizer) }
                view.subviews.forEach(look)
            }
            look(in: window)
            held.forEach { $0.isEnabled = false }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                held.forEach { $0.isEnabled = true }
            }
        }

        /// The press is ours only while the sidebar has focus; otherwise everything works as before.
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer === back ? (sidebar as? UICollectionView).flatMap(place) != nil : super.gestureRecognizerShouldBegin(gestureRecognizer)
        }

        private var sidebar: UIView? {
            guard let window, window.rootViewController?.presentedViewController == nil,
                  let focused = UIFocusSystem.focusSystem(for: window)?.focusedItem as? UIView else { return nil }
            var view: UIView? = focused
            while let current = view {
                let frame = current.convert(current.bounds, to: window)
                // (A quarter of the screen across; wider with large text.)
                if current is UIScrollView, frame.minX < window.bounds.width * 0.05, frame.width < window.bounds.width * 0.4,
                   frame.height > window.bounds.height * 0.5 { return current }
                view = current.superview
            }
            return nil
        }

        /// Choosing the section that's showing folds the sidebar and gives focus back to its page.
        /// (Focus itself can't be asked to leave the sidebar: every request is refused.)
        @objc private func pressed() {
            guard let list = sidebar as? UICollectionView, let path = place(in: list) else { return }
            list.delegate?.collectionView?(list, didSelectItemAt: path)
            list.delegate?.collectionView?(list, performPrimaryActionForItemAt: path)
        }

        /// Where the section showing is in the list (a group's title may be its first row).
        private func place(in list: UICollectionView) -> IndexPath? {
            guard let showing, showing.group < list.numberOfSections else { return nil }
            let titles = list.numberOfItems(inSection: showing.group) - showing.count
            guard titles == 0 || titles == 1 else { return nil }
            return IndexPath(item: showing.row + titles, section: showing.group)
        }
    }
}
#endif

#if os(macOS)
extension EnvironmentValues {
    /// The page this is on, as the window's stack has it (nil for a sidebar choice's own page).
    @Entry var pageRoute: Route?
    /// The window this page was opened in, as its pages and Back and Forward are kept.
    @Entry var windowHistory: WindowHistory?
}

/// Pages opened in a window's stack don't always get what the window sets for them. They're opened in the
/// window in front, so its history and its search are theirs from then on, whichever window is in front later.
struct KeepsWindowHistory: ViewModifier {
    @State private var home: WindowHistory?
    @State private var search: WindowSearch?

    func body(content: Content) -> some View {
        content
            .environment(\.windowHistory, home ?? WindowHistory.current)
            .environment(\.windowSearch, search ?? WindowSearch.current)
            .onAppear {
                if home == nil { home = WindowHistory.current }
                if search == nil { search = WindowSearch.current }
            }
    }
}
#endif

/// Told as a page comes on screen and as it leaves or is covered by another. (On the Mac a page opened
/// over another doesn't make it disappear: the window's own stack says which is in front.)
private struct PageShowing: ViewModifier {
    let changed: (Bool) -> Void
    @State private var appeared = false
    @State private var told = false
    #if os(macOS)
    @Environment(\.pageRoute) private var route
    @Environment(\.windowHistory) private var windowHistory
    private var isCovered: Bool { (windowHistory ?? WindowHistory.current).map { $0.front != route } ?? false }
    #else
    private var isCovered: Bool { false }
    #endif

    func body(content: Content) -> some View {
        content
            .onAppear { appeared = true; tell() }
            .onDisappear { appeared = false; tell() }
            .onChange(of: isCovered) { tell() }
    }

    private func tell() {
        let showing = appeared && !isCovered
        guard showing != told else { return }
        told = showing
        changed(showing)
    }
}

extension View {
    func onPageShowing(_ changed: @escaping (Bool) -> Void) -> some View { modifier(PageShowing(changed: changed)) }
}

// MARK: - Collapsing

extension EnvironmentValues {
    /// Scrolls the page to something in it, by its ID (a page marked `returnsOnCollapse`).
    @Entry var scrollBackTo: ScrollBack?
}

struct ScrollBack: Equatable {
    /// Its scroll view's, which stays the same.
    let proxy: ScrollViewProxy
    static func == (_: ScrollBack, _: ScrollBack) -> Bool { true }
    @MainActor func callAsFunction(_ id: UUID) { proxy.scrollTo(id, anchor: UnitPoint(x: 0, y: 0.03)) }
}

/// Something that opens out and collapses: collapsed from far down it, the page goes back to where it
/// starts, rather than being left somewhere further down.
private struct CollapsesInPlace: ViewModifier {
    let isOpen: Bool
    @State private var id = UUID()
    /// Its start has been scrolled out of view.
    @State private var startsAbove = false
    @Environment(\.scrollBackTo) private var scrollBack

    func body(content: Content) -> some View {
        content
            .id(id)
            // Watched only while it's open (there's nothing to go back to otherwise): a page of comments would
            // have every one of them measured on each frame of a scroll.
            .background {
                if isOpen {
                    Color.clear.onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView(axis: .vertical)).minY < 8 } action: { startsAbove = $0 }
                }
            }
            .onChange(of: isOpen) { _, open in
                guard !open, startsAbove, let scrollBack else { return }
                withAnimation(.soft) { scrollBack(id) }
            }
    }
}

private struct ReturnsOnCollapse: ViewModifier {
    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.environment(\.scrollBackTo, ScrollBack(proxy: proxy))
        }
    }
}

extension View {
    /// The shadow under a video's picture, drawn from its plain shape. (Asked of the picture itself, each
    /// card's image is drawn a second time off screen to find its outline, on every frame of a scroll.)
    func cardShadow(cornerRadius: CGFloat = Layout.thumbnailRadius) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.black)
                .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                .padding(1)
                .accessibilityHidden(true)
        }
    }

    #if os(tvOS)
    /// A list starts a little below the page's name, which floats over the top left corner.
    func clearOfPageName() -> some View { contentMargins(.top, 40, for: .scrollContent) }
    #endif

    /// On Apple TV, a row with buttons at only one end is reached from anywhere above or below it.
    /// Without this, focus only moves straight up or down, and stops where there's no button in line.
    @ViewBuilder func reachableRow() -> some View {
        #if os(tvOS)
        frame(maxWidth: .infinity, alignment: .leading).focusSection()
        #else
        self
        #endif
    }

    /// A section's title on a page, the same on every page.
    func sectionTitle() -> some View {
        #if os(tvOS)
        font(.headline.weight(.bold)).tracking(-0.6).accessibilityAddTraits(.isHeader)
        #else
        font(.title2.weight(.bold)).tracking(-0.3).accessibilityAddTraits(.isHeader)
        #endif
    }

    /// A title within a section, or in a narrow column.
    func subsectionTitle() -> some View {
        #if os(tvOS)
        font(.headline.weight(.bold)).tracking(-0.6).accessibilityAddTraits(.isHeader)
        #else
        font(.title3.weight(.bold)).tracking(-0.2).accessibilityAddTraits(.isHeader)
        #endif
    }

    /// The quiet surface that groups a few words or controls on a page.
    func quietCard(cornerRadius: CGFloat = Layout.cardRadius) -> some View {
        background(.fill.quaternary, in: .rect(cornerRadius: cornerRadius, style: .continuous))
    }

    func collapsesInPlace(isOpen: Bool) -> some View { modifier(CollapsesInPlace(isOpen: isOpen)) }
    /// On a scrolling page with things in it that collapse.
    func returnsOnCollapse() -> some View { modifier(ReturnsOnCollapse()) }
}

/// In: out of a blur, settling to its size. Out: the reverse. Softer than a plain fade when one whole
/// picture takes the place of another (a video's artwork and its picture).
struct SoftFocus: ViewModifier {
    let away: Bool
    func body(content: Content) -> some View {
        content.blur(radius: away ? 16 : 0).scaleEffect(away ? 0.97 : 1).opacity(away ? 0 : 1)
    }
}

extension AnyTransition {
    static var softFocus: AnyTransition { .modifier(active: SoftFocus(away: true), identity: SoftFocus(away: false)) }
}

#if os(macOS)
/// See `shelfScrolling()`. The row's scroll view is widened leftwards by its distance from the window's
/// edge and its content moved back by as much, so nothing shifts: only what counts as on screen grows.
/// Measured on the row's own place (outside the widening), so it settles at once and changes only when
/// the window or the sidebar does.
/// The row's own rectangle, with room above and below for cards that lift or grow when pointed at,
/// and on the right as far as the gap between the watch page's columns.
private struct TallerThanRow: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY - 60, width: rect.width + 40, height: rect.height + 120))
    }
}

private struct ShelfReach: ViewModifier {
    @State private var reach: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .scrollClipDisabled()
            .contentMargins(.leading, reach, for: .scrollContent)
            // Cut off on the right only past the gap where another column may sit (Up Next beside
            // Chapters): cards still run on into the page's margin.
            .clipShape(TallerThanRow())
            .padding(.leading, -reach)
            .onGeometryChange(for: CGFloat.self) { max(0, $0.frame(in: .global).minX.rounded()) } action: { reach = $0 }
    }
}
#endif
