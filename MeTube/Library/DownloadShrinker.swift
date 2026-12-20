#if !os(tvOS)
import AVFoundation
import Foundation
import VideoToolbox
#if os(iOS)
import UIKit
#else
import IOKit.ps
#endif

/// Makes finished downloads smaller at the same picture: YouTube's downloads are H.264 (the system's
/// downloader takes nothing newer), and the device's own HEVC encoder holds the same picture in about
/// a third less. The sound is kept exactly as it came.
///
/// Only while the device is charging, cool and not playing anything, one at a time. The original stays
/// until the new file has been checked against it, frame by frame, and is dropped only if the new one
/// looks the same and is at least a fifth smaller. Otherwise the original is kept and not tried again.
@MainActor
final class DownloadShrinker {
    static let shared = DownloadShrinker()

    static let enabledKey = "downloads.shrink"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    private var task: Task<Void, Never>?

    /// Works through what's waiting, if it's a good moment. Called when a download finishes, the app
    /// comes to the front, or power is connected.
    func start() {
        guard task == nil, Self.isEnabled, Self.mayWork else { return }
        task = Task(priority: .utility) { [weak self] in
            await self?.work()
            self?.task = nil
        }
    }

    func stop() { task?.cancel() }

    /// The work, for a background task to wait on.
    func run() async {
        start()
        await task?.value
    }

    var hasWork: Bool { Self.isEnabled && next != nil }

    private var next: DownloadManager.Item? {
        DownloadManager.shared.items.last { $0.state == .finished && !$0.isAudio && $0.shrinkTried != true && PlaybackSession.current?.videoId != $0.id }
    }

    static var mayWork: Bool {
        guard AppleIntelligence.mayWorkNow, !PlaybackSession.anythingPlaying else { return false }
        #if DEBUG
        if CommandLine.arguments.contains("--demo-shrink") { return true }
        #endif
        return isCharging
    }

    private static var isCharging: Bool {
        #if os(iOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        return [.charging, .full].contains(UIDevice.current.batteryState)
        #else
        guard let source = IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String? else { return true }
        return source == kIOPSACPowerValue
        #endif
    }

    private func work() async {
        while !Task.isCancelled, Self.isEnabled, Self.mayWork, let item = next {
            guard let package = DownloadManager.shared.localPackage(for: item.id) else {
                DownloadManager.shared.shrunk(item.id, to: nil)
                continue
            }
            let folder = DownloadManager.sideFolder(for: item.id)
            do {
                let file = try await DownloadConverter.convert(package, into: folder) { await MainActor.run { Self.mayWork } }
                // Opened to watch meanwhile: the file it's playing from is left alone this time.
                guard PlaybackSession.current?.videoId != item.id, DownloadManager.shared.item(item.id) != nil else {
                    if let file { try? FileManager.default.removeItem(at: file) }
                    if DownloadManager.shared.item(item.id) == nil { try? FileManager.default.removeItem(at: folder) }
                    continue
                }
                DownloadManager.shared.shrunk(item.id, to: file)
            } catch is CancellationError {
                return  // another time
            } catch {
                Log.playback.notice("download kept as it is: \(error.logged, privacy: .public)")
                DownloadManager.shared.shrunk(item.id, to: nil)
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }
}

/// One download converted: H.264 in Apple's offline package to HEVC in an MP4.
enum DownloadConverter {
    enum Problem: LocalizedError {
        case unreadable, failed(String), looksDifferent(Double), notSmaller

        var errorDescription: String? {
            switch self {
            case .unreadable: "its streams couldn't be read"
            case .failed(let why): why
            case .looksDifferent(let score): "the smaller copy looked different (\(score))"
            case .notSmaller: "the smaller copy wasn't enough smaller"
            }
        }
    }

    /// The encoder's constant quality: high enough that the result can't be told from the original.
    private static let quality: Float = 0.6
    /// The least alike (structural similarity, 1 = identical) the new frames may be, on average and at worst.
    private static let leastAverage = 0.97, leastWorst = 0.94
    private static let patch = 320

    /// The new file, or nil when the package isn't H.264 (nothing to gain). Throws when the original is
    /// to be kept, `CancellationError` when it should be tried another time.
    static func convert(_ package: URL, into folder: URL, mayContinue: @escaping @Sendable () async -> Bool) async throws -> URL? {
        let files = FileManager.default
        let work = files.temporaryDirectory.appending(path: "shrink-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        // Room for the streams laid end to end and the new file.
        let originalSize = size(of: package)
        let free = (try? work.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? .max
        guard originalSize > 0, free > originalSize * 3 else { throw CancellationError() }
        guard let video = try join(package, stream: "0-", into: work.appending(path: "video.ts"), strippingTags: false),
              let audio = try join(package, stream: "1-", into: work.appending(path: "audio.aac"), strippingTags: true) else { throw Problem.unreadable }

        let source = AVURLAsset(url: video), sound = AVURLAsset(url: audio)
        guard let track = try await source.loadTracks(withMediaType: .video).first,
              let soundTrack = try await sound.loadTracks(withMediaType: .audio).first else { throw Problem.unreadable }
        guard let format = try await track.load(.formatDescriptions).first else { throw Problem.unreadable }
        guard CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264 else { return nil }
        let dimensions = try await track.load(.naturalSize)
        let seconds = try await source.load(.duration).seconds
        guard seconds.isFinite, seconds > 0, seconds < 86_400 * 2, dimensions.width > 0 else { throw Problem.unreadable }

        let reader = try AVAssetReader(asset: source)
        let frames = reader.outputProvider(for: AVAssetReaderTrackOutput(track: track, outputSettings: Self.pixels))
        let soundReader = try AVAssetReader(asset: sound)
        let soundFormat = try await soundTrack.load(.formatDescriptions).first
        let samples = soundReader.outputProvider(for: AVAssetReaderTrackOutput(track: soundTrack, outputSettings: nil))  // as it is

        let output = work.appending(path: "video.mp4")
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: dimensions.width, AVVideoHeightKey: dimensions.height,
            AVVideoCompressionPropertiesKey: [kVTCompressionPropertyKey_Quality as String: quality,
                                              AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel as String,
                                              AVVideoMaxKeyFrameIntervalDurationKey: 4],
        ], sourceFormatHint: format)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: soundFormat)
        guard writer.canAdd(picture), writer.canAdd(audioInput) else { throw Problem.failed("the encoder refused it") }
        let pictureReceiver = writer.inputReceiver(for: picture)
        let audioReceiver = writer.inputReceiver(for: audioInput)
        try writer.start()
        try reader.start()
        try soundReader.start()
        // Both streams are on one clock, which begins at zero.
        writer.startSession(atSourceTime: .zero)

        // Every so often a patch of the original is kept, to compare with the result.
        let every = max(1, Int(seconds * 30 / 24))
        var kept: [Int: [UInt8]] = [:]
        var count = 0
        do {
            async let soundDone: Void = copy(samples, into: audioReceiver)
            while let sample = try await frames.next() {
                if count % 60 == 0 {
                    try Task.checkCancellation()
                    guard await mayContinue() else { throw CancellationError() }
                }
                if count == 0, abs(sample.presentationTimeStamp.seconds) > 0.25 { throw Problem.unreadable }
                if count % every == every / 2 { kept[count] = patchOf(sample) }
                try await pictureReceiver.append(sample)
                count += 1
            }
            pictureReceiver.finish()
            try await soundDone
        } catch {
            reader.cancelReading()
            soundReader.cancelReading()
            writer.cancelWriting()
            throw error
        }
        guard reader.status == .completed, soundReader.status == .completed, count > 0 else { writer.cancelWriting(); throw Problem.unreadable }
        await writer.finishWriting()
        guard writer.status == .completed else { throw Problem.failed(writer.error?.localizedDescription ?? "it couldn't be written") }

        try await check(output, against: kept, frames: count, seconds: seconds)
        guard Double(size(of: output)) < Double(originalSize) * 0.8 else { throw Problem.notSmaller }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let place = folder.appending(path: "video.mp4")
        try? files.removeItem(at: place)
        try files.moveItem(at: output, to: place)
        // As the system's own downloads are: not in backups, as it can be downloaded again.
        var saved = place
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? saved.setResourceValues(values)
        return place
    }

    private static var pixels: [String: Any] { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] }

    private typealias Samples = AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>

    private static func copy(_ samples: sending Samples, into receiver: sending AVAssetWriterInput.SampleBufferReceiver) async throws {
        while let sample = try await samples.next() {
            try Task.checkCancellation()
            try await receiver.append(sample)
        }
        receiver.finish()
    }

    /// The package's stream, its pieces laid end to end in order. Sound pieces each begin with an ID3
    /// tag (their time), which is left out.
    private static func join(_ package: URL, stream prefix: String, into file: URL, strippingTags: Bool) throws -> URL? {
        let files = FileManager.default
        guard let folder = try files.contentsOfDirectory(at: package, includingPropertiesForKeys: nil).first(where: { $0.lastPathComponent.hasPrefix(prefix) }) else { return nil }
        /// "(111.25)_(0)_(5.62).frag": where the piece starts.
        func start(_ url: URL) -> Double? { Double(url.lastPathComponent.dropFirst().prefix { $0 != ")" }) }
        let pieces = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "frag" }
        let ordered = pieces.compactMap { piece in start(piece).map { (piece, $0) } }.sorted { $0.1 < $1.1 }
        guard !ordered.isEmpty, ordered.count == pieces.count else { return nil }
        guard files.createFile(atPath: file.path, contents: nil) else { return nil }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        for (piece, _) in ordered {
            try autoreleasepool {
                var data = try Data(contentsOf: piece, options: .mappedIfSafe)
                while strippingTags, data.count > 10, data.starts(with: [0x49, 0x44, 0x33]) {
                    let bytes = [UInt8](data.prefix(10))
                    let length = 10 + (Int(bytes[6]) << 21 | Int(bytes[7]) << 14 | Int(bytes[8]) << 7 | Int(bytes[9]))
                    guard length <= data.count else { break }
                    data = data.dropFirst(length)
                }
                try handle.write(contentsOf: data)
            }
        }
        return file
    }

    // MARK: Checking

    /// The new file plays for as long, has every frame, and its frames look like the original's.
    private static func check(_ file: URL, against kept: [Int: [UInt8]], frames: Int, seconds: Double) async throws {
        let asset = AVURLAsset(url: file)
        guard try await asset.load(.isPlayable), abs(try await asset.load(.duration).seconds - seconds) < 2.5,
              try await !asset.loadTracks(withMediaType: .audio).isEmpty,
              let track = try await asset.loadTracks(withMediaType: .video).first else { throw Problem.failed("the smaller copy doesn't play") }
        let reader = try AVAssetReader(asset: asset)
        let output = reader.outputProvider(for: AVAssetReaderTrackOutput(track: track, outputSettings: Self.pixels))
        try reader.start()
        var count = 0, scores: [Double] = []
        while let sample = try await output.next() {
            if count % 120 == 0 { try Task.checkCancellation() }
            if let original = kept[count] { scores.append(similarity(original, patchOf(sample))) }
            count += 1
        }
        guard reader.status == .completed, count == frames, !scores.isEmpty else { throw Problem.failed("the smaller copy is missing frames") }
        let average = scores.reduce(0, +) / Double(scores.count)
        guard average >= leastAverage, (scores.min() ?? 0) >= leastWorst else { throw Problem.looksDifferent(min(average, scores.min() ?? 0)) }
    }

    /// The brightness of a square from the middle of a frame, at full size.
    private static func patchOf(_ sample: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) -> [UInt8] {
        sample.withUnsafeSampleBuffer { $0.imageBuffer.map(patchOf) ?? [] }
    }

    private static func patchOf(_ buffer: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return [] }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let side = min(patch, width, height)
        let x = (width - side) / 2, y = (height - side) / 2
        var bytes = [UInt8](repeating: 0, count: side * side)
        bytes.withUnsafeMutableBytes { target in
            for row in 0..<side {
                memcpy(target.baseAddress! + row * side, base + (y + row) * stride + x, side)
            }
        }
        return bytes
    }

    /// Structural similarity (SSIM) over 8-pixel squares: 1 is identical.
    static func similarity(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        let side = Int(Double(a.count).squareRoot())
        let c1 = 6.5025, c2 = 58.5225
        var total = 0.0, squares = 0
        for top in stride(from: 0, to: side - 7, by: 8) {
            for left in stride(from: 0, to: side - 7, by: 8) {
                var sumA = 0.0, sumB = 0.0, sumAA = 0.0, sumBB = 0.0, sumAB = 0.0
                for row in top..<top + 8 {
                    for column in left..<left + 8 {
                        let x = Double(a[row * side + column]), y = Double(b[row * side + column])
                        sumA += x; sumB += y; sumAA += x * x; sumBB += y * y; sumAB += x * y
                    }
                }
                let meanA = sumA / 64, meanB = sumB / 64
                let varianceA = sumAA / 64 - meanA * meanA, varianceB = sumBB / 64 - meanB * meanB, shared = sumAB / 64 - meanA * meanB
                total += ((2 * meanA * meanB + c1) * (2 * shared + c2)) / ((meanA * meanA + meanB * meanB + c1) * (varianceA + varianceB + c2))
                squares += 1
            }
        }
        return squares > 0 ? total / Double(squares) : 0
    }

    private static func size(of url: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]), url.hasDirectoryPath || (try? url.checkResourceIsReachable()) == true else { return 0 }
        var total: Int64 = 0, any = false
        for case let file as URL in walker {
            any = true
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return any ? total : Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}
#endif
