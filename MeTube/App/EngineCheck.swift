#if DEBUG
import Foundation
import SwiftData

/// `MeTube --engine-check`: exercises the JavaScriptCore engine end to end (search, streams,
/// HLS index, related, comments, channel) and exits. Used after engine updates and in CI-style runs.
enum EngineCheck {
    static var isRequested: Bool {
        ["--engine-check", "--engine-self-test", "--feed-check", "--engine-update", "--takeout-check", "--library-check", "--data-check", "--hls-dump", "--download-test", "--find-in-info", "--license-check", "--recap-write-check", "--search-check", "--autoplay-check", "--widget-render", "--cloud-schema", "--shared-playlist-check", "--intelligence-bench", "--mood-bench", "--thumbnail-check", "--subtitle-check", "--dns-check", "--route-check", "--music-check", "--framing-check", "--notes-check", "--notes-bench", "--shazam-check", "--themes-check", "--slow-check", "--stream-check", "--perf-check", "--sync-report", "--library-find"].contains { CommandLine.arguments.contains($0) }
    }

    static func runAndExit() -> Never {
        if CommandLine.arguments.contains("--feed-check") { feedCheckAndExit() }
        if CommandLine.arguments.contains("--engine-self-test") { engineSelfTestAndExit() }
        #if DEBUG
        if CommandLine.arguments.contains("--sync-report") { MainActor.assumeIsolated { syncReportAndExit() } }
        // `--library-find "Artist|Title|seconds"`: an Apple Music library song looked for on YouTube, as mixes do.
        if let spec = DemoLaunch.value("--library-find") {
            let parts = spec.split(separator: "|").map(String.init)
            let favourite = AppleMusicLibrary.Favourite(title: parts.count > 1 ? parts[1] : "", artist: parts[0], seconds: parts.count > 2 ? Int(parts[2]) : nil, score: 1)
            Task {
                // `--raw`: what the searches gave, and how each result reads.
                if CommandLine.arguments.contains("--raw") {
                    for query in ["\(favourite.artist) \(favourite.title)", "\(favourite.artist) - Topic \(favourite.title)"] {
                        print("» \(query)")
                        for video in (try? await YouTubeEngine.shared.search(query))?.videos.prefix(8) ?? [] {
                            let credit = MusicMix.credit(video)
                            print("  \(video.duration ?? "-") · \(video.author ?? "") · \(credit.artist) — \(credit.name)")
                        }
                    }
                }
                let found = await LibraryFinds.look(for: favourite)
                print(found.map { "✓ \($0.title) · \($0.author ?? "") · \($0.duration ?? "") · \($0.id)" } ?? "✗ not found")
                exit(0)
            }
            RunLoop.main.run()
        }
        if CommandLine.arguments.contains("--dns-check") { dnsCheckAndExit() }
        if CommandLine.arguments.contains("--route-check") { routeCheckAndExit() }
        if CommandLine.arguments.contains("--music-check") { musicCheckAndExit() }
        if CommandLine.arguments.contains("--framing-check") { framingCheckAndExit() }
        #if !os(tvOS)
        if CommandLine.arguments.contains("--notes-check") { notesCheckAndExit() }
        if CommandLine.arguments.contains("--notes-bench") { notesBenchAndExit() }
        if CommandLine.arguments.contains("--shazam-check") { shazamCheckAndExit() }
        if CommandLine.arguments.contains("--themes-check") { themesCheckAndExit() }
        #if os(macOS)
        if CommandLine.arguments.contains("--slow-check") { slowCheckAndExit() }
        if CommandLine.arguments.contains("--perf-check") { perfCheckAndExit() }
        if CommandLine.arguments.contains("--stream-check") { streamCheckAndExit() }
        #endif
        #endif
        #endif
        #if os(macOS)
        if CommandLine.arguments.contains("--cloud-schema") { cloudSchemaAndExit() }
        #if DEBUG
        if CommandLine.arguments.contains("--intelligence-bench") { intelligenceBenchAndExit() }
        #if os(macOS)
        if CommandLine.arguments.contains("--mood-bench") { moodBenchAndExit() }
        if CommandLine.arguments.contains("--thumbnail-check") { thumbnailCheckAndExit() }
        #endif
        #endif
        if CommandLine.arguments.contains("--shared-playlist-check") { sharedPlaylistCheckAndExit() }
        #endif
        if CommandLine.arguments.contains("--engine-update") { updateAndExit() }
        if CommandLine.arguments.contains("--hls-dump") { hlsDumpAndExit() }
        if CommandLine.arguments.contains("--find-in-info") { findInInfoAndExit() }
        #if !os(tvOS)
        if CommandLine.arguments.contains("--license-check") { licenseCheckAndExit() }
        #endif
        #if DEBUG && !os(tvOS)
        if CommandLine.arguments.contains("--download-test") { DownloadTest.run() }
        if CommandLine.arguments.contains("--subtitle-check") { subtitleCheckAndExit() }
        #endif
        #if !os(tvOS)
        if CommandLine.arguments.contains("--takeout-check") { takeoutCheckAndExit() }
        if CommandLine.arguments.contains("--library-check") { libraryCheckAndExit() }
        if CommandLine.arguments.contains("--data-check") { dataCheckAndExit() }
        #if DEBUG
        if CommandLine.arguments.contains("--recap-write-check") { recapWriteCheckAndExit() }
        if CommandLine.arguments.contains("--search-check") { searchCheckAndExit() }
        if CommandLine.arguments.contains("--autoplay-check") { autoplayCheckAndExit() }
        if CommandLine.arguments.contains("--widget-render") { widgetRenderAndExit() }
        #endif
        #endif
        let done = DispatchSemaphore(value: 0)
        var failures = 0
        Task.detached {
            func check(_ name: String, _ body: () async throws -> String) async {
                let start = Date()
                do {
                    let detail = try await body()
                    print("✓ \(name) (\(Int(Date().timeIntervalSince(start) * 1000)) ms) \(detail)")
                } catch {
                    failures += 1
                    print("✗ \(name): \(error.localizedDescription)")
                }
            }
            let engine = YouTubeEngine.shared
            if let library = await engine.library() {
                print("youtubei.js \(library.version) (\(library.isBuiltIn ? "built in" : "downloaded"))")
            }
            var first: VideoSummary?
            await check("search") {
                let results = try await engine.search("blender donut tutorial").videos
                first = results.first
                guard results.count > 5, first?.channelId != nil else { throw URLError(.cannotParseResponse) }
                return "\(results.count) videos"
            }
            await check("search paging + suggestions") {
                let page = try await engine.search("lofi hip hop")
                guard let token = page.next else { throw URLError(.cannotParseResponse) }
                let more = try await engine.searchMore(token)
                let filtered = try await engine.search("lofi", filters: SearchFilters(uploadDate: .week))
                let suggestions = try await engine.searchSuggestions("never gonna")
                guard more.videos.count > 5, !suggestions.isEmpty else { throw URLError(.cannotParseResponse) }
                return "page 1: \(page.videos.count), page 2: \(more.videos.count), filtered next: \(filtered.next != nil), suggestions: \(suggestions.prefix(3).joined(separator: " | "))"
            }
            await check("search channels + playlists") {
                let channels = try await engine.search("woodworking", filters: SearchFilters(kind: .channels))
                guard let channel = channels.channels?.first, channel.id.hasPrefix("UC"), !channel.name.isEmpty,
                      channel.avatar != nil, let token = channels.next else { throw URLError(.cannotParseResponse) }
                let moreChannels = try await engine.searchMore(token)
                let lists = try await engine.search("woodworking hand plane", filters: SearchFilters(kind: .playlists))
                guard let list = lists.playlists?.first, !list.title.isEmpty, list.thumbnail != nil,
                      (moreChannels.channels?.count ?? 0) > 3 else { throw URLError(.cannotParseResponse) }
                let preview = try await engine.playlist(list.id, limit: 50)
                guard !preview.videos.isEmpty else { throw URLError(.cannotParseResponse) }
                return "\(channels.channels?.count ?? 0) channels (\(channel.name), \(channel.subscribers ?? "-")), next page \(moreChannels.channels?.count ?? 0); \(lists.playlists?.count ?? 0) playlists (\(list.title), \(list.videoCount ?? "-")), first \(preview.videos.count) of \(preview.videoCount ?? "?")"
            }
            guard let video = first else { done.signal(); return }
            await check("video + HLS (late segment)") {
                let details = try await engine.video(video.id)
                let source = try HLSSource(details: details)
                guard let manifest = source.manifestURL else { throw URLError(.resourceUnavailable) }
                let master = String(decoding: try await PrivateNetwork.session.data(from: manifest).0, as: UTF8.self)
                let adjusted = HLSSource.preferOriginalAudio(master)
                let variants = master.components(separatedBy: "\n").filter { $0.hasPrefix("#EXT-X-STREAM-INF") }
                // Seeking used to fail: googlevideo rejected anything past the first minute.
                guard let media = master.components(separatedBy: "\n").last(where: { $0.hasPrefix("https://") }),
                      let mediaURL = URL(string: media) else { throw URLError(.badURL) }
                let playlist = String(decoding: try await PrivateNetwork.session.data(from: mediaURL).0, as: UTF8.self)
                let segments = playlist.components(separatedBy: "\n").filter { $0.hasPrefix("https://") }
                let late = segments[segments.count * 9 / 10]
                let (_, response) = try await PrivateNetwork.session.data(from: URL(string: late)!)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "segment at 90% returned \(status)"]) }
                let defaults = adjusted.components(separatedBy: "\n").filter { $0.contains("TYPE=AUDIO") && $0.contains("DEFAULT=YES") }.count
                return "\(variants.count) variants, \(segments.count) segments, 90% segment 200, default audio tracks \(defaults)"
            }
            await check("watch extras") {
                let extras = try await engine.watchExtras(video.id)
                return "\(extras.related.count) related, category \(extras.category ?? "none")"
            }
            await check("video kind") {
                let song = try await engine.videoKind("fJ9rUzIMcZQ")  // Queen – Bohemian Rhapsody
                guard song.category == "Music", !song.isPodcast else { throw URLError(.cannotParseResponse, userInfo: [NSLocalizedDescriptionKey: "a song came back as \(song)"]) }
                return "a song is \(song.category ?? "?")"
            }
            await check("kinds for logged videos") {
                // Three real videos and one that doesn't exist, logged without a kind; a fourth viewing
                // already marked as music is left alone.
                let box = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let context = ModelContext(box)
                let logged = [("fJ9rUzIMcZQ", "Queen – Bohemian Rhapsody"), (video.id, video.title), ("jNQXAC9IVRw", "Me at the zoo"), ("zzzzzzzzzzz", "Gone")]
                for (offset, entry) in logged.enumerated() {
                    context.insert(WatchSession(videoId: entry.0, title: entry.1, channelId: nil, channelName: nil,
                                                startedAt: Date.now.addingTimeInterval(-Double(offset) * 60), lengthSeconds: nil))
                }
                context.insert(WatchSession(videoId: "fJ9rUzIMcZQ", title: "Queen – Bohemian Rhapsody", channelId: nil, channelName: nil, lengthSeconds: nil))
                try context.save()
                let maintenance = LibraryMaintenance(modelContainer: box)
                let ids = await maintenance.videosWithoutKind(limit: 10, skipping: [])
                let (tags, silent, lengths, _) = await VideoKinds.ask(ids)
                await maintenance.setKinds(tags)
                // Lengths come with the answers (Recap times imported viewings by them).
                guard (lengths["jNQXAC9IVRw"] ?? 0) > 0 else {
                    throw URLError(.cannotParseResponse, userInfo: [NSLocalizedDescriptionKey: "no length for jNQXAC9IVRw: \(lengths)"])
                }
                let after = try ModelContext(box).fetch(FetchDescriptor<WatchSession>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))
                let kinds = after.map { $0.kind ?? "-" }
                guard ids.count == 4, tags["fJ9rUzIMcZQ"] == WatchKind.music, tags["jNQXAC9IVRw"]?.hasPrefix(WatchKind.categoryPrefix) == true,
                      silent == ["zzzzzzzzzzz"], kinds.filter({ $0 == WatchKind.music }).count == 2, kinds.filter({ $0 == "-" }).count == 1 else {
                    throw URLError(.cannotParseResponse, userInfo: [NSLocalizedDescriptionKey: "ids \(ids), tags \(tags), silent \(silent), kinds \(kinds)"])
                }
                return "\(tags.sorted { $0.key < $1.key }.map(\.value).joined(separator: ", ")); no answer for \(silent.count)"
            }
            await check("comments") {
                let page = try await engine.comments(video.id)
                return "\(page.comments.count) comments, more: \(page.next != nil)"
            }
            await check("channel") {
                let page = try await engine.channel(video.channelId!)
                var moreCount = 0
                if let token = page.next { moreCount = try await engine.channelVideos(continuation: token).videos.count }
                return "\(page.name): \(page.videos.count) + \(moreCount) videos"
            }
            await check("subscription RSS feed") {
                do {
                    let videos = try await RSSFeed.fetch(channelId: video.channelId!)
                    guard !videos.isEmpty else { throw URLError(.zeroByteResource) }
                    return "\(videos.count) uploads (Shorts removed), newest \(videos.first?.published ?? "?")"
                } catch {
                    throw NSError(domain: "RSS", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(error)"])
                }
            }
            done.signal()
        }
        done.wait()
        exit(failures == 0 ? 0 : 1)
    }

    /// `MeTube --feed-check`: runs the real subscription feed against the local library.
    static func feedCheckAndExit() -> Never {
        Task { @MainActor in
            let container = LibraryStore.makeContainer()
            let subs = (try? container.mainContext.fetch(FetchDescriptor<Subscription>())) ?? []
            let feed = FeedModel()
            let start = Date()
            await feed.refresh(channels: subs.map { ($0.channelId, $0.name) })
            let calendar = Calendar.current
            let today = feed.videos.filter { $0.publishedDate.map(calendar.isDateInToday) ?? false }.count
            print("channels: \(subs.count), videos: \(feed.videos.count), today: \(today), failed: \(feed.failedChannels.count) \(feed.failedChannels.prefix(5)), \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            exit(feed.failedChannels.isEmpty ? 0 : 1)
        }
        dispatchMain()
    }

    /// `MeTube --engine-self-test`: the checks a new youtubei.js release must pass, run on the built-in one
    /// (about ten requests to YouTube), and exit.
    static func engineSelfTestAndExit() -> Never {
        Task { @MainActor in
            guard let library = EngineLibrary.builtIn else { print("no built-in engine"); exit(2) }
            let failures = await EngineSelfTest.run(YouTubeEngine(library: library), expecting: library.version)
            print(failures.isEmpty ? "youtubei.js \(library.version) passed" : failures.map { "✗ \($0)" }.joined(separator: "\n"))
            exit(failures.isEmpty ? 0 : 1)
        }
        while true { RunLoop.main.run(until: .now + 0.1) }
    }

    /// `MeTube --engine-update [version]`: run the in-app updater once (optionally for a specific
    /// youtubei.js release), print what happened, and exit.
    static func updateAndExit() -> Never {
        let args = CommandLine.arguments
        let index = args.firstIndex(of: "--engine-update")!
        let version = index + 1 < args.count && !args[index + 1].hasPrefix("-") ? args[index + 1] : nil
        // The updater runs on the main actor, so keep the main run loop turning instead of blocking it.
        var finished = false
        Task { @MainActor in
            let updater = EngineUpdater.shared
            await updater.check(version: version)
            print("result: \(updater.message ?? "-")")
            let running = await YouTubeEngine.shared.library()
            print("running: youtubei.js \(running?.version ?? "?") (\(running?.isBuiltIn == true ? "built in" : "downloaded"))")
            let check = try? await YouTubeEngine.shared.search("lofi").videos
            print("search with running engine: \(check?.count ?? 0) results")
            finished = true
        }
        while !finished { RunLoop.main.run(until: .now + 0.1) }
        exit(0)
    }

    #if !os(tvOS)
    /// `MeTube --takeout-check <folder>`: imports a Takeout export into a throwaway in-memory library
    /// (never the real one), prints what came in, and exits.
    static func takeoutCheckAndExit() -> Never {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--takeout-check"), index + 1 < args.count else {
            print("usage: --takeout-check <folder>"); exit(2)
        }
        let folder = URL(fileURLWithPath: args[index + 1])
        var finished = false
        Task { @MainActor in
            do {
                let container = try ModelContainer(for: LibraryStore.schema,
                                                   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let context = container.mainContext
                let (result, snapshot) = try TakeoutImporter.run(from: folder, into: context, profile: Profiles.currentId, previous: nil)
                print(result.summary)
                let subs = try context.fetch(FetchDescriptor<Subscription>())
                let lists = try context.fetch(FetchDescriptor<Playlist>())
                let items = try context.fetch(FetchDescriptor<PlaylistItem>())
                let history = try context.fetch(FetchDescriptor<WatchRecord>(sortBy: [SortDescriptor(\.lastWatched, order: .reverse)]))
                print("subscriptions: \(subs.map(\.name).sorted())")
                print("playlists: \(lists.map { list in "\(list.name) (\(items.filter { $0.playlistId == list.playlistId }.count))" }.sorted())")
                print("history: \(history.prefix(3).map { "\($0.title) — \($0.author ?? "?")" })")
                let again = try TakeoutImporter.run(from: folder, into: context, profile: Profiles.currentId, previous: snapshot)
                print("second import (should change nothing): \(again.result.summary)")
            } catch {
                print("error: \(error.localizedDescription)")
            }
            finished = true
        }
        while !finished { RunLoop.main.run(until: .now + 0.1) }
        exit(0)
    }
    #endif

    /// `--hls-dump <id>`: prints the video's HLS master playlist and the start of one variant playlist.
    static func hlsDumpAndExit() -> Never {
        let args = CommandLine.arguments
        let id = args.firstIndex(of: "--hls-dump").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "dQw4w9WgXcQ"
        var finished = false
        Task {
            do {
                let details = try await YouTubeEngine.shared.video(id)
                guard let master = details.hlsManifestUrl.flatMap(URL.init(string:)) else { print("no HLS"); finished = true; return }
                print("=== URL \(master.absoluteString)")
                let text = String(decoding: try await PrivateNetwork.session.data(from: master).0, as: UTF8.self)
                print("=== MASTER\n" + text.split(separator: "\n").map { String($0.prefix(220)) }.joined(separator: "\n"))
                for prefix in ["#EXT-X-MEDIA", "https://"] {
                    guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }) else { continue }
                    let urlText = prefix == "https://" ? String(line) : (line.components(separatedBy: "URI=\"").last?.components(separatedBy: "\"").first ?? "")
                    guard let url = URL(string: urlText) else { continue }
                    let media = String(decoding: try await PrivateNetwork.session.data(from: url).0, as: UTF8.self)
                    let lines = media.split(separator: "\n")
                    print("=== MEDIA (\(prefix)) \(lines.count) lines\n" + lines.prefix(14).map { String($0.prefix(200)) }.joined(separator: "\n"))
                    print("... last: " + lines.suffix(3).map { String($0.prefix(120)) }.joined(separator: " | "))
                }
            } catch { print("error: \(error)") }
            finished = true
        }
        while !finished { RunLoop.main.run(until: .now + 0.1) }
        exit(0)
    }

    /// `--find-in-info <id> <phrase>`: where a phrase occurs in the watch response (debugging).
    static func findInInfoAndExit() -> Never {
        let args = CommandLine.arguments
        let i = args.firstIndex(of: "--find-in-info")!
        let id = args[i + 1], phrase = args[i + 2]
        var finished = false
        Task {
            struct Result: Decodable { let hits: [String] }
            do {
                let r = try await YouTubeEngine.shared.call("findInInfo", ["id": id, "phrase": phrase, "client": args.count > i + 3 ? args[i + 3] : ""], as: Result.self)
                r.hits.forEach { print($0) }
                if r.hits.isEmpty { print("no hits") }
            } catch { print("error: \(error)") }
            finished = true
        }
        while !finished { RunLoop.main.run(until: .now + 0.1) }
        exit(0)
    }

    #if !os(tvOS)
    /// `--license-check <id>...`: what MeTube concludes about each video's licence.
    static func licenseCheckAndExit() -> Never {
        let args = CommandLine.arguments
        let ids = Array(args[(args.firstIndex(of: "--license-check")! + 1)...])
        var finished = false
        Task { @MainActor in
            for id in ids { print(id, await VideoLicense.fetch(id)) }
            finished = true
        }
        while !finished { RunLoop.main.run(until: .now + 0.1) }
        exit(0)
    }
    #endif
}
#endif
