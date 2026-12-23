import Foundation
import Observation
import SwiftData
import SwiftUI

/// What's playing on your Apple TV, offered on your other devices to carry on there ("Continue Here").
/// Apple TV has no Handoff, so the TV writes what's playing in iCloud's key-value store (one small
/// entry: on play and pause, and once a minute), and a device that takes the video over writes a
/// request there for the TV to pause. Only on the same Apple Account, and the same profile.
@MainActor @Observable
final class TVHandover {
    static let shared = TVHandover()

    struct Playing: Codable, Equatable {
        var videoId: String
        var title: String
        var author: String?
        var channelId: String?
        var length: Int?
        var position: Double
        var speed: Double
        var isPlaying: Bool
        var profile: String
        var at: Date

        /// Where it is now: it has played on since it was written.
        var positionNow: Double {
            guard isPlaying else { return position }
            let now = position + max(0, Date.now.timeIntervalSince(at)) * speed
            return length.map { min(now, Double($0)) } ?? now
        }

        /// Recent enough to offer: the TV writes every minute while it plays; paused, for ten minutes.
        var isCurrent: Bool {
            let age = Date.now.timeIntervalSince(at)
            guard age > -60, age < (isPlaying ? 5 : 10) * 60 else { return false }
            return length.map { positionNow < Double($0) - 10 } ?? true
        }
    }

    private struct Pause: Codable {
        var videoId: String
        var at: Date
    }

    private static let playingKey = "tv.playing", pauseKey = "tv.pause"
    @ObservationIgnored private let store = NSUbiquitousKeyValueStore.default
    @ObservationIgnored private var observer: NSObjectProtocol?

    /// Listens, and reads what's there. Safe to call often (each time the app comes to the front).
    func start() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                              object: store, queue: .main) { _ in
                MainActor.assumeIsolated { TVHandover.shared.read() }
            }
        }
        store.synchronize()
        read()
    }

    private func read() {
        #if os(tvOS)
        guard let data = store.data(forKey: Self.pauseKey), let pause = try? JSONDecoder().decode(Pause.self, from: data) else { return }
        guard let session = PlaybackSession.current, session.videoId == pause.videoId, session.isPlaying,
              pause.at > startedPlaying, Date.now.timeIntervalSince(pause.at) < 120 else { return }
        session.pause()
        #else
        #if DEBUG
        if DemoLaunch.value("--demo-tv-playing") != nil { return }
        #endif
        // (One too old to offer is let go, so nothing goes on looking at it as it ages.)
        let found = store.data(forKey: Self.playingKey).flatMap { try? JSONDecoder().decode(Playing.self, from: $0) }
            .flatMap { $0.isCurrent ? $0 : nil }
        if found != playing { withAnimation(.smooth(duration: 0.3)) { playing = found } }
        #endif
    }

    #if os(tvOS)
    /// When the video last began playing: an older request to pause isn't for this.
    @ObservationIgnored private var startedPlaying = Date.distantPast
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var lastWritten = Date.distantPast

    /// It started or paused: said shortly (a seek or a skip makes a run of these).
    func changed(_ session: PlaybackSession) {
        if session.isPlaying { startedPlaying = .now }
        pending?.cancel()
        pending = Task { [weak session] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let session else { return }
            write(session)
        }
    }

    /// While it plays, once a minute.
    func tick(_ session: PlaybackSession) {
        guard session.isPlaying, Date.now.timeIntervalSince(lastWritten) >= 60 else { return }
        write(session)
    }

    private func write(_ session: PlaybackSession) {
        guard !session.isLive else { return }
        lastWritten = .now
        if session.isStopped || session.hasEnded { store.removeObject(forKey: Self.playingKey); return }
        let details = session.details
        let playing = Playing(videoId: session.videoId, title: details.title, author: details.author, channelId: details.channelId,
                              length: details.lengthSeconds, position: session.currentPosition, speed: session.speed,
                              isPlaying: session.isPlaying, profile: Profiles.currentId, at: .now)
        store.set(try? JSONEncoder().encode(playing), forKey: Self.playingKey)
        store.synchronize()
    }

    /// The video was left for good.
    func stopped(_ session: PlaybackSession) {
        pending?.cancel()
        store.removeObject(forKey: Self.playingKey)
    }
    #else
    private(set) var playing: Playing?
    /// Closed here: not offered again until something else plays.
    private var dismissed: String?

    /// The one from the TV has grown too old to offer: let go of it.
    func dropIfStale() {
        if let playing, !playing.isCurrent { withAnimation(.smooth(duration: 0.3)) { self.playing = nil } }
    }

    /// What to offer now, if anything.
    var offer: Playing? {
        guard let playing, playing.isCurrent, playing.profile == ProfileState.shared.currentId, dismissed != playing.videoId else { return nil }
        // Not over a video: you're watching something here.
        guard NowPlaying.shared.visiblePages == 0, NowPlaying.shared.model?.summary.id != playing.videoId else { return nil }
        return playing
    }

    func dismiss() {
        withAnimation(.smooth(duration: 0.3)) { dismissed = playing?.videoId }
    }

    /// Taken over here: the TV pauses.
    func take(_ playing: Playing) {
        store.set(try? JSONEncoder().encode(Pause(videoId: playing.videoId, at: .now)), forKey: Self.pauseKey)
        store.synchronize()
        dismiss()
    }

    #if DEBUG
    /// `--demo-tv-playing <id>`: as if that video were playing on an Apple TV.
    func pretend(_ id: String) {
        playing = Playing(videoId: id, title: "YOASOBI「アイドル」 Official Music Video", author: "YOASOBI", channelId: nil, length: 226, position: 62,
                          speed: 1, isPlaying: true, profile: Profiles.currentId, at: .now)
    }
    #endif
    #endif
}

#if !os(tvOS)
/// "Playing on Apple TV · Continue Here", along the bottom.
struct TVHandoverPill: View {
    let onContinue: (TVHandover.Playing) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    private let handover = TVHandover.shared

    var body: some View {
        ZStack {
            // Looked at again as it ages, while one is up. With nothing from the TV there's no clock:
            // the app isn't woken every 30 seconds for a pill that can't show.
            if handover.playing != nil {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    if let playing = handover.offer {
                        pill(playing).arrivesAsNotice()
                    }
                    Color.clear.frame(width: 0, height: 0)
                        .onChange(of: context.date) { _, _ in handover.dropIfStale() }
                }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in if phase == .active { handover.start() } }
    }

    private func pill(_ playing: TVHandover.Playing) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "appletv.fill").font(.title3).foregroundStyle(.muted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(playing.isPlaying ? "Playing on Apple TV" : "Paused on Apple TV").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(DeArrow.shared.title(id: playing.videoId, original: playing.title)).font(.subheadline.weight(.semibold))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Continue Here") {
                handover.take(playing)
                onContinue(playing)
            }
            // (Solid, as the pill it sits on is the glass.)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(.accentFill)
            .font(.subheadline.weight(.semibold))
            .fixedSize()
            Button("Close", systemImage: "xmark", action: handover.dismiss)
                .labelStyle(.iconOnly)
                .font(.footnote.weight(.bold))
                .foregroundStyle(.muted)
                .buttonStyle(.plain)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.vertical, 8)
        .frame(maxWidth: 520)
        .glassEffect(.regular.tint(scheme == .dark ? .black.opacity(0.55) : .white.opacity(0.55)), in: .rect(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 16)
    }
}
#endif
