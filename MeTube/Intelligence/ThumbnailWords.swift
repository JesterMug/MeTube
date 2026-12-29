#if !os(tvOS)
import Foundation
import FoundationModels
import ImageIO
import os

/// What a video is about, in a few words, read by Apple Intelligence from its thumbnail and title
/// together ("How Google Tracks Everything You Do" → google, tracking, privacy; "Getting 1% better
/// every day" → math, progress). Titles often don't say what a video is ("NO NO NO NO", "I can't
/// believe this"); with the picture, the model usually can. Pick for Me's moods and the topics behind
/// Top Picks and Browse match these words as well as the title's.
///
/// Asked about the picture alone, the model listed what's in it ("earth" for a video about privacy
/// with a globe on it, "burrito" for a design lesson using a menu), which matched the wrong moods.
///
/// Read once per video and kept (a few words each, in the language titles are matched in), and only
/// for videos something is about to look at: Watch Later when Pick for Me opens, the feed when Top
/// Picks are worked out. Reading is background work nobody waits for, done the way the rest of
/// KoTube's model work is (see `AppleIntelligence.rest()`): one picture at a time with seconds off
/// in between, none while a video plays, in Low Power Mode or when the device is warm, and at most
/// a few dozen per launch. Anything not read yet simply matches by its title, as before.
enum ThumbnailWords {
    /// The words for this video, or none (not read yet, or nothing to say).
    nonisolated static func of(_ videoId: String) -> [String] {
        VideoNotes.of(videoId).map { $0.topics.flatMap(Topic.words) } ?? store.withLock { $0.words[videoId] ?? [] }
    }

    /// Read these videos when there's a moment (the most wanted first; ones already read are skipped).
    @MainActor static func want(_ videos: [VideoSummary]) {
        // (Each is a small request to YouTube: never over mobile data, or in Low Data Mode.)
        guard AppleIntelligence.isReady, canSee, !Connection.shared.isMobile, !Connection.shared.isLowData else { return }
        let fresh = videos.filter { VideoNotes.of($0.id) == nil && !VideoNotes.isDone($0.id) && !$0.title.isEmpty }
        let waiting = Set(queue.map(\.id))
        queue = (fresh.filter { !waiting.contains($0.id) }.map { (id: $0.id, title: $0.title) } + queue).prefix(queueLimit).map { $0 }
        guard reader == nil, !queue.isEmpty, readThisLaunch < launchLimit, !GetToKnow.shared.isRunning else { return }
        reader = Task(priority: .utility) {
            await readQueue()
            reader = nil
        }
    }

    // MARK: Reading

    private static let launchLimit = 40
    private static let queueLimit = 120
    @MainActor private static var queue: [(id: String, title: String)] = []
    @MainActor private static var reader: Task<Void, Never>?
    @MainActor private static var readThisLaunch = 0

    /// Whether the on-device model takes pictures (it does from iOS 27 and macOS 27 where Apple
    /// Intelligence runs).
    private static var canSee: Bool { SystemLanguageModel.default.capabilities.contains(.vision) }

    @MainActor private static func readQueue() async {
        var unsaved = 0
        while let video = queue.first, readThisLaunch < launchLimit, !GetToKnow.shared.isRunning, AppleIntelligence.isReady, !Connection.shared.isMobile, !Connection.shared.isLowData,
              await AppleIntelligence.rest() {
            // (Others can have been put in front of it while the chip rested.)
            queue.removeAll { $0.id == video.id }
            if VideoNotes.isDone(video.id) { continue }
            // (Each try counts, read or not: a run of videos that can't be fetched isn't asked for one after another.)
            readThisLaunch += 1
            guard let note = await VideoNotes.read(video.id, title: video.title) else { continue }  // not fetched: tried another time
            VideoNotes.add(note, for: video.id)
            unsaved += 1
            if unsaved >= 20 { VideoNotes.save(); unsaved = 0 }
        }
        if unsaved > 0 { VideoNotes.save() }
    }

    // MARK: Keeping

    private struct Known: Codable {
        /// Video ID → its picture's words.
        var words: [String: [String]] = [:]
    }

    /// Kept per language: words are matched against titles in the device's language.
    private static var file: URL {
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        return URL.cachesDirectory.appending(path: "MeTube/video-words-\(language).json")
    }

    private static let store = OSAllocatedUnfairLock<Known>(initialState: {
        guard let data = try? Data(contentsOf: file), let known = try? JSONDecoder().decode(Known.self, from: data) else { return Known() }
        return known
    }())
}
#endif
