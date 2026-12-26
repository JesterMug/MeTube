#if !os(tvOS)
import AVFoundation
import CoreMedia
import Foundation
import os
import Speech

/// Captions made on this device, for videos YouTube has none for. The video's smallest audio stream is
/// fetched (about a third of a megabyte a minute) and Apple's on-device speech model writes down what's
/// said, word by word with timings, which are cut into caption lines. Nothing is sent anywhere.
///
/// It starts where you are and works ahead (then from the start up to there), handing back lines as
/// they're made: the first within a second or two, the rest far faster than the video plays (over 60×
/// on a Mac). It stays at most two minutes ahead of the model, so the sound waiting to be read never
/// grows, and stops when the stream it feeds is dropped. Finished captions are kept per video.
enum DeviceCaptions {
    static let trackURL = "kotube:device-captions"

    /// The caption track that stands for these (in the player's menu); nil where speech can't be
    /// written down here: no speech model, or none for the device's language (`findLanguages()`).
    static var track: CaptionTrack? {
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        guard SpeechTranscriber.isAvailable, languages.withLock({ $0.contains(language) }) else { return nil }
        return CaptionTrack(url: trackURL, language: Locale.current.language.languageCode?.identifier ?? "en",
                            name: "Transcribed", isAuto: true)
    }

    static func isDeviceTrack(_ track: CaptionTrack) -> Bool { track.url == trackURL }

    /// The languages this device's speech model can write down, found once at launch (a quick question
    /// to the system); until then none are offered.
    private static let languages = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    static func findLanguages() async {
        guard SpeechTranscriber.isAvailable else { return }
        let found = Set(await SpeechTranscriber.supportedLocales.compactMap { $0.language.languageCode?.identifier })
        languages.withLock { $0 = found }
    }

    enum Event {
        /// The speech model for this language is being downloaded (the first time only).
        case preparing
        /// Every line made so far, in order.
        case cues([HLSSource.Cue])
        /// All of the video is done.
        case finished
    }

    enum Failure: LocalizedError {
        case unsupportedLanguage(String)
        case noAudio

        var errorDescription: String? {
            switch self {
            case .unsupportedLanguage(let name): "Captions can't be made on this device for videos in \(name) yet."
            case .noAudio: "Captions couldn't be made for this video."
            }
        }
    }

    /// Captions for a video, from `position` (seconds) on. Cancelled when the stream is dropped.
    static func make(videoId: String, manifest: URL?, from position: Double, keeping known: [HLSSource.Cue] = []) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            let work = Task.detached(priority: .userInitiated) {
                do {
                    try await run(videoId: videoId, manifest: manifest, from: position, known: known, continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? CancellationError() : error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    /// Finished captions kept from before, if any.
    static func saved(_ videoId: String) -> [HLSSource.Cue]? {
        guard let data = try? Data(contentsOf: file(videoId)), let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.complete else { return nil }
        return saved.cues.map { HLSSource.Cue(start: $0.s, end: $0.e, text: $0.t) }
    }

    // MARK: Making them

    private static func run(videoId: String, manifest: URL?, from position: Double, known: [HLSSource.Cue],
                            _ continuation: AsyncThrowingStream<Event, Error>.Continuation) async throws {
        if let saved = saved(videoId) {
            continuation.yield(.cues(saved))
            continuation.yield(.finished)
            return
        }
        guard let manifest else { throw Failure.noAudio }
        let master = String(decoding: try await PrivateNetwork.session.data(from: manifest).0, as: UTF8.self)
        guard let audio = HLSSource.speechAudio(in: master, relativeTo: manifest) else { throw Failure.noAudio }

        // The language the video's sound is in, as YouTube says; otherwise the device's own.
        let spoken = Locale(identifier: audio.language ?? Locale.current.language.languageCode?.identifier ?? "en")
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: spoken) else {
            throw Failure.unsupportedLanguage(Locale.current.localizedString(forLanguageCode: spoken.language.languageCode?.identifier ?? "") ?? "this language")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if await AssetInventory.status(forModules: [transcriber]) != .installed,
           let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            continuation.yield(.preparing)
            try await request.downloadAndInstall()
        }

        let segments = try await mediaSegments(audio.url)
        guard !segments.isEmpty, let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw Failure.noAudio }
        let progress = OSAllocatedUnfairLock(initialState: Progress(cues: known))
        // From the segment playing now to the end, then from the start up to there: two passes, as the
        // model only takes sound that comes after what it has already heard.
        let first = segments.lastIndex { $0.start <= position } ?? 0
        for (pass, run) in [segments[first...], segments[..<first]].enumerated() where !run.isEmpty {
            let module = pass == 0 ? transcriber : SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            try await transcribe(Array(run), with: module, format: format, into: progress, continuation)
        }
        let cues = progress.withLock { $0.cues }
        save(cues, for: videoId)
        continuation.yield(.cues(cues))
        continuation.yield(.finished)
    }

    /// One unbroken run of segments through a fresh analyzer, adding its lines as they're finished.
    private static func transcribe(_ run: [(url: URL, start: Double, duration: Double)], with transcriber: SpeechTranscriber, format: AVAudioFormat,
                                   into progress: OSAllocatedUnfairLock<Progress>, _ continuation: AsyncThrowingStream<Event, Error>.Continuation) async throws {
        let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.start(inputSequence: input)
        let finished = OSAllocatedUnfairLock(initialState: -Double.infinity)
        let reading = Task {
            for try await result in transcriber.results {
                let end = result.range.end.seconds
                if end.isFinite { finished.withLock { $0 = max($0, end) } }
                let lines = Self.lines(in: result)
                let all = progress.withLock { progress in
                    progress.add(lines)
                    return progress.cues
                }
                continuation.yield(.cues(all))
            }
        }
        defer { reading.cancel() }

        // Fed a few segments at a time, never more than two minutes ahead of what the model has heard.
        // (Paced by what it has heard, not by finished lines: it holds a line open until it hears how it
        // ends, so waiting for lines before feeding more would wait for ever.)
        var fedThrough: Double?
        var gaveUpAt: Double?
        for chunk in stride(from: 0, to: run.count, by: 4).map({ Array(run[$0..<min($0 + 4, run.count)]) }) {
            try Task.checkCancellation()
            // (Where the model doesn't say how far it has heard, its last finished line stands in, for half
            // a minute at most: sound is never fetched and decoded far faster than it's being heard.)
            var waited = 0.0
            while let fed = fedThrough {
                let said = await analyzer.volatileRange?.end.seconds
                let heard = said.flatMap { $0.isFinite ? $0 : nil }
                if let heard {
                    guard fed - heard > 120 else { break }
                } else {
                    // (Nothing said yet, or nothing more since the last wait ran out: a stretch without
                    // speech isn't held up.)
                    let last = finished.withLock { $0 }
                    guard last.isFinite, last != gaveUpAt, fed - last > 120 else { break }
                    guard waited < 30 else { gaveUpAt = last; break }
                    waited += 0.3
                }
                try await Task.sleep(for: .milliseconds(300))
            }
            var adts = Data()
            for segment in chunk { adts.append(TransportStream.adtsAudio(in: try await PrivateNetwork.session.data(from: segment.url).0)) }
            let start = chunk[0].start, length = chunk.reduce(0) { $0 + $1.duration }
            // (Exactly as long as its place in the video, filled out with silence: the pieces follow on from
            // each other, so one that came up short, or empty, would bring every line after it forward.)
            guard let buffer = filledOut(try decode(adts, to: format, lasting: length), to: length, format: format) else { continue }
            // Only the first piece is given its time: the rest follow on, each cut to its playlist
            // length, so the timing doesn't drift over a long video.
            feed.yield(AnalyzerInput(buffer: buffer, bufferStartTime: fedThrough == nil ? CMTime(seconds: start, preferredTimescale: 1000) : nil))
            fedThrough = start + length
        }
        feed.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        try await reading.value
    }

    private struct Progress {
        var cues: [HLSSource.Cue]

        mutating func add(_ lines: [HLSSource.Cue]) {
            guard !lines.isEmpty else { return }
            // Lines already there (from before a restart) for the same moments give way to the new.
            let first = lines[0].start, last = lines[lines.count - 1].end
            cues.removeAll { $0.start >= first && $0.start < last }
            cues.append(contentsOf: lines)
            cues.sort { $0.start < $1.start }
            for index in cues.indices.dropLast() where cues[index].end > cues[index + 1].start {
                cues[index].end = cues[index + 1].start
            }
        }
    }

    /// The audio rendition's segments, each with where it starts in the video.
    private static func mediaSegments(_ url: URL) async throws -> [(url: URL, start: Double, duration: Double)] {
        let playlist = String(decoding: try await PrivateNetwork.session.data(from: url).0, as: UTF8.self)
        var segments: [(url: URL, start: Double, duration: Double)] = []
        var duration = 0.0, start = 0.0
        for line in playlist.split(separator: "\n") {
            if line.hasPrefix("#EXTINF:") {
                // (From YouTube's list: "nan", "inf" or a negative length is read as none, never sized from.)
                let said = Double(line.dropFirst(8).split(separator: ",").first ?? "") ?? 0
                duration = said.isFinite && said > 0 && said < 3600 ? said : 0
            } else if !line.hasPrefix("#"), let segment = URL(string: String(line), relativeTo: url)?.absoluteURL {
                segments.append((segment, start, duration))
                start += duration
            }
        }
        return segments
    }

    /// AAC (ADTS) bytes as one buffer in the speech model's format, `seconds` long: decoding adds a
    /// few hundredths of a second of start-up silence, taken off the front.
    private static func decode(_ adts: Data, to format: AVAudioFormat, lasting seconds: Double) throws -> AVAudioPCMBuffer? {
        guard !adts.isEmpty else { return nil }
        let file = FileManager.default.temporaryDirectory.appending(path: "device-captions-\(UUID().uuidString).aac")
        try adts.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let audio = try AVAudioFile(forReading: file)
        guard let source = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)) else { return nil }
        try audio.read(into: source)
        guard let converter = AVAudioConverter(from: source.format, to: format) else { return nil }
        let capacity = AVAudioFrameCount(Double(source.frameLength) * format.sampleRate / source.format.sampleRate) + 1024
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var given = false
        var failure: NSError?
        converter.convert(to: converted, error: &failure) { _, status in
            if given { status.pointee = .endOfStream; return nil }
            given = true
            status.pointee = .haveData
            return source
        }
        if let failure { throw failure }
        let wanted = AVAudioFrameCount(seconds * format.sampleRate)
        guard converted.frameLength > wanted, wanted > 0, let trimmed = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: wanted) else { return converted }
        let extra = Int(converted.frameLength - wanted)
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        let from = converted.audioBufferList.pointee.mBuffers, to = trimmed.mutableAudioBufferList.pointee.mBuffers
        guard let source = from.mData, let destination = to.mData else { return converted }
        destination.copyMemory(from: source.advanced(by: extra * bytesPerFrame), byteCount: Int(wanted) * bytesPerFrame)
        trimmed.frameLength = wanted
        return trimmed
    }

    /// `sound` with silence after it up to `seconds` (all silence when there's none).
    static func filledOut(_ sound: AVAudioPCMBuffer?, to seconds: Double, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let wanted = AVAudioFrameCount(max(seconds, 0) * format.sampleRate), have = sound?.frameLength ?? 0
        if let sound, have >= wanted { return sound }
        guard wanted > 0, let whole = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: wanted) else { return sound }
        whole.frameLength = wanted
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        let target = UnsafeMutableAudioBufferListPointer(whole.mutableAudioBufferList)
        let source = sound.map { UnsafeMutableAudioBufferListPointer($0.mutableAudioBufferList) }
        for index in target.indices {
            guard let data = target[index].mData else { continue }
            memset(data, 0, Int(wanted) * bytesPerFrame)
            if let source, source.indices.contains(index), let from = source[index].mData { memcpy(data, from, Int(have) * bytesPerFrame) }
        }
        return whole
    }

    /// A few seconds of a video's sound, for naming a song by it (`SongFinder`).
    /// `start`: where in the video it really begins (a piece of the stream's own).
    static func sample(manifest: URL, at position: Double, seconds: Double) async throws -> (sound: AVAudioPCMBuffer, start: Double)? {
        let master = String(decoding: try await PrivateNetwork.session.data(from: manifest).0, as: UTF8.self)
        guard let audio = HLSSource.speechAudio(in: master, relativeTo: manifest) else { return nil }
        let segments = try await mediaSegments(audio.url)
        guard let first = segments.lastIndex(where: { $0.start <= position }),
              let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else { return nil }
        var adts = Data(), length = 0.0
        for segment in segments[first...] where length < seconds {
            adts.append(TransportStream.adtsAudio(in: try await PrivateNetwork.session.data(from: segment.url).0))
            length += segment.duration
        }
        guard let sound = try decode(adts, to: format, lasting: min(length, seconds)) else { return nil }
        return (sound, segments[first].start)
    }

    /// What's said at a few moments of a video, written down here: a short stretch from the middle of each of
    /// `count` equal parts. For knowing what it's about, not for showing: about two minutes of sound in all
    /// (under a megabyte), a few seconds' work.
    /// `mayGoOn` is asked before each part: stopped there when it says no.
    static func samples(manifest: URL, count: Int, seconds: Double, mayGoOn: @Sendable () async -> Bool = { true }) async throws -> [(at: Double, text: String)] {
        let master = String(decoding: try await PrivateNetwork.session.data(from: manifest).0, as: UTF8.self)
        guard let audio = HLSSource.speechAudio(in: master, relativeTo: manifest) else { throw Failure.noAudio }
        let spoken = Locale(identifier: audio.language ?? Locale.current.language.languageCode?.identifier ?? "en")
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: spoken) else { throw Failure.unsupportedLanguage(spoken.identifier) }
        // (Only with the speech model already here: it isn't fetched for this.)
        let probe = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        guard await AssetInventory.status(forModules: [probe]) == .installed else { throw Failure.noAudio }
        let segments = try await mediaSegments(audio.url)
        guard let end = segments.last.map({ $0.start + $0.duration }), end > 60,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe]) else { throw Failure.noAudio }
        var heard: [(at: Double, text: String)] = []
        for part in 0..<count {
            try Task.checkCancellation()
            guard await mayGoOn() else { throw CancellationError() }
            let from = end * (Double(part) + 0.5) / Double(count) - seconds / 2
            guard let first = segments.lastIndex(where: { $0.start <= from }) else { continue }
            var run: [(url: URL, start: Double, duration: Double)] = [], length = 0.0
            for segment in segments[first...] where length < seconds { run.append(segment); length += segment.duration }
            let progress = OSAllocatedUnfairLock(initialState: Progress(cues: []))
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            let (unused, continuation) = AsyncThrowingStream<Event, Error>.makeStream()
            _ = unused
            try await transcribe(run, with: transcriber, format: format, into: progress, continuation)
            continuation.finish()
            heard += progress.withLock { $0.cues }.map { (Double($0.start) / 1000, $0.text) }
        }
        return heard
    }

    private static func endsSentence(_ text: String) -> Bool {
        [".", "?", "!"].contains(text.trimmingCharacters(in: .whitespaces).last.map(String.init) ?? "")
    }

    /// A result cut into caption lines: a new line at a pause, after a sentence once the line has some
    /// length, or when it would run past two short lines or six seconds.
    private static func lines(in result: SpeechTranscriber.Result) -> [HLSSource.Cue] {
        var lines: [HLSSource.Cue] = []
        var text = "", start: Double?, end = 0.0
        func close() {
            guard let begun = start else { return }
            let words = text.trimmingCharacters(in: .whitespaces)
            if !words.isEmpty {
                // Held a moment past the last word (the next line cuts it short if it comes sooner).
                lines.append(HLSSource.Cue(start: Int(begun * 1000), end: Int(max(end + 0.6, begun + 1.2) * 1000), text: words))
            }
            text = ""; start = nil
        }
        for run in result.text.runs {
            let word = String(result.text[run.range].characters)
            guard let range = run.audioTimeRange else { text += word; continue }
            let (from, to) = (range.start.seconds, range.end.seconds)
            if let begun = start {
                let sentenceDone = text.count >= 36 && endsSentence(text)
                // A word that finishes the sentence may run the line a little long, rather than being
                // left alone on the next one.
                let finishing = endsSentence(word) && text.count + word.count <= 92 && to - begun <= 7.5
                if (text.count + word.count > 80 || to - begun > 6) && !finishing || from - end > 0.8 || sentenceDone { close() }
            }
            if start == nil { start = from }
            text += word
            end = to
        }
        close()
        return lines
    }

    // MARK: Keeping them

    private struct Saved: Codable {
        struct Line: Codable { let s: Int; let e: Int; let t: String }
        let cues: [Line]
        let complete: Bool
    }

    private static func file(_ videoId: String) -> URL {
        URL.cachesDirectory.appending(path: "MeTube/Captions/\(Incoming.fileName(for: videoId)).json")
    }

    private static func save(_ cues: [HLSSource.Cue], for videoId: String) {
        let saved = Saved(cues: cues.map { Saved.Line(s: $0.start, e: $0.end, t: $0.text) }, complete: true)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        let url = file(videoId)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
#endif
