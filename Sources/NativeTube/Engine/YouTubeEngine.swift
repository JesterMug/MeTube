import Foundation
import WebKit

/// Hosts youtubei.js (bundled as `engine.js`) in a hidden WKWebView.
///
/// - Swift → JS: `call(_:_:)` runs `window.engine.<fn>(args)` and decodes its JSON result.
/// - JS → Swift: the engine's `fetch` is routed here and performed with URLSession, so requests
///   are not subject to browser CORS rules and keep headers such as User-Agent.
///
/// Updating YouTube support = bumping youtubei.js in `engine/` and running `npm run build`.
@MainActor
final class YouTubeEngine: NSObject {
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

    private var webView: WKWebView?
    private var isReady = false
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.httpShouldSetCookies = true
        return URLSession(configuration: config)
    }()

    private override init() { super.init() }

    /// Loads the engine page. Safe to call more than once.
    func start() throws {
        guard webView == nil else { return }
        guard let url = Self.scriptURL(), let source = try? String(contentsOf: url, encoding: .utf8) else {
            throw EngineError.missingScript
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let controller = config.userContentController
        controller.addScriptMessageHandler(self, contentWorld: .page, name: "native")
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: config)
        view.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: URL(string: "https://nativetube.local/"))
        webView = view
    }

    /// Calls `window.engine[function](args)` and decodes the JSON it returns.
    func call<T: Decodable>(_ function: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        try start()
        await waitUntilReady()
        guard let webView else { throw EngineError.badResult }
        do {
            let result = try await webView.callAsyncJavaScript(
                "return JSON.stringify(await window.engine[fn](args));",
                arguments: ["fn": function, "args": args],
                contentWorld: .page
            )
            guard let json = result as? String else { throw EngineError.badResult }
            return try JSONDecoder().decode(T.self, from: Data(json.utf8))
        } catch let error as NSError where error.domain == WKError.errorDomain {
            let message = error.userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
            throw EngineError.js(message.replacingOccurrences(of: "Error: ", with: ""))
        }
    }

    private func waitUntilReady() async {
        if isReady { return }
        await withCheckedContinuation { readyWaiters.append($0) }
    }

    private static func scriptURL() -> URL? {
        // Inside the .app the script sits in Contents/Resources; under `swift run` it is in the SwiftPM bundle.
        Bundle.main.url(forResource: "engine", withExtension: "js")
            ?? Bundle.module.url(forResource: "engine", withExtension: "js")
    }

    // MARK: Native networking for the engine

    private static let droppedRequestHeaders: Set<String> = ["accept-encoding", "content-length", "host", "connection"]
    private static let droppedResponseHeaders: Set<String> = ["content-encoding", "content-length", "transfer-encoding"]

    private func perform(_ message: [String: Any]) async throws -> [String: Any] {
        guard let urlString = message["url"] as? String, let url = URL(string: urlString) else {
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

extension YouTubeEngine: WKScriptMessageHandlerWithReply {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else {
            replyHandler(nil, "Malformed message")
            return
        }
        switch type {
        case "ready":
            isReady = true
            readyWaiters.forEach { $0.resume() }
            readyWaiters.removeAll()
            replyHandler(true, nil)
        case "log":
            print("[engine \(body["level"] ?? "log")] \(body["message"] ?? "")")
            replyHandler(nil, nil)
        case "fetch":
            Task {
                do { replyHandler(try await perform(body), nil) }
                catch { replyHandler(nil, error.localizedDescription) }
            }
        default:
            replyHandler(nil, "Unknown message type \(type)")
        }
    }
}
