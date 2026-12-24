import AVFoundation
import os
import VideoToolbox

/// Gives AVPlayer an HLS presentation for a video (seeking, quality switching, PiP, AirPlay).
///
/// Preferred: YouTube's own HLS manifest (from the visionOS client). Its master playlist is fetched
/// once and adjusted so the original audio is the default rather than an auto-dubbed track picked
/// by system language; the media playlists and segments then load straight from googlevideo.com.
///
/// Fallback: YouTube's separate fragmented-MP4 streams, turned into byte-range media playlists from
/// each stream's segment index (`sidx`). These only play the first minute or so now, because
/// googlevideo rejects later ranges without a proof-of-origin token.
///
/// The master (and fallback media) playlists are served through a custom `metube://` URL scheme via
/// AVAssetResourceLoader, so nothing is written to disk.
final class HLSSource: NSObject, AVAssetResourceLoaderDelegate {
    static let scheme = "metube"

    enum SourceError: LocalizedError {
        case noPlayableStreams, badIndex
        var errorDescription: String? {
            switch self {
            case .noPlayableStreams: "No streams this Mac can play were found for this video."
            case .badIndex: "Could not read the stream's segment index."
            }
        }
    }

    let details: VideoDetails
    let videoFormats: [StreamFormat]
    let audioFormat: StreamFormat?
    /// YouTube's HLS master playlist, when the video has one.
    let manifestURL: URL?
    let startHeight: Int
    private let adaptsStart: Bool
    private let startsAtLeast: Int?

    /// Called on the main actor once the stream's qualities are known (from the master playlist).
    /// (Set on the main actor and read by the loader, wherever that runs: kept behind a lock. One set after
    /// the qualities were found is told them at once.)
    var onQualitiesLoaded: (@MainActor ([QualityOption]) -> Void)? {
        get { qualities.withLock { $0.handler } }
        set {
            let known = qualities.withLock { state -> [QualityOption]? in
                state.handler = newValue
                return state.options
            }
            if let newValue, let known { Task { @MainActor in newValue(known) } }
        }
    }
    private struct Qualities: @unchecked Sendable {
        var handler: (@MainActor ([QualityOption]) -> Void)?
        var options: [QualityOption]?
    }
    private let qualities = OSAllocatedUnfairLock(initialState: Qualities())

    private func tell(_ options: [QualityOption]) async {
        let handler = qualities.withLock { state -> (@MainActor ([QualityOption]) -> Void)? in
            state.options = options
            return state.handler
        }
        await handler?(options)
    }

    private let queue = DispatchQueue(label: "metube.hls")
    private let locked = OSAllocatedUnfairLock<Int?>(initialState: nil)

    /// A quality picked by hand: the player is offered only that resolution, so it plays that (as the
    /// site does), rather than treating it as a ceiling and dropping lower on its own. Nil: every
    /// resolution, the player choosing. Takes effect with the next player item.
    var lockedHeight: Int? {
        get { locked.withLock { $0 } }
        set { locked.withLock { $0 = newValue } }
    }
    private let plain = OSAllocatedUnfairLock(initialState: false)

    /// Offered in H.264 alone: after a stream kept failing for no reason of its links.
    var isPlain: Bool {
        get { plain.withLock { $0 } }
        set { plain.withLock { $0 = newValue } }
    }
    private var playlistCache: [Int: Data] = [:]  // itag → media playlist

    /// - Parameter startHeight: the variant AVPlayer should start with (it then adapts to the connection).
    /// - Parameter adaptsStart: Auto: no more than the connection looks able to carry, so it starts promptly.
    /// - Parameter startsAtLeast: Auto on Wi-Fi: what it starts with unless a recent video had less to go on.
    init(details: VideoDetails, maxHeight: Int = 2160, startHeight: Int = 1080, adaptsStart: Bool = false, startsAtLeast: Int? = nil) throws {
        self.details = details
        self.adaptsStart = adaptsStart
        self.startsAtLeast = startsAtLeast
        self.startHeight = startHeight
        let mp4 = details.formats.filter { $0.isMP4 && $0.initRange != nil && $0.indexRange != nil }

        let av1Supported = Self.av1Supported
        func isUsable(_ f: StreamFormat) -> Bool {
            guard f.hasVideo, !f.hasAudio, (f.height ?? 0) <= maxHeight else { return false }
            return f.codecs.hasPrefix("avc1") || (av1Supported && f.codecs.hasPrefix("av01"))
        }
        // One variant per resolution: prefer AV1 where the hardware decodes it, else H.264.
        var byHeight: [Int: StreamFormat] = [:]
        for f in mp4 where isUsable(f) {
            let h = f.height ?? 0
            if let existing = byHeight[h], existing.codecs.hasPrefix("av01") || !f.codecs.hasPrefix("av01") { continue }
            byHeight[h] = f
        }
        videoFormats = byHeight.values.sorted { ($0.height ?? 0) > ($1.height ?? 0) }

        let audio = mp4.filter { $0.hasAudio && !$0.hasVideo && $0.codecs.hasPrefix("mp4a") && !$0.isDrc }
        let preferred = audio.filter(\.isDefaultAudio)
        audioFormat = (preferred.isEmpty ? audio : preferred).max(by: { $0.bitrate < $1.bitrate })
        manifestURL = details.hlsManifestUrl.flatMap(URL.init(string:))
        guard manifestURL != nil || (audioFormat != nil && !videoFormats.isEmpty) else { throw SourceError.noPlayableStreams }
        super.init()
    }

    /// Whether this device decodes AV1 in hardware. Asked once: the check is slow, and it was being
    /// repeated (on the main thread) for every video opened.
    private static let av1Supported = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)

    /// Asks it at launch, off the main thread, so the first video doesn't wait for the answer.
    static func prepare() {
        Task.detached(priority: .utility) { _ = av1Supported }
    }

    /// A downloaded copy to play instead of streaming.
    var localPackage: URL?

    /// - Parameter audioOnly: only the sound (no video is fetched): saves data, and suits listening.
    func makePlayerItem(audioOnly: Bool = false) -> AVPlayerItem {
        if let localPackage { return AVPlayerItem(asset: AVURLAsset(url: localPackage)) }
        #if DEBUG
        // `--demo-stream <url>`: any HLS stream in the player instead, to try the player itself while
        // YouTube turns this machine away.
        if let at = CommandLine.arguments.firstIndex(of: "--demo-stream"), at + 1 < CommandLine.arguments.count,
           let url = URL(string: CommandLine.arguments[at + 1]) { return AVPlayerItem(url: url) }
        // `--demo-sample-list`: the sample's list of streams handled as YouTube's is, to see what Auto starts with.
        if DemoSample.isOn, !CommandLine.arguments.contains("--demo-sample-list") { return AVPlayerItem(url: DemoSample.stream) }
        #endif
        let playlist = audioOnly ? "audio.m3u8" : "master.m3u8"
        // Built from parts, so an unusual video ID can't produce an invalid address.
        var address = URLComponents()
        address.scheme = Self.scheme
        address.host = details.id
        address.path = "/\(playlist)"
        let asset = AVURLAsset(url: address.url ?? URL(fileURLWithPath: "/\(playlist)"))
        asset.resourceLoader.setDelegate(self, queue: queue)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30
        // Something was put first for a reason: that is what it starts with.
        let opening = opening
        if opening.limit != nil || opening.atLeast != nil { item.startsOnFirstEligibleVariant = true }
        return item
    }

    /// What Auto starts with, going by the connection as it is now.
    private var opening: Opening {
        guard adaptsStart else { return Opening() }
        return Self.opening(estimate: SpeedMeter.shared.estimate, lastVideo: SpeedMeter.shared.lastVideo, atLeast: startsAtLeast)
    }

    /// `limit`: the most bits a second it may need. `atLeast`: the size to start with even so.
    struct Opening: Equatable { var limit: Double?, atLeast: Int? }

    /// A video says what the connection carries. Without a recent one there are only small downloads to go
    /// by, which make a fast connection look slow: those may raise the start above `atLeast`, never lower it.
    static func opening(estimate: Double?, lastVideo: Double?, atLeast: Int?) -> Opening {
        // (The streams say their busiest moment: most of one needs a good deal less.)
        func limit(_ bits: Double?) -> Double? { bits.map { $0 * 0.9 } }
        guard let atLeast else { return Opening(limit: limit(estimate)) }
        if let lastVideo { return Opening(limit: limit(max(lastVideo, estimate ?? 0))) }
        return Opening(limit: limit(estimate), atLeast: atLeast)
    }

    // MARK: Playlists

    private func masterPlaylist() async throws -> Data {
        guard let manifestURL else {
            // The direct streams, as a master of our own: its qualities are offered too, and a
            // picked one is all the player gets.
            let opening = opening
            let master = Self.startWithVariant(nearest: startHeight, within: opening.limit, atLeast: opening.atLeast, anyCodec: true, in: try fallbackMasterPlaylist())
            await tell(Self.qualityOptions(in: master))
            return Data((lockedHeight.map { Self.onlyVariants(nearest: $0, in: master) } ?? master).utf8)
        }
        #if DEBUG
        var master = Self.preferOriginalAudio(DemoSample.isOn ? Self.absolute(try await Self.manifest(at: manifestURL), from: manifestURL) : try await Self.manifest(at: manifestURL))
        #else
        var master = Self.preferOriginalAudio(try await Self.manifest(at: manifestURL))
        #endif
        if isPlain { master = Self.plainOnly(master) }
        #if os(iOS)
        master = Self.hardwareFirst(master)
        #endif
        let opening = opening
        master = Self.startWithVariant(nearest: startHeight, within: opening.limit, atLeast: opening.atLeast, in: master)
        #if os(tvOS)
        // Apple TV uses the system player, which shows subtitle groups natively; Mac and iPhone draw captions themselves.
        master = Self.addSubtitles(details.captions, videoId: details.id, to: master)
        #endif
        #if DEBUG && os(macOS)
        if let port = PrivateNetwork.slowProxy { master = master.replacingOccurrences(of: "https://", with: "http://127.0.0.1:\(port)/") }
        #endif
        #if DEBUG
        if DemoSample.isOn {
            let order = master.components(separatedBy: "\n").filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }.map { "\(Self.tier(of: $0[...]))" }
            print("[quality] speed \(SpeedMeter.shared.estimate.map { "\(Int($0 / 1000)) kbps" } ?? "unknown"), \(opening), offered \(order.joined(separator: " "))")
        }
        #endif
        // Every quality goes in the menu; a picked one is then all the player is given.
        let options = Self.qualityOptions(in: master)
        if let lockedHeight { master = Self.onlyVariants(nearest: lockedHeight, in: master) }
        let firstVariant = master.split(separator: "\n").first { $0.hasPrefix("http") }.flatMap { URL(string: String($0)) }
        queue.sync { firstVariantURL = firstVariant }
        await tell(options)
        return Data(master.utf8)
    }

    #if DEBUG
    /// The sample's list gives its addresses from where it is (YouTube's are whole).
    private static func absolute(_ master: String, from url: URL) -> String {
        let base = url.deletingLastPathComponent().absoluteString
        return master.components(separatedBy: "\n").map { line in
            if line.hasPrefix("#") { return line.replacingOccurrences(of: "URI=\"", with: "URI=\"" + base) }
            return line.isEmpty ? line : base + line
        }.joined(separator: "\n")
    }
    #endif

    /// YouTube's own list of a video's streams. One dropped connection or server error here would stop the
    /// video before it began: asked for again, a moment later.
    private static func manifest(at url: URL) async throws -> String {
        func fetch() async throws -> String {
            let (data, response) = try await PrivateNetwork.data(for: URLRequest(url: url), retries: 1)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw URLError(http.statusCode >= 500 ? .cannotLoadFromNetwork : .badServerResponse)
            }
            return String(decoding: data, as: UTF8.self)
        }
        do { return try await fetch() } catch where EngineTrouble.isConnection(error) && Connection.isUp {
            try await Task.sleep(for: .milliseconds(600))
            return try await fetch()
        }
    }

    /// Only the H.264 pictures, when there are any.
    static func plainOnly(_ master: String) -> String {
        var lines = master.components(separatedBy: "\n")
        let variants = lines.indices.filter { lines[$0].hasPrefix("#EXT-X-STREAM-INF:") && $0 + 1 < lines.count && !lines[$0 + 1].hasPrefix("#") }
        guard variants.contains(where: { lines[$0].contains("avc1") }) else { return master }
        for index in variants.reversed() where !lines[index].contains("avc1") { lines.removeSubrange(index...index + 1) }
        return lines.joined(separator: "\n")
    }

    /// The audio-only presentation: the video's audio renditions (original language first, dubs still
    /// selectable) with one audio-only variant, so no video segments are ever requested.
    private func audioOnlyPlaylist() async throws -> Data {
        guard let manifestURL else {
            guard let audioFormat else { throw SourceError.noPlayableStreams }
            let lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS",
                         "#EXT-X-STREAM-INF:BANDWIDTH=\(audioFormat.bitrate),CODECS=\"\(audioFormat.codecs)\"",
                         mediaURL(audioFormat)]
            return Data((lines.joined(separator: "\n") + "\n").utf8)
        }
        let master = Self.preferOriginalAudio(try await Self.manifest(at: manifestURL))
        guard let audioOnly = Self.audioOnlyMaster(from: master, relativeTo: manifestURL) else { throw SourceError.noPlayableStreams }
        return Data(audioOnly.utf8)
    }

    /// From a master playlist: the best audio group's renditions, plus one audio-only variant pointing
    /// at the default one among them. Nil when the master has no separate audio.
    ///
    /// YouTube lists its audio twice: a low-bitrate stream (HE-AAC, about 48 kbps, for the smallest
    /// pictures) first, and the full one (AAC, about 128 kbps) second. Taking the first, as this did,
    /// meant Audio Only played the worse of the two: the one mode where the sound is all there is.
    static func audioOnlyMaster(from master: String, relativeTo base: URL) -> String? {
        guard let best = bestAudio(in: master, relativeTo: base) else { return nil }
        return (["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"] + best.renditions + [
            "#EXT-X-STREAM-INF:BANDWIDTH=160000,CODECS=\"\(best.codec)\",AUDIO=\"\(best.group)\"",
            best.url.absoluteString,
        ]).joined(separator: "\n") + "\n"
    }

    /// The best sound a master playlist offers: its group, that group's renditions (the original
    /// language and any dubs), the one to play, and its codec. Also what an audio download fetches.
    static func bestAudio(in master: String, relativeTo base: URL) -> (group: String, renditions: [String], url: URL, codec: String)? {
        let lines = master.components(separatedBy: "\n")
        let audio = lines.filter { $0.hasPrefix("#EXT-X-MEDIA:") && $0.contains("TYPE=AUDIO") && $0.contains("URI=") }
        let videoCodecs = ["avc1", "av01", "vp09", "hvc1", "hev1", "dvh1"]
        /// The audio codec as the video variants using a group declare it (AAC unless said otherwise).
        func codec(of group: String) -> String {
            lines.lazy
                .filter { $0.hasPrefix("#EXT-X-STREAM-INF:") && $0.contains("AUDIO=\"\(group)\"") }
                .compactMap { attribute("CODECS", in: Substring($0)) }
                .flatMap { $0.split(separator: ",").map(String.init) }
                .first { codec in !videoCodecs.contains { codec.hasPrefix($0) } } ?? "mp4a.40.2"
        }
        /// Higher is better sound. Plain AAC over HE-AAC, which is what a low-bitrate stream uses.
        func quality(_ codec: String) -> Int {
            if codec.hasPrefix("mp4a.40.5") || codec.hasPrefix("mp4a.40.29") { return 1 }
            return codec.hasPrefix("mp4a.40.2") ? 3 : 2
        }
        var groups: [String] = []
        for line in audio {
            if let group = attribute("GROUP-ID", in: Substring(line)), !groups.contains(group) { groups.append(group) }
        }
        // The best group; between equals, the one listed later (YouTube lists the better one last).
        guard let group = groups.enumerated().max(by: { (quality(codec(of: $0.element)), $0.offset) < (quality(codec(of: $1.element)), $1.offset) })?.element
        else { return nil }
        let renditions = audio.filter { attribute("GROUP-ID", in: Substring($0)) == group }
        guard let chosen = renditions.first(where: { $0.contains("DEFAULT=YES") }) ?? renditions.first,
              let uri = attribute("URI", in: Substring(chosen)),
              let url = URL(string: uri, relativeTo: base)?.absoluteURL else { return nil }
        return (group, renditions, url, codec(of: group))
    }

    /// The sound to transcribe (`DeviceCaptions`): the smallest audio stream (speech needs no more,
    /// and it's a third of the data), its default rendition, and the language YouTube gives for it.
    static func speechAudio(in master: String, relativeTo base: URL) -> (url: URL, language: String?)? {
        let master = withoutLockedStreams(master)
        let renditions = master.components(separatedBy: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:") && $0.contains("TYPE=AUDIO") && $0.contains("URI=") }
        /// The lowest-bandwidth variant using each audio group.
        var bandwidth: [String: Int] = [:]
        for line in master.split(separator: "\n") where line.hasPrefix("#EXT-X-STREAM-INF:") {
            guard let group = attribute("AUDIO", in: line), let value = attribute("BANDWIDTH", in: line).flatMap(Int.init) else { continue }
            bandwidth[group] = min(bandwidth[group] ?? .max, value)
        }
        let groups = Set(renditions.compactMap { attribute("GROUP-ID", in: Substring($0)) })
        guard let group = groups.min(by: { (bandwidth[$0] ?? .max, $0) < (bandwidth[$1] ?? .max, $1) }) else { return nil }
        let inGroup = renditions.filter { attribute("GROUP-ID", in: Substring($0)) == group }
        guard let chosen = inGroup.first(where: { $0.contains("DEFAULT=YES") }) ?? inGroup.first,
              let uri = attribute("URI", in: Substring(chosen)),
              let url = URL(string: uri, relativeTo: base)?.absoluteURL else { return nil }
        let language = attribute("LANGUAGE", in: Substring(chosen)).map { String($0.split(separator: "-").first ?? Substring($0)) }
        return (url, language?.isEmpty == false ? language : nil)
    }

    // MARK: Qualities

    /// One choice in the quality menu: a resolution and its best frame rate.
    struct QualityOption: Hashable, Identifiable {
        let height: Int
        let fps: Int
        var id: Int { height }
        var label: String {
            (height >= 4320 ? "4320p 8K" : height >= 2160 ? "2160p 4K" : "\(height)p") + (fps > 30 ? "\(fps)" : "")
        }
    }

    /// The usual name for a picture's size, as a height: 1080 for 1920×1080, for an upright 1080×1920,
    /// and for a wide 1920×804 alike. It's the smallest step the picture fits, short side and long, so a
    /// quality picked on one video means the same on the next, whatever its shape.
    static func tier(width: Int, height: Int) -> Int {
        let short = min(width, height), long = max(width, height)
        guard short > 0 else { return 0 }
        let steps = [144, 240, 360, 480, 720, 1080, 1440, 2160, 4320]
        // (854×480 is a pixel over 16:9: a little room is left for that.)
        return steps.first { short <= $0 && long * 9 <= $0 * 16 + 18 } ?? short
    }

    /// A variant line's tier (0 when it gives no size).
    private static func tier(of line: Substring) -> Int {
        guard let size = attribute("RESOLUTION", in: line)?.split(separator: "x"), size.count == 2,
              let width = Int(size[0]), let height = Int(size[1]) else { return 0 }
        return tier(width: width, height: height)
    }

    /// The distinct resolutions in a master playlist, highest first.
    static func qualityOptions(in master: String) -> [QualityOption] {
        var best: [Int: Int] = [:]
        for line in master.split(separator: "\n") where line.hasPrefix("#EXT-X-STREAM-INF:") {
            let height = tier(of: line)
            guard height >= 144 else { continue }
            let fps = attribute("FRAME-RATE", in: line).flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? Int(min($0, 1000).rounded()) : nil } ?? 30
            best[height] = max(best[height] ?? 0, fps)
        }
        return best.map { QualityOption(height: $0.key, fps: $0.value) }.sorted { $0.height > $1.height }
    }

    private static func attribute(_ name: String, in line: Substring) -> String? {
        guard let range = line.range(of: name + "=") else { return nil }
        let rest = line[range.upperBound...]
        if rest.hasPrefix("\"") { return rest.dropFirst().split(separator: "\"").first.map(String.init) }
        return rest.split(separator: ",").first.map(String.init)
    }

    // MARK: Captions

    /// Adds YouTube's caption tracks as an HLS subtitle group, so the system subtitle menus (and Apple TV's
    /// Subtitles tab) list them. Each track is one WebVTT segment served through the resource loader.
    static func addSubtitles(_ tracks: [CaptionTrack], videoId: String, to master: String) -> String {
        guard !tracks.isEmpty else { return master }
        let media = tracks.enumerated().map { index, track in
            let name = track.name.replacingOccurrences(of: "\"", with: "'")
            return "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"\(name)\",LANGUAGE=\"\(track.language)\","
                + "DEFAULT=NO,AUTOSELECT=\(track.isAuto ? "NO" : "YES"),FORCED=NO,URI=\"\(scheme)://\(videoId)/subs/\(index).m3u8\""
        }
        var lines: [String] = []
        var inserted = false
        for line in master.components(separatedBy: "\n") {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                if !inserted { lines += media; inserted = true }
                lines.append(line + ",SUBTITLES=\"subs\"")
            } else {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }

    private func subtitlePlaylist(index: Int) -> Data {
        // (Length not known: longer than any video, rather than a second.)
        let duration = max(details.lengthSeconds ?? 86_400, 1)
        let lines = [
            "#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:\(duration)", "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-PLAYLIST-TYPE:VOD", "#EXTINF:\(duration).0,", "\(Self.scheme)://\(details.id)/subs/\(index).vtt", "#EXT-X-ENDLIST",
        ]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private func subtitleFile(index: Int) async throws -> Data {
        guard details.captions.indices.contains(index) else { throw URLError(.fileDoesNotExist) }
        let cues = try await Self.captionCues(for: details.captions[index])
        // (Without it the subtitles are off the video's timeline, and it isn't asked for again: worth another try.)
        var start = await streamStartTimestamp()
        for _ in 0..<2 where start == nil && manifestURL != nil {
            try? await Task.sleep(for: .milliseconds(500))
            start = await streamStartTimestamp()
        }
        return Data(Self.webVTT(cues, mpegtsStart: start).utf8)
    }

    /// A caption line and when it's on screen, in milliseconds.
    struct Cue: Equatable {
        let start: Int
        var end: Int
        let text: String
    }

    /// Downloads a caption track (json3) and turns it into cues.
    static func captionCues(for track: CaptionTrack, videoId: String? = nil) async throws -> [Cue] {
        #if !os(tvOS)
        // Downloaded videos keep their captions on disk.
        if let videoId, let data = try? Data(contentsOf: DownloadManager.captionFile(for: track, videoId: videoId)) {
            return cues(fromJSON3: data)
        }
        #endif
        return cues(fromJSON3: try await captionData(for: track))
    }

    /// A caption track as YouTube's json3.
    static func captionData(for track: CaptionTrack) async throws -> Data {
        guard var components = URLComponents(string: track.url) else { throw URLError(.badURL) }
        components.queryItems = (components.queryItems ?? []).filter { $0.name != "fmt" } + [URLQueryItem(name: "fmt", value: "json3")]
        guard let url = components.url else { throw URLError(.badURL) }
        // The player's and what Personalisation reads are the same file, asked for once.
        return try await RequestCache.shared.value("captions|\(url.absoluteString)", lasting: 600, keepIf: { (data: Data) in !data.isEmpty }) {
            let (data, response) = try await PrivateNetwork.session.data(from: url)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                Log.playback.notice("captions: YouTube answered \(http.statusCode)")
                if http.statusCode == 429 { CaptionReading.refused() }
                throw URLError(.badServerResponse)
            }
            return data
        }
    }

    // MARK: Stream timeline

    private var firstVariantURL: URL?
    private var cachedStartTimestamp: UInt64?

    /// The first presentation timestamp (90 kHz) of YouTube's MPEG-TS segments. WebVTT cues for a TS
    /// stream must be anchored to it with X-TIMESTAMP-MAP, or AVFoundation places them off the timeline.
    /// Reads only the first 4 KB of the first segment.
    private func streamStartTimestamp() async -> UInt64? {
        if let cached = queue.sync(execute: { cachedStartTimestamp }) { return cached }
        guard let variant = queue.sync(execute: { firstVariantURL }),
              let (playlist, _) = try? await PrivateNetwork.session.data(from: variant),
              let line = String(decoding: playlist, as: UTF8.self).split(separator: "\n").first(where: { $0.hasPrefix("https://") }),
              let segment = URL(string: String(line)) else { return nil }
        var request = URLRequest(url: segment)
        request.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
        guard let (head, _) = try? await PrivateNetwork.session.data(for: request),
              let pts = Self.firstPTS(inTransportStream: head) else { return nil }
        queue.sync { cachedStartTimestamp = pts }
        return pts
    }

    /// The first PES presentation timestamp in an MPEG-TS byte range.
    static func firstPTS(inTransportStream data: Data) -> UInt64? {
        let bytes = [UInt8](data)
        var offset = 0
        while offset + 188 <= bytes.count {
            defer { offset += 188 }
            guard bytes[offset] == 0x47, bytes[offset + 1] & 0x40 != 0 else { continue }  // sync byte, payload unit start
            var payload = offset + 4
            let adaptation = (bytes[offset + 3] >> 4) & 0x3
            if adaptation == 2 { continue }                                              // adaptation field only
            if adaptation == 3 { payload += 1 + Int(bytes[offset + 4]) }
            guard payload + 14 <= offset + 188,
                  bytes[payload] == 0, bytes[payload + 1] == 0, bytes[payload + 2] == 1,  // PES start code
                  bytes[payload + 7] & 0x80 != 0 else { continue }                       // has PTS
            let p = payload + 9
            let pts = (UInt64(bytes[p] >> 1) & 0x07) << 30 | UInt64(bytes[p + 1]) << 22
                | UInt64(bytes[p + 2] >> 1) << 15 | UInt64(bytes[p + 3]) << 7 | UInt64(bytes[p + 4] >> 1)
            return pts
        }
        return nil
    }

    /// YouTube's json3 captions → cues. Auto-generated tracks come as word-by-word "append" events;
    /// they're merged into whole lines so captions read cleanly instead of flickering word by word.
    static func cues(fromJSON3 data: Data) -> [Cue] {
        struct Doc: Decodable { let events: [Event]? }
        struct Event: Decodable {
            let tStartMs: Int?
            let dDurationMs: Int?
            let aAppend: Int?
            let segs: [Seg]?
        }
        struct Seg: Decodable { let utf8: String? }

        let events = (try? JSONDecoder().decode(Doc.self, from: data))?.events ?? []
        var cues: [Cue] = []
        for event in events where event.aAppend != 1 {
            let text = (event.segs ?? []).compactMap(\.utf8).joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let start = event.tStartMs, !text.isEmpty else { continue }
            cues.append(Cue(start: start, end: start + (event.dDurationMs ?? 2000), text: text))
        }
        // Rolling auto-captions overlap; end each cue when the next one starts.
        for i in cues.indices.dropLast() where cues[i].end > cues[i + 1].start {
            cues[i].end = max(cues[i].start + 300, cues[i + 1].start)
        }
        return cues
    }

    /// Cues → WebVTT for the stream's subtitle group (Apple TV's player), anchored to the TS timeline.
    static func webVTT(_ cues: [Cue], mpegtsStart: UInt64? = nil) -> String {
        func stamp(_ ms: Int) -> String {
            String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
        }
        var out = "WEBVTT\n"
        if let mpegtsStart { out += "X-TIMESTAMP-MAP=MPEGTS:\(mpegtsStart),LOCAL:00:00:00.000\n" }
        out += "\n"
        for cue in cues {
            // "<" starts a tag and "&" a name in WebVTT, and an empty line ends the cue.
            let text = cue.text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                .components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
            guard !text.isEmpty else { continue }
            out += "\(stamp(cue.start)) --> \(stamp(cue.end))\n\(text)\n\n"
        }
        return out
    }

    /// Some videos' playlists also list streams that become encrypted part way (FairPlay, from about
    /// the first minute: only YouTube's own apps have the key), sound and picture both. Playing one, the
    /// video stops there with a format error. Their links lack what YouTube puts in every clear
    /// stream's (`sgovp`, `sgoap`: the source format's details), so where some streams have that, the
    /// rest go: audio groups, and the variants that are, or use, one of them. Nothing changes where
    /// none has it (a live stream), or if no variant would be left.
    static func withoutLockedStreams(_ master: String) -> String {
        let lines = master.components(separatedBy: "\n")
        func isClear(_ url: String) -> Bool { url.contains("/sgovp/") || url.contains("/sgoap/") }
        let audio = lines.filter { $0.hasPrefix("#EXT-X-MEDIA:") && $0.contains("TYPE=AUDIO") }
        var lockedGroups: Set<String> = []
        for line in audio {
            if let uri = attribute("URI", in: Substring(line)), !isClear(uri), let group = attribute("GROUP-ID", in: Substring(line)) { lockedGroups.insert(group) }
        }
        let anyClear = lines.contains { $0.hasPrefix("https://") && isClear($0) } || audio.contains { attribute("URI", in: Substring($0)).map(isClear) ?? false }
        guard anyClear else { return master }
        var kept: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("#EXT-X-MEDIA:"), line.contains("TYPE=AUDIO"), let group = attribute("GROUP-ID", in: Substring(line)), lockedGroups.contains(group) {
                index += 1; continue
            }
            if line.hasPrefix("#EXT-X-STREAM-INF:"), index + 1 < lines.count {
                let url = lines[index + 1]
                let usesLocked = attribute("AUDIO", in: Substring(line)).map(lockedGroups.contains) ?? false
                if (url.hasPrefix("https://") && !isClear(url)) || usesLocked { index += 2; continue }
            }
            kept.append(line)
            index += 1
        }
        guard kept.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }) else { return master }
        return kept.joined(separator: "\n")
    }

    /// YouTube lists auto-dubbed audio tracks with AUTOSELECT=YES, so AVPlayer may pick one that matches
    /// the system language. Make the original track the default; the others stay in the audio menu.
    /// (Every use of a master goes through here first, so streams that lock part way are left out too.)
    static func preferOriginalAudio(_ master: String) -> String {
        let master = withoutLockedStreams(master)
        let lines = master.components(separatedBy: "\n")
        func isAudio(_ line: String) -> Bool { line.hasPrefix("#EXT-X-MEDIA:") && line.contains("TYPE=AUDIO") }
        func isOriginal(_ line: String) -> Bool {
            guard let range = line.range(of: #"NAME="[^"]*""#, options: .regularExpression) else { return false }
            return line[range].localizedCaseInsensitiveContains("original")
        }
        guard lines.contains(where: { isAudio($0) && isOriginal($0) }) else { return master }
        func set(_ key: String, _ value: String, in line: String) -> String {
            let pattern = "\(key)=(YES|NO)"
            if line.range(of: pattern, options: .regularExpression) != nil {
                return line.replacingOccurrences(of: pattern, with: "\(key)=\(value)", options: .regularExpression)
            }
            return line + ",\(key)=\(value)"
        }
        return lines.map { line in
            guard isAudio(line) else { return line }
            let value = isOriginal(line) ? "YES" : "NO"
            return set("AUTOSELECT", value, in: set("DEFAULT", value, in: line))
        }.joined(separator: "\n")
    }

    /// iPhone and iPad: at every size YouTube offers in H.264, only the H.264 stream is kept. YouTube
    /// lists each size two or three times over (H.264, VP9, and VP9 in HDR at up to twice the data),
    /// and left to choose, AVPlayer takes the heaviest. H.264 is decoded by the chip on every device;
    /// the others cost more power for a picture that looks the same on a small screen. Sizes YouTube
    /// only has in VP9 (1440p, 4K) are left alone, so they can still be chosen.
    static func hardwareFirst(_ master: String) -> String {
        var lines = master.components(separatedBy: "\n")
        func height(_ line: String) -> Int? {
            guard let r = line.range(of: #"RESOLUTION=\d+x(\d+)"#, options: .regularExpression) else { return nil }
            return Int(line[r].split(separator: "x").last ?? "")
        }
        /// Frames a second, rounded (30 when the line doesn't say).
        func rate(_ line: String) -> Int {
            guard let r = line.range(of: #"FRAME-RATE=[\d.]+"#, options: .regularExpression),
                  let value = Double(line[r].dropFirst("FRAME-RATE=".count)), value.isFinite, value > 0 else { return 30 }
            // (From YouTube's list: a silly figure is kept to a real one rather than overflowing.)
            return Int(min(value, 1000).rounded())
        }
        let variants = lines.indices.filter { lines[$0].hasPrefix("#EXT-X-STREAM-INF:") && $0 + 1 < lines.count && !lines[$0 + 1].hasPrefix("#") }
        // The smoothest H.264 at each size: another codec goes only when H.264 is at least as smooth
        // there (a 60-frame VP9 isn't dropped for a 30-frame H.264).
        var h264Rate: [Int: Int] = [:]
        for index in variants where lines[index].contains("avc1") {
            if let height = height(lines[index]) { h264Rate[height] = max(h264Rate[height] ?? 0, rate(lines[index])) }
        }
        for index in variants.reversed() where !lines[index].contains("avc1") {
            if let height = height(lines[index]), let best = h264Rate[height], best >= rate(lines[index]) { lines.removeSubrange(index...index + 1) }
        }
        return lines.joined(separator: "\n")
    }

    /// AVPlayer starts with the first variant listed. Put the best one at or below `height` first,
    /// preferring H.264 at equal height since every device decodes it in hardware.
    /// The smaller ones follow it, largest first: the player starts with the first that fits the page's own
    /// limit, so where the best is too large for that it's the next size down, not the smallest there is.
    /// `within`: the most bits a second it may need (the smallest of at least 240p, when none fits).
    /// `atLeast`: this size even when it needs more than that, and no larger when there's no limit to go by.
    /// `anyCodec`: every variant is one this device plays well, so H.264 isn't held to.
    static func startWithVariant(nearest target: Int, within limit: Double? = nil, atLeast floor: Int? = nil, anyCodec: Bool = false, in master: String) -> String {
        var lines = master.components(separatedBy: "\n")
        let variants = lines.indices.filter { lines[$0].hasPrefix("#EXT-X-STREAM-INF:") && $0 + 1 < lines.count && !lines[$0 + 1].hasPrefix("#") }
        func height(at index: Int) -> Int { tier(of: lines[index][...]) }
        func isH264(_ index: Int) -> Bool { lines[index].contains("avc1") }
        func bits(_ index: Int) -> Double { attribute("BANDWIDTH", in: Substring(lines[index])).flatMap(Double.init) ?? 0 }
        func ranksBelow(_ a: Int, _ b: Int) -> Bool { (height(at: a), isH264(a) ? 1 : 0) < (height(at: b), isH264(b) ? 1 : 0) }
        let target = limit == nil ? min(target, floor ?? target) : target
        var candidates = variants.filter { height(at: $0) <= target }
        if let limit {
            // H.264, as everywhere: a newer format would fit a size up, but not every player starts on one.
            let plain = anyCodec ? [] : candidates.filter(isH264)
            if !plain.isEmpty { candidates = plain }
            let fitting = candidates.filter { bits($0) <= limit && height(at: $0) >= 240 }
            let least = candidates.filter { height(at: $0) >= 240 }.min { bits($0) < bits($1) }
            let floored = floor.map { floor in candidates.filter { height(at: $0) <= floor } } ?? []
            if !fitting.isEmpty { candidates = fitting } else if let least { candidates = [least] }
            if let sharp = floored.max(by: ranksBelow), let best = candidates.max(by: ranksBelow), height(at: best) < height(at: sharp) { candidates = floored }
        }
        guard let best = (candidates.isEmpty ? variants : candidates).max(by: ranksBelow), let first = variants.first else { return master }
        let smaller = variants.filter { $0 != best && height(at: $0) <= height(at: best) }.sorted { ranksBelow($1, $0) }
        let front = [best] + smaller
        let pairs = front.flatMap { [lines[$0], lines[$0 + 1]] }
        for index in front.sorted(by: >) { lines.removeSubrange(index...index + 1) }
        // (`first` is the first variant's place: nothing before it was taken out.)
        lines.insert(contentsOf: pairs, at: first)
        return lines.joined(separator: "\n")
    }

    private func fallbackMasterPlaylist() throws -> String {
        guard let audioFormat else { throw SourceError.noPlayableStreams }
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-INDEPENDENT-SEGMENTS",
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(mediaURL(audioFormat))\"",
        ]
        for f in videoFormats {
            var attributes = [
                "BANDWIDTH=\(f.bitrate + audioFormat.bitrate)",
                "CODECS=\"\(f.codecs),\(audioFormat.codecs)\"",
                "AUDIO=\"audio\"",
            ]
            if let w = f.width, let h = f.height { attributes.append("RESOLUTION=\(w)x\(h)") }
            if let fps = f.fps { attributes.append("FRAME-RATE=\(fps)") }
            lines.append("#EXT-X-STREAM-INF:" + attributes.joined(separator: ","))
            lines.append(mediaURL(f))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The master with only the variants at one resolution: `target`'s, or the nearest below it (the
    /// lowest there is when nothing is that small). Everything else (audio, subtitles) is kept.
    static func onlyVariants(nearest target: Int, in master: String) -> String {
        var lines = master.components(separatedBy: "\n")
        let variants = lines.indices.filter { lines[$0].hasPrefix("#EXT-X-STREAM-INF:") && $0 + 1 < lines.count && !lines[$0 + 1].hasPrefix("#") }
        let tiers = Dictionary(uniqueKeysWithValues: variants.map { ($0, tier(of: lines[$0][...])) })
        let heights = Set(tiers.values).filter { $0 > 0 }
        guard let keep = heights.filter({ $0 <= target }).max() ?? heights.min() else { return master }
        for index in variants.reversed() where tiers[index] != keep { lines.removeSubrange(index...index + 1) }
        return lines.joined(separator: "\n")
    }

    private func mediaURL(_ f: StreamFormat) -> String { "\(Self.scheme)://\(details.id)/media/\(f.itag).m3u8" }

    private func mediaPlaylist(for format: StreamFormat) async throws -> Data {
        if let cached = queue.sync(execute: { playlistCache[format.itag] }) { return cached }
        guard let initRange = format.initRange, let indexRange = format.indexRange else { throw SourceError.badIndex }

        // The address comes from YouTube: one that isn't a URL fails this stream (the player then tries
        // its next route) rather than stopping the app.
        guard let url = URL(string: format.url) else { throw SourceError.badIndex }
        var request = URLRequest(url: url)
        request.setValue("bytes=\(indexRange.start)-\(indexRange.end)", forHTTPHeaderField: "Range")
        let (data, _) = try await PrivateNetwork.session.data(for: request)
        let index = try SegmentIndex(sidx: data, boxStart: indexRange.start)

        let target = Int((index.segments.map(\.duration).max() ?? 10).rounded(.up))
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(target)",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-INDEPENDENT-SEGMENTS",
            "#EXT-X-MAP:URI=\"\(format.url)\",BYTERANGE=\"\(initRange.length)@\(initRange.start)\"",
        ]
        for segment in index.segments {
            lines.append(String(format: "#EXTINF:%.3f,", segment.duration))
            lines.append("#EXT-X-BYTERANGE:\(segment.size)@\(segment.offset)")
            lines.append(format.url)
        }
        lines.append("#EXT-X-ENDLIST")
        let playlist = Data((lines.joined(separator: "\n") + "\n").utf8)
        queue.sync { playlistCache[format.itag] = playlist }
        return playlist
    }

    /// The media playlist text for one format (used by `--engine-check`).
    func debugMediaPlaylist(for format: StreamFormat) async throws -> String {
        String(decoding: try await mediaPlaylist(for: format), as: UTF8.self)
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let url = loadingRequest.request.url, url.scheme == Self.scheme else { return false }
        Task {
            do {
                let data: Data
                var contentType = "public.m3u-playlist"
                if url.lastPathComponent == "master.m3u8" {
                    data = try await masterPlaylist()
                } else if url.lastPathComponent == "audio.m3u8" {
                    data = try await audioOnlyPlaylist()
                } else if url.pathComponents.contains("subs"), let index = Int(url.deletingPathExtension().lastPathComponent) {
                    if url.pathExtension == "vtt" {
                        data = try await subtitleFile(index: index)
                        contentType = "org.w3.webvtt"
                    } else {
                        data = subtitlePlaylist(index: index)
                    }
                } else {
                    let itag = Int(url.deletingPathExtension().lastPathComponent)
                    guard let format = (videoFormats + [audioFormat].compactMap { $0 }).first(where: { $0.itag == itag }) else {
                        throw URLError(.fileDoesNotExist)
                    }
                    data = try await mediaPlaylist(for: format)
                }
                loadingRequest.contentInformationRequest?.contentType = contentType
                loadingRequest.contentInformationRequest?.contentLength = Int64(data.count)
                loadingRequest.contentInformationRequest?.isByteRangeAccessSupported = false
                loadingRequest.dataRequest?.respond(with: data)
                loadingRequest.finishLoading()
            } catch {
                #if DEBUG
                print("[hls] \(url.path) failed: \(error.localizedDescription)")
                #endif
                loadingRequest.finishLoading(with: error)
            }
        }
        return true
    }
}

/// Parses an ISO-BMFF `sidx` box into absolute byte ranges and durations.
struct SegmentIndex {
    struct Segment { let offset: Int; let size: Int; let duration: Double }
    let segments: [Segment]

    /// - Parameters:
    ///   - sidx: The bytes of the `sidx` box.
    ///   - boxStart: The box's absolute offset in the file (segment offsets are relative to its end).
    init(sidx data: Data, boxStart: Int) throws {
        let bytes = [UInt8](data)
        var pos = 0
        func read(_ n: Int) throws -> UInt64 {
            guard pos + n <= bytes.count else { throw HLSSource.SourceError.badIndex }
            var value: UInt64 = 0
            for i in 0..<n { value = value << 8 | UInt64(bytes[pos + i]) }
            pos += n
            return value
        }
        let boxSize = Int(try read(4))
        guard try read(4) == 0x7369_6478 else { throw HLSSource.SourceError.badIndex }  // "sidx"
        let version = try read(1)
        _ = try read(3)  // flags
        _ = try read(4)  // reference_ID
        let timescale = Double(try read(4))
        _ = try read(version == 0 ? 4 : 8)  // earliest_presentation_time
        // (A 64-bit offset beyond any real file means a damaged index, not one to add up and overflow.)
        let limit: UInt64 = 1 << 44
        let rawOffset = try read(version == 0 ? 4 : 8)
        guard rawOffset < limit, boxStart >= 0, UInt64(boxStart) < limit else { throw HLSSource.SourceError.badIndex }
        let firstOffset = Int(rawOffset)
        _ = try read(2)  // reserved
        let count = Int(try read(2))
        guard timescale > 0 else { throw HLSSource.SourceError.badIndex }

        var offset = boxStart + boxSize + firstOffset
        var result: [Segment] = []
        result.reserveCapacity(count)
        for _ in 0..<count {
            let size = Int(try read(4) & 0x7FFF_FFFF)
            let duration = Double(try read(4)) / timescale
            _ = try read(4)  // SAP info
            result.append(Segment(offset: offset, size: size, duration: duration))
            offset += size
        }
        segments = result
    }
}
