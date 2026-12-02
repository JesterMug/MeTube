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
    private var inFlight: (visitor: String, task: Task<String, Error>)?

    func token(for challenge: Challenge) async throws -> String {
        // (Another visitor's being minted: this one's after it, not that one's token.)
        while let running = inFlight, running.visitor != challenge.visitorData { _ = try? await running.task.value }
        if let cached = cache[challenge.visitorData], Date.now.timeIntervalSince(cached.at) < 6 * 3600 { return cached.token }
        if let inFlight { return try await inFlight.task.value }
        let task = Task { try await self.mint(challenge) }
        inFlight = (challenge.visitorData, task)
        defer { inFlight = nil }
        let token = try await task.value
        cache[challenge.visitorData] = (token, .now)
        if cache.count > 8 { cache = cache.filter { Date.now.timeIntervalSince($0.value.at) < 6 * 3600 } }
        return token
    }

    /// Answered once: by the page, or by the clock.
    private final class Once {
        var done = false
    }

    /// The page's answer, or a failure after half a minute: a page that never answers holds nothing up.
    private func answer(of view: WKWebView, _ arguments: [String: Any]) async throws -> String {
        let once = Once()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            Task { @MainActor in
                do {
                    let result = try await view.callAsyncJavaScript("return await window.__kotubeMint(args)", arguments: ["args": arguments], contentWorld: .page)
                    guard !once.done else { return }
                    once.done = true
                    if let token = result as? String, !token.isEmpty { continuation.resume(returning: token) } else { continuation.resume(throwing: TokenError.failed("no token")) }
                } catch {
                    guard !once.done else { return }
                    once.done = true
                    continuation.resume(throwing: TokenError.failed(error.localizedDescription))
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                guard !once.done else { return }
                once.done = true
                continuation.resume(throwing: TokenError.failed("no answer"))
            }
        }
    }

    /// A page that failed is taken out of the window and let go; another is made next time.
    private func discard() {
        guard let view = webView else { return }
        webView = nil
        view.navigationDelegate = nil
        view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "kotubeFetch", contentWorld: .page)
        view.removeFromSuperview()
    }

    private func mint(_ challenge: Challenge) async throws -> String {
        let view = try await preparedWebView()
        let arguments: [String: Any] = ["visitorData": challenge.visitorData, "program": challenge.program,
                                        "globalName": challenge.globalName, "interpreterUrl": challenge.interpreterUrl]
        do {
            return try await answer(of: view, arguments)
        } catch {
            // A broken page is rebuilt next time.
            discard()
            throw error
        }
    }

    /// A blank page on youtube.com's origin with potoken.js loaded.
    private func preparedWebView() async throws -> WKWebView {
        if let webView { return webView }
        // (The downloaded one, or where that can't be read, the one the app came with.)
        let scripts = [EnginePack.current?.potoken, Bundle.main.url(forResource: "potoken", withExtension: "js")].compactMap(\.self)
        guard let script = scripts.lazy.compactMap({ try? String(contentsOf: $0, encoding: .utf8) }).first(where: { !$0.isEmpty }) else { throw TokenError.noScript }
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

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loaded(webView) }
    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loaded(webView) }
    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loaded(webView, gone: true) }
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded(webView) }

    private nonisolated func loaded(_ view: WKWebView, gone: Bool = false) {
        MainActor.assumeIsolated {
            // (Only the page in use: one let go earlier has no say.)
            guard view === webView else { return }
            pageLoaded?.resume()
            pageLoaded = nil
            // Its process ended: nothing more comes of it.
            if gone { discard() }
        }
    }

    /// The page's network requests (the BotGuard script and the integrity-token call).
    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                           replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        let body = MainActor.assumeIsolated { message.body as? [String: Any] }
        guard let body, let urlString = body["url"] as? String, let url = URL(string: urlString), url.scheme == "https",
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
