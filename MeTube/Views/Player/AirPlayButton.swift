#if !os(tvOS)
import AVKit
import SwiftUI

/// Whether there's an AirPlay device around to play to. Apple's players only show their AirPlay button
/// then; the search for devices runs only while a player is on screen.
@MainActor @Observable
final class AirPlayRoutes {
    static let shared = AirPlayRoutes()
    private(set) var available = false
    @ObservationIgnored private let detector = AVRouteDetector()
    @ObservationIgnored private var players = 0

    private init() {
        NotificationCenter.default.addObserver(forName: .AVRouteDetectorMultipleRoutesDetectedDidChange, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { AirPlayRoutes.shared.refresh() }
        }
    }

    func playerAppeared() {
        players += 1
        detector.isRouteDetectionEnabled = true
        refresh()
    }

    func playerDisappeared() {
        players = max(0, players - 1)
        if players == 0 { detector.isRouteDetectionEnabled = false }
    }

    private func refresh() {
        let found = detector.multipleRoutesDetected
        if found != available { available = found }
    }
}

/// The system's AirPlay picker (its own button and device list), white over the video and red while
/// playing to another device.
struct AirPlayButton: View {
    let player: AVPlayer
    var size: CGFloat = 36

    var body: some View {
        Picker(player: player)
            .frame(width: size, height: size)
            .accessibilityLabel("AirPlay")
            .help("AirPlay")
    }

    #if os(macOS)
    private struct Picker: NSViewRepresentable {
        let player: AVPlayer
        func makeNSView(context: Context) -> AVRoutePickerView {
            let view = AVRoutePickerView()
            view.player = player
            view.isRoutePickerButtonBordered = false
            view.setRoutePickerButtonColor(.white, for: .normal)
            view.setRoutePickerButtonColor(NSColor(Color.metubeRed), for: .active)
            return view
        }
        func updateNSView(_ view: AVRoutePickerView, context: Context) {
            if view.player !== player { view.player = player }
        }
    }
    #else
    private struct Picker: UIViewRepresentable {
        let player: AVPlayer

        /// Red only while the video plays on another screen. The picker's own "active" also takes in
        /// sound going to AirPods or other headphones, which isn't AirPlay and shouldn't look like it.
        final class Coordinator {
            var watching: NSKeyValueObservation?
            weak var player: AVPlayer?
        }

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeUIView(context: Context) -> AVRoutePickerView {
            let view = AVRoutePickerView()
            view.prioritizesVideoDevices = true
            view.tintColor = .white
            view.backgroundColor = .clear
            watch(player, from: view, context.coordinator)
            return view
        }

        func updateUIView(_ view: AVRoutePickerView, context: Context) {
            if context.coordinator.player !== player { watch(player, from: view, context.coordinator) }
        }

        private func watch(_ player: AVPlayer, from view: AVRoutePickerView, _ coordinator: Coordinator) {
            coordinator.player = player
            let red = UIColor(Color.metubeRed)
            view.activeTintColor = player.isExternalPlaybackActive ? red : .white
            coordinator.watching = player.observe(\.isExternalPlaybackActive) { [weak view] player, _ in
                let onAnotherScreen = player.isExternalPlaybackActive
                DispatchQueue.main.async { view?.activeTintColor = onAnotherScreen ? red : .white }
            }
        }
    }
    #endif
}
#endif
