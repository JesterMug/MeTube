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
            switch route {
            case .video(let video): WatchView(summary: video)
            case .channel(let id, let name): ChannelView(channelId: id, fallbackName: name)
            case .playlist(let id): PlaylistView(playlistId: id)
            case .history: HistoryView()
            }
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

enum Layout {
    #if os(tvOS)
    static let gridMinimum: CGFloat = 380
    static let gridSpacing: CGFloat = 48
    static let pagePadding: CGFloat = 80
    #elseif os(iOS)
    static let gridMinimum: CGFloat = 280
    static let gridSpacing: CGFloat = 20
    static let pagePadding: CGFloat = 20
    #else
    static let gridMinimum: CGFloat = 260
    static let gridSpacing: CGFloat = 24
    static let pagePadding: CGFloat = 28
    #endif
    /// Comfortable reading width for descriptions and comments.
    static let readableWidth: CGFloat = 820
    static let thumbnailRadius: CGFloat = 14
}

/// The system video player for each platform.
#if os(macOS)
struct PlayerView: NSViewRepresentable {
    let session: PlaybackSession

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = true
        view.showsFullScreenToggleButton = true
        view.speeds = PlaybackSession.speeds
        view.player = session.player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== session.player { view.player = session.player }
    }
}
#else
struct PlayerView: UIViewControllerRepresentable {
    let session: PlaybackSession

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = session.player
        #if os(iOS)
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.speeds = PlaybackSession.speeds
        #else
        session.attach(controller)
        #endif
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== session.player { controller.player = session.player }
    }
}
#endif
