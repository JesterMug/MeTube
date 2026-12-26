import ImageIO
import os
import SwiftUI

/// A GIF or picture posted with a comment. YouTube sends a GIF as an animated WebP; the system plays
/// it a frame at a time (nothing is unpacked ahead), only while it's on screen. With Reduce Motion, or
/// while saving data, it waits to be asked.
struct CommentImageView: View {
    let image: CommentImage
    var maxWidth: CGFloat = 260
    var maxHeight: CGFloat = 220
    /// Apple TV's cards: a still, until the comment is opened.
    var plays = true
    @State private var player = AnimatedImagePlayer()
    @State private var asked = false
    /// Stopped by hand: it stays stopped when it comes back on screen.
    @State private var paused = false
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var aspect: CGFloat {
        guard let width = image.width, let height = image.height, width > 0, height > 0 else { return 4.0 / 3 }
        return min(3, max(1.0 / 3, CGFloat(width) / CGFloat(height)))
    }

    /// Loaded without being asked, except while saving data.
    private var loadsItself: Bool { !DataSaver.isActive }
    private var waitsToLoad: Bool { !loadsItself && !asked }
    private var mayMove: Bool { plays && image.animated && !paused && (asked || !reduceMotion) }
    private var kind: String { image.animated ? "GIF" : "Picture" }
    /// Pressing it does something: loads it, tries again, or plays and pauses it.
    private var isControl: Bool { plays && (player.failed || waitsToLoad || image.animated) }

    var body: some View {
        Group {
            if isControl {
                Button(action: toggle) { picture }
                    #if os(tvOS)
                    .buttonStyle(.card)
                    #else
                    .buttonStyle(.plain)
                    #endif
                    .accessibilityLabel(label)
                    .accessibilityValue(image.animated && player.frame != nil ? (player.isPlaying ? "Playing" : "Paused") : "")
                    .accessibilityHint(player.failed ? "Tries again" : waitsToLoad ? "Loads it" : player.isPlaying ? "Pauses it" : "Plays it")
            } else {
                picture
                    .accessibilityElement()
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(.isImage)
            }
        }
        .onAppear { visible = true; update() }
        .onDisappear { visible = false; player.pause() }
        .onChange(of: scenePhase) { update() }
        .onChange(of: reduceMotion) { update() }
    }

    private var label: String { player.failed ? "\(kind) unavailable" : waitsToLoad ? "Show \(kind)" : kind }

    private var picture: some View {
        let size = fitted
        return ZStack {
            RoundedRectangle(cornerRadius: Corner.card, style: .continuous).fill(.quaternary)
            if let frame = player.frame {
                Image(decorative: frame, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else if player.failed {
                note("\(kind) unavailable", "arrow.clockwise")
            } else if waitsToLoad {
                note("Show \(kind)", "arrow.down.circle")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        // (Before there's a picture, wide enough for its words.)
        .frame(width: player.frame == nil ? max(size.width, min(maxWidth, 120)) : size.width, height: size.height)
        .clipShape(.rect(cornerRadius: Corner.card, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            // Still: it says what it is, and that it can move.
            if image.animated, player.frame != nil, !player.isPlaying, plays {
                Label("GIF", systemImage: "play.fill")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: .capsule)
                    .foregroundStyle(.white)
                    .padding(8)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(.rect(cornerRadius: Corner.card, style: .continuous))
        .animation(.press, value: player.frame == nil)
    }

    private func note(_ text: String, _ symbol: String) -> some View {
        ViewThatFits {
            Label(text, systemImage: symbol)
            Image(systemName: symbol)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }

    private var fitted: CGSize {
        let width = min(maxWidth, maxHeight * aspect)
        return CGSize(width: width, height: width / aspect)
    }

    private func toggle() {
        if player.failed {
            player.retry()
        } else if !waitsToLoad, image.animated {
            paused = player.isPlaying
        }
        asked = true
        update()
    }

    private func update() {
        guard visible, scenePhase == .active, loadsItself || asked else { return player.pause() }
        player.show(image.url, moving: mayMove)
    }
}

/// Fetches a picture once and shows its first frame, or plays it.
@MainActor @Observable
final class AnimatedImagePlayer {
    private(set) var frame: CGImage?
    private(set) var failed = false
    private(set) var isPlaying = false
    @ObservationIgnored private var data: Data?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var running: Running?

    /// What tells the system's animation to stop: it asks on each frame, from wherever it's drawing.
    private final class Running: Sendable {
        private let stopped = OSAllocatedUnfairLock(initialState: false)
        var isStopped: Bool { stopped.withLock { $0 } }
        func stop() { stopped.withLock { $0 = true } }
    }

    private static let kept: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private static let largest = 12 * 1024 * 1024

    func show(_ address: String, moving: Bool) {
        if let data { return moving ? play(data) : pause() }
        // (Asked for again while it's still coming: the latest word on whether it's to move is the one kept.)
        wanted = moving
        guard loading == nil, !failed, let url = URL(string: address) else { return }
        loading = Task {
            let found = await Self.fetch(url)
            loading = nil
            guard let found else { failed = true; return }
            data = found.data
            if frame == nil { frame = found.first }
            // (Gone from the screen meanwhile: `pause` has been called, and nothing starts.)
            if wanted { play(found.data) }
        }
    }

    /// On screen and meant to move, as last said.
    @ObservationIgnored private var wanted = false

    isolated deinit { running?.stop() }

    /// After it couldn't be fetched: asked for again.
    func retry() { failed = false }

    func pause() {
        wanted = false
        stop()
        // (Its turn goes to the latest still on screen that's meant to move.)
        if Self.moving === self {
            Self.moving = nil
            Self.waiting.removeAll { $0.player == nil || $0.player === self }
            while let next = Self.waiting.popLast() {
                if let player = next.player, player.wanted, let data = player.data { player.play(data); break }
            }
        }
    }

    /// Stops the frames, whether or not it's still meant to move.
    private func stop() {
        running?.stop()
        running = nil
        if isPlaying { isPlaying = false }
    }

    /// Only one moves at a time, however many are on screen: the one that came or was pressed last.
    /// The others show their first frame until their turn.
    private static weak var moving: AnimatedImagePlayer?
    private static var waiting: [Weak] = []
    private struct Weak { weak var player: AnimatedImagePlayer? }

    private func play(_ data: Data) {
        wanted = true
        guard running == nil else { return }
        if let other = Self.moving, other !== self {
            other.stop()
            Self.waiting.removeAll { $0.player == nil || $0.player === other }
            Self.waiting.append(Weak(player: other))
        }
        Self.waiting.removeAll { $0.player == nil || $0.player === self }
        Self.moving = self
        let token = Running()
        running = token
        isPlaying = true
        let status = CGAnimateImageDataWithBlock(data as CFData, nil) { [weak self] _, image, stop in
            // (Stopped, or nobody left to show it to.)
            if token.isStopped || self == nil { stop.pointee = true; return }
            // (The system calls back on the main thread; were it ever not to, the frame still arrives there.)
            if Thread.isMainThread {
                MainActor.assumeIsolated { if let self, self.running === token { self.frame = image } }
            } else {
                Task { @MainActor in if let self, self.running === token { self.frame = image } }
            }
        }
        if status != noErr {
            running = nil
            isPlaying = false
            if Self.moving === self { Self.moving = nil }
        }
    }

    private static func fetch(_ url: URL) async -> (data: Data, first: CGImage)? {
        let key = url.absoluteString as NSString
        let data: Data
        if let known = kept.object(forKey: key) {
            data = known as Data
        } else {
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            guard let (fetched, response) = try? await PrivateNetwork.session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
                  fetched.count <= largest else { return nil }
            kept.setObject(fetched as NSData, forKey: key, cost: fetched.count)
            data = fetched
        }
        return await Task.detached(priority: .userInitiated) {
            // The still at the size it's shown at most, decoded here: a phone's photo isn't held whole, nor
            // decoded on the main thread as it's first drawn.
            let small: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                          kCGImageSourceThumbnailMaxPixelSize: 900, kCGImageSourceShouldCacheImmediately: true]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
                  let first = CGImageSourceCreateThumbnailAtIndex(source, 0, small as CFDictionary) ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return (data, first)
        }.value
    }
}
