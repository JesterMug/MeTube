import Foundation
@preconcurrency import JavaScriptCore
import Security

/// Hosts youtubei.js in a JavaScriptCore context: `engine.js` (MeTube's glue and polyfills) plus a
/// youtubei.js library script, either built in or a newer release the app downloaded (`EngineUpdater`).
///
/// JavaScriptCore is available on macOS, iOS and tvOS (Apple TV has no WebKit), so one engine
/// serves every platform. The bundle's polyfills cover the web APIs youtubei.js expects; the
/// host provides networking (URLSession), timers and randomness.
///
/// - Swift → JS: `call(_:_:)` runs `engine[fn](args)` through `__engineCall` and decodes the JSON result.
/// - JS → Swift: `__hostPost` carries fetch requests, answered with `__hostReply` / `__hostFail`.
///
/// All JSContext access happens on one serial queue.
final class YouTubeEngine: @unchecked Sendable {
    /// The app's engine. Uses the preferred library (newest verified download, else built in).
    static let shared = YouTubeEngine()

    enum EngineError: LocalizedError {
        /// `noAnswer`: it was asked and never said anything (asking again would only wait as long again).
        case missingScript, badResult, noAnswer, js(String)
        var errorDescription: String? {
            switch self {
            case .missingScript: "engine.js is missing from the app bundle."
            case .badResult: "The engine returned an unexpected result."
            case .noAnswer: "YouTube took too long to answer."
            case .js(let message): message
            }
        }
    }

    let turns = EngineTurns()
    private let queue = DispatchQueue(label: "metube.engine", qos: .userInitiated)
    private var context: JSContext?
    /// Contexts replaced by `reload`, kept until their in-flight calls have had time to finish.
    private var retired: [JSContext] = []
    /// nil = choose `EngineLibrary.preferred` at load time.
    private var requestedLibrary: EngineLibrary?
    private var loaded: EngineLibrary?
    /// A test engine must run exactly the library it was given; only the app's engine falls back.
    private let fallbackAllowed: Bool
    /// The engine pack's engine.js failed to load this launch: the built-in one is used.
    private var packFailed = false
    /// The engine takes answers as text (one from an engine pack made before that takes only base64).
    private var takesText = false
    private var calls: [Int: CheckedContinuation<String, Error>] = [:]
    private var nextCallId = 1
    private let session: URLSession = {
        // No cookies: the engine identifies itself only by the visitor ID it sends, which is what
        // proof-of-origin tokens are bound to (a cookie could tie requests to a different visitor).
        let config = PrivateNetwork.configuration()
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: SpeedMeter.shared, delegateQueue: nil)
    }()

    /// - Parameter library: a specific youtubei.js to run (used to test a download before switching to it).
    init(library: EngineLibrary? = nil) {
        requestedLibrary = library
        fallbackAllowed = library == nil
    }

    /// Settings › Show Shorts changed: tell the loaded engine.
    func applyShortsPreference() {
        let shorts = PlaybackPreferences.showShorts
        RequestCache.shared.forgetAll()
        queue.async { self.context?.evaluateScript("engine.configure({ shorts: \(shorts) })") }
    }

    /// Loads the engine ahead of the first call. Safe to call more than once.
    func start() {
        queue.async { _ = try? self.loadContext() }
    }

    /// The youtubei.js this engine is running (loads the engine if needed).
    func library() async -> EngineLibrary? {
        await withCheckedContinuation { continuation in
            queue.async {
                _ = try? self.loadContext()
                continuation.resume(returning: self.loaded)
            }
        }
    }

    /// Switch to another youtubei.js. Calls already running finish on the old context; new calls use the new one.
    func reload(with library: EngineLibrary) {
        RequestCache.shared.forgetAll()
        queue.async {
            if let old = self.context { self.retired.append(old) }
            self.context = nil
            self.requestedLibrary = library
            self.queue.asyncAfter(deadline: .now() + 120) { if !self.retired.isEmpty { self.retired.removeFirst() } }
            _ = try? self.loadContext()
        }
    }

    /// Calls `engine[function](args)` and decodes the JSON it returns.
    func call<T: Decodable>(_ function: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        #if DEBUG
        if DemoSample.isOn, let wait = DemoLaunch.value("--demo-slow").flatMap(Double.init) { try await Task.sleep(for: .seconds(wait)) }
        if let sample = try DemoSample.answer(to: function, args) { return try JSONDecoder().decode(T.self, from: sample) }
        // (`--demo-offline`: nothing from YouTube either.)
        if !Connection.isUp, CommandLine.arguments.contains("--demo-offline") { throw URLError(.notConnectedToInternet) }
        #endif
        let argsJSON = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        // (Only the app's own engine, not one being tried out.)
        let isApps = fallbackAllowed
        if EngineTurns.current == .quiet { try await paced(function) }
        let json: String
        do {
            json = try await turns.take { try await answer(to: function, argsJSON) }
        } catch {
            // (The connection failed, whatever the script made of it.)
            if case EngineError.js(let message) = error, let failure = EngineTrouble.connection(in: message) { throw failure }
            if isApps, error is EngineError, EngineHealth.isEngines(error) { EngineHealth.shared.failed(function) }
            throw error
        }
        do {
            let value = try SpeedLog.timed("engine result of \(json.utf8.count / 1024) KB decoded") { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }
            if isApps { EngineHealth.shared.worked(function) }
            return value
        } catch {
            if isApps { EngineHealth.shared.failed(function) }
            throw EngineError.badResult
        }
    }

    /// Waits for a quiet question's time to come (see `EnginePace`), and counts it. Thrown when there's to be none.
    func paced(_ function: String) async throws {
        #if DEBUG
        if DemoSample.isOn { return }
        #endif
        guard fallbackAllowed else { return }
        let wait = EnginePace.shared.wait(shown: EngineTurns.isShown)
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        // (Some questions take two requests: a video's page and its details, a channel and its videos.)
        let rest = ["playlist", "several"].contains(function) ? EngineRest.lists : .shared
        guard rest.mayAsk(["videoKind", "channel", "several"].contains(function) ? 2 : 1) else { throw URLError(.resourceUnavailable) }
    }

    private func answer(to function: String, _ argsJSON: String) async throws -> String {
        let asked = ContinuousClock.now
        defer { SpeedLog.note(String(format: "engine %@ took %.0f ms", function, asked.duration(to: .now) / .milliseconds(1))) }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                SpeedLog.note(String(format: "engine %@ waited %.1f ms to begin", function, asked.duration(to: .now) / .milliseconds(1)))
                do {
                    let context = try self.loadContext()
                    let id = self.nextCallId
                    self.nextCallId += 1
                    self.calls[id] = continuation
                    // Never answered (the engine was replaced, an answer was lost): not waited for for ever.
                    self.queue.asyncAfter(deadline: .now() + 75) { self.calls.removeValue(forKey: id)?.resume(throwing: EngineError.noAnswer) }
                    context.objectForKeyedSubscript("__engineCall").call(withArguments: [id, function, argsJSON])
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: Context setup (on `queue`)

    private func loadContext() throws -> JSContext {
        if let context { return context }
        let preferred = requestedLibrary ?? EngineLibrary.preferred(state: EngineUpdater.State.load())
        do {
            guard let preferred else { throw EngineError.missingScript }
            return try makeContext(with: preferred)
        } catch where fallbackAllowed && !packFailed && EnginePack.current != nil {
            // The engine pack's files wouldn't load: set aside for good, and the built-in engine runs.
            // (A downloaded library may be what's at fault, not the pack: the pack is tried with the
            // library the app came with first, and only the library set aside if that works.)
            if let preferred, !preferred.isBuiltIn, !preferred.isPack, let builtIn = EngineLibrary.builtIn, let context = try? makeContext(with: builtIn) {
                EngineUpdater.State.reject(preferred.version, reason: error.localizedDescription)
                return context
            }
            packFailed = true
            if let revision = EnginePack.current?.revision { EnginePack.reject(revision, reason: error.localizedDescription) }
            guard let builtIn = EngineLibrary.builtIn else { throw error }
            return try makeContext(with: builtIn)
        } catch {
            // A downloaded library that won't load is set aside; the built-in copy always works.
            guard fallbackAllowed, let fallback = EngineLibrary.builtIn, preferred != fallback else { throw error }
            Log.engine.error("youtubei.js \(preferred?.version ?? "?", privacy: .public) failed to load (\(error.logged, privacy: .public)); using built-in \(fallback.version, privacy: .public)")
            if let bad = preferred, !bad.isBuiltIn, !bad.isPack { EngineUpdater.State.reject(bad.version, reason: error.localizedDescription) }
            return try makeContext(with: fallback)
        }
    }

    private func makeContext(with library: EngineLibrary) throws -> JSContext {
        // The engine pack's engine.js, unless it already failed this launch.
        let packEngine = packFailed ? nil : EnginePack.current?.engine
        guard let url = packEngine ?? Self.scriptURL(), let source = try? String(contentsOf: url, encoding: .utf8),
              let librarySource = try? String(contentsOf: library.url, encoding: .utf8),
              let context = JSContext() else { throw EngineError.missingScript }

        var exceptions: [String] = []
        context.exceptionHandler = { _, exception in
            let message = exception?.toString() ?? "unknown"
            exceptions.append(message)
            Log.engine.error("exception: \(message)")
        }
        let log: @convention(block) (String, String) -> Void = { level, message in
            guard level == "warn" || level == "error" else { return }
            Log.engine.warning("\(level, privacy: .public): \(String(message.prefix(2000)))")
        }
        let setTimer: @convention(block) (Int, Double) -> Void = { [weak self, weak context] id, ms in
            // (An engine let go of, a test one after an update say, with a timer still to come: nothing.)
            guard let self else { return }
            // (Whatever the script asks for: never, or longer than a day, is a day.)
            let delay = ms.isFinite ? Int(min(max(ms, 0), 86_400_000)) : 86_400_000
            queue.asyncAfter(deadline: .now() + .milliseconds(delay)) {
                context?.objectForKeyedSubscript("__timerFire").call(withArguments: [id])
            }
        }
        let randomBytes: @convention(block) (Int) -> [NSNumber] = { count in
            var bytes = [UInt8](repeating: 0, count: max(0, count))
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            return bytes.map { NSNumber(value: $0) }
        }
        let post: @convention(block) (Int, String) -> Void = { [weak self, weak context] id, json in
            guard let self else { return }
            self.handlePost(id: id, json: json, context: context)
        }
        let done: @convention(block) (Int, String) -> Void = { [weak self] id, json in
            guard let self else { return }
            self.calls.removeValue(forKey: id)?.resume(returning: json)
        }
        let fail: @convention(block) (Int, String) -> Void = { [weak self] id, message in
            guard let self else { return }
            self.calls.removeValue(forKey: id)?.resume(throwing: EngineError.js(message))
        }
        context.setObject(log, forKeyedSubscript: "__hostLog" as NSString)
        context.setObject(setTimer, forKeyedSubscript: "__hostSetTimer" as NSString)
        context.setObject(randomBytes, forKeyedSubscript: "__hostRandomBytes" as NSString)
        context.setObject(post, forKeyedSubscript: "__hostPost" as NSString)
        context.setObject(done, forKeyedSubscript: "__hostDone" as NSString)
        context.setObject(fail, forKeyedSubscript: "__hostError" as NSString)

        let kept: @convention(block) (String) -> String? = { EngineKept.read($0) }
        let keep: @convention(block) (String, JSValue) -> Void = { key, value in EngineKept.keep(value.isString ? value.toString() : nil, for: key) }
        context.setObject(kept, forKeyedSubscript: "__hostKept" as NSString)
        context.setObject(keep, forKeyedSubscript: "__hostKeep" as NSString)

        context.evaluateScript(source, withSourceURL: url)
        guard context.objectForKeyedSubscript("__engineCall")?.isObject == true else {
            throw EngineError.js("engine.js failed to load")
        }
        context.evaluateScript(librarySource, withSourceURL: library.url)
        guard context.evaluateScript("typeof globalThis.__youtubei?.Innertube?.create === 'function'")?.toBool() == true else {
            throw EngineError.js("youtubei.js \(library.version) failed to load: \(exceptions.last ?? "no Innertube")")
        }
        // Shorts stay out unless turned on in Settings (re-applied whenever the engine is reloaded).
        context.evaluateScript("engine.configure({ shorts: \(PlaybackPreferences.showShorts) })")
        self.context = context
        takesText = context.objectForKeyedSubscript("__engineTakesText")?.toBool() ?? false
        loaded = library
        Log.engine.notice("engine \(packEngine == nil ? "built in" : "from pack \(EnginePack.current?.revision ?? 0)", privacy: .public), youtubei.js \(library.version, privacy: .public)")
        return context
    }

    private static func scriptURL() -> URL? {
        // Xcode builds put the script in the app's resources; under `swift run` it is in the SwiftPM bundle.
        if let url = Bundle.main.url(forResource: "engine", withExtension: "js") { return url }
        #if SWIFT_PACKAGE
        return Bundle.module.url(forResource: "engine", withExtension: "js")
        #else
        return nil
        #endif
    }

    // MARK: Networking for the engine

    private static let droppedRequestHeaders: Set<String> = ["accept-encoding", "content-length", "host", "connection"]
    private static let droppedResponseHeaders: Set<String> = ["content-encoding", "content-length", "transfer-encoding"]

    /// (On `queue`.)
    private func handlePost(id: Int, json: String, context: JSContext?) {
        let takesText = takesText
        Task {
            let name: String, arguments: [Any]
            do {
                var response = try await perform(json)
                let body = response.removeValue(forKey: "bytes") as? Data ?? Data()
                // Text is handed over as it is, and only anything else packed into the message (see `engine.js`).
                let text = takesText ? String(validating: body, as: UTF8.self) : nil
                if text == nil { response["body"] = body.base64EncodedString() }
                let data = try JSONSerialization.data(withJSONObject: response)
                let message = String(decoding: data, as: UTF8.self)
                (name, arguments) = ("__hostReply", text.map { [id, message, $0] } ?? [id, message])
            } catch {
                (name, arguments) = ("__hostFail", [id, EngineTrouble.marked(error)])
            }
            queue.async {
                SpeedLog.timed("engine reads an answer of \(arguments.compactMap { ($0 as? String)?.utf8.count }.reduce(0, +) / 1024) KB") {
                    _ = context?.objectForKeyedSubscript(name).call(withArguments: arguments)
                }
            }
        }
    }

    private func mintToken(_ message: [String: Any], url: String) async -> [String: Any] {
        #if os(tvOS)
        return ["status": 501, "url": url, "headers": [String: String]()]
        #else
        do {
            guard let body = message["body"] as? String, let data = Data(base64Encoded: body) else { throw URLError(.badURL) }
            let challenge = try JSONDecoder().decode(PoTokenProvider.Challenge.self, from: data)
            let token = try await PoTokenProvider.shared.token(for: challenge)
            Log.engine.debug("proof-of-origin token minted (\(token.count) characters)")
            return ["status": 200, "url": url, "headers": ["content-type": "text/plain"], "bytes": Data(token.utf8)]
        } catch {
            Log.engine.error("proof-of-origin token failed: \(error.logged, privacy: .public)")
            return ["status": 503, "url": url, "headers": [String: String]()]
        }
        #endif
    }

    private static let allowedHosts = ["youtube.com", "youtu.be", "youtube-nocookie.com", "googlevideo.com", "google.com", "googleapis.com", "ytimg.com",
                                       "ggpht.com", "gstatic.com", "googleusercontent.com"]

    private func perform(_ json: String) async throws -> [String: Any] {
        guard let message = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let urlString = message["url"] as? String, let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        // The engine asking for a proof-of-origin token (its backup playback route).
        if url.host == "potoken.kotube.invalid" { return await mintToken(message, url: urlString) }
        // The script is fetched code: it reaches YouTube and Google over HTTPS, and nothing else. (Never a
        // file on this device, or a server of someone else's choosing.)
        guard url.scheme == "https", let host = url.host?.lowercased(), Self.allowedHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
            Log.engine.error("engine asked for a host it isn't allowed: \(url.host ?? "-", privacy: .public)")
            throw URLError(.unsupportedURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = message["method"] as? String ?? "GET"
        for (name, value) in message["headers"] as? [String: String] ?? [:]
        where !Self.droppedRequestHeaders.contains(name.lowercased()) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let body = message["body"] as? String, let data = Data(base64Encoded: body) {
            request.httpBody = data
        }
        #if DEBUG
        if let kept = EngineReplay.answer(to: url) { return ["status": 200, "url": urlString, "headers": ["content-type": kept.type], "bytes": kept.body] }
        #endif
        // (Where a request for several videos is sent is the answer: the page there isn't wanted.)
        let (data, response) = url.path() == "/watch_videos" ? try await session.data(for: request, delegate: StayPut.shared)
            : try await PrivateNetwork.data(for: request, using: session)
        #if DEBUG
        EngineReplay.keep(data, (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), for: url)
        #endif
        let http = response as? HTTPURLResponse
        if EngineRest.isRefusal(status: http?.statusCode ?? 200, path: url.path(), body: data) || EngineRest.isTurnedAway(http, asked: url) {
            if http?.statusCode != 429, EngineRest.isAside(path: url.path(), request: request.httpBody) {
                EngineRest.asides.refused()
            } else {
                // (A list refused is about lists, and everything else is asked less too.)
                if url.path().hasSuffix("/browse") || url.path() == "/watch_videos" { EngineRest.lists.refused() }
                EngineRest.shared.refused()
            }
        }
        var headers: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] {
            guard let name = key as? String, !Self.droppedResponseHeaders.contains(name.lowercased()) else { continue }
            headers[name] = "\(value)"
        }
        return [
            "status": http?.statusCode ?? 200,
            "url": response.url?.absoluteString ?? urlString,
            "headers": headers,
            "bytes": data,
        ]
    }
}

/// Doesn't follow redirects: where YouTube sends a request is the answer.
final class StayPut: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = StayPut()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
