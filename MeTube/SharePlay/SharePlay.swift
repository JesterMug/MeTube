import AVFoundation
import Combine
import CoreTransferable
import GroupActivities
import OSLog
import SwiftUI

private let log = Logger(subsystem: "dev.metube.app", category: "shareplay")

/// Watching one video together over FaceTime. Only the video's ID travels through SharePlay;
/// every device streams on its own and `AVPlayerPlaybackCoordinator` keeps play, pause and seeks in step.
struct WatchTogether: GroupActivity {
    static let activityIdentifier = "dev.metube.app.watch-together"

    let videoId: String
    let title: String
    let author: String?
    let channelId: String?

    init(_ video: VideoSummary) {
        videoId = video.id
        title = video.title
        author = video.author
        channelId = video.channelId
    }

    var summary: VideoSummary {
        VideoSummary(id: videoId, title: title, author: author, channelId: channelId, duration: nil,
                     thumbnail: thumbnailURL(for: videoId), views: nil, published: nil)
    }

    var metadata: GroupActivityMetadata {
        var metadata = GroupActivityMetadata()
        metadata.type = .watchTogether
        metadata.title = title
        metadata.subtitle = author
        metadata.fallbackURL = summary.watchURL  // friends without MeTube can still follow along
        metadata.supportsContinuationOnTV = true  // hand the session to Apple TV from an iPhone call
        return metadata
    }
}

#if !os(tvOS)
/// Lets the share sheet offer SharePlay (and start a FaceTime call) when no call is active.
extension WatchTogether: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        GroupActivityTransferRepresentation { $0 }
    }
}
#endif

/// The app's one SharePlay session: joins incoming sessions, asks the UI to open the shared video,
/// and coordinates whichever player is showing that video.
@MainActor @Observable
final class SharePlayModel {
    static let shared = SharePlayModel()

    private(set) var session: GroupSession<WatchTogether>?
    private(set) var participantCount = 0
    /// The video the group is watching; bumping `openRequests` tells RootView to navigate to it.
    private(set) var sharedVideo: VideoSummary?
    private(set) var openRequests = 0
    /// True while a FaceTime call is active, so activating starts SharePlay right away.
    private(set) var isEligible = false

    @ObservationIgnored private let groupState = GroupStateObserver()
    @ObservationIgnored private var subscriptions = Set<AnyCancellable>()
    @ObservationIgnored private var sessionSubscriptions = Set<AnyCancellable>()
    @ObservationIgnored private weak var player: AVPlayer?
    @ObservationIgnored private var playerVideoId: String?
    @ObservationIgnored private var coordinatorDelegate: CoordinatorDelegate?
    /// What the coordinator is attached to now, so it's set up once (setting it up again mid-playback
    /// resets the group's state and shows as a glitch).
    @ObservationIgnored private var coordinated: (player: ObjectIdentifier, session: ObjectIdentifier, videoId: String)?
    @ObservationIgnored private var joinTask: Task<Void, Never>?
    /// True from receiving a session until this device has joined it (its player is ready).
    private(set) var isJoining = false

    var isActive: Bool { session != nil }

    private init() {
        isEligible = groupState.isEligibleForGroupSession
        groupState.$isEligibleForGroupSession
            .receive(on: DispatchQueue.main)
            .sink { [weak self] eligible in self?.isEligible = eligible }
            .store(in: &subscriptions)
    }

    /// Run for the app's lifetime: every session another participant (or this device) starts lands here.
    func observeSessions() async {
        for await session in WatchTogether.sessions() {
            configure(session)
        }
    }

    /// Start watching `video` together, or switch the running session to it.
    func start(_ video: VideoSummary) async {
        TasteSignals.note(.watchedTogether, videoId: video.id, text: video.title)
        if let session {
            session.activity = WatchTogether(video)
            return
        }
        let activity = WatchTogether(video)
        switch await activity.prepareForActivation() {
        case .activationPreferred:
            do { _ = try await activity.activate() } catch {
                Log.sharePlay.error("activate failed: \(error.logged, privacy: .public)")
                AppState.front?.announce("SharePlay Couldn't Start", symbol: "shareplay.slash")
            }
        case .activationDisabled, .cancelled:
            break
        @unknown default:
            break
        }
    }

    func leave() {
        session?.leave()
    }

    /// Called by each PlaybackSession once its player exists.
    func register(player: AVPlayer, videoId: String) {
        self.player = player
        playerVideoId = videoId
        coordinateIfMatching()
    }

    func unregister(player: AVPlayer) {
        guard self.player === player else { return }
        self.player = nil
        playerVideoId = nil
        coordinated = nil
    }

    /// Whether a new player for `videoId` should hold off on resuming/playing and follow the group instead.
    func isWatching(_ videoId: String) -> Bool {
        session?.activity.videoId == videoId
    }

    private func configure(_ session: GroupSession<WatchTogether>) {
        // (From another person's device: only ever a video.)
        guard Incoming.isPlainId(session.activity.videoId) else { return session.leave() }
        sessionSubscriptions.removeAll()
        joinTask?.cancel()
        coordinated = nil
        self.session = session
        log.info("session received for \(session.activity.videoId)")

        session.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self, case .invalidated = state else { return }
                if self.session === session {
                    log.info("session invalidated")
                    self.joinTask?.cancel()
                    self.session = nil
                    self.participantCount = 0
                    self.sharedVideo = nil
                    self.isJoining = false
                    self.coordinated = nil
                }
            }
            .store(in: &sessionSubscriptions)

        session.$activeParticipants
            .receive(on: DispatchQueue.main)
            .sink { [weak self] participants in self?.participantCount = participants.count }
            .store(in: &sessionSubscriptions)

        session.$activity
            .receive(on: DispatchQueue.main)
            .sink { [weak self] activity in
                guard let self, Incoming.isPlainId(activity.videoId) else { return }
                if self.sharedVideo?.id != activity.videoId {
                    self.sharedVideo = activity.summary
                    self.openRequests += 1
                }
                self.coordinateIfMatching()
            }
            .store(in: &sessionSubscriptions)

        joinWhenReady(session)
    }

    /// Joins once this device's player for the video exists, is attached to the coordinator and has
    /// loaded. Apple's order is: coordinate, then join. Joining first (while the video page was still
    /// opening and loading) meant the group's current position and play state arrived before this device
    /// could use them, and it started out of step. Gives up waiting after 20 s and joins anyway.
    private func joinWhenReady(_ session: GroupSession<WatchTogether>) {
        isJoining = true
        joinTask = Task { [weak self] in
            let started = Date.now
            while let self, !Task.isCancelled, self.session === session {
                if self.isPlayerReady(for: session) { break }
                if Date.now.timeIntervalSince(started) > 20 { log.error("player not ready after 20 s; joining anyway"); break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard let self, !Task.isCancelled, self.session === session else { return }
            self.coordinateIfMatching()
            log.info("joining after \(Date.now.timeIntervalSince(started), format: .fixed(precision: 1)) s")
            session.join()
            self.isJoining = false
        }
    }

    private func isPlayerReady(for session: GroupSession<WatchTogether>) -> Bool {
        guard let player, playerVideoId == session.activity.videoId, let item = player.currentItem else { return false }
        return item.status == .readyToPlay
    }

    private func coordinateIfMatching() {
        guard let session, let player, playerVideoId == session.activity.videoId else { return }
        let key = (ObjectIdentifier(player), ObjectIdentifier(session), session.activity.videoId)
        if let coordinated, coordinated == key { return }
        coordinated = key
        let delegate = CoordinatorDelegate(videoId: session.activity.videoId)
        coordinatorDelegate = delegate
        player.playbackCoordinator.delegate = delegate
        player.playbackCoordinator.coordinateWithSession(session)
        log.info("coordinating \(session.activity.videoId)")
    }
}

/// Every device builds its own player item, so identify items by video ID rather than by URL.
private final class CoordinatorDelegate: NSObject, AVPlayerPlaybackCoordinatorDelegate {
    let videoId: String
    init(videoId: String) { self.videoId = videoId }

    func playbackCoordinator(_ coordinator: AVPlayerPlaybackCoordinator, identifierFor playerItem: AVPlayerItem) -> String {
        videoId
    }
}

/// Toolbar control on the watch page: start SharePlay, or show who's watching and leave.
struct SharePlayButton: View {
    let video: VideoSummary
    @State private var sharePlay = SharePlayModel.shared

    var body: some View {
        if sharePlay.isActive {
            Menu {
                Text(sharePlay.isJoining ? "Joining…"
                     : sharePlay.participantCount == 1 ? "Just you so far" : "\(sharePlay.participantCount) people watching")
                if !sharePlay.isWatching(video.id) {
                    Button("Watch This Together", systemImage: "play.rectangle.on.rectangle") {
                        Task { await sharePlay.start(video) }
                    }
                }
                Button("Leave SharePlay", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    sharePlay.leave()
                }
            } label: {
                Label("SharePlay", systemImage: "shareplay")
            }
            .tint(.green)
        } else if sharePlay.isEligible {
            Button { Task { await sharePlay.start(video) } } label: {
                Label("SharePlay", systemImage: "shareplay")
            }
        } else {
            #if os(tvOS)
            EmptyView()
            #else
            // Not in a call: the share sheet offers SharePlay and starts the FaceTime call for you.
            ShareLink(item: WatchTogether(video), preview: SharePreview("Watch “\(video.title)” together")) {
                Label("SharePlay", systemImage: "shareplay")
            }
            #endif
        }
    }
}
