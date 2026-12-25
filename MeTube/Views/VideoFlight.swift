#if os(macOS)
import SwiftUI

/// A video's picture on its way from one place to another: from its card into its page, and from the page down to
/// the small player. What travels is a still over the window. The player itself is never moved or paused for it, so
/// it plays on throughout, and its own picture is there when the still lands.
@MainActor @Observable
final class VideoFlight {
    /// The window in front's (pages and cards don't always get what their window sets for them).
    @ObservationIgnored static weak var current: VideoFlight?

    struct Trip {
        let id = UUID()
        let videoId: String
        let still: CGImage
        let from: CGRect
        let fromCorner: CGFloat
        var to: CGRect
        let toCorner: CGFloat
        let landsSmall: Bool
    }

    private(set) var trip: Trip?
    private(set) var isUnderWay = false

    /// The card under the pointer: where it is, and its picture.
    @ObservationIgnored var card: (videoId: String, place: () -> CGRect, still: () -> CGImage?)?
    /// Where the page's player and the small player's picture are.
    @ObservationIgnored var stage: CGRect = .zero { didSet { if stage != oldValue { arrived(at: stage, small: false) } } }
    @ObservationIgnored var small: CGRect = .zero { didSet { if small != oldValue { arrived(at: small, small: true) } } }
    /// Waiting for the place it's going to, which is laid out a moment after the page changes.
    @ObservationIgnored private var waiting: (videoId: String, still: CGImage, from: CGRect, corner: CGFloat, small: Bool)?
    @ObservationIgnored private var giveUp: Task<Void, Never>?

    /// The page's player keeps out of sight until the still has landed on it. (Apart from the trip, whose end can
    /// move on the way: the page isn't drawn again for that.)
    private(set) var hiddenVideoId: String?
    func hides(_ videoId: String) -> Bool { hiddenVideoId == videoId }

    /// A video's page is opening: from its card, or from the small player.
    func opens(_ videoId: String) {
        guard !Motion.isReduced else { return }
        if let card, card.videoId == videoId, let still = card.still() {
            wait(videoId, still, from: card.place(), corner: Corner.card, small: false)
            self.card = nil
        } else if NowPlaying.shared.model?.summary.id == videoId, small.width > 0, let still = playing {
            wait(videoId, still, from: small, corner: Corner.small, small: false)
        }
    }

    /// Its page is left, and it plays on in the small player.
    func closes(_ videoId: String) {
        guard !Motion.isReduced, NowPlaying.shared.model?.summary.id == videoId, stage.width > 0, let still = playing else { return }
        wait(videoId, still, from: stage, corner: Corner.panel, small: true)
    }

    /// The picture as it was a moment ago.
    private var playing: CGImage? { NowPlaying.shared.model?.playback?.pictureHost.still }

    private func wait(_ videoId: String, _ still: CGImage, from: CGRect, corner: CGFloat, small toSmall: Bool) {
        guard from.width > 1 else { return }
        waiting = (videoId, still, from, corner, toSmall)
        giveUp?.cancel()
        // It says where it is as it's laid out. One that's where it was before says nothing: then that's where it is.
        giveUp = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled, waiting != nil else { return }
            arrived(at: toSmall ? small : stage, small: toSmall)
            waiting = nil
        }
    }

    private func arrived(at place: CGRect, small isSmall: Bool) {
        // (The window or the page changes size on the way: it lands where the player is now.)
        if trip?.landsSmall == isSmall, place.width > 1 { trip?.to = place }
        guard let start = waiting, start.small == isSmall, place.width > 1 else { return }
        waiting = nil
        giveUp?.cancel()
        let trip = Trip(videoId: start.videoId, still: start.still, from: start.from, fromCorner: start.corner, to: place,
                        toCorner: isSmall ? Corner.small : Corner.panel, landsSmall: isSmall)
        self.trip = trip
        isUnderWay = false
        hiddenVideoId = isSmall ? nil : trip.videoId
        #if DEBUG
        let began = Date.now, line = { (r: CGRect) in "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))" }
        print("flight: \(trip.videoId) from \(line(trip.from)) to \(line(trip.to))")
        #endif
        // (Drawn once where it starts, then off.)
        Task { @MainActor in
            withAnimation(.flight, completionCriteria: .logicallyComplete) { isUnderWay = true } completion: {
                guard self.trip?.id == trip.id else { return }
                self.hiddenVideoId = nil
                withAnimation(.easeOut(duration: 0.18)) { self.trip = nil }
                #if DEBUG
                print("flight: landed after \(String(format: "%.2f", Date.now.timeIntervalSince(began))) s, playing \(NowPlaying.shared.model?.playback?.isPlaying == true)")
                #endif
            }
        }
    }
}

/// The still, over everything in the window.
struct VideoFlightView: View {
    let flight: VideoFlight

    var body: some View {
        GeometryReader { space in
            if let trip = flight.trip {
                let window = space.frame(in: .global).origin
                let place = flight.isUnderWay ? trip.to : trip.from
                Image(decorative: trip.still, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: place.width, height: place.height)
                    .clipShape(.rect(cornerRadius: flight.isUnderWay ? trip.toCorner : trip.fromCorner, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 30, y: 16)
                    .position(x: place.midX - window.x, y: place.midY - window.y)
                    .id(trip.id)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct FlightCard: ViewModifier {
    let videoId: String
    let still: () -> CGImage?
    private final class Place { var read: () -> CGRect = { .zero } }
    @State private var place = Place()

    func body(content: Content) -> some View {
        content
            // (Its place is read when it's needed, not followed as the page scrolls.)
            .background { GeometryReader { geo in Color.clear.onAppear { place.read = { geo.frame(in: .global) } } } }
            .onHover { inside in
                if inside {
                    VideoFlight.current?.card = (videoId, { place.read() }, still)
                } else if VideoFlight.current?.card?.videoId == videoId {
                    VideoFlight.current?.card = nil
                }
            }
    }
}

extension View {
    /// Where a video's page grows from when this is opened.
    func flightCard(_ videoId: String, still: @escaping () -> CGImage?) -> some View { modifier(FlightCard(videoId: videoId, still: still)) }
}
#endif
