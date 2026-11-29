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
                case .playlist(let id): PlaylistView(playlistId: id)
                case .sharedPlaylist(let id): SharedPlaylistView(id: id)
                case .history: HistoryView()
                case .settings: SettingsView()
                case .search(let query): SearchView(initialQuery: query)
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
                }
            }
            #if os(macOS)
            // The window's own Back and Forward (in the toolbar) take its place.
            .navigationBarBackButtonHidden(true)
            .windowHistoryButtons()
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

    func body(content: Content) -> some View {
        content
            .onAppear { onScreen = true }
            .onDisappear { onScreen = false }
            .onChange(of: appState.feedRefreshRequests) { if onScreen { Task { await reload() } } }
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
    @State private var first: VideoSummary?

    var body: some View {
        Group {
            if let first {
                WatchView(summary: first)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard first == nil else { return }
            let playlist = context.playable(playlistId)
            first = PlayQueue.shared.play(list: playlistId, name: playlist.name, videos: playlist.videos, shuffled: shuffled)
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
            .animation(.smooth(duration: 0.2), value: hovering)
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
/// A whole row as one focusable item on Apple TV: when focused it lifts onto a soft plate, instead of
/// the default effect landing on one image inside it.
struct TVRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TVRow(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct TVRow<Label: View>: View {
        let label: Label
        let pressed: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            label
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .background(.white.opacity(focused ? 0.3 : 0), in: .rect(cornerRadius: 24, style: .continuous))
                .scaleEffect(pressed ? 0.98 : focused ? 1.03 : 1)
                .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 18, y: 10)
                .animation(.smooth(duration: 0.2), value: focused)
                .animation(.smooth(duration: 0.12), value: pressed)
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
                .font(compact ? .callout.weight(.semibold) : .headline)
                .foregroundStyle(focused || fill == .white ? Color.black : .white)
                .modifier(PlateShape(compact: compact, round: round))
                .background(focused ? AnyShapeStyle(.white) : fill.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.white.opacity(0.16)), in: .capsule)
                .scaleEffect(pressed ? 0.97 : focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 20, y: 10)
                .opacity(enabled ? 1 : 0.45)
                .animation(.smooth(duration: 0.2), value: focused)
                .animation(.smooth(duration: 0.12), value: pressed)
        }
    }
}

/// The plate's size: padded around the label, or (round) a fixed circle.
private struct PlateShape: ViewModifier {
    let compact: Bool
    let round: Bool

    func body(content: Content) -> some View {
        if round {
            content.labelStyle(.iconOnly).frame(width: 74, height: 74)
        } else {
            content.padding(.horizontal, compact ? 28 : 36).padding(.vertical, compact ? 12 : 18)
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
                .foregroundStyle(focused ? .primary : .secondary)
                .scaleEffect(pressed ? 1.04 : focused ? 1.14 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 20, y: 12)
                .animation(.smooth(duration: 0.2), value: focused)
                .animation(.smooth(duration: 0.12), value: pressed)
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
                .animation(.smooth(duration: 0.22), value: focused)
                .animation(.smooth(duration: 0.12), value: pressed)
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
    /// SponsorBlock segments on the scrubber.
    static let sponsorGreen = Color(red: 0.19, green: 0.82, blue: 0.35)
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
    static let pagePadding: CGFloat = 20
    static let sectionSpacing: CGFloat = 32
    static let thumbnailRadius: CGFloat = 20
    #else
    static let gridMinimum: CGFloat = 230
    static let gridSpacing: CGFloat = 28
    static let pagePadding: CGFloat = 44
    static let sectionSpacing: CGFloat = 44
    static let thumbnailRadius: CGFloat = 18
    #endif
    /// Comfortable reading width for descriptions and comments.
    static let readableWidth: CGFloat = 820
}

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
        let controller = AVPlayerViewController()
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
        // Swipe down while playing: the system's Info, and the video's comments beside it.
        if session.details.isLive != true {
            let comments = TVInfoPanelHost(rootView: TVCommentsShelf(videoId: session.details.id, showsHeader: false, inPlayer: true)
                .padding(.horizontal, 80))
            comments.title = "Comments"
            // The cards' own height and their focus room: the panel sizes to its tallest tab, and a taller
            // one lifted the whole panel (Info too) up the screen.
            comments.preferredContentSize = CGSize(width: 1920, height: TVCommentsShelf.playerPanelHeight)
            comments.view.backgroundColor = .clear
            controller.customInfoViewControllers = [comments]
        }
        context.coordinator.session = session
        context.coordinator.onFirstFrame = onFirstFrame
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
            session.attach(controller)
            #endif
        }
        #if os(tvOS)
        context.coordinator.onClose = onClose
        #endif
    }

    #if os(tvOS)
    func makeCoordinator() -> Coordinator { Coordinator(onClose: onClose) }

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

        /// Once per player: the artwork behind it is no longer needed.
        func firstFrameShown() {
            guard let onFirstFrame else { return }
            self.onFirstFrame = nil
            onFirstFrame()
        }

        func playerViewControllerShouldDismiss(_ playerViewController: AVPlayerViewController) -> Bool {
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
    }
    #endif
}
#endif

// MARK: - Legible secondary text

#if os(tvOS)
extension ShapeStyle where Self == Color {
    /// Secondary text: on Apple TV, seen from across the room over artwork, the system's grey is too
    /// dim, so it's brighter.
    static var muted: Color { Color.white.opacity(0.8) }
}
#else
extension ShapeStyle where Self == HierarchicalShapeStyle {
    /// Secondary text (the system's own on Mac and iPhone).
    static var muted: HierarchicalShapeStyle { .secondary }
}
#endif

#if os(tvOS)
extension View {
    /// Apple TV has no mini player (the system player handles playback).
    func miniPlayerInset(open: @escaping () -> Void) -> some View { self }
}

/// Only the iPhone's collapsing tab bar needs this (see `TabBarCollapseTracker` in MiniPlayer.swift).
struct TabBarCollapseTracker: ViewModifier {
    func body(content: Content) -> some View { content }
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

extension View {
    /// The list's search field (Apple TV has none: its lists are browsed, and searched from Search).
    @ViewBuilder func listSearch(_ query: Binding<String>, prompt: String) -> some View {
        #if os(tvOS)
        self
        #else
        searchable(text: query, prompt: prompt)
        #endif
    }
}

/// "1 video", "12 videos"
func videoCount(_ count: Int) -> String { count == 1 ? "1 video" : "\(count.formatted()) videos" }

#if !os(tvOS)
/// Large tiles (Browse, Library, Recap): they give a little under the finger, springing back on release.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(duration: 0.28, bounce: 0.35), value: configuration.isPressed)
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
    func tabPageTitle() -> some View {
        toolbarTitleDisplayMode(.inlineLarge)
    }
}
#endif

extension View {
    /// The app's action buttons: Liquid Glass on iPhone, iPad and Mac (prominent, in `tint`, when one
    /// is given); on Apple TV a plate that reads clearly focused or not (see `TVActionButtonStyle`).
    @ViewBuilder func actionButtonStyle(prominent tint: Color? = nil) -> some View {
        #if os(tvOS)
        buttonStyle(TVActionButtonStyle(fill: tint))
        #else
        if let tint {
            buttonStyle(.glassProminent).tint(tint)
        } else {
            buttonStyle(.glass)
        }
        #endif
    }
}
