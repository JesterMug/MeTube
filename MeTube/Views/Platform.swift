import AVKit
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
                }
            }
            #if os(iOS)
            .hidesSystemTabBarOnPhone()
            #endif
        }
        #if os(iOS)
        .hidesSystemTabBarOnPhone()
        #endif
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
