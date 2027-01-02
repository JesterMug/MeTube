import AVFoundation
import Combine
import CoreTransferable
import GroupActivities
import ImageIO
import OSLog
import SwiftUI
import UniformTypeIdentifiers
// (GroupActivities has its sharing sheet only beside these.)
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private let log = Logger(subsystem: "dev.metube.app", category: "shareplay")

/// Watching one video together over FaceTime. Only the video's ID travels through SharePlay;
/// every device streams on its own and `AVPlayerPlaybackCoordinator` keeps play, pause and seeks in step (for YouTube's
/// player, `EmbeddedTogether`). Whatever video anyone goes to, everyone goes to (`GroupTurns`).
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
/// A video as the share sheet has it: its link, and what SharePlay starts from there. (The system puts SharePlay on
/// every sheet of an app that has it. Given the link alone it began with nothing to watch, and asked for content.)
struct SharedVideo: Transferable {
    let video: VideoSummary

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.video.watchURL)
        GroupActivityTransferRepresentation { WatchTogether($0.video) }
    }
}

/// The video's picture, for the top of the share sheet.
private struct SharedPicture: Transferable {
    let video: VideoSummary

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { shared in
            guard let url = URL(string: shared.video.thumbnail ?? thumbnailURL(for: shared.video.id)),
                  let image = await ImageCache.shared.image(for: url, maxPixels: 480) else { throw CocoaError(.fileNoSuchFile) }
            let data = NSMutableData()
            guard let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(file, image, nil)
            guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
            return data as Data
        }
    }
}

/// Share, for a video.
struct VideoShareLink<Label: View>: View {
    let video: VideoSummary
    @ViewBuilder let label: Label

    var body: some View {
        ShareLink(item: SharedVideo(video: video), preview: SharePreview(video.title, image: SharedPicture(video: video))) { label }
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
    /// Every player the group has hold of: the one playing, and the one before it until it's stopped.
    @ObservationIgnored private let following = NSHashTable<AVPlayer>.weakObjects()
    @ObservationIgnored private var joinTask: Task<Void, Never>?
    #if !os(tvOS)
    /// YouTube's player, when that's what has the video.
    @ObservationIgnored private weak var embedded: EmbeddedPlayback?
    #endif
    /// Whose videos the group goes through, and what comes next in them.
    private var turns: GroupTurns?
    @ObservationIgnored private var messenger: GroupSessionMessenger?
    @ObservationIgnored private var hearing: Task<Void, Never>?
    /// What was last told the others, so it's only said again when it changes (or someone new needs to hear it).
    @ObservationIgnored private var told: (videoId: String, next: VideoSummary?)?
    /// Opened here for everyone, and not played yet: this device starts it, where the others join it.
    @ObservationIgnored private var beginning: String?
    /// True from receiving a session until this device has joined it (its player is ready).
    private(set) var isJoining = false
    /// The system is asking who to watch with, or starting the session.
    private(set) var isStarting = false

    var isActive: Bool {
        #if DEBUG
        if pretends { return true }
        #endif
        return session != nil
    }
    #if DEBUG
    /// `--demo-shareplay`: as if two people were watching, to see how it looks without a call.
    private var pretends = CommandLine.arguments.contains("--demo-shareplay")
    #endif
    /// Who's there, in a few words.
    var company: String {
        isJoining ? "Joining…" : participantCount <= 1 ? "Just you so far" : "\(participantCount) people watching"
    }

    private init() {
        #if DEBUG
        if pretends { participantCount = 2 }
        #endif
        isEligible = groupState.isEligibleForGroupSession
        groupState.$isEligibleForGroupSession
            .receive(on: DispatchQueue.main)
            .sink { [weak self] eligible in
                self?.isEligible = eligible
                self?.refreshTVBar()
            }
            .store(in: &subscriptions)
    }

    /// Run for the app's lifetime: every session another participant (or this device) starts lands here.
    func observeSessions() async {
        for await session in WatchTogether.sessions() {
            configure(session)
        }
    }

    /// Starts watching `video` together, or switches the running session to it. In a call it starts at once. Otherwise
    /// the system asks who to call, and starts it with them. Returns what to say if it couldn't.
    func start(_ video: VideoSummary) async -> String? {
        let activity = WatchTogether(video)
        if session != nil {
            share(video)
            return nil
        }
        #if !os(tvOS)
        // (Asked already. Judged by the sheet itself: one that went without an answer mustn't leave the button dead.)
        guard !SharePlayInvitation.isUp else { return nil }
        #endif
        isStarting = true
        defer { isStarting = false }
        do {
            if groupState.isEligibleForGroupSession {
                guard try await activity.activate() else { return nil }
            } else {
                #if os(tvOS)
                return "Start a FaceTime call first"
                #else
                let asked = Date.now
                guard try await SharePlayInvitation.present(activity) else {
                    // (Gone before anyone could have closed it: the system has no FaceTime to start it with.)
                    return Date.now.timeIntervalSince(asked) < 1 ? "SharePlay Isn't Available" : nil
                }
                #endif
            }
            TasteSignals.note(.watchedTogether, videoId: video.id, text: video.title)
            return nil
        } catch {
            Log.sharePlay.error("start failed: \(error.logged, privacy: .public)")
            return "SharePlay Couldn't Start"
        }
    }

    func leave() {
        #if DEBUG
        pretends = false
        #endif
        session?.leave()
    }

    /// Apple TV: SharePlay is in the player's bar during a call, and while watching together.
    private func refreshTVBar() {
        #if os(tvOS)
        PlaybackSession.current?.refreshTVControls()
        #endif
    }

    /// Called by each PlaybackSession once its player exists.
    func register(player: AVPlayer, videoId: String) {
        self.player = player
        playerVideoId = videoId
        coordinateIfMatching()
        cameBack(to: videoId)
    }

    /// `hasPlayed`: it got going, so a player made for the same video after it joins the others where they are.
    /// True if it was one the group follows: it has to let go of its video before it's stopped, or it stops for everyone.
    @discardableResult
    func unregister(player: AVPlayer, hasPlayed: Bool) -> Bool {
        // (The next video's player can have taken its place here already.)
        let wasCoordinated = session != nil && following.contains(player)
        following.remove(player)
        guard self.player === player else { return wasCoordinated }
        if hasPlayed, beginning == playerVideoId { beginning = nil }
        self.player = nil
        playerVideoId = nil
        coordinated = nil
        return wasCoordinated
    }

    #if !os(tvOS)
    /// YouTube's player answers: it can be kept in step from here on.
    func register(embedded: EmbeddedPlayback) {
        self.embedded = embedded
        coordinateIfMatching()
        cameBack(to: embedded.videoId)
    }

    func unregister(embedded: EmbeddedPlayback) {
        guard self.embedded === embedded else { return }
        if beginning == embedded.videoId, embedded.position > embedded.start + 1 { beginning = nil }
        self.embedded = nil
    }
    #endif

    /// Whether `videoId` is what the group is watching: a new player for it follows the group.
    func isWatching(_ videoId: String) -> Bool {
        #if DEBUG
        if pretends { return sharedVideo?.id == videoId }
        #endif
        return session?.activity.videoId == videoId
    }

    /// Whether a new player for `videoId` starts where the others are. (Not if it was opened here for them, or nobody else
    /// has come yet: then it's taken up as usual.)
    func joins(_ videoId: String) -> Bool {
        guard isWatching(videoId), !begins(videoId) else { return false }
        return isJoining || (turns?.present.count ?? 0) > 1
    }

    /// The video was closed here, with SharePlay still on: someone else says what comes after it.
    func steppedAway(from videoId: String) {
        guard isWatching(videoId), turns?.isAway == false else { return }
        turns?.isHere(false)
        tellWhetherHere()
    }

    private func cameBack(to videoId: String) {
        guard isWatching(videoId), turns?.isAway == true else { return }
        turns?.isHere(true)
        tellWhetherHere()
        tellNext(again: true)
    }

    private func tellWhetherHere() {
        guard let messenger, let turns, turns.present.count > 1 else { return }
        var message = GroupLead(videoId: turns.videoId, next: nil)
        message.isHere = !turns.isAway
        messenger.send(message) { @Sendable error in
            if let error { log.error("couldn't say who's here: \(error.logged, privacy: .public)") }
        }
    }

    /// What comes next here may have changed (Apple TV's pages say so).
    func nextChanged() { if session != nil { tellNext() } }

    // MARK: From video to video

    /// Opened here for everyone: this device's player starts it, from where it was left.
    func begins(_ videoId: String) -> Bool { beginning == videoId && isWatching(videoId) }

    /// A video is about to play on this device: the group goes to it too. Nothing if it's there already.
    func opened(_ video: VideoSummary) {
        #if DEBUG
        if pretends { return sharedVideo = video }
        #endif
        guard let session, !isJoining, session.activity.videoId != video.id, Incoming.isPlainId(video.id) else { return }
        beginning = video.id
        share(video)
    }

    private func share(_ video: VideoSummary) {
        guard let session, session.activity.videoId != video.id, Incoming.isPlainId(video.id) else { return }
        log.info("taking the group to \(video.id)")
        turns?.opens(video.id)
        sharedVideo = video
        session.activity = WatchTogether(video)
        letGoOfOthers()
        tellNext(again: true)
    }

    /// Someone else went to another video: it takes the last one's place, wherever that's showing.
    private func follow(_ video: VideoSummary, from last: String?) {
        #if !os(tvOS)
        // (With the app in the background there's no page to do it, and the next one still has to play.)
        if let model = NowPlaying.shared.model {
            if model.summary.id == video.id { return }
            if let last, model.summary.id == last { return NowPlaying.shared.play(video) }
        }
        #endif
        openRequests += 1
    }

    #if DEBUG
    /// `--demo-shareplay-moves <video>`: as if someone else watching together went to it.
    func pretendMove(to id: String) {
        let last = Self.videoHere
        let video = VideoSummary(id: id, title: "", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)
        sharedVideo = video
        follow(video, from: last)
    }
    private static var videoHere: String? {
        #if os(tvOS)
        PlaybackSession.current?.videoId
        #else
        NowPlaying.shared.model?.summary.id
        #endif
    }
    #endif

    /// Whether what comes after `videoId` is someone else's to say: nothing starts by itself here.
    func waitsForLead(after videoId: String) -> Bool { isWatching(videoId) && turns?.leads == false }

    /// What the one leading the group has after `videoId`. Nil when it's this device that leads.
    func nextInGroup(after videoId: String) -> VideoSummary? { isWatching(videoId) ? turns?.next : nil }

    /// Tells the others what comes next here, now and whenever it changes, while this device leads.
    private func tellNext(again: Bool = false) {
        if again { told = nil }
        guard let session, let messenger, let turns, turns.leads, !isJoining else { return }
        let videoId = session.activity.videoId
        // (Each look replaces the one before.)
        looks += 1
        let look = looks
        let next = withObservationTracking { Self.comesNext(after: videoId) } onChange: {
            Task { @MainActor in if SharePlayModel.shared.looks == look { SharePlayModel.shared.tellNext() } }
        }
        if let told, told.videoId == videoId, told.next?.id == next?.id { return }
        told = (videoId, next)
        // (Nobody to tell. Whoever comes is told as they do.)
        guard turns.present.count > 1 else { return }
        messenger.send(GroupLead(videoId: videoId, next: next)) { @Sendable error in
            if let error { log.error("couldn't say what's next: \(error.logged, privacy: .public)") }
        }
    }

    @ObservationIgnored private var looks = 0

    private static func comesNext(after videoId: String) -> VideoSummary? {
        #if os(tvOS)
        guard let session = PlaybackSession.current, session.videoId == videoId else { return nil }
        return session.nextVideos.first
        #else
        guard let model = NowPlaying.shared.model, model.summary.id == videoId else { return nil }
        return model.upNext
        #endif
    }

    /// The video before this one is its own player's business again.
    private func letGoOfOthers() {
        #if !os(tvOS)
        if let embedded, !isWatching(embedded.videoId) { embedded.leaveGroup() }
        #endif
    }

    private func configure(_ session: GroupSession<WatchTogether>) {
        // (From another person's device: only ever a video.)
        guard Incoming.isPlainId(session.activity.videoId) else { return session.leave() }
        sessionSubscriptions.removeAll()
        joinTask?.cancel()
        coordinated = nil
        #if !os(tvOS)
        embedded?.leaveGroup()
        #endif
        beginning = nil
        self.session = session
        turns = GroupTurns(me: session.localParticipant.id, videoId: session.activity.videoId, isMine: session.isLocallyInitiated)
        told = nil
        let messenger = GroupSessionMessenger(session: session)
        self.messenger = messenger
        hearing?.cancel()
        hearing = Task { [weak self] in
            for await (lead, context) in messenger.messages(of: GroupLead.self) {
                guard let self, self.session === session else { return }
                self.turns?.heard(lead, from: context.source.id)
                // (It can be this device's turn now.)
                self.tellNext()
            }
        }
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
                    self.turns = nil
                    self.messenger = nil
                    self.hearing?.cancel()
                    self.told = nil
                    self.beginning = nil
                    #if !os(tvOS)
                    self.embedded?.leaveGroup()
                    #endif
                    self.refreshTVBar()
                }
            }
            .store(in: &sessionSubscriptions)

        session.$activeParticipants
            .receive(on: DispatchQueue.main)
            .sink { [weak self] participants in
                self?.participantCount = participants.count
                self?.turns?.present = Set(participants.map(\.id))
                self?.tellNext(again: true)
                if self?.turns?.isAway == true { self?.tellWhetherHere() }
                self?.refreshTVBar()
            }
            .store(in: &sessionSubscriptions)

        session.$activity
            .receive(on: DispatchQueue.main)
            .sink { [weak self] activity in
                // (Only the latest: two can choose at once, and each is told of both.)
                guard let self, Incoming.isPlainId(activity.videoId), self.session === session, session.activity.videoId == activity.videoId else { return }
                let last = self.sharedVideo?.id
                if last != activity.videoId {
                    self.turns?.moved(to: activity.videoId, isMyNext: self.told?.next?.id == activity.videoId)
                    self.beginning = nil
                    self.sharedVideo = activity.summary
                    self.letGoOfOthers()
                    self.follow(activity.summary, from: last)
                    self.tellNext(again: true)
                }
                self.coordinateIfMatching()
                self.refreshTVBar()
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
            self.tellNext(again: true)
            self.refreshTVBar()
        }
    }

    private func isPlayerReady(for session: GroupSession<WatchTogether>) -> Bool {
        #if !os(tvOS)
        if let embedded, embedded.videoId == session.activity.videoId, embedded.isReady { return true }
        #endif
        guard let player, playerVideoId == session.activity.videoId, let item = player.currentItem else { return false }
        return item.status == .readyToPlay
    }

    private func coordinateIfMatching() {
        #if !os(tvOS)
        if let session, let embedded, embedded.videoId == session.activity.videoId, embedded.isReady, embedded.together == nil {
            embedded.join(session)
            log.info("coordinating \(session.activity.videoId) in YouTube's player")
        }
        #endif
        guard let session, let player, playerVideoId == session.activity.videoId else { return }
        let key = (ObjectIdentifier(player), ObjectIdentifier(session), session.activity.videoId)
        if let coordinated, coordinated == key { return }
        coordinated = key
        let delegate = CoordinatorDelegate(videoId: session.activity.videoId)
        coordinatorDelegate = delegate
        player.playbackCoordinator.delegate = delegate
        player.playbackCoordinator.coordinateWithSession(session)
        following.add(player)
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

#if !os(tvOS)
/// The system's sheet for choosing who to watch with. It starts the FaceTime call, with the video ready in it.
@MainActor
private enum SharePlayInvitation {
    private static weak var sheet: GroupActivitySharingController?
    static var isUp: Bool { sheet?.presentingViewController != nil }

    /// False if it was closed without choosing anyone.
    static func present(_ activity: WatchTogether) async throws -> Bool {
        let controller = try GroupActivitySharingController(activity)
        sheet = controller
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController else { throw CocoaError(.featureUnsupported) }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        top.present(controller, animated: true)
        #else
        guard let top = WindowControl.keyWindow?.contentViewController else { throw CocoaError(.featureUnsupported) }
        top.presentAsSheet(controller)
        #endif
        return await controller.result == .success
    }
}

/// SharePlay among the player's controls. It starts the video playing for everyone. While watching together it's green,
/// and opens who's there and the way out.
struct SharePlayButton: View {
    let video: VideoSummary
    /// The panel is open: the controls stay up for it.
    @Binding var isOpen: Bool
    var size: CGFloat = 18
    /// Says what couldn't be done.
    var say: (String) -> Void = { AppState.front?.announce($0, symbol: "shareplay.slash") }
    private let sharePlay = SharePlayModel.shared

    var body: some View {
        Button {
            if sharePlay.isActive { isOpen.toggle() } else { start() }
        } label: {
            Image(systemName: "shareplay")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(sharePlay.isActive ? Color.green : .white)
                .symbolEffect(.pulse, isActive: sharePlay.isJoining || sharePlay.isStarting)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .accessibilityLabel("SharePlay")
        .accessibilityValue(sharePlay.isActive ? sharePlay.company : "")
        .accessibilityHint(sharePlay.isActive ? "" : "Watch this video with others in FaceTime")
        .help(sharePlay.isActive ? "SharePlay, \(sharePlay.company)" : "Watch together with SharePlay")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { panel.presentationCompactAdaptation(.popover) }
        // (Ended from FaceTime, or by the last one out.)
        .onChange(of: sharePlay.isActive) { _, active in if !active { isOpen = false } }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "shareplay").foregroundStyle(.green).frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text("SharePlay").font(.headline)
                    Text(sharePlay.company).font(.subheadline).foregroundStyle(.muted)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .accessibilityElement(children: .combine)
            Divider().padding(.horizontal, 10)
            if !sharePlay.isWatching(video.id) {
                row("Watch This Together", "play.rectangle.on.rectangle") { start() }
            }
            row("Leave SharePlay", "rectangle.portrait.and.arrow.right", role: .destructive) { sharePlay.leave() }
        }
        .padding(8)
        .frame(width: 250)
    }

    private func row(_ title: String, _ symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role) { isOpen = false; action() } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 24)
                Text(title)
                Spacer(minLength: 0)
            }
            .foregroundStyle(role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    private func start() {
        Task { if let trouble = await sharePlay.start(video) { say(trouble) } }
    }
}
#endif
