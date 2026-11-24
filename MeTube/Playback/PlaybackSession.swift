import AVKit
import SwiftData
import SwiftUI

/// Owns the player for one watch page: resume position, quality cap, per-channel speed, chapters
/// and SponsorBlock skipping. Observable so the watch page and menus can follow along.
@MainActor @Observable
final class PlaybackSession {
    /// The session on screen, for menu-bar commands and keyboard shortcuts.
    private(set) static var current: PlaybackSession?

    let player: AVPlayer
    let videoId: String
    let channelId: String?

    private(set) var time: Double = 0
    private(set) var isPlaying = false
    private(set) var chapters: [Chapter] = []
    private(set) var quality: VideoQuality
    private(set) var speed: Double
    private(set) var skipSegments: [SponsorBlock.Segment] = []
    /// The segment just skipped; shown as "Skipped Sponsor · Undo" for a few seconds.
    private(set) var lastSkip: SponsorBlock.Segment?

    @ObservationIgnored private let source: HLSSource  // keeps the resource-loader delegate alive
    @ObservationIgnored private let record: WatchRecord
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let details: VideoDetails
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastSaved: Double = 0
    @ObservationIgnored private var skipped: Set<String> = []
    @ObservationIgnored private var clearSkipTask: Task<Void, Never>?
    #if os(tvOS)
    @ObservationIgnored private weak var controller: AVPlayerViewController?
    @ObservationIgnored private var shownChapterStart: Double?
    #endif

    static let speeds = PlaybackPreferences.speeds.map { AVPlaybackSpeed(rate: Float($0), localizedName: formatSpeed($0)) }

    init(source: HLSSource, details: VideoDetails, context: ModelContext, autoplay: Bool) {
        self.source = source
        self.context = context
        self.details = details
        videoId = details.id
        channelId = details.channelId
        let quality = PlaybackPreferences.quality
        let speed = details.channelId.flatMap { context.channelSettings(for: $0)?.speed } ?? PlaybackPreferences.defaultSpeed
        self.quality = quality
        self.speed = speed

        let item = source.makePlayerItem()
        item.preferredMaximumResolution = quality.maximumResolution
        let player = AVPlayer(playerItem: item)
        player.defaultRate = Float(speed)
        self.player = player

        let record = context.watchRecord(for: details.id) ?? {
            let new = WatchRecord(videoId: details.id, title: details.title, author: details.author,
                                  channelId: details.channelId, lengthSeconds: details.lengthSeconds)
            context.insert(new)
            return new
        }()
        record.lastWatched = .now
        record.title = details.title
        record.lengthSeconds = details.lengthSeconds ?? record.lengthSeconds
        self.record = record
        try? context.save()

        // In a SharePlay session for this video the group decides position and play state.
        let followsGroup = SharePlayModel.shared.isWatching(details.id)

        // Resume automatically, without asking (HIG: Playing video), unless it was nearly finished.
        if !followsGroup, let length = details.lengthSeconds, record.position > 5, record.position < Double(length) - 15 {
            player.seek(to: CMTime(seconds: record.position, preferredTimescale: 600))
            time = record.position
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        // The system speed menus (and SharePlay) change the rate directly; remember the choice per channel.
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            let rate = Double(player.rate)
            Task { @MainActor in self?.rateChanged(rate) }
        }
        setInfo(description: details.description)
        if autoplay && !followsGroup { player.play() }
        SharePlayModel.shared.register(player: player, videoId: details.id)
        PlaybackSession.current = self
        Task { await loadSkipSegments() }
        #if DEBUG
        DemoLaunch.exerciseSeeking(player)
        #endif
    }

    // MARK: Playback

    var currentPosition: Double {
        let t = player.currentTime().seconds
        return t.isFinite ? t : record.position
    }

    var duration: Double? {
        let d = player.currentItem?.duration.seconds ?? .nan
        return d.isFinite && d > 0 ? d : details.lengthSeconds.map(Double.init)
    }

    func resume() { player.play() }

    func restart() {
        player.seek(to: .zero)
        player.play()
    }

    func togglePlayPause() {
        if player.rate == 0 { player.play() } else { pause() }
    }

    func pause() {
        savePosition(currentPosition, force: true)
        player.pause()
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, (duration ?? seconds) - 1))
        time = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(by delta: Double) { seek(to: currentPosition + delta) }

    func stop() {
        savePosition(currentPosition, force: true)
        SharePlayModel.shared.unregister(player: player)
        // Leaving the page shouldn't pause everyone in SharePlay: detach the item before stopping.
        if SharePlayModel.shared.isWatching(details.id) { player.replaceCurrentItem(with: nil) }
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        rateObservation = nil
        if PlaybackSession.current === self { PlaybackSession.current = nil }
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        time = seconds
        isPlaying = player.rate != 0
        savePosition(seconds, force: false)
        skipSponsorSegmentIfNeeded(at: seconds)
        #if os(tvOS)
        // Keep the checkmark in the Chapters menu on the chapter that's playing.
        if currentChapter?.start != shownChapterStart {
            shownChapterStart = currentChapter?.start
            refreshTVControls()
        }
        #endif
    }

    private func savePosition(_ seconds: Double, force: Bool) {
        guard seconds.isFinite, seconds > 0, force || abs(seconds - lastSaved) >= 5 else { return }
        lastSaved = seconds
        record.position = seconds
        record.lastWatched = .now
        try? context.save()
    }

    // MARK: Quality and speed

    func setQuality(_ quality: VideoQuality) {
        self.quality = quality
        player.currentItem?.preferredMaximumResolution = quality.maximumResolution
        refreshTVControls()
    }

    func setSpeed(_ speed: Double) {
        self.speed = speed
        player.defaultRate = Float(speed)
        if player.rate != 0 { player.rate = Float(speed) }
        if let channelId { context.setSpeed(speed, forChannel: channelId) }
        refreshTVControls()
    }

    func changeSpeed(by steps: Int) {
        let list = PlaybackPreferences.speeds
        let index = list.firstIndex { $0 >= speed - 0.01 } ?? list.firstIndex(of: 1)!
        setSpeed(list[max(0, min(list.count - 1, index + steps))])
    }

    private func rateChanged(_ rate: Double) {
        isPlaying = rate != 0
        guard rate > 0, abs(rate - speed) > 0.01 else { return }
        speed = rate
        player.defaultRate = Float(rate)
        if let channelId { context.setSpeed(rate, forChannel: channelId) }
        refreshTVControls()
    }

    // MARK: Chapters

    func setChapters(_ chapters: [Chapter]) {
        self.chapters = chapters
        refreshTVControls()
    }

    var currentChapter: Chapter? { chapters.last { $0.start <= time + 0.5 } }

    func nextChapter() {
        if let next = chapters.first(where: { $0.start > time + 1 }) { seek(to: next.start) }
    }

    /// Back to the start of this chapter, or the previous one if it only just began (like a CD player).
    func previousChapter() {
        guard let current = currentChapter, let index = chapters.firstIndex(of: current) else { return }
        if time - current.start > 3 || index == 0 { seek(to: current.start) } else { seek(to: chapters[index - 1].start) }
    }

    // MARK: SponsorBlock

    private func loadSkipSegments() async {
        let segments = await SponsorBlock.segments(for: details.id, categories: PlaybackPreferences.skippedCategories)
        skipSegments = segments
        // Starting inside a segment because of resume: treat it as already decided.
        for segment in segments where record.position > segment.start && record.position < segment.end { skipped.insert(segment.id) }
    }

    private func skipSponsorSegmentIfNeeded(at seconds: Double) {
        guard player.rate != 0,
              let segment = skipSegments.first(where: { !skipped.contains($0.id) && seconds >= $0.start && seconds < $0.end - 0.5 })
        else { return }
        skipped.insert(segment.id)
        seek(to: segment.end)
        lastSkip = segment
        refreshTVControls()
        clearSkipTask?.cancel()
        clearSkipTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.lastSkip = nil
            self?.refreshTVControls()
        }
    }

    /// Go back to the start of the segment just skipped; it won't be skipped again.
    func undoSkip() {
        guard let segment = lastSkip else { return }
        lastSkip = nil
        seek(to: segment.start)
        refreshTVControls()
    }

    // MARK: Now Playing info

    /// Title and description for the system player's info panel (tvOS/iOS).
    func setInfo(description: String?) {
        #if os(tvOS) || os(iOS)
        func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = id
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item
        }
        var items = [item(.commonIdentifierTitle, details.title)]
        if let description, !description.isEmpty { items.append(item(.commonIdentifierDescription, description)) }
        player.currentItem?.externalMetadata = items
        #endif
    }

    // MARK: Apple TV transport bar

    #if os(tvOS)
    /// Quality and chapter menus live in the player's transport bar; "Undo Skip" is a contextual action.
    func attach(_ controller: AVPlayerViewController) {
        self.controller = controller
        controller.speeds = Self.speeds
        refreshTVControls()
    }

    private func refreshTVControls() {
        guard let controller else { return }
        var items: [UIMenuElement] = []
        let qualityActions = VideoQuality.allCases.map { option in
            UIAction(title: option.label, state: option == quality ? .on : .off) { [weak self] _ in self?.setQuality(option) }
        }
        items.append(UIMenu(title: "Quality", image: UIImage(systemName: "sparkles.tv"), options: .singleSelection, children: qualityActions))
        if !chapters.isEmpty {
            let current = currentChapter
            let chapterActions = chapters.map { chapter in
                UIAction(title: chapter.title, subtitle: formatDuration(Int(chapter.start)),
                         state: chapter == current ? .on : .off) { [weak self] _ in self?.seek(to: chapter.start) }
            }
            items.append(UIMenu(title: "Chapters", image: UIImage(systemName: "list.bullet"), children: chapterActions))
        }
        controller.transportBarCustomMenuItems = items
        if let skip = lastSkip {
            controller.contextualActions = [UIAction(title: "Undo Skip \(skip.category.label)", image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in
                self?.undoSkip()
            }]
        } else {
            controller.contextualActions = []
        }
    }
    #else
    private func refreshTVControls() {}
    #endif
}
