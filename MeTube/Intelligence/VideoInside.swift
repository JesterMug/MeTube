#if !os(tvOS)
import CoreGraphics
import Foundation
import NaturalLanguage
import os

/// What happens inside a video: what's said across the whole of it, from its captions, and a few
/// stills from along it. Read with the rest of it (`VideoNotes`), and not kept beyond a few words.
enum VideoInside {
    static let sections = 6

    struct Said: Codable, Sendable, Equatable {
        /// A line from each part of the video, as it's said.
        var lines: [String]
        /// Each part's own words: what's named there more than elsewhere.
        var outline: [[String]]
    }

    /// What's said: the most telling moments of each sixth, and of where it's replayed most.
    ///
    /// YouTube soon refuses anyone asking for captions by the dozen, so few are asked for (`CaptionReading`),
    /// and those of what's being watched first.
    static func said(_ id: String, title: String, length: Int?, replayed: Double?) async -> Said? {
        if let heard = VideoNotes.heard(id) { return heard }
        guard !EngineRest.asides.isRefused(), CaptionReading.mayRead(.catchingUp) else { return nil }
        guard let tracks = try? await YouTubeEngine.shared.quietly({ try await $0.captionTracks(id) }), let track = track(among: tracks, title: title),
              let data = try? await HLSSource.captionData(for: track), !Task.isCancelled else { return nil }
        let cues = HLSSource.cues(fromJSON3: data).map { (at: Double($0.start) / 1000, text: $0.text) }
        return Self.said(cues, length: Double(length ?? 0), replayed: replayed)
    }

    /// The video being watched: what's said in it is kept for when it's read. From its captions; where
    /// YouTube has none or won't give them, from a few short stretches of its sound, written down here.
    @MainActor static func hear(_ details: VideoDetails) {
        guard TasteProfile.isEnabled, AppleIntelligence.isReady, !details.isLive, !Connection.shared.isMobile, !Connection.shared.isLowData,
              let length = details.lengthSeconds, length > 120, VideoNotes.heard(details.id) == nil, VideoNotes.of(details.id)?.outline == nil else { return }
        let track = track(among: details.captions, title: details.title).flatMap { CaptionReading.mayRead(.watching) ? $0 : nil }
        let manifest = details.hlsManifestUrl.flatMap(URL.init(string:))
        let era = VideoNotes.era
        Task.detached(priority: .utility) {
            if let track, let data = try? await HLSSource.captionData(for: track),
               let said = said(HLSSource.cues(fromJSON3: data).map { (at: Double($0.start) / 1000, text: $0.text) }, length: Double(length), replayed: nil) {
                VideoNotes.hear(said, for: details.id, since: era)
                VideoNotes.save()
                await GetToKnow.shared.heardSomething()
                return
            }
            // (A little while in, so nothing's spent on a video that's left at once.)
            try? await Task.sleep(for: .seconds(30))
            // (As things are now, half a minute on: not as they were when it started.)
            guard let manifest, VideoNotes.heard(details.id) == nil, TasteProfile.isEnabled else { return }
            await MainActor.run {
                guard DeviceCaptions.track != nil, PlaybackSession.current?.videoId == details.id else { return }
                listenLater(Waiting(id: details.id, manifest: manifest, length: Double(length), era: era))
            }
        }
    }

    /// A video to be listened to once nothing is playing.
    private struct Waiting {
        var id: String
        var manifest: URL
        var length: Double
        var era: Int
        var since = Date.now
    }

    @MainActor private static var waiting: [Waiting] = []
    @MainActor private static var listener: Task<Void, Never>?
    /// The last few: after a long run of videos, the rest aren't worth the wait. Their links last a few hours.
    private static let mostWaiting = 4, linksLast: TimeInterval = 4 * 3600

    /// Writing down sound works the chip hard: never beside the video itself, or the next one. It waits for
    /// a pause, and stops between two parts when something starts playing.
    @MainActor private static func listenLater(_ video: Waiting) {
        waiting.removeAll { $0.id == video.id }
        waiting = (waiting + [video]).suffix(mostWaiting)
        guard listener == nil else { return }
        listener = Task(priority: .utility) {
            defer { listener = nil }
            while !waiting.isEmpty {
                try? await Task.sleep(for: .seconds(15))
                waiting.removeAll { Date.now.timeIntervalSince($0.since) > linksLast || VideoNotes.heard($0.id) != nil }
                guard !PlaybackSession.anythingPlaying, Listening.mayListenNow, let video = waiting.last else { continue }
                guard TasteProfile.isEnabled, !Connection.shared.isMobile, !Connection.shared.isLowData, Listening.take() else { waiting = []; return }
                do {
                    let heard = try await DeviceCaptions.samples(manifest: video.manifest, count: sections, seconds: 20) { await !PlaybackSession.anythingPlaying }
                    waiting.removeAll { $0.id == video.id }
                    guard let said = said(heard, length: video.length, replayed: nil) else { continue }
                    Log.intelligence.notice("heard \(heard.count, privacy: .public) lines of a video by ear")
                    VideoNotes.hear(said, for: video.id, since: video.era)
                    VideoNotes.save()
                    GetToKnow.shared.heardSomething()
                } catch is CancellationError {
                    continue
                } catch {
                    waiting.removeAll { $0.id == video.id }
                }
            }
        }
    }

    /// Captions the player fetched to show: what's said is known from those, with nothing more asked for.
    @MainActor static func heard(_ cues: [HLSSource.Cue], in details: VideoDetails) {
        guard TasteProfile.isEnabled, !cues.isEmpty, let length = details.lengthSeconds, length > 120, VideoNotes.heard(details.id) == nil,
              VideoNotes.of(details.id)?.outline == nil else { return }
        let lines = cues.map { (at: Double($0.start) / 1000, text: $0.text) }
        let era = VideoNotes.era
        Task.detached(priority: .utility) {
            guard let said = said(lines, length: Double(length), replayed: nil) else { return }
            VideoNotes.hear(said, for: details.id, since: era)
            VideoNotes.save()
            await GetToKnow.shared.heardSomething()
        }
    }

    /// Writing down a video's sound to know what it's about: only with the speech model here, on Wi-Fi, cool,
    /// not in Low Power Mode, and a few dozen a day at most.
    enum Listening {
        private static let key = "taste.listened"
        private static let most = 30

        @MainActor static var mayListenNow: Bool {
            let process = ProcessInfo.processInfo
            return DeviceCaptions.track != nil && !process.isLowPowerModeEnabled && AppleIntelligence.isCoolEnough
        }

        /// One of today's, if any are left.
        static func take(now: Date = .now) -> Bool {
            let today = Int(now.timeIntervalSince1970 / 86_400)
            let used = taken.withLock { taken -> Int? in
                let used = taken.first == today ? taken.last ?? 0 : 0
                guard used < most else { return nil }
                taken = [today, used + 1]
                return used + 1
            }
            guard let used else { return false }
            // (With the lock let go of: see `ShortVideos.note`.)
            UserDefaults.standard.set([today, used], forKey: key)
            return true
        }

        /// The day, and how many that day.
        private static let taken = OSAllocatedUnfairLock(initialState: UserDefaults.standard.array(forKey: key) as? [Int] ?? [])
    }

    /// The language it's spoken in, as near as can be told: the title's, then the device's, then English.
    static func track(among tracks: [CaptionTrack], title: String) -> CaptionTrack? {
        let wanted = [VideoNotes.language(of: title), Locale.current.language.languageCode?.identifier, "en"].compactMap { $0 }
        for language in wanted {
            let matching = tracks.filter { $0.language.hasPrefix(language) }
            if let track = matching.first(where: { !$0.isAuto }) ?? matching.first { return track }
        }
        return tracks.count == 1 ? tracks[0] : tracks.first { $0.isAuto && !$0.name.contains("(") } ?? tracks.first
    }

    static func said(_ cues: [(at: Double, text: String)], length: Double, replayed: Double?) -> Said? {
        let end = max(length, cues.last?.at ?? 0)
        guard end >= 20, !cues.isEmpty else { return nil }
        // In stretches of a dozen seconds or so: long enough to say something, short enough to choose between.
        var stretches: [(at: Double, text: String)] = []
        for cue in cues {
            let text = cue.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !text.hasPrefix("["), !text.hasPrefix("♪") else { continue }
            if let last = stretches.last, cue.at - last.at < 14, last.text.count + text.count < 200 { stretches[stretches.count - 1].text += " " + text } else { stretches.append((cue.at, text)) }
        }
        guard stretches.count >= 2 else { return nil }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        let names = stretches.map { nouns(in: $0.text, with: tagger) }
        var spread: [String: Int] = [:]
        for words in names { for word in Set(words) { spread[word, default: 0] += 1 } }
        func part(_ at: Double) -> Int { min(sections - 1, max(0, Int(at / end * Double(sections)))) }
        // Telling: names things that come up again, without being all it ever says.
        func worth(_ index: Int) -> Double {
            Set(names[index]).reduce(0) { sum, word in
                let share = Double(spread[word] ?? 1) / Double(stretches.count)
                return sum + ((spread[word] ?? 0) >= 2 && share < 0.5 ? 1.5 : 0.6)
            }
        }
        var lines: [String] = [], outline = [[String]](repeating: [], count: sections)
        for section in 0..<sections {
            let here = stretches.indices.filter { part(stretches[$0].at) == section }
            if let best = here.max(by: { worth($0) < worth($1) }) { lines.append(String(stretches[best].text.prefix(180))) }
            var counts: [String: Int] = [:]
            for index in here { for word in names[index] { counts[word, default: 0] += 1 } }
            outline[section] = counts.filter { $0.value >= 2 && !Topic.isGeneral($0.key) }
                .sorted { (Double($0.value) / Double(max(1, spread[$0.key] ?? 1)) * Double($0.value), $1.key) > (Double($1.value) / Double(max(1, spread[$1.key] ?? 1)) * Double($1.value), $0.key) }
                .prefix(4).map(\.key)
        }
        if let replayed, let best = stretches.indices.filter({ abs(stretches[$0].at / end - replayed) < 0.03 }).max(by: { worth($0) < worth($1) }) {
            let line = String(stretches[best].text.prefix(180))
            if !lines.contains(line) { lines.append(line) }
        }
        return Said(lines: lines, outline: outline)
    }

    private static func nouns(in text: String, with tagger: NLTagger) -> [String] {
        tagger.string = text
        var found: [String] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]) { tag, range in
            if tag == .noun || tag == .otherWord {
                let word = text[range].lowercased()
                if word.count >= 4, !TitleWords.common.contains(word) { found.append(word) }
            }
            return true
        }
        return found
    }

    /// Its thumbnail and stills from a quarter, half and three quarters of the way, on one sheet.
    static func sheet(_ id: String) async -> CGImage? {
        async let first = picture(id, "mqdefault"), one = picture(id, "mq1"), two = picture(id, "mq2"), three = picture(id, "mq3")
        let pictures = await [first, one, two, three]
        guard let cover = pictures[0] else { return nil }
        guard pictures.compactMap({ $0 }).count == 4,
              let context = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return cover }
        for (index, picture) in pictures.enumerated() {
            guard let picture else { continue }
            context.draw(picture, in: CGRect(x: index % 2 * 320, y: index < 2 ? 180 : 0, width: 320, height: 180))
        }
        return context.makeImage() ?? cover
    }

    private static func picture(_ id: String, _ name: String) async -> CGImage? {
        guard let url = URL(string: "https://i.ytimg.com/vi/\(id)/\(name).jpg") else { return nil }
        return await ImageCache.shared.image(for: url, maxPixels: 320)
    }
}
#endif
