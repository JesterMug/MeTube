import Foundation
import os

/// Keeps youtubei.js current from inside the app, on every device, with no rebuild:
/// at launch and every 12 hours it asks npm for the latest release. A newer one is downloaded,
/// checked against npm's SHA-512, and tested against live YouTube in a separate engine
/// (search, a stream that plays past the first minute, watch page, channel). Only if every
/// check passes does the app switch to it; otherwise it keeps the working version and won't
/// retry that release for a day. The built-in copy is always there as a fallback.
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
                if (lastChecked.map { Date.now.timeIntervalSince($0) > 12 * 3600 }) ?? true {
                    await check()
                }
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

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
                message = "youtubei.js \(release.version) didn't pass its checks; will retry later."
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
            let failures = await EngineSelfTest.run(YouTubeEngine(library: candidate), expecting: release.version)
            guard failures.isEmpty else {
                State.reject(release.version, reason: failures.joined(separator: "; "))
                message = "youtubei.js \(release.version) failed: \(failures.first ?? "")"
                log("rejected \(release.version): \(failures.joined(separator: "; "))")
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

    private func log(_ text: String) { Log.engine.info("update: \(text, privacy: .public)") }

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
    static func run(_ engine: YouTubeEngine, expecting version: String) async -> [String] {
        var failures: [String] = []
        // Make sure the engine really loaded this release before testing it.
        guard let loaded = await engine.library(), loaded.version == version else {
            return ["youtubei.js \(version) didn't load"]
        }
        func check(_ name: String, _ body: () async throws -> Void) async {
            do { try await body() } catch { failures.append("\(name): \(error.localizedDescription)") }
        }
        var first: VideoSummary?
        await check("search") {
            let results = try await engine.search("documentary").videos
            first = results.first { $0.channelId != nil }
            guard results.count > 5, first != nil else { throw URLError(.cannotParseResponse) }
        }
        guard let video = first else { return failures }
        await check("playback") {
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
        await check("watch page") {
            let extras = try await engine.watchExtras(video.id)
            guard !extras.related.isEmpty else { throw URLError(.cannotParseResponse) }
        }
        await check("channel") {
            guard let channel = video.channelId else { throw URLError(.cannotParseResponse) }
            let page = try await engine.channel(channel)
            guard !page.videos.isEmpty else { throw URLError(.cannotParseResponse) }
        }
        return failures
    }
}
