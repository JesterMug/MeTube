import Foundation
import os

/// Keeps youtubei.js current from inside the app, on every device, with no rebuild:
/// at launch and every 12 hours it asks npm for the latest release. A newer one is downloaded,
/// checked against npm's SHA-512, and tested against live YouTube in a separate engine
/// (search, a stream that plays past the first minute, watch page, channel, comments, playlists…).
/// Only if it can do all the running version can does the app switch to it; otherwise it keeps the
/// working version and won't retry that release for a day. One that stops working later is given up too. The built-in copy is always there as a fallback.
@MainActor @Observable
final class EngineUpdater {
    static let shared = EngineUpdater()

    private(set) var running: EngineLibrary?
    private(set) var isChecking = false
    private(set) var lastChecked: Date?
    private(set) var message: String?

    @ObservationIgnored private var loop: Task<Void, Never>?

    private init() {
        lastChecked = State.load().lastChecked
    }

    /// Called once at launch.
    func start() {
        guard loop == nil else { return }
        loop = Task {
            running = await YouTubeEngine.shared.library()
            try? await Task.sleep(for: .seconds(15))  // let the first screen load first
            while !Task.isCancelled {
                // (Never checked: counted from when it first wanted to.)
                if UserDefaults.standard.object(forKey: Self.wantedKey) == nil { UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: Self.wantedKey) }
                let wanted = Date.now.timeIntervalSince1970 - UserDefaults.standard.double(forKey: Self.wantedKey)
                if Self.isDue(since: lastChecked.map { Date.now.timeIntervalSince($0) }, wanted: wanted, isMobile: Connection.shared.isMobile, isLowData: Connection.shared.isLowData) { await check() }
                await stepBackIfBroken()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// Twice a day. Never by itself in Low Data Mode, and over mobile data only once a week has gone by
    /// without Wi-Fi: YouTube's changes reach everyone, and a player that no longer works costs more than
    /// the few megabytes an update takes.
    nonisolated static func isDue(since checked: TimeInterval?, wanted: TimeInterval, isMobile: Bool, isLowData: Bool) -> Bool {
        guard !isLowData else { return false }
        if isMobile { return (checked ?? wanted) > 7 * 86_400 }
        return (checked ?? .infinity) > 12 * 3600
    }

    private static let wantedKey = "engineUpdate.wantedSince"

    /// Check now (Settings › Check for Update). With `version`, try that exact release (debug/testing).
    /// `asked`: by hand, so a release that was turned down (Use Built-In Version) may be taken again.
    func check(version: String? = nil, asked: Bool = false) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        running = await YouTubeEngine.shared.library()
        if asked { State.change { $0.declined = nil } }

        do {
            let release = try await EngineLibrary.release(version ?? "latest")
            // Answered: checked. (Unanswered, offline say, it's asked again in an hour, not in twelve.)
            let state = State.change { $0.lastChecked = .now }
            lastChecked = state.lastChecked
            // (It names files, and goes into the script: nothing but a version.)
            guard release.version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else {
                message = "The update couldn't be read."
                return
            }
            let current = running?.version ?? "0"
            guard version != nil || EngineLibrary.isNewer(release.version, than: current) else {
                message = "Up to date."
                log("up to date (\(current))")
                return
            }
            // Turned down here: not put back by itself.
            if version == nil, state.declined?.contains(release.version) == true {
                message = "Using the built-in youtubei.js."
                return
            }
            if version == nil, let rejectedAt = state.rejected[release.version], Date.now.timeIntervalSince(rejectedAt) < 24 * 3600 {
                message = "youtubei.js \(release.version) didn't pass its checks. KoTube tries again later."
                return
            }
            message = "Testing youtubei.js \(release.version)…"
            log("trying \(release.version) (running \(current))")
            let script: String
            do {
                script = try await EngineLibrary.download(release)
            } catch {
                // A release we can't use as-is (no browser bundle, bad checksum) counts as failing its checks.
                State.reject(release.version, reason: error.localizedDescription)
                message = "youtubei.js \(release.version) can't be used: \(error.localizedDescription)"
                log("rejected \(release.version): \(error.localizedDescription)")
                return
            }

            try FileManager.default.createDirectory(at: EngineLibrary.directory, withIntermediateDirectories: true)
            let candidateURL = EngineLibrary.directory.appending(path: "candidate-\(release.version).js")
            try Data(script.utf8).write(to: candidateURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: candidateURL) }

            let candidate = EngineLibrary(version: release.version, url: candidateURL, isBuiltIn: false)
            var failures = await EngineSelfTest.run(YouTubeEngine(library: candidate), expecting: release.version)
            // Something the running version can't do either (YouTube away, or changed under both) isn't
            // held against the new one, unless it's what KoTube can't do without.
            if !failures.isEmpty, !failures.contains(where: \.isEssential), let running {
                let same = await EngineSelfTest.run(YouTubeEngine(library: running), expecting: running.version)
                failures = EngineSelfTest.broken(by: failures, before: same)
            }
            guard failures.isEmpty else {
                let reason = failures.map(\.description).joined(separator: "; ")
                State.reject(release.version, reason: reason)
                message = "youtubei.js \(release.version) failed: \(failures[0])"
                log("rejected \(release.version): \(reason)")
                return
            }

            let finalURL = EngineLibrary.downloadedURL(for: release.version)
            try? FileManager.default.removeItem(at: finalURL)
            try FileManager.default.copyItem(at: candidateURL, to: finalURL)
            State.change { updated in
                updated.activeVersion = release.version
                updated.rejected[release.version] = nil
                updated.declined?.remove(release.version)
            }
            removeOldDownloads(keeping: release.version)

            let library = EngineLibrary(version: release.version, url: finalURL, isBuiltIn: false)
            YouTubeEngine.shared.reload(with: library)
            running = library
            message = "Updated to youtubei.js \(release.version)."
            log("switched to \(release.version)")
        } catch {
            message = "Couldn't check for updates: \(error.localizedDescription)"
            log("check failed: \(error.localizedDescription)")
        }
    }

    @ObservationIgnored private var lastLookedInto = Date.distantPast

    /// Parts of YouTube keep failing on a downloaded release that passed its checks: it's checked again
    /// beside the version it replaced, and given up when that one still works.
    func stepBackIfBroken() async {
        // (Checking plays videos' openings: not over mobile data or in Low Data Mode.)
        guard !isChecking, let active = running, !active.isBuiltIn, !active.isPack, Connection.isUp, !Connection.shared.isMobile, !Connection.shared.isLowData, EngineHealth.shared.looksBroken,
              Date.now.timeIntervalSince(lastLookedInto) > 6 * 3600 else { return }
        isChecking = true
        defer { isChecking = false }
        lastLookedInto = .now
        var without = State.load()
        without.activeVersion = nil
        guard let before = EngineLibrary.preferred(state: without), before != active else { return }
        let failures = await EngineSelfTest.run(YouTubeEngine(library: active), expecting: active.version)
        guard !failures.isEmpty else { return EngineHealth.shared.forget() }
        let same = await EngineSelfTest.run(YouTubeEngine(library: before), expecting: before.version)
        let broken = EngineSelfTest.broken(by: failures, before: same)
        guard !broken.isEmpty else { return log("\(active.version) and \(before.version) fail alike") }
        let reason = broken.map(\.description).joined(separator: "; ")
        State.reject(active.version, reason: reason)
        YouTubeEngine.shared.reload(with: before)
        EngineHealth.shared.forget()
        running = before
        message = "youtubei.js \(active.version) stopped working. Using \(before.version)."
        log("stepped back from \(active.version) to \(before.version): \(reason)")
    }

    /// Settings › Check for Update: youtubei.js releases, then the engine pack from Apple.
    func checkEverything() async {
        await check(asked: true)
        if let arrived = await EnginePack.checkNow() { message = arrived }
    }

    func refreshRunning() async { running = await YouTubeEngine.shared.library() }

    /// Go back to the built-in youtubei.js (Settings › Use Built-In Version).
    func useBuiltIn() {
        guard let builtIn = EngineLibrary.builtIn else { return }
        State.change { state in
            if let active = state.activeVersion { state.declined = (state.declined ?? []).union([active]) }
            state.activeVersion = nil
        }
        YouTubeEngine.shared.reload(with: builtIn)
        running = builtIn
        message = "Using the built-in youtubei.js \(builtIn.version)."
    }

    private func removeOldDownloads(keeping version: String) {
        let keep = EngineLibrary.downloadedURL(for: version).lastPathComponent
        let files = (try? FileManager.default.contentsOfDirectory(at: EngineLibrary.directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix("youtubei-") && file.lastPathComponent != keep {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func log(_ text: String) { Log.engine.info("update: \(Log.clean(text), privacy: .public)") }

    // MARK: Persistent state (per device)

    struct State: Codable {
        var activeVersion: String?
        var lastChecked: Date?
        /// Releases that failed their checks, with when; retried after a day.
        var rejected: [String: Date] = [:]
        /// Releases turned down by hand (Use Built-In Version): not taken again until an update is asked for.
        var declined: Set<String>?

        private static var file: URL { EngineLibrary.directory.appending(path: "state.json") }

        static func load() -> State {
            guard let data = try? Data(contentsOf: file), let state = try? JSONDecoder().decode(State.self, from: data) else { return State() }
            return state
        }

        private func save() {
            try? FileManager.default.createDirectory(at: EngineLibrary.directory, withIntermediateDirectories: true)
            try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
        }

        /// One change at a time: these come from the main thread and the engine's own.
        private static let lock = OSAllocatedUnfairLock()
        @discardableResult
        static func change(_ body: (inout State) -> Void) -> State {
            lock.withLock {
                var state = load()
                body(&state)
                state.save()
                return state
            }
        }

        static func reject(_ version: String, reason: String) {
            change { state in
                state.rejected[version] = .now
                if state.activeVersion == version { state.activeVersion = nil }
            }
        }
    }
}

/// The checks a youtubei.js release must pass before the app switches to it. Returns failure messages.
enum EngineSelfTest {
    struct Failure: Sendable, Equatable, CustomStringConvertible {
        var part: String
        var why: String
        /// Finding and playing videos: a release that can't is never taken.
        var isEssential: Bool { ["load", "search", "playback"].contains(part) }
        var description: String { part == "load" ? why : "\(part): \(why)" }
    }

    /// What one version can't do that the other still can.
    static func broken(by failures: [Failure], before: [Failure]) -> [Failure] {
        let parts = Set(before.map(\.part))
        // (The other doesn't even load, or can't search: it says nothing of the rest.)
        guard !before.contains(where: { $0.part == "load" || $0.part == "search" }) else { return failures.filter(\.isEssential).filter { !parts.contains($0.part) } }
        return failures.filter { !parts.contains($0.part) }
    }

    static func run(_ engine: YouTubeEngine, expecting version: String) async -> [Failure] {
        var failures: [Failure] = []
        // Make sure the engine really loaded this release before testing it.
        guard let loaded = await engine.library(), loaded.version == version else {
            return [Failure(part: "load", why: "youtubei.js \(version) didn't load")]
        }
        func check(_ name: String, _ body: () async throws -> Void) async {
            do { try await body() } catch { failures.append(Failure(part: name, why: error.localizedDescription)) }
        }
        /// Works for any of a few videos: one that's live, age-limited or just taken down says nothing about
        /// the engine, and mustn't turn a good release away.
        func check(_ name: String, any videos: [VideoSummary], _ body: (VideoSummary) async throws -> Void) async {
            await check(name) {
                var refusal: Error = URLError(.resourceUnavailable)
                for video in videos {
                    do { return try await body(video) } catch { refusal = error }
                }
                throw refusal
            }
        }
        var tried: [VideoSummary] = []
        await check("search") {
            let results = try await engine.search("documentary").videos
            // (With a length: a live one or a premiere has none.)
            tried = Array(results.filter { $0.channelId?.hasPrefix("UC") == true && $0.duration?.contains(":") == true }.prefix(3))
            guard results.count > 5, !tried.isEmpty else { throw URLError(.cannotParseResponse) }
        }
        guard !tried.isEmpty else { return failures }
        await check("playback", any: tried) { video in
            let details = try await engine.video(video.id)
            let source = try HLSSource(details: details)
            guard let manifest = source.manifestURL else { throw URLError(.resourceUnavailable) }
            // The stream must keep working past the first minute (seeking).
            let master = String(decoding: try await PrivateNetwork.session.data(from: manifest).0, as: UTF8.self)
            guard let media = master.split(separator: "\n").last(where: { $0.hasPrefix("https://") }).flatMap({ URL(string: String($0)) })
            else { throw URLError(.badURL) }
            let playlist = String(decoding: try await PrivateNetwork.session.data(from: media).0, as: UTF8.self)
            let segments = playlist.split(separator: "\n").filter { $0.hasPrefix("https://") }
            guard segments.count > 2, let late = URL(string: String(segments[segments.count * 9 / 10])) else { throw URLError(.cannotParseResponse) }
            let (_, response) = try await PrivateNetwork.session.data(from: late)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        }
        await check("watch page", any: tried) { video in
            let extras = try await engine.watchExtras(video.id)
            guard !extras.related.isEmpty else { throw URLError(.cannotParseResponse) }
        }
        await check("channel", any: tried) { video in
            guard let channel = video.channelId else { throw URLError(.cannotParseResponse) }
            let page = try await engine.channel(channel)
            guard !page.videos.isEmpty else { throw URLError(.cannotParseResponse) }
        }
        await check("suggestions") {
            guard try await !engine.searchSuggestions("documentary").isEmpty else { throw URLError(.cannotParseResponse) }
        }
        await check("comments", any: tried) { video in
            // (A video can have its comments turned off: one with none is no failure, one that can't be read is.)
            _ = try await engine.comments(video.id)
        }
        await check("playlist", any: tried) { video in
            // Every channel's uploads are a playlist of their own.
            guard let channel = video.channelId, channel.hasPrefix("UC") else { throw URLError(.cannotParseResponse) }
            let uploads = try await engine.playlist("UU" + channel.dropFirst(2), limit: 20)
            guard !uploads.videos.isEmpty else { throw URLError(.cannotParseResponse) }
        }
        await check("lengths", any: tried) { video in
            guard let found = try await engine.several([video.id]).videos.first(where: { $0.id == video.id }), found.duration.flatMap(parseDuration) ?? 0 > 0 else { throw URLError(.cannotParseResponse) }
        }
        return failures
    }
}

/// Whether the running engine keeps failing at something, counted from its own answers.
final class EngineHealth: Sendable {
    static let shared = EngineHealth()

    /// Failures in a row for each part of it, since that part last worked.
    struct Tally: Sendable, Equatable {
        private(set) var inARow: [String: Int] = [:]
        static let many = 4

        mutating func worked(_ part: String) { inARow[part] = nil }
        mutating func failed(_ part: String) { inARow[part, default: 0] += 1 }
        /// One video that can't be played says nothing: the same part, time after time, does.
        var looksBroken: Bool { inARow.values.contains { $0 >= Self.many } }
    }

    private let tally = OSAllocatedUnfairLock(initialState: Tally())

    /// Whether an error says something of the engine, and not of one video (private, removed, members only),
    /// a list kept too long, or this connection (the bot check): an old playlist has many such in a row.
    static func isEngines(_ error: Error) -> Bool {
        guard [.refused, .stoppedPartWay].contains(PlaybackProblem(error, afterStreamFailure: false)) else { return false }
        return error.localizedDescription.range(of: "list has expired|not a bot", options: [.regularExpression, .caseInsensitive]) == nil
    }

    func worked(_ part: String) { tally.withLock { $0.worked(part) } }
    func failed(_ part: String) {
        // (No connection: nothing to do with the engine.)
        guard Connection.isUp else { return }
        let isBroken = tally.withLock { tally in
            tally.failed(part)
            return tally.looksBroken
        }
        // (Each time, since it may be put off until there's Wi-Fi. It looks into it every six hours at most.)
        if isBroken { Task { @MainActor in await EngineUpdater.shared.stepBackIfBroken() } }
    }
    func forget() { tally.withLock { $0 = Tally() } }
    var looksBroken: Bool { tally.withLock { $0.looksBroken } }
}
