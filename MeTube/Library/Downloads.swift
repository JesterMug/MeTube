#if !os(tvOS)
import AVFoundation
import Foundation
import Observation

/// A video's licence, read from its watch page. Any video can be downloaded; a Creative Commons one is
/// credited as such in the Downloads list.
enum VideoLicense: Equatable, Sendable {
    /// The licence as YouTube words it: "Creative Commons Attribution license (reuse allowed)".
    case creativeCommons(String)
    /// The standard YouTube licence: streaming only.
    case standard
    /// The video's page couldn't be read (offline, or YouTube changed it).
    case unknown

    @MainActor private static var cache: [String: VideoLicense] = [:]

    @MainActor static func cached(_ id: String) -> VideoLicense? { cache[id] }

    /// Reads the "License" row from the video's watch page (about 300 KB), once per video.
    @MainActor static func fetch(_ id: String) async -> VideoLicense {
        if let known = cache[id] { return known }
        guard var components = URLComponents(string: "https://www.youtube.com/watch") else { return .unknown }
        components.queryItems = [URLQueryItem(name: "v", value: id), URLQueryItem(name: "hl", value: "en")]
        guard let address = components.url else { return .unknown }
        var request = URLRequest(url: address)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("CONSENT=YES+1; SOCS=CAI", forHTTPHeaderField: "Cookie")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await PrivateNetwork.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return .unknown }
        let page = String(decoding: data, as: UTF8.self)
        // The page must have loaded as a real watch page, or "no licence row" would wrongly mean Standard.
        guard page.contains("ytInitialData") else { return .unknown }
        let pattern = #""text":"License"\}\]\},"contents":\[\{"runs":\[\{"text":"([^"]+)""#
        let result: VideoLicense
        if let range = page.range(of: pattern, options: .regularExpression),
           let text = page[range].split(separator: "\"").last.map(String.init),
           text.localizedCaseInsensitiveContains("Creative Commons") {
            result = .creativeCommons(text)
        } else {
            result = .standard
        }
        cache[id] = result
        return result
    }
}

/// Videos saved for offline watching (Mac, iPhone, iPad). Each download is Apple's HLS offline
/// package (`AVAssetDownloadTask`), so it downloads in the background, survives the app quitting,
/// and plays through the same player with no network. Downloads stay on the device that made them.
///
/// Alongside the package, MeTube keeps what the watch page needs offline: the video's details and
/// extras (title, description, chapters), its caption tracks, its thumbnail and its top comments.
/// Each is shown only when the live one can't be loaded.
@MainActor @Observable
final class DownloadManager: NSObject {
    static let shared = DownloadManager()

    /// `queued`: part of a list being downloaded, waiting for its turn (one at a time, from the top).
    enum State: String, Codable { case queued, preparing, downloading, paused, finished, failed }

    struct Item: Codable, Identifiable {
        let summary: VideoSummary
        /// The quality chosen: the best available at or below this height.
        let height: Int
        var state: State
        var progress: Double = 0
        var bytes: Int64 = 0
        var addedAt: Date = .now
        /// The offline package, relative to the home folder when it lives there (iOS moves containers).
        var packagePath: String?
        var details: VideoDetails?
        var extras: WatchExtras?
        var error: String?
        /// The licence it was downloaded under (shown as credit).
        var license: String?
        /// The playlist it was downloaded with ("Download All"), if it was.
        var group: String?
        /// Made smaller (see `DownloadShrinker`), or looked at and kept as it is.
        var shrinkTried: Bool?
        /// How much space that saved.
        var saved: Int64?
        var id: String { summary.id }
        /// Only the sound was downloaded.
        var isAudio: Bool { height == DownloadManager.audio }
        /// "1080p", or "Audio".
        var qualityLabel: String { isAudio ? "Audio" : "\(height)p" }
        /// A song: only its sound was kept, YouTube files it under Music, or its title and channel say so.
        @MainActor var isMusic: Bool {
            if isAudio { return true }
            if let category = extras?.category { return category == "Music" }
            let signs = SongSigns(title: summary.title, channel: summary.author ?? details?.author, length: details?.lengthSeconds, duration: summary.duration)
            if let known = SongSigns.judged[id], known.signs == signs { return known.isSong }
            let isSong = WatchKind.looksLikeSong(WatchKind.Viewing(videoId: id, title: signs.title, channelId: summary.channelId, channelName: signs.channel,
                                                                   length: signs.length ?? signs.duration.flatMap(parseDuration), tagged: nil))
            SongSigns.judged[id] = (signs, isSong)
            return isSong
        }
    }

    /// What a download is judged a song by. The Downloads page asks this of every one each time it's drawn, several times
    /// a second during a download, so each is judged once and again only when one of these changes.
    private struct SongSigns: Equatable {
        let title: String
        let channel: String?
        let length: Int?
        let duration: String?
        @MainActor static var judged: [String: (signs: SongSigns, isSong: Bool)] = [:]
    }

    /// The choices offered when downloading, best first.
    static let heights = [1080, 720, 480, 360]
    /// The "height" that means sound alone, at the best quality there is (for music, talks, podcasts).
    nonisolated static let audio = 0
    /// How often each download has been started again by itself after YouTube refused it.
    @ObservationIgnored private var retried: [String: Int] = [:]
    /// Tries after the first, each with a fresh link and a little later than the last.
    private static let retries = 2

    /// Newest first.
    private(set) var items: [Item] = [] {
        didSet { updateMarks() }
    }

    /// What one video's corner mark shows. Each card follows its own: following the list, every card on the
    /// page was drawn again with each step of a download, several times a second.
    @MainActor @Observable
    final class Mark {
        fileprivate(set) var state: State?
        fileprivate(set) var progress = 0.0
    }
    @ObservationIgnored private var marks: [String: Mark] = [:]
    /// The same list, for a card to be told its state without following the rest.
    @ObservationIgnored private var states: [String: (state: State, progress: Double)] = [:]

    func mark(for id: String) -> Mark {
        if let mark = marks[id] { return mark }
        let mark = Mark()
        if let now = states[id] { (mark.state, mark.progress) = (now.state, now.progress) }
        marks[id] = mark
        return mark
    }

    private func updateMarks() {
        let before = states
        states = Dictionary(items.map { ($0.id, ($0.state, $0.progress)) }, uniquingKeysWith: { first, _ in first })
        for id in Set(before.keys).union(states.keys) {
            guard let mark = marks[id] else { continue }
            let now = states[id]
            if mark.state != now?.state { mark.state = now?.state }
            // (To the hundredth: the ring is twelve points across.)
            let progress = ((now?.progress ?? 0) * 100).rounded() / 100
            if mark.progress != progress { mark.progress = progress }
        }
    }
    /// Auto-tidy: delete a download once it has been watched to the end.
    var autoTidy: Bool = UserDefaults.standard.bool(forKey: "downloads.autoTidy") {
        didSet { UserDefaults.standard.set(autoTidy, forKey: "downloads.autoTidy") }
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    var finishedCount: Int { items.filter { $0.state == .finished }.count }
    var activeCount: Int { items.filter { $0.state == .downloading || $0.state == .preparing || $0.state == .queued }.count }

    @ObservationIgnored private var session: AVAssetDownloadURLSession!
    @ObservationIgnored private var tasks: [String: AVAssetDownloadTask] = [:]
    /// The preparing under way for each video. Cancelling or pausing takes it away, and starting again
    /// replaces it: whatever an earlier one was still waiting for then comes to nothing.
    @ObservationIgnored private var attempts: [String: UUID] = [:]
    /// iOS: the system's "background session finished" handler, called once our events are delivered.
    @ObservationIgnored var backgroundCompletion: (() -> Void)?

    private override init() {
        super.init()
        load()
        let config = URLSessionConfiguration.background(withIdentifier: "dev.metube.downloads")
        config.sessionSendsLaunchEvents = true
        session = AVAssetDownloadURLSession(configuration: config, assetDownloadDelegate: self, delegateQueue: .main)
        // Pick up downloads still running from a previous launch.
        // (Called back on whatever thread it likes.)
        session.getAllTasks { [weak self] found in
            let tasks = UncheckedTasks(found)
            Task { @MainActor in
                guard let self else { return }
                for case let task as AVAssetDownloadTask in tasks.all {
                    guard let id = task.taskDescription, let item = self.item(id) else { task.cancel(); continue }
                    // (Over already, and only its ending still to be told, or told just now: not one to wait for.)
                    guard item.state != .finished, task.state == .running || task.state == .suspended else { continue }
                    self.tasks[id] = task
                    self.update(id) { $0.state = task.state == .suspended ? .paused : .downloading }
                }
                // Anything that was "downloading" with no task left was lost (e.g. the system cleared it).
                for item in self.items where (item.state == .downloading || item.state == .preparing) && self.tasks[item.id] == nil && self.attempts[item.id] == nil {
                    self.update(item.id) { $0.state = .failed; $0.error = "The download was interrupted." }
                }
                Task { await self.tidyWatched() }
                self.startNextQueued()
                self.keepMissingPictures()
                #if DEBUG
                // `--demo-download <id>`: downloads it at 360p.
                if let id = DemoLaunch.value("--demo-download"), self.item(id) == nil {
                    self.download(VideoSummary(id: id, title: id, author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil), height: 360)
                }
                #endif
                #if os(iOS)
                // A Live Activity left from before this launch catches up with what happened meanwhile.
                DownloadActivity.shared.update(self.items)
                #if DEBUG
                DownloadActivity.shared.playDemo()
                #endif
                #endif
            }
        }
    }

    private struct UncheckedTasks: @unchecked Sendable {
        let all: [URLSessionTask]
        init(_ all: [URLSessionTask]) { self.all = all }
    }

    // MARK: Lookups

    func item(_ id: String) -> Item? { items.first { $0.id == id } }
    func isDownloaded(_ id: String) -> Bool { item(id)?.state == .finished }

    /// The offline package to play, when this video is fully downloaded and its files are still there.
    func localPackage(for id: String) -> URL? {
        guard let item = item(id), item.state == .finished, let path = item.packagePath else { return nil }
        let url = Self.resolve(path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Actions

    /// Its file wouldn't play: said on the Downloads page, where it can be downloaded again.
    func foundDamaged(_ id: String) {
        guard item(id)?.state == .finished else { return }
        Log.playback.error("download \(id) is damaged")
        update(id) { $0.state = .failed; $0.error = "The file is damaged. Download it again." }
        save()
    }

    /// Starts downloading `video` at the best quality at or below `height`.
    func download(_ video: VideoSummary, height: Int) {
        if let existing = item(video.id) {
            if existing.state == .paused { resume(video.id); return }
            if existing.state != .failed { return }
            remove(video.id)
        }
        items.insert(Item(summary: video, height: height, state: .preparing), at: 0)
        save()
        TasteSignals.note(.downloaded, videoId: video.id, text: video.title)
        Task { await start(video, height: height) }
    }

    private func start(_ video: VideoSummary, height: Int) async {
        guard item(video.id)?.state == .preparing else { return }  // cancelled before it began
        let attempt = UUID()
        attempts[video.id] = attempt
        var isCurrent: Bool { attempts[video.id] == attempt }
        do {
            async let extrasTask = try? YouTubeEngine.shared.watchExtras(video.id)
            let details = try await YouTubeEngine.shared.video(video.id, fresh: true)
            guard !details.isLive else { throw DownloadError.live }
            // Best effort: a Creative Commons video is credited as such.
            var licenseLabel: String?
            if case .creativeCommons(let label) = await VideoLicense.fetch(video.id) { licenseLabel = label }
            guard let master = details.hlsManifestUrl.flatMap(URL.init(string:)) else { throw DownloadError.noStream }
            var filled = await extrasTask
            filled?.fill(description: details.description, tag: await VideoKinds.known(video.id, channelId: details.channelId))
            // (Whether it's a song decides where it's listed.)
            if filled != nil, filled?.category == nil, filled?.isPodcast == false { filled?.category = await YouTubeEngine.shared.category(of: video.id) }
            let extras = filled
            guard isCurrent else { return }  // cancelled or paused while preparing

            let configuration: AVAssetDownloadConfiguration
            if height == Self.audio {
                // Sound alone: the best audio stream's own playlist (the original language's), with no
                // picture fetched at all.
                let (data, _) = try await PrivateNetwork.session.data(from: master)
                let original = HLSSource.preferOriginalAudio(String(decoding: data, as: UTF8.self))
                guard let best = HLSSource.bestAudio(in: original, relativeTo: master) else { throw DownloadError.noStream }
                guard isCurrent else { return }
                configuration = AVAssetDownloadConfiguration(asset: AVURLAsset(url: best.url), title: details.title)
            } else {
                let asset = AVURLAsset(url: master)
                configuration = AVAssetDownloadConfiguration(asset: asset, title: details.title)
                // (Only streams that stay clear to the end are chosen from.)
                let text = (try? await PrivateNetwork.session.data(from: master)).map { HLSSource.withoutLockedStreams(String(decoding: $0.0, as: UTF8.self)) } ?? ""
                let chosen = await DownloadCodec.qualifier(of: asset, master: text, height: height)
                guard isCurrent else { return }  // cancelled meanwhile
                configuration.primaryContentConfiguration.variantQualifiers = [chosen ?? AVAssetVariantQualifier(
                    predicate: AVAssetVariantQualifier.predicate(forPresentationHeight: CGFloat(height), operatorType: .lessThanOrEqualTo))]
                // The original soundtrack, not an auto-dubbed one picked by system language.
                if let group = try? await asset.loadMediaSelectionGroup(for: .audible),
                   let original = group.options.first(where: { $0.displayName.localizedCaseInsensitiveContains("original") }) {
                    let selection = (try? await asset.load(.preferredMediaSelection))?.mutableCopy() as? AVMutableMediaSelection
                    if let selection {
                        selection.select(original, in: group)
                        configuration.primaryContentConfiguration.mediaSelections = [selection]
                    }
                }
            }
            guard isCurrent else { return }
            let task = session.makeAssetDownloadTask(downloadConfiguration: configuration)
            task.taskDescription = video.id
            tasks[video.id] = task
            update(video.id) {
                $0.license = licenseLabel
                $0.details = details
                $0.extras = extras
                $0.state = .downloading
                $0.error = nil
            }
            task.resume()
            await Self.saveSideFiles(for: details)
            await Self.keepPictures(extras, videoId: video.id)
            // Deleted while its pictures were being saved: they go too.
            if item(video.id) == nil { try? FileManager.default.removeItem(at: Self.sideFolder(for: video.id)) }
        } catch {
            guard isCurrent else { return }
            update(video.id) { $0.state = .failed; $0.error = Self.plainMessage(error) }
            if let group = item(video.id)?.group { groupMayHaveFinished(group) }
            startNextQueued()
        }
    }

    func pause(_ id: String) {
        // (Still preparing: that stops, and Resume starts it again.)
        attempts[id] = nil
        tasks[id]?.suspend()
        update(id) { $0.state = .paused }
        startNextQueued()
    }

    func resume(_ id: String) {
        guard let item = item(id) else { return }
        if let task = tasks[id] {
            task.resume()
            update(id) { $0.state = .downloading }
        } else {
            // The task is gone (failed, stopped from the Lock Screen, or lost while the app was closed):
            // from the start again, in its own place and with the list it came with.
            startOver(id, as: .preparing)
            Task { await start(item.summary, height: item.height) }
        }
    }

    /// Nothing of it is kept.
    private func startOver(_ id: String, as state: State) {
        if let path = item(id)?.packagePath { try? FileManager.default.removeItem(at: Self.resolve(path)) }
        update(id) { $0.state = state; $0.packagePath = nil; $0.progress = 0; $0.error = nil }
    }

    /// Its page loaded YouTube's own description and chapters: if they've changed since, the saved copy
    /// takes them, so offline shows them as they are now.
    func refreshed(_ extras: WatchExtras, for id: String) {
        guard let saved = item(id)?.extras, item(id)?.state == .finished,
              saved.description != extras.description || saved.chapters != extras.chapters else { return }
        update(id) {
            $0.extras = extras
            // (Asked for on its own, so what was loaded now needn't have it.)
            if extras.category == nil { $0.extras?.category = saved.category }
        }
    }

    /// Cancels a download in progress, or deletes a finished one (and its files).
    func remove(_ id: String) {
        discard(id)
        save()
        startNextQueued()
    }

    private func discard(_ id: String) {
        attempts[id] = nil
        tasks[id]?.cancel()
        tasks[id] = nil
        retried[id] = nil
        if let path = item(id)?.packagePath { try? FileManager.default.removeItem(at: Self.resolve(path)) }
        try? FileManager.default.removeItem(at: Self.sideFolder(for: id))
        items.removeAll { $0.id == id }
    }

    func remove(all ids: [String]) {
        for id in ids { discard(id) }
        save()
        startNextQueued()
    }

    /// Downloads a list's videos (Download All on a playlist or Watch Later): one at a time, in the
    /// list's order, so the first ones are ready soonest and the network isn't split many ways.
    /// Ones already downloaded or on their way are left as they are.
    func download(all videos: [VideoSummary], height: Int, group: String? = nil) {
        let start = Date.now
        var added = 0, waiting = false
        for video in videos {
            if let existing = item(video.id) {
                // (Paused earlier: it goes on from where it was, when its turn comes.)
                if existing.state == .paused {
                    if tasks[video.id] == nil { startOver(video.id, as: .queued) } else { update(video.id) { $0.state = .queued } }
                    waiting = true
                }
                guard existing.state == .failed else { continue }
                discard(video.id)
            }
            // A step apart, so the queue keeps the list's order however they're shown.
            var item = Item(summary: video, height: height, state: .queued)
            item.addedAt = start.addingTimeInterval(Double(added) * 0.001)
            item.group = group
            items.insert(item, at: 0)
            added += 1
        }
        guard added > 0 || waiting else { return }
        save()
        startNextQueued()
    }

    /// Cancels what's still to come of a list's downloads (finished ones stay).
    func cancel(_ ids: some Sequence<String>) {
        let waiting = ids.filter { item($0).map { $0.state != .finished } == true }
        if !waiting.isEmpty { remove(all: waiting) }
    }

    /// The last of a list has downloaded: bumped, so the app can say so (see `RootView`).
    private(set) var finishedGroup: (id: String, count: Int, serial: Int)?

    private func groupMayHaveFinished(_ group: String) {
        let mine = items.filter { $0.group == group }
        guard mine.allSatisfy({ $0.state == .finished || $0.state == .failed }) else { return }
        let finished = mine.count { $0.state == .finished }
        // (All of them failed: each says so in Downloads, and there's nothing to say is done.)
        if finished > 0 { finishedGroup = (group, finished, (finishedGroup?.serial ?? 0) + 1) }
        // Said once: the list is done, and what's added to it later is a run of its own.
        for item in mine { update(item.id) { $0.group = nil } }
    }

    /// Starts the next queued video when nothing else is downloading.
    private func startNextQueued() {
        guard !items.contains(where: { $0.state == .preparing || $0.state == .downloading }),
              let next = items.filter({ $0.state == .queued }).min(by: { $0.addedAt < $1.addedAt }) else { return }
        if let paused = tasks[next.id] {
            paused.resume()
            return update(next.id) { $0.state = .downloading }
        }
        update(next.id) { $0.state = .preparing }
        Task { await start(next.summary, height: next.height) }
    }

    /// A finished download was made smaller (its new file), or is kept as it is (nil).
    func shrunk(_ id: String, to file: URL?) {
        guard let before = item(id) else { return }
        guard let file else { update(id) { $0.shrinkTried = true }; return }
        let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        update(id) {
            $0.packagePath = Self.storable(file)
            $0.shrinkTried = true
            $0.saved = max(0, before.bytes - size)
            $0.bytes = size
        }
        if let path = before.packagePath { try? FileManager.default.removeItem(at: Self.resolve(path)) }
    }

    var savedBytes: Int64 { items.reduce(0) { $0 + ($1.saved ?? 0) } }

    /// A video was watched to the end: with auto-tidy on, its download goes.
    func finishedWatching(_ id: String) {
        guard autoTidy, isDownloaded(id) else { return }
        remove(id)
    }

    /// Auto-tidy for videos finished while the app wasn't running (or on another device). Not one downloaded
    /// after it was finished, to watch again, nor the one that's open now.
    func tidyWatched() async {
        let done = items.filter { $0.state == .finished }
        guard autoTidy, !done.isEmpty else { return }
        let watched = await LibraryMaintenance.home().finished(among: Dictionary(done.map { ($0.id, $0.addedAt) }, uniquingKeysWith: max), profile: Profiles.currentId)
        let gone = watched.filter { $0 != NowPlaying.shared.model?.summary.id && isDownloaded($0) }
        if autoTidy, !gone.isEmpty { remove(all: Array(gone)) }
    }

    // MARK: Size estimates

    /// Roughly how big each quality would be for this video, from the stream's bitrates.
    static func estimatedSizes(for details: VideoDetails) async -> [Int: Int64] {
        guard let url = details.hlsManifestUrl.flatMap(URL.init(string:)), let seconds = details.lengthSeconds,
              let (data, _) = try? await PrivateNetwork.session.data(from: url) else { return [:] }
        var bandwidth: [Int: Int] = [:]  // height → best bandwidth (bits/s, includes audio)
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.hasPrefix("#EXT-X-STREAM-INF:") {
            guard let res = line.range(of: #"RESOLUTION=\d+x(\d+)"#, options: .regularExpression),
                  let height = Int(line[res].split(separator: "x").last ?? ""),
                  let bw = line.range(of: #"(?<![A-Z-])BANDWIDTH=(\d+)"#, options: .regularExpression),
                  let bits = Int(line[bw].split(separator: "=").last ?? "") else { continue }
            // What would be downloaded: the smaller of the formats this device plays in hardware.
            let efficient = line.contains("vp09") && DownloadCodec.playsVP9 || line.contains("av01") && DownloadCodec.playsAV1
            guard line.contains("avc1") || efficient, line.contains("mp4a.40.2") || bandwidth[height] == nil else { continue }
            bandwidth[height] = min(bandwidth[height] ?? .max, bits)
        }
        // The video's own resolutions, up to 1080p, as offered choices (most videos: 1080/720/480/360).
        var result: [Int: Int64] = [:]
        for (height, bits) in bandwidth where height <= 1080 && height >= 144 {
            result[height] = Int64(bits) * Int64(seconds) / 8
        }
        let kept = result.keys.sorted(by: >).prefix(5)
        result = result.filter { kept.contains($0.key) }
        // Sound alone: YouTube's full-quality audio runs at about 130 kbps.
        result[audio] = Int64(130_000) * Int64(seconds) / 8
        return result
    }

    // MARK: Storage

    /// No room left on the device. (It comes as it is, or wrapped in the download's own error.)
    nonisolated static func isOutOfSpace(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError { return true }
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCannotWriteToFile { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? Error).map(isOutOfSpace) ?? false
    }

    /// What went wrong, as it can be said: YouTube refusing is said so, not as the system's code.
    nonisolated static func plainMessage(_ error: Error) -> String {
        if isOutOfSpace(error) { return "There isn't enough storage. Make some room, then try again." }
        let error = error as NSError
        if error.domain == NSURLErrorDomain, [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut].contains(error.code) {
            return "Connection lost. Try again."
        }
        if error.domain == "CoreMediaErrorDomain" || error.domain == NSURLErrorDomain { return "YouTube stopped it. Try again." }
        return (error as? LocalizedError)?.errorDescription ?? "Couldn’t download it. Try again."
    }

    private enum DownloadError: LocalizedError {
        case noStream, live
        var errorDescription: String? {
            switch self {
            case .noStream: "This video can't be downloaded."
            case .live: "Live streams can't be downloaded."
            }
        }
    }

    nonisolated private static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appending(path: "MeTube/Downloads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static var indexURL: URL { folder.appending(path: "index.json") }

    nonisolated static func sideFolder(for id: String) -> URL { folder.appending(path: Incoming.fileName(for: id), directoryHint: .isDirectory) }

    #if DEBUG
    /// `--demo-downloads`: finished sample videos and songs to look at, in memory only (nothing is
    /// fetched or saved, and the real list comes back at the next launch).
    func showDemo(_ shown: Bool = true) {
        guard shown else { items = []; load(); return }
        func item(_ id: String, _ title: String, _ author: String, _ duration: String, height: Int, mb: Int64) -> Item {
            Item(summary: VideoSummary(id: id, title: title, author: author, channelId: nil, duration: duration,
                                       thumbnail: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg", views: nil, published: nil),
                 height: height, state: .finished, progress: 1, bytes: mb * 1_000_000)
        }
        items = [
            item("aqz-KE-bpKQ", "Big Buck Bunny 60fps 4K - Official Blender Foundation Short Film", "Blender", "10:35", height: 1080, mb: 412),
            item("eRsGyueVLvQ", "Sintel - Open Movie by Blender Foundation", "Blender", "14:48", height: 720, mb: 236),
            item("dQw4w9WgXcQ", "Rick Astley - Never Gonna Give You Up (Official Video)", "Rick Astley", "3:33", height: DownloadManager.audio, mb: 4),
            item("kJQP7kiw5Fk", "Luis Fonsi - Despacito ft. Daddy Yankee", "Luis Fonsi", "4:42", height: DownloadManager.audio, mb: 6),
            item("WxfZkMm3wcg", "Tears of Steel - Blender VFX Open Movie", "Blender", "12:14", height: 480, mb: 118),
        ]
    }
    #endif

    private func load() {
        guard let data = try? Data(contentsOf: Self.indexURL),
              let saved = try? JSONDecoder().decode([Item].self, from: data) else { return }
        // (Failed under an earlier version, with the system's wording: said plainly.)
        items = saved.map { item in
            var item = item
            if item.state == .failed, item.error?.contains("couldn’t be completed") == true { item.error = "YouTube stopped it. Try again." }
            return item
        }
    }

    @ObservationIgnored private var lastSaved = Date.distantPast
    private static let writing = DispatchQueue(label: "dev.metube.downloads-index", qos: .utility)

    private func save() {
        lastSaved = .now
        // (Made and written off the main thread, one at a time and in order.)
        let items = items, url = Self.indexURL
        Self.writing.async {
            if let data = try? JSONEncoder().encode(items) { try? data.write(to: url, options: .atomic) }
        }
        #if os(iOS)
        DownloadActivity.shared.update(items)
        #endif
    }

    private func index(_ id: String) -> Int? { items.firstIndex { $0.id == id } }

    private func setSize(_ size: Int64, of id: String) { update(id) { $0.bytes = size } }

    private func update(_ id: String, _ change: (inout Item) -> Void) {
        guard let i = index(id) else { return }
        let before = items[i]
        change(&items[i])
        // Only further along (many times a second): shown at once, written now and then.
        let now = items[i]
        let onlyProgress = now.state == .downloading && before.state == .downloading && now.packagePath == before.packagePath
            && now.error == before.error && now.progress > before.progress
        if onlyProgress, items[i].progress < 1, Date.now.timeIntervalSince(lastSaved) < 3 {
            #if os(iOS)
            DownloadActivity.shared.update(items)
            #endif
            return
        }
        save()
    }

    /// Paths are stored relative to the home folder when they're inside it (iOS changes the container
    /// path between installs); otherwise absolute.
    private static func storable(_ url: URL) -> String {
        let path = url.path.replacingOccurrences(of: "/.nofollow", with: "")
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func resolve(_ path: String) -> URL {
        path.hasPrefix("~/") ? URL(fileURLWithPath: NSHomeDirectory() + path.dropFirst()) : URL(fileURLWithPath: path)
    }

    nonisolated private static func size(of url: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    // MARK: Side files (captions, thumbnail)

    /// Captions and the thumbnail, saved next to the package so the page is complete offline.
    private static func saveSideFiles(for details: VideoDetails) async {
        let folder = sideFolder(for: details.id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let thumb = URL(string: "https://i.ytimg.com/vi/\(details.id)/hqdefault.jpg"),
           let (data, _) = try? await PrivateNetwork.session.data(from: thumb) {
            try? data.write(to: folder.appending(path: "thumbnail.jpg"))
        }
        for track in details.captions {
            guard let data = try? await HLSSource.captionData(for: track) else { continue }
            try? data.write(to: captionFile(for: track, videoId: details.id))
        }
    }

    /// The channel's picture and the chapters' pictures, kept so the page is whole offline.
    private static func keepPictures(_ extras: WatchExtras?, videoId: String) async {
        guard let extras else { return }
        let urls = ([extras.channelAvatar] + extras.chapters.map(\.thumbnail)).compactMap { $0 }.compactMap { URL(string: $0) }
        await KeptPictures.keep(urls, videoId: videoId)
    }

    /// Downloads from before pictures were kept get them now, while there's a connection.
    private func keepMissingPictures() {
        let waiting = items.filter { $0.state == .finished && !KeptPictures.hasPictures(videoId: $0.id) }
        guard !waiting.isEmpty, Connection.isUp else { return }
        Task(priority: .background) {
            for item in waiting { await Self.keepPictures(item.extras, videoId: item.id) }
        }
    }

    nonisolated static func captionFile(for track: CaptionTrack, videoId: String) -> URL {
        let safeName = String(track.name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "_" })
        let name = "\(track.language)-\(track.isAuto ? "auto" : "manual")-\(safeName)"
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "MeTube/Downloads/\(Incoming.fileName(for: videoId))/\(name).json")
    }

    /// The saved thumbnail, for the Downloads page when offline.
    static func thumbnailFile(for id: String) -> URL { sideFolder(for: id).appending(path: "thumbnail.jpg") }
}

// MARK: - AVAssetDownloadDelegate

extension DownloadManager: AVAssetDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        let id = assetDownloadTask.taskDescription
        MainActor.assumeIsolated {
            guard let id else { return }
            update(id) { $0.packagePath = Self.storable(location) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange,
                                totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        let loaded = loadedTimeRanges.map { $0.timeRangeValue.duration.seconds }.reduce(0, +)
        let total = timeRangeExpectedToLoad.duration.seconds
        let id = assetDownloadTask.taskDescription
        MainActor.assumeIsolated {
            guard let id, total > 0 else { return }
            let fraction = min(max(loaded / total, 0), 1)
            // Small steps aren't worth redrawing (or saving) for.
            if let current = item(id)?.progress, fraction - current < 0.01, fraction < 1 { return }
            update(id) { $0.progress = fraction; if $0.state == .preparing { $0.state = .downloading } }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskDescription
        let cancelled = (error as? URLError)?.code == .cancelled
        // Stopped from the system's own download notice, on the Lock Screen: it waits as if paused.
        let stopped = (error as? CocoaError)?.code == .userCancelled
        let message = error.map(Self.plainMessage)
        let isFull = error.map(Self.isOutOfSpace) ?? false
        MainActor.assumeIsolated {
            // (Only this task's own ending: one cancelled and started again has a new task under the same name.)
            guard let id, tasks[id] == nil || tasks[id] === task else { return }
            tasks[id] = nil
            if cancelled {
                // Removed by hand, its item is gone already. Still here, the system stopped it (the app was closed from
                // the app switcher): said so, and what's queued behind it goes on.
                guard item(id)?.state == .downloading else { return }
                update(id) { $0.state = .failed; $0.error = "The download was interrupted." }
                if let group = item(id)?.group { groupMayHaveFinished(group) }
                return startNextQueued()
            }
            if stopped {
                // (What it had can't be gone on with.)
                startOver(id, as: .paused)
                startNextQueued()
                return
            }
            if let message {
                // YouTube refuses a link now and then (HTTP 401 or 403), at the start or partway through:
                // a fresh one, a little later, usually works. What was fetched is let go (a new link is a new
                // package), and it goes back in line where it was.
                let tries = retried[id, default: 0]
                if item(id) != nil, tries < Self.retries, !isFull {
                    retried[id] = tries + 1
                    if let path = item(id)?.packagePath { try? FileManager.default.removeItem(at: Self.resolve(path)) }
                    update(id) { $0.state = .queued; $0.packagePath = nil; $0.progress = 0 }
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(10 * (tries + 1)))
                        self?.startNextQueued()
                    }
                    return
                }
                retried[id] = nil
                update(id) { $0.state = .failed; $0.error = message }
                if let group = item(id)?.group { groupMayHaveFinished(group) }
            } else {
                retried[id] = nil
                update(id) { $0.state = .finished; $0.progress = 1 }
                // Its size is counted file by file: off the main thread, and filled in when known.
                if let package = item(id)?.packagePath.map(Self.resolve) {
                    Task.detached(priority: .utility) { [weak self] in
                        let size = Self.size(of: package)
                        await self?.setSize(size, of: id)
                    }
                }
                // The top comments and some replies, for its page offline.
                Task { if let saved = await SavedComments.fetch(id) { SavedComments.save(saved, for: id) } }
                if let group = item(id)?.group { groupMayHaveFinished(group) }
                if !items.contains(where: { $0.state == .downloading || $0.state == .preparing || $0.state == .queued }) { DownloadShrinker.shared.start() }
            }
            startNextQueued()
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            backgroundCompletion?()
            backgroundCompletion = nil
        }
    }
}
#endif
