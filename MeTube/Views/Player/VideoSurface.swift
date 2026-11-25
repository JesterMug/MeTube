#if !os(tvOS)
import AVKit
import SwiftUI

/// Owns the `AVPlayerLayer` that draws the video and its Picture in Picture controller.
/// MeTube draws its own controls on top (`GlassPlayer`); Apple TV keeps the system player.
@MainActor @Observable
final class PlayerLayerHost: NSObject, AVPictureInPictureControllerDelegate {
    @ObservationIgnored let layer = AVPlayerLayer()
    /// The layer is showing a frame; until then the player shows the video's thumbnail instead of black.
    private(set) var hasPicture = false
    @ObservationIgnored private var readyObservation: NSKeyValueObservation?
    @ObservationIgnored private var pip: AVPictureInPictureController?
    /// Told when Picture in Picture starts (true) and ends (false).
    @ObservationIgnored var onPictureInPictureChange: ((Bool) -> Void)?
    @ObservationIgnored private let gravity: AVLayerVideoGravity

    /// `fill`: crop to the frame (the mini player); otherwise the whole picture fits.
    init(fill: Bool = false) {
        gravity = fill ? .resizeAspectFill : .resizeAspect
        super.init()
    }

    func attach(_ player: AVPlayer) {
        guard layer.player !== player else { return }
        layer.player = player
        layer.videoGravity = gravity
        if readyObservation == nil {
            readyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                let ready = layer.isReadyForDisplay
                Task { @MainActor in if self?.hasPicture != ready { self?.hasPicture = ready } }
            }
        }
        if pip == nil, AVPictureInPictureController.isPictureInPictureSupported() {
            pip = AVPictureInPictureController(playerLayer: layer)
            pip?.delegate = self
            #if os(iOS)
            pip?.canStartPictureInPictureAutomaticallyFromInline = startsPictureInPictureAutomatically
            #endif
        }
    }

    func detach() { layer.player = nil }

    /// Crop to fill the frame (pinch out in full screen), or fit the whole picture.
    func setFills(_ fills: Bool) {
        let gravity: AVLayerVideoGravity = fills ? .resizeAspectFill : self.gravity
        guard layer.videoGravity != gravity else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        layer.videoGravity = gravity
        CATransaction.commit()
    }

    /// Whether leaving the app turns this layer into Picture in Picture. Only the player on top (see
    /// `PictureInPictureOwner`) may: with two candidates, iOS can pick a hidden one, which fails and
    /// leaves the video playing as sound only.
    @ObservationIgnored private var startsPictureInPictureAutomatically = false
    func setStartsPictureInPictureAutomatically(_ on: Bool) {
        startsPictureInPictureAutomatically = on
        #if os(iOS)
        pip?.canStartPictureInPictureAutomaticallyFromInline = on
        #endif
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { onPictureInPictureChange?(true) }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { onPictureInPictureChange?(false) }
    }

    /// Expanding the Picture in Picture window: open the video's page, then let the picture fly back once
    /// it's on screen (without this, iOS returns to nothing: the picture goes black and playback pauses).
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated {
            NowPlaying.shared.restoreFromPictureInPicture?()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                completion(true)
            }
        }
    }

    var canTogglePictureInPicture: Bool { pip?.isPictureInPicturePossible ?? false }

    func togglePictureInPicture() {
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }
}

/// The players on screen, newest last. The newest (full screen over a watch page, a watch page over
/// the mini player) is the one that becomes Picture in Picture when you leave the app.
@MainActor
enum PictureInPictureOwner {
    private final class Entry { weak var host: PlayerLayerHost?; init(_ host: PlayerLayerHost) { self.host = host } }
    private static var stack: [Entry] = []

    static func appeared(_ host: PlayerLayerHost) {
        stack.removeAll { $0.host == nil || $0.host === host }
        stack.append(Entry(host))
        update()
    }

    static func disappeared(_ host: PlayerLayerHost) {
        stack.removeAll { $0.host == nil || $0.host === host }
        update()
    }

    private static func update() {
        for (index, entry) in stack.enumerated() { entry.host?.setStartsPictureInPictureAutomatically(index == stack.count - 1) }
    }
}

#if os(macOS)
struct VideoSurface: NSViewRepresentable {
    let host: PlayerLayerHost
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = LayerView()
        view.wantsLayer = true
        view.layer = CALayer()
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.addSublayer(host.layer)
        host.attach(player)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { host.attach(player) }

    /// Keeps the player layer sized to the view.
    private final class LayerView: NSView {
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.sublayers?.forEach { $0.frame = bounds }
            CATransaction.commit()
        }
    }
}
#else
struct VideoSurface: UIViewRepresentable {
    let host: PlayerLayerHost
    let player: AVPlayer

    func makeUIView(context: Context) -> UIView {
        let view = LayerView()
        view.backgroundColor = .black
        view.layer.addSublayer(host.layer)
        host.attach(player)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { host.attach(player) }

    private final class LayerView: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.sublayers?.forEach { $0.frame = bounds }
            CATransaction.commit()
        }
    }
}
#endif
#endif
