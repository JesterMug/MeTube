import Foundation
import JavaScriptCore
import Security

/// Hosts youtubei.js (bundled as `engine.js`) in a JavaScriptCore context.
///
/// JavaScriptCore is available on macOS, iOS and tvOS (Apple TV has no WebKit), so one engine
/// serves every platform. The bundle's polyfills cover the web APIs youtubei.js expects; the
/// host provides networking (URLSession), timers and randomness.
///
/// - Swift → JS: `call(_:_:)` runs `engine[fn](args)` through `__engineCall` and decodes the JSON result.
/// - JS → Swift: `__hostPost` carries fetch requests, answered with `__hostReply` / `__hostFail`.
///
/// All JSContext access happens on one serial queue.
/// Updating YouTube support = bumping youtubei.js in `engine/` and running `npm run build`.
final class YouTubeEngine: @unchecked Sendable {
    static let shared = YouTubeEngine()

    enum EngineError: LocalizedError {
        case missingScript, badResult, js(String)
        var errorDescription: String? {
            switch self {
            case .missingScript: "engine.js is missing from the app bundle."
            case .badResult: "The engine returned an unexpected result."
            case .js(let message): message
            }
        }
    }

    private let queue = DispatchQueue(label: "nativetube.engine", qos: .userInitiated)
    private var context: JSContext?
    private var calls: [Int: CheckedContinuation<String, Error>] = [:]
    private var nextCallId = 1
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    private init() {}

    /// Loads the engine ahead of the first call. Safe to call more than once.
    func start() {
        queue.async { _ = try? self.loadContext() }
    }

    /// Calls `engine[function](args)` and decodes the JSON it returns.
    func call<T: Decodable>(_ function: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        let argsJSON = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        let json: String = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let context = try self.loadContext()
                    let id = self.nextCallId
                    self.nextCallId += 1
                    self.calls[id] = continuation
                    context.objectForKeyedSubscript("__engineCall").call(withArguments: [id, function, argsJSON])
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        do {
            return try JSONDecoder().decode(T.self, from: Data(json.utf8))
        } catch {
            throw EngineError.badResult
        }
    }

    // MARK: Context setup (on `queue`)

    private func loadContext() throws -> JSContext {
        if let context { return context }
        guard let url = Self.scriptURL(), let source = try? String(contentsOf: url, encoding: .utf8),
              let context = JSContext() else { throw EngineError.missingScript }

        context.exceptionHandler = { _, exception in
            print("[engine exception] \(exception?.toString() ?? "unknown")")
        }
        let log: @convention(block) (String, String) -> Void = { level, message in
            guard level == "warn" || level == "error" else { return }
            print("[engine \(level)] \(message.prefix(2000))")
        }
        let setTimer: @convention(block) (Int, Double) -> Void = { [unowned self] id, ms in
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(ms))) {
                self.context?.objectForKeyedSubscript("__timerFire").call(withArguments: [id])
            }
        }
        let randomBytes: @convention(block) (Int) -> [NSNumber] = { count in
            var bytes = [UInt8](repeating: 0, count: max(0, count))
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            return bytes.map { NSNumber(value: $0) }
        }
        let post: @convention(block) (Int, String) -> Void = { [unowned self] id, json in
            handlePost(id: id, json: json)
        }
        let done: @convention(block) (Int, String) -> Void = { [unowned self] id, json in
            calls.removeValue(forKey: id)?.resume(returning: json)
        }
        let fail: @convention(block) (Int, String) -> Void = { [unowned self] id, message in
            calls.removeValue(forKey: id)?.resume(throwing: EngineError.js(message))
        }
        context.setObject(log, forKeyedSubscript: "__hostLog" as NSString)
        context.setObject(setTimer, forKeyedSubscript: "__hostSetTimer" as NSString)
        context.setObject(randomBytes, forKeyedSubscript: "__hostRandomBytes" as NSString)
        context.setObject(post, forKeyedSubscript: "__hostPost" as NSString)
        context.setObject(done, forKeyedSubscript: "__hostDone" as NSString)
        context.setObject(fail, forKeyedSubscript: "__hostError" as NSString)

        context.evaluateScript(source, withSourceURL: url)
        guard context.objectForKeyedSubscript("__engineCall")?.isObject == true else {
            throw EngineError.js("engine.js failed to load")
        }
        self.context = context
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

    private func handlePost(id: Int, json: String) {
        Task {
            let reply: (String, String)
            do {
                let response = try await perform(json)
                let data = try JSONSerialization.data(withJSONObject: response)
                reply = ("__hostReply", String(decoding: data, as: UTF8.self))
            } catch {
                reply = ("__hostFail", error.localizedDescription)
            }
            queue.async {
                self.context?.objectForKeyedSubscript(reply.0).call(withArguments: [id, reply.1])
            }
        }
    }

    private func perform(_ json: String) async throws -> [String: Any] {
        guard let message = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let urlString = message["url"] as? String, let url = URL(string: urlString) else {
            throw URLError(.badURL)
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
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] {
            guard let name = key as? String, !Self.droppedResponseHeaders.contains(name.lowercased()) else { continue }
            headers[name] = "\(value)"
        }
        return [
            "status": http?.statusCode ?? 200,
            "url": response.url?.absoluteString ?? urlString,
            "headers": headers,
            "body": data.base64EncodedString(),
        ]
    }
}
