#if !os(tvOS)
import AVKit
import CoreImage
import SwiftUI

#if os(macOS)
typealias PlatformView = NSView
#else
typealias PlatformView = UIView
#endif

#if os(macOS)
private extension AVPlayerLayer {
    /// Auto fits the stream to the size the picture is drawn at, in points unless the layer says how many
    /// pixels each is: on a Retina display a small player got half the quality it has room for. Up to
    /// 1080 pixels tall: more than that costs far more to fetch and decode than it shows.
    func fitPixels(of view: NSView) {
        let height = view.bounds.height
        guard height > 0 else { return }
        let most = (max(1, 1080 / height) * 4).rounded(.up) / 4
        let scale = min(view.window?.backingScaleFactor ?? 2, most)
        if contentsScale != scale { contentsScale = scale }
    }
}
#endif

/// A place on screen the video's picture can be shown: the floating video, a video page's player,
/// full screen. A video has one picture layer, handed from place to place, so a page opening or
/// closing, or full screen, carries on with the frame already showing instead of waiting for a new
/// layer's first one. It's shown in the highest ranked place that's in a window (the newest of
/// equals). The others show the video's artwork.
@MainActor
final class PictureSlot {
    enum Rank: Int { case mini, page, fullScreen }
    var rank: Rank
    /// Pinched out to fill the frame.
    var zoomed = false
    fileprivate weak var view: PlatformView?
    fileprivate var order = 0
    init(_ rank: Rank) { self.rank = rank }
    /// The small players crop to their frame; the others fit the whole picture unless zoomed.
    fileprivate var gravity: AVLayerVideoGravity { rank == .mini || zoomed ? .resizeAspectFill : .resizeAspect }
}

/// Owns the `AVPlayerLayer` that draws a video and its Picture in Picture controller. One for each
/// video (its session keeps it), shown in one `PictureSlot` at a time.
/// MeTube draws its own controls on top (`GlassPlayer`); Apple TV keeps the system player.
@MainActor @Observable
final class PlayerLayerHost: NSObject, AVPictureInPictureControllerDelegate {
    @ObservationIgnored let layer = AVPlayerLayer()
    /// The layer is showing a frame; until then the player shows the video's thumbnail instead of black.
    private(set) var hasPicture = false
    /// The place showing the picture now.
    private(set) var holder: ObjectIdentifier?
    /// A recent frame of the video (twice a second, small). Opening or closing a page is drawn from
    /// snapshots of the page and the floating video, taken as it starts, and video never shows in a
    /// snapshot: it came out black, then as the video's artwork. With this frame under the picture,
    /// and in the floating video while the page has the picture, the snapshots show the video as it
    /// was a moment before, and the live picture takes over where it left off.
    private(set) var still: CGImage?
    /// `still`, under the live picture wherever it's shown (live, it's never seen).
    @ObservationIgnored private let backdrop = CALayer()
    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    /// The item `output` is on.
    @ObservationIgnored private weak var outputItem: AVPlayerItem?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    /// Frames are kept only while the picture has somewhere to be shown.
    @ObservationIgnored private var keepsFrames = false
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    nonisolated private static let imaging = CIContext()

    @ObservationIgnored private var readyObservation: NSKeyValueObservation?
    @ObservationIgnored private var pip: AVPictureInPictureController?
    /// Told when Picture in Picture starts (true) and ends (false).
    @ObservationIgnored var onPictureInPictureChange: ((Bool) -> Void)?

    private final class Weak { weak var slot: PictureSlot?; init(_ slot: PictureSlot) { self.slot = slot } }
    @ObservationIgnored private var slots: [Weak] = []
    @ObservationIgnored private var entries = 0

    /// Whether this place is the one showing the picture.
    func shows(in slot: PictureSlot) -> Bool { holder == ObjectIdentifier(slot) }

    /// A place's view has come into a window.
    func entered(_ slot: PictureSlot, view: PlatformView) {
        if grace === slot { grace = nil }
        entries += 1
        slot.order = entries
        slot.view = view
        slots.removeAll { $0.slot == nil || $0.slot === slot }
        slots.append(Weak(slot))
        place()
    }

    /// A place's view has gone.
    func left(_ slot: PictureSlot) {
        slots.removeAll { $0.slot == nil || $0.slot === slot }
        if grace === slot { grace = nil }
        place()
    }

    /// A place's view has left its window but is still there. The one showing the picture keeps it
    /// a moment: a closing page leaves its window as it starts to shrink and is still drawn, from its
    /// own views, until it's gone. Moved at once, the picture went to the floating video under it and
    /// the shrinking page showed the artwork. Held at most a second (a page only covered gives it up).
    func leftWindow(_ slot: PictureSlot) {
        guard shows(in: slot) else { place(); return }
        grace = slot
        graceEnd?.cancel()
        graceEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, self.grace != nil else { return }
            self.grace = nil
            self.place()
        }
    }
    @ObservationIgnored private var graceEnd: Task<Void, Never>?

    /// A view stops being a place for this picture (it shows another video's now): the layer leaves it,
    /// so it neither keeps this video's player alive nor shows through the new one's picture.
    func release(from view: PlatformView) {
        #if os(macOS)
        let target = view.layer
        #else
        let target: CALayer? = view.layer
        #endif
        guard let target, layer.superlayer === target else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeFromSuperlayer()
        backdrop.removeFromSuperlayer()
        CATransaction.commit()
    }

    /// The place keeping the picture after leaving its window (see `leftWindow`).
    @ObservationIgnored private weak var grace: PictureSlot?

    /// Puts the layer in the best place showing. With none, it stays where it was, and that place
    /// still counts as showing it: a page closing leaves its window as it starts to shrink, and is
    /// drawn from a snapshot taken then, which should have the picture rather than the artwork. A
    /// picture in Picture in Picture goes on from there too.
    private func place() {
        let best = slots.compactMap(\.slot)
            .filter { $0.view?.window != nil || $0 === grace }
            .max { ($0.rank.rawValue, $0.order) < ($1.rank.rawValue, $1.order) }
        guard let best, let view = best.view else {
            setKeepsFrames(false)
            PictureInPictureOwner.disappeared(self)
            return
        }
        #if os(macOS)
        let target = view.layer
        #else
        let target: CALayer? = view.layer
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        #if os(macOS)
        layer.fitPixels(of: view)
        #endif
        if let target, layer.superlayer !== target {
            target.addSublayer(layer)
            target.insertSublayer(backdrop, below: layer)
            renewPictureInPictureSoon()
        }
        layer.frame = view.bounds
        backdrop.frame = view.bounds
        layer.videoGravity = best.gravity
        backdrop.contentsGravity = best.gravity == .resizeAspectFill ? .resizeAspectFill : .resizeAspect
        CATransaction.commit()
        if holder != ObjectIdentifier(best) { holder = ObjectIdentifier(best) }
        setKeepsFrames(true)
        PictureInPictureOwner.appeared(self)
    }

    func attach(_ player: AVPlayer) {
        guard layer.player !== player else { return }
        // Another video (carried on in Picture in Picture): the last one's frame goes.
        if layer.player != nil {
            still = nil
            backdrop.contents = nil
        }
        layer.player = player
        // A new stream (another quality, sound only and back): frames are copied from it instead.
        itemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.attachOutput() }
        }
        attachOutput()
        // Playing again: stills are copied at once, not after the slow paused checks.
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            guard player.rate != 0 else { return }
            Task { @MainActor in self?.wakeStills() }
        }
        if readyObservation == nil {
            readyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                let ready = layer.isReadyForDisplay
                Task { @MainActor in
                    if self?.hasPicture != ready { self?.hasPicture = ready }
                    if ready { self?.wakeStills() }
                }
            }
        }
        #if os(iOS)
        // Ready beforehand: leaving the app starts it.
        makePictureInPicture()
        #endif
    }

    /// On a Mac it's made when it's asked for, and let go afterwards. It asks the player for its time on
    /// every seek, and the app waits for the answer until the seek is done.
    private func makePictureInPicture() {
        guard pip == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        pip = AVPictureInPictureController(playerLayer: layer)
        pip?.delegate = self
        #if os(iOS)
        pip?.canStartPictureInPictureAutomaticallyFromInline = startsPictureInPictureAutomatically
        #endif
    }

    private func setKeepsFrames(_ on: Bool) {
        guard on != keepsFrames else { return }
        keepsFrames = on
        attachOutput()
        refreshing?.cancel()
        guard on else { return }
        refreshing = Task { [weak self] in
            // (The Mac draws nothing from snapshots: there it only stands in for a moment as the
            // picture changes place.)
            #if os(macOS)
            let often: Duration = .seconds(2)
            #else
            let often: Duration = .milliseconds(500)
            #endif
            var quiet = 0
            while !Task.isCancelled {
                guard let self else { return }
                // Paused with a still, in the background or in Picture in Picture there's nothing to
                // copy: the checks slow to one every 4 seconds, and playing again wakes it at once
                // (`wakeStills`), so a paused video doesn't keep the app busy.
                quiet = await self.refreshStill() ? 0 : quiet + 1
                try? await Task.sleep(for: quiet > 2 ? .seconds(4) : often)
            }
        }
    }

    /// Playing again (or a first picture): stills are wanted at once rather than after a slow check.
    func wakeStills() {
        guard keepsFrames else { return }
        keepsFrames = false
        setKeepsFrames(true)
    }

    /// Takes a new `still` while the video moves (or until there is one). False when there was
    /// nothing to copy: no picture wanted now.
    @discardableResult private func refreshStill() async -> Bool {
        // Nothing to hand over in the background or while floating in Picture in Picture.
        #if os(iOS)
        guard UIApplication.shared.applicationState == .active else { return false }
        #else
        // A window that's hidden, minimised or covered.
        guard slots.contains(where: { $0.slot?.view?.window?.occlusionState.contains(.visible) == true }) else { return false }
        #endif
        guard pip?.isPictureInPictureActive != true else { return false }
        guard hasPicture, let player = layer.player, player.rate != 0 || still == nil else { return false }
        guard let output,
              let buffer = output.pixelBufferAndDisplayTime(forItemTime: output.itemTime(forHostTime: CACurrentMediaTime())).pixelBuffer else { return true }
        // Made into a picture off the main thread: twice a second, it's work that can hold up a scroll.
        let frame = await Task.detached(priority: .utility) { Self.picture(of: buffer) }.value
        // (Another video or stream has come meanwhile: that frame isn't its.)
        guard let frame, self.output === output, keepsFrames else { return true }
        still = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.contents = frame
        CATransaction.commit()
        return true
    }

    /// Puts the frame copier on the playing item while frames are wanted, and takes it off otherwise.
    private func attachOutput() {
        let item = layer.player?.currentItem
        if let output, !(keepsFrames && outputItem === item && item != nil) {
            if let owner = outputItem, owner.outputs.contains(output) { owner.remove(output) }
            self.output = nil
            outputItem = nil
        }
        guard keepsFrames, output == nil, let item else { return }
        // (The decoder's own format: nothing is converted for frames that aren't asked for.)
        let fresh = AVPlayerItemVideoOutput(pixelBufferAttributes: CVPixelBufferAttributes())
        item.add(fresh)
        output = fresh
        outputItem = item
    }

    /// A frame as a picture, at most 640 points wide.
    nonisolated private static func picture(of frame: CVReadOnlyPixelBuffer) -> CGImage? {
        frame.withUnsafeBuffer { buffer in
            var image = CIImage(cvPixelBuffer: buffer)
            let scale = min(1, 640 / max(image.extent.width, 1))
            if scale < 1 { image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
            return imaging.createCGImage(image, from: image.extent)
        }
    }

    /// Crop to fill the frame (pinch out in full screen), or fit the whole picture.
    func setFills(_ fills: Bool, in slot: PictureSlot) {
        slot.zoomed = fills
        let gravity = slot.gravity
        guard shows(in: slot), layer.videoGravity != gravity else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        layer.videoGravity = gravity
        backdrop.contentsGravity = gravity == .resizeAspectFill ? .resizeAspectFill : .resizeAspect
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
        MainActor.assumeIsolated {
            #if os(iOS)
            // Started by leaving the app (not by its button, with the app in front): coming back ends it.
            startedByLeaving = UIApplication.shared.applicationState != .active
            #endif
            onPictureInPictureChange?(true)
        }
    }

    #if os(iOS)
    /// Picture in Picture began because the app was left, so it ends when the app is returned to.
    @ObservationIgnored private var startedByLeaving = false

    /// The app is in front again: a picture that floated out because you left goes back into its
    /// player, as it does in the TV app. One you asked for with the button stays, so you can keep
    /// browsing under it.
    func returnedToApp() {
        guard startedByLeaving, let pip, pip.isPictureInPictureActive else { return }
        startedByLeaving = false
        pip.stopPictureInPicture()
    }
    #endif

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            onPictureInPictureChange?(false)
            #if os(macOS)
            pip = nil
            #endif
        }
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

    /// Moved to another view: once it has settled there, Picture in Picture is checked.
    private func renewPictureInPictureSoon() {
        #if os(iOS)
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            renewPictureInPicture()
        }
        #endif
    }

    /// A layer taken out of the window and put back (covered by full screen) can leave its controller
    /// saying Picture in Picture isn't possible, so leaving the app plays sound only. A new one works.
    func renewPictureInPicture() {
        guard let old = pip, !old.isPictureInPictureActive, !old.isPictureInPicturePossible, layer.player != nil else { return }
        // A layer takes one controller: the old one goes first.
        old.delegate = nil
        pip = nil
        guard let fresh = AVPictureInPictureController(playerLayer: layer) else { return }
        fresh.delegate = self
        #if os(iOS)
        fresh.canStartPictureInPictureAutomaticallyFromInline = startsPictureInPictureAutomatically
        #endif
        pip = fresh
    }

    /// Starts it, or ends it. False when it can't be started: the system can need a moment after the
    /// picture has moved (or another controller, see `renewPictureInPicture`), so it's given that first.
    func togglePictureInPicture() async -> Bool {
        if let pip, pip.isPictureInPictureActive { pip.stopPictureInPicture(); return true }
        if pip?.isPictureInPicturePossible != true {
            if pip == nil { makePictureInPicture() } else { renewPictureInPicture() }
            // (One just made can need longer than one that was there, on a Mac doing other things.)
            for _ in 0..<30 where pip?.isPictureInPicturePossible != true { try? await Task.sleep(for: .milliseconds(100)) }
        }
        guard let pip, pip.isPictureInPicturePossible else { letGoOfPictureInPicture(); return false }
        failedToStart = false
        pip.startPictureInPicture()
        // (It says so shortly if it couldn't after all.)
        for _ in 0..<10 where !pip.isPictureInPictureActive && !failedToStart { try? await Task.sleep(for: .milliseconds(100)) }
        if failedToStart { letGoOfPictureInPicture() }
        return !failedToStart
    }

    /// Mac: its controller is there only while it's used (idle, it holds every seek up). One that couldn't
    /// start goes too.
    private func letGoOfPictureInPicture() {
        #if os(macOS)
        guard pip?.isPictureInPictureActive != true else { return }
        pip?.delegate = nil
        pip = nil
        #endif
    }
    @ObservationIgnored private var failedToStart = false

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) {
        Log.playback.error("picture in picture: \(error.logged, privacy: .public)")
        MainActor.assumeIsolated { failedToStart = true }
    }

    /// Ends it, if it's there: its video has gone to YouTube's player, which the window can't show.
    func endPictureInPicture() {
        if let pip, pip.isPictureInPictureActive { pip.stopPictureInPicture() }
    }
}

/// The players on screen, newest last. The newest (full screen over a watch page, a watch page over
/// the mini player) is the one that becomes Picture in Picture when you leave the app.
@MainActor
enum PictureInPictureOwner {
    private final class Entry { weak var host: PlayerLayerHost?; init(_ host: PlayerLayerHost) { self.host = host } }
    private static var stack: [Entry] = []

    #if os(iOS)
    /// Watches, once, for the app coming back to the front.
    private static let returning: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            // The one in Picture in Picture is kept by its session, whether or not its page is still up.
            MainActor.assumeIsolated {
                (PlaybackSession.pictureInPicture?.1 as? PlayerLayerHost)?.returnedToApp()
                // Stills slowed while away: the next is copied now, not a few seconds into being back.
                for entry in stack { entry.host?.wakeStills() }
            }
        }
    #endif

    static func appeared(_ host: PlayerLayerHost) {
        #if os(iOS)
        _ = returning
        #endif
        stack.removeAll { $0.host == nil || $0.host === host }
        stack.append(Entry(host))
        update()
    }

    static func disappeared(_ host: PlayerLayerHost) {
        stack.removeAll { $0.host == nil || $0.host === host }
        // Off as it goes: a player that has left the screen (full screen closed) can outlive its view,
        // and left on, iOS may pick it over the one showing when the app is left (sound only).
        host.setStartsPictureInPictureAutomatically(false)
        // The one showing again (full screen closed over it) may have lost Picture in Picture while it
        // was covered: once it's back in the window, it gets a working one.
        #if os(iOS)
        if let top = stack.last?.host {
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                if stack.last?.host === top { top.renewPictureInPicture() }
            }
        }
        #endif
        update()
    }

    private static func update() {
        for (index, entry) in stack.enumerated() { entry.host?.setStartsPictureInPictureAutomatically(!held && index == stack.count - 1) }
    }

    private static var held = false

    #if os(iOS)
    /// Leaving for Apple Music: what's playing carries on as sound, with no picture floating over it.
    /// Until the app is come back to, or it turns out not to have been left.
    static func leavingForMusic() {
        _ = entering
        held = true
        update()
        Task {
            try? await Task.sleep(for: .seconds(8))
            if UIApplication.shared.applicationState == .active { release() }
        }
    }

    private static func release() {
        guard held else { return }
        held = false
        update()
    }

    private static let entering: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { release() }
        }
    #endif
}

#if os(macOS)
struct VideoSurface: NSViewRepresentable {
    let host: PlayerLayerHost
    let slot: PictureSlot
    var rank: PictureSlot.Rank = .page

    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        view.wantsLayer = true
        view.layer = CALayer()
        slot.rank = rank
        view.slot = slot
        view.host = host
        return view
    }

    func updateNSView(_ view: LayerView, context: Context) {
        slot.rank = rank
        view.host = host
    }

    static func dismantleNSView(_ view: LayerView, coordinator: ()) { view.host = nil }

    /// Takes the picture while it's in a window, and keeps the layer sized to it.
    final class LayerView: NSView {
        var slot: PictureSlot?
        var host: PlayerLayerHost? {
            didSet {
                guard oldValue !== host, let slot else { return }
                oldValue?.release(from: self)
                oldValue?.left(slot)
                if window != nil { host?.entered(slot, view: self) }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let slot, let host else { return }
            if window != nil { host.entered(slot, view: self) } else { host.leftWindow(slot) }
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.sublayers?.forEach {
                $0.frame = bounds
                ($0 as? AVPlayerLayer)?.fitPixels(of: self)
            }
            CATransaction.commit()
        }

        /// On another display, whose pixels may be a different size.
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }
    }
}
#else
struct VideoSurface: UIViewRepresentable {
    let host: PlayerLayerHost
    let slot: PictureSlot
    var rank: PictureSlot.Rank = .page

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        // Clear: a place not showing the picture lets the artwork under it through.
        view.backgroundColor = .clear
        slot.rank = rank
        view.slot = slot
        view.host = host
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        slot.rank = rank
        view.host = host
    }

    static func dismantleUIView(_ view: LayerView, coordinator: ()) { view.host = nil }

    /// Takes the picture while it's in a window, and keeps the layer sized to it.
    final class LayerView: UIView {
        var slot: PictureSlot?
        var host: PlayerLayerHost? {
            didSet {
                guard oldValue !== host, let slot else { return }
                oldValue?.release(from: self)
                oldValue?.left(slot)
                if window != nil { host?.entered(slot, view: self) }
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let slot, let host else { return }
            if window != nil { host.entered(slot, view: self) } else { host.leftWindow(slot) }
        }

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
