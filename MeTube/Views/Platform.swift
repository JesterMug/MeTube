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
                case .history: HistoryView()
                case .settings: SettingsView()
                case .search(let query): SearchView(initialQuery: query)
                case .playAll(let id, let shuffled): PlayAllView(playlistId: id, shuffled: shuffled)
                case .recap: RecapHubView()
                case .browse(let destination): BrowsePage(destination: destination)
                case .downloads:
                    #if os(tvOS)
                    EmptyView()
                    #else
                    DownloadsView()
                    #endif
                }
            }
        }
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
            let items = context.items(in: playlistId).sorted { $0.addedAt > $1.addedAt }.map(\.summary)
            let order = shuffled ? items.shuffled() : items
            PlayQueue.shared.replace(with: Array(order.dropFirst()))
            first = order.first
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

extension Color {
    /// MeTube's accent (selected tabs, progress, prominent actions).
    static let metubeRed = Color(red: 1.0, green: 0.27, blue: 0.23)
    /// SponsorBlock segments on the scrubber.
    static let sponsorGreen = Color(red: 0.19, green: 0.82, blue: 0.35)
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
struct PlayerView: UIViewControllerRepresentable {
    let session: PlaybackSession

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = session.player
        session.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== session.player { controller.player = session.player }
    }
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

#if os(macOS)
/// The Mac's large page title (as on Subscriptions): title and a quiet subtitle on the left, actions on
/// the right. The window toolbar shows the title only once this has scrolled away (`scrollAwayTitle`).
struct MacPageHeader<Actions: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 34, weight: .bold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.muted).lineLimit(1) }
            }
            Spacer(minLength: 16)
            actions
        }
    }
}

extension MacPageHeader where Actions == EmptyView {
    init(title: String, subtitle: String? = nil) { self.init(title: title, subtitle: subtitle) { EmptyView() } }
}

private struct ScrollAwayTitle: ViewModifier {
    @State private var away = false
    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 56 } action: { _, now in
                withAnimation(.easeOut(duration: 0.2)) { away = now }
            }
            .toolbar(removing: away ? nil : .title)
    }
}

extension View {
    /// For a scroll view with a `MacPageHeader` at its top: the toolbar title appears once it's gone.
    func scrollAwayTitle() -> some View { modifier(ScrollAwayTitle()) }
}
#endif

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
    /// The title of a tab's own page: small and inline in the bar on iPhone; large under the tab bar on
    /// iPad, where the tabs sit at the top and an inline title would have nowhere to show.
    func tabPageTitle() -> some View {
        navigationBarTitleDisplayMode(UIDevice.current.userInterfaceIdiom == .phone ? .inline : .large)
    }
}
#endif
