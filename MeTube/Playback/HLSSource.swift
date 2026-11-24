import AVFoundation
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

    private let queue = DispatchQueue(label: "metube.hls")
    private var playlistCache: [Int: Data] = [:]  // itag → media playlist

    /// - Parameter startHeight: the variant AVPlayer should start with (it then adapts to the connection).
    init(details: VideoDetails, maxHeight: Int = 2160, startHeight: Int = 1080) throws {
        self.details = details
        self.startHeight = startHeight
        let mp4 = details.formats.filter { $0.isMP4 && $0.initRange != nil && $0.indexRange != nil }

        let av1Supported = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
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

    func makePlayerItem() -> AVPlayerItem {
        let asset = AVURLAsset(url: URL(string: "\(Self.scheme)://\(details.id)/master.m3u8")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30
        return item
    }

    // MARK: Playlists

    private func masterPlaylist() async throws -> Data {
        guard let manifestURL else { return try fallbackMasterPlaylist() }
        let (data, response) = try await URLSession.shared.data(from: manifestURL)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        let master = Self.preferOriginalAudio(String(decoding: data, as: UTF8.self))
        return Data(Self.startWithVariant(nearest: startHeight, in: master).utf8)
    }

    /// YouTube lists auto-dubbed audio tracks with AUTOSELECT=YES, so AVPlayer may pick one that matches
    /// the system language. Make the original track the default; the others stay in the audio menu.
    static func preferOriginalAudio(_ master: String) -> String {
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

    /// AVPlayer starts with the first variant listed. Put the best one at or below `height` first,
    /// preferring H.264 at equal height since every device decodes it in hardware.
    static func startWithVariant(nearest target: Int, in master: String) -> String {
        var lines = master.components(separatedBy: "\n")
        let variants = lines.indices.filter { lines[$0].hasPrefix("#EXT-X-STREAM-INF:") && $0 + 1 < lines.count }
        func height(at index: Int) -> Int {
            guard let r = lines[index].range(of: #"RESOLUTION=\d+x(\d+)"#, options: .regularExpression) else { return 0 }
            return Int(lines[index][r].split(separator: "x").last ?? "") ?? 0
        }
        func isH264(_ index: Int) -> Bool { lines[index].contains("avc1") }
        let candidates = variants.filter { height(at: $0) <= target }
        guard let best = (candidates.isEmpty ? variants : candidates).max(by: { a, b in
            (height(at: a), isH264(a) ? 1 : 0) < (height(at: b), isH264(b) ? 1 : 0)
        }), let first = variants.first, best != first else { return master }
        let pair = [lines[best], lines[best + 1]]
        lines.removeSubrange(best...best + 1)
        lines.insert(contentsOf: pair, at: first)
        return lines.joined(separator: "\n")
    }

    private func fallbackMasterPlaylist() throws -> Data {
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
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private func mediaURL(_ f: StreamFormat) -> String { "\(Self.scheme)://\(details.id)/media/\(f.itag).m3u8" }

    private func mediaPlaylist(for format: StreamFormat) async throws -> Data {
        if let cached = queue.sync(execute: { playlistCache[format.itag] }) { return cached }
        guard let initRange = format.initRange, let indexRange = format.indexRange else { throw SourceError.badIndex }

        var request = URLRequest(url: URL(string: format.url)!)
        request.setValue("bytes=\(indexRange.start)-\(indexRange.end)", forHTTPHeaderField: "Range")
        let (data, _) = try await URLSession.shared.data(for: request)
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
                if url.lastPathComponent == "master.m3u8" {
                    data = try await masterPlaylist()
                } else {
                    let itag = Int(url.deletingPathExtension().lastPathComponent)
                    guard let format = (videoFormats + [audioFormat].compactMap { $0 }).first(where: { $0.itag == itag }) else {
                        throw URLError(.fileDoesNotExist)
                    }
                    data = try await mediaPlaylist(for: format)
                }
                loadingRequest.contentInformationRequest?.contentType = "public.m3u-playlist"
                loadingRequest.contentInformationRequest?.contentLength = Int64(data.count)
                loadingRequest.contentInformationRequest?.isByteRangeAccessSupported = false
                loadingRequest.dataRequest?.respond(with: data)
                loadingRequest.finishLoading()
            } catch {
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
        let firstOffset = Int(try read(version == 0 ? 4 : 8))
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
