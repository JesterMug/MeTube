import Foundation
#if !os(tvOS)
import WebKit

/// Mints proof-of-origin tokens for the engine's backup playback route: YouTube's BotGuard check runs in
/// a hidden web view (it needs a real browser), then the token is minted for the session's visitor ID.
/// Requests from the page go through the app, so there are no cross-origin limits. Tokens are kept for
/// six hours. Apple TV has no web view, so it has no token route.
@MainActor
final class PoTokenProvider: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    static let shared = PoTokenProvider()

    struct Challenge: Decodable {
        let visitorData: String
        let program: String
        let globalName: String
        let interpreterUrl: String
    }

    enum TokenError: LocalizedError {
        case noScript, failed(String)
        var errorDescription: String? {
            switch self {
            case .noScript: "The BotGuard script is missing."
            case .failed(let reason): "BotGuard: \(reason)"
            }
        }
    }

    private var webView: WKWebView?
    private var pageLoaded: CheckedContinuation<Void, Never>?
    private var cache: [String: (token: String, at: Date)] = [:]
    /// One mint at a time; others wait for it.
    private var inFlight: Task<String, Error>?

    func token(for challenge: Challenge) async throws -> String {
        if let cached = cache[challenge.visitorData], Date.now.timeIntervalSince(cached.at) < 6 * 3600 { return cached.token }
        if let inFlight { return try await inFlight.value }
        let task = Task { try await self.mint(challenge) }
        inFlight = task
        defer { inFlight = nil }
        let token = try await task.value
        cache[challenge.visitorData] = (token, .now)
        return token
    }

    private func mint(_ challenge: Challenge) async throws -> String {
        let view = try await preparedWebView()
        let arguments: [String: Any] = ["visitorData": challenge.visitorData, "program": challenge.program,
                                        "globalName": challenge.globalName, "interpreterUrl": challenge.interpreterUrl]
        do {
            let result = try await view.callAsyncJavaScript("return await window.__kotubeMint(args)",
                                                            arguments: ["args": arguments], contentWorld: .page)
            guard let token = result as? String, !token.isEmpty else { throw TokenError.failed("no token") }
            return token
        } catch let error as TokenError {
            throw error
        } catch {
            // A broken page is rebuilt next time.
            webView = nil
            throw TokenError.failed(error.localizedDescription)
        }
    }

    /// A blank page on youtube.com's origin with potoken.js loaded.
    private func preparedWebView() async throws -> WKWebView {
        if let webView { return webView }
        guard let url = EnginePack.current?.potoken ?? Bundle.main.url(forResource: "potoken", withExtension: "js"),
              let script = try? String(contentsOf: url, encoding: .utf8) else { throw TokenError.noScript }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "kotubeFetch")
        configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd,
                                                                       forMainFrameOnly: true, in: .page))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: configuration)
        view.navigationDelegate = self
        // A browser's identity, as YouTube's site would see from Safari.
        view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        // In the window (invisibly), so its timers and rendering run like a normal page: BotGuard judges
        // an off-screen, throttled page as less trustworthy.
        #if os(iOS)
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        if let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            window.insertSubview(view, at: 0)
        }
        #elseif os(macOS)
        view.alphaValue = 0.01
        if let content = NSApplication.shared.windows.first(where: \.isVisible)?.contentView {
            content.addSubview(view, positioned: .below, relativeTo: nil)
        }
        #endif
        webView = view
        await withCheckedContinuation { continuation in
            pageLoaded = continuation
            view.loadHTMLString("<!DOCTYPE html><html><head></head><body></body></html>", baseURL: URL(string: "https://www.youtube.com/"))
        }
        return view
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loaded() }
    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loaded() }
    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loaded() }
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded() }

    private nonisolated func loaded() {
        MainActor.assumeIsolated {
            pageLoaded?.resume()
            pageLoaded = nil
        }
    }

    /// The page's network requests (the BotGuard script and the integrity-token call).
    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                           replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        let body = MainActor.assumeIsolated { message.body as? [String: Any] }
        guard let body, let urlString = body["url"] as? String, let url = URL(string: urlString),
              ["www.google.com", "jnn-pa.googleapis.com", "www.youtube.com"].contains(url.host ?? "") else {
            Task { @MainActor in replyHandler(nil, "Request not allowed") }
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = body["method"] as? String ?? "GET"
        for (name, value) in body["headers"] as? [String: String] ?? [:] { request.setValue(value, forHTTPHeaderField: name) }
        if let text = body["body"] as? String { request.httpBody = Data(text.utf8) }
        Task {
            do {
                let (data, response) = try await PrivateNetwork.session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let reply: [String: Any] = ["status": status, "text": String(decoding: data, as: UTF8.self)]
                await MainActor.run { replyHandler(reply, nil) }
            } catch {
                await MainActor.run { replyHandler(nil, error.localizedDescription) }
            }
        }
    }
}
#endif
