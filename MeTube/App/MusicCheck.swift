#if DEBUG
import Foundation

extension EngineCheck {
    /// `--music-check <id> <id> …`: for each video, the names worked out for its song, what's found on
    /// Apple Music, and the radio Autoplay would play after it.
    static func musicCheckAndExit() -> Never {
        let args = CommandLine.arguments
        let ids = args.drop { $0 != "--music-check" }.dropFirst().prefix { !$0.hasPrefix("-") }
        Task { @MainActor in
            for id in ids {
                guard let details = try? await YouTubeEngine.shared.video(id, avoid: [], route: nil) else { print("\(id): no details"); continue }
                let extras = try? await YouTubeEngine.shared.watchExtras(id)
                let radio = extras?.category == "Music" ? try? await YouTubeEngine.shared.musicRadio(id) : nil
                let credits = [extras?.song, radio?.song].compactMap { $0 }
                let names = AppleMusic.names(title: details.title, channel: details.author, credits: credits)
                print("## \(details.title) | \(details.author ?? "?") | \(details.lengthSeconds ?? 0)s | \(extras?.category ?? "?")")
                for credit in credits { print("   credit: \(credit.title ?? "-") by \(credit.artist ?? "-") \(credit.artists ?? [])") }
                print("   names: \(names.songs) by \(names.artists)")
                if extras?.category == "Music" {
                    let found = await AppleMusic.shared.song(videoId: id + UUID().uuidString, title: details.title, channel: details.author, length: details.lengthSeconds, credits: credits)
                    print("   apple: \(found.map { "\($0.title) — \($0.artist) \($0.url.absoluteString)" } ?? "NOT FOUND")")
                }
                if let radio {
                    let current = VideoSummary(id: id, title: details.title, author: details.author, channelId: details.channelId, duration: nil, thumbnail: nil, views: nil, published: nil)
                    let lineup = Autoplay.radioLineup(after: current, radio: radio.tracks, played: [], library: Autoplay.Library())
                    print("   radio: \(radio.tracks.count) → \(lineup.count): " + lineup.prefix(6).map { "\($0.title) (\($0.author ?? "?"))" }.joined(separator: " · "))
                }
            }
            exit(0)
        }
        dispatchMain()
    }
}
#endif

#if DEBUG
extension EngineCheck {
    /// `--framing-check <id> …`: the picture and subject chosen for Continue Watching.
    static func framingCheckAndExit() -> Never {
        let ids = CommandLine.arguments.drop { $0 != "--framing-check" }.dropFirst().prefix { !$0.hasPrefix("-") }
        Task {
            await HeroFraming.shared.forgetAll()
            for id in ids {
                let start = Date.now
                let thumbnail = await HeroFraming.shared.choice(for: id, preferred: nil)
                let still = await HeroFraming.shared.choice(for: id, preferred: 2)
                print("\(id): thumbnail \(thumbnail.map { "(\($0.x), \($0.y))" } ?? "-")  still \(still.map { "\($0.still) (\($0.x), \($0.y))" } ?? "-")  \(Int(Date.now.timeIntervalSince(start) * 1000)) ms")
            }
            exit(0)
        }
        dispatchMain()
    }
}
#endif

#if DEBUG && !os(tvOS)
extension EngineCheck {
    /// `--notes-check <id or search:words> …`: what Apple Intelligence says each video is, and whether
    /// it would be picked for a calm mood.
    static func notesCheckAndExit() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        let args = CommandLine.arguments.drop { $0 != "--notes-check" }.dropFirst().prefix { !$0.hasPrefix("-") }
        Task { @MainActor in
            guard AppleIntelligence.isReady else { print("Apple Intelligence isn't available here: \(AppleIntelligence.status)"); exit(0) }
            let calm = try? await PickForMe.ask(for: "something calm and relaxing")
            print("calm: moods \(calm?.moods ?? []) words \(calm?.words ?? [])")
            for arg in args {
                var video = VideoSummary(id: arg, title: "", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)
                if arg.hasPrefix("search:"), let found = try? await YouTubeEngine.shared.search(String(arg.dropFirst(7))).videos.first { video = found }
                let start = Date.now
                guard let note = await VideoNotes.read(video.id, title: video.title) else { print("\(arg): not read"); continue }
                let fits = calm.map { PickForMe.match(video, $0, note: note) != nil } ?? false
                print("\n\(video.title.isEmpty ? video.id : video.title)  [\(String(format: "%.1f", Date.now.timeIntervalSince(start))) s]\n   \(note.kind) · \(note.topics.joined(separator: " ")) · \(note.moods.joined(separator: " ")) · energy \(note.energy) serious \(note.seriousness) dark \(note.isDark) · \(note.people.joined(separator: ", ")) \(note.genre ?? "")\n   \(note.style ?? "-") level \(note.level.map(String.init) ?? "-")\n   inside: \(note.outline.map { $0.map { $0.joined(separator: " ") }.joined(separator: " | ") } ?? "-")\n   calm: \(fits)")
            }
            exit(0)
        }
        dispatchMain()
    }
}
#endif

#if DEBUG && !os(tvOS)
extension EngineCheck {
    /// `--shazam-check <id> …`: names each video's song by its sound. `--themes-check`: the themes for
    /// the record of a made-up viewer.
    static func shazamCheckAndExit() -> Never {
        let ids = CommandLine.arguments.drop { $0 != "--shazam-check" }.dropFirst().prefix { !$0.hasPrefix("-") }
        Task { @MainActor in
            for id in ids {
                guard let details = try? await YouTubeEngine.shared.video(id) else { print("\(id): no details"); continue }
                let start = Date.now
                let song = await SongFinder.song(videoId: id, manifest: details.hlsManifestUrl.flatMap(URL.init(string:)), length: details.lengthSeconds ?? 200)
                print("\(details.title): \(song.map { "\($0.title) — \($0.artist) \($0.url)" } ?? "not named") (\(Int(Date.now.timeIntervalSince(start) * 1000)) ms)")
            }
            exit(0)
        }
        dispatchMain()
    }

    static func themesCheckAndExit() -> Never {
        Task { @MainActor in
            var record = TasteProfile()
            record.topics = ["chess", "endgame", "opening", "whale", "ocean", "dolphin", "iphone", "laptop", "keyboard", "guitar", "piano", "sourdough", "ramen", "grandmaster"]
                .map { TasteProfile.Entry(name: $0, weight: 0.5, evidence: 3, trend: 0, first: .now, last: .now) }
            let start = Date.now
            let themes = await TasteThemes.named(for: record)
            print(themes?.map { "\($0.name): \($0.topics.joined(separator: ", "))" }.joined(separator: "\n") ?? "none", "(\(Int(Date.now.timeIntervalSince(start) * 1000)) ms)")
            exit(0)
        }
        dispatchMain()
    }
}
#endif
