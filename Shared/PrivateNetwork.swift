import Foundation

/// How KoTube reaches the network for everything besides the YouTube engine's own calls: feeds, stream
/// lists, SponsorBlock, dislike counts, the bot check, engine updates and the widgets' pictures.
///
/// No cookies are kept or sent, so nothing ties one request to the next, and nothing is cached on disk,
/// so no record of what was watched is left behind in a network cache.
enum PrivateNetwork {
    static let session = URLSession(configuration: configuration(), delegate: SpeedMeter.shared, delegateQueue: nil)

    /// A cookie-free configuration: `.ephemeral` (nothing on disk) unless a session keeps a cache of
    /// its own on purpose, as the picture cache does.
    static func configuration(_ base: URLSessionConfiguration = .ephemeral) -> URLSessionConfiguration {
        base.httpCookieStorage = nil
        base.httpShouldSetCookies = false
        base.httpCookieAcceptPolicy = .never
        #if DEBUG && os(macOS)
        // `--slow-proxy <port>`: everything through a slowed-down proxy on this Mac (see `--slow-check`).
        if let port = slowProxy {
            base.connectionProxyDictionary = [kCFNetworkProxiesHTTPSEnable: 1, kCFNetworkProxiesHTTPSProxy: "127.0.0.1", kCFNetworkProxiesHTTPSPort: port]
        }
        #endif
        return base
    }

    #if DEBUG && os(macOS)
    static let slowProxy: Int? = {
        let args = CommandLine.arguments
        guard let at = args.firstIndex(of: "--slow-proxy"), at + 1 < args.count else { return nil }
        return Int(args[at + 1])
    }()
    #endif

    /// The app's shared cookie store, which the video player's own requests use: it takes no cookies
    /// and keeps none from before.
    static func refuseCookies() {
        let store = HTTPCookieStorage.shared
        store.cookieAcceptPolicy = .never
        store.removeCookies(since: .distantPast)
    }
}

extension PrivateNetwork {
    /// One request, answered politely when the server says it's busy (429, or 503 with a time to come
    /// back): a wait (the server's own figure, or a growing one with a little randomness so retries
    /// from many requests don't line up), then up to `retries` more tries. Requests to that server
    /// meanwhile hold back too, rather than each knocking on its own; requests elsewhere carry on.
    static func data(for request: URLRequest, using session: URLSession = session, retries: Int = 2) async throws -> (Data, URLResponse) {
        let host = request.url?.host ?? ""
        var attempt = 0
        while true {
            await Courtesy.shared.waitIfPaused(host)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, attempt < retries,
                  let delay = busyDelay(http, attempt: attempt) else { return (data, response) }
            await Courtesy.shared.pause(host, for: delay)
            attempt += 1
        }
    }

    /// How long to wait after this answer, or nil when it isn't "busy".
    static func busyDelay(_ response: HTTPURLResponse, attempt: Int) -> Double? {
        // (A number, and a sane one: "nan" and "inf" are numbers too, and can't be waited for.)
        let retryAfter = (response.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        switch response.statusCode {
        case 429: break
        case 503 where retryAfter != nil: break
        default: return nil
        }
        let base = retryAfter ?? pow(2, Double(attempt))  // 1 s, then 2 s
        return min(base, 10) + Double.random(in: 0...0.5)
    }
}

/// Servers that asked to be left alone for a moment, by host.
actor Courtesy {
    static let shared = Courtesy()
    private var pausedUntil: [String: ContinuousClock.Instant] = [:]

    func waitIfPaused(_ host: String) async {
        guard let until = pausedUntil[host] else { return }
        if until > .now { try? await Task.sleep(until: until, clock: .continuous) } else { pausedUntil[host] = nil }
    }

    func pause(_ host: String, for seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        let until = ContinuousClock.now + .milliseconds(Int(min(seconds, 60) * 1000))
        if pausedUntil[host].map({ $0 < until }) ?? true { pausedUntil[host] = until }
    }
}
