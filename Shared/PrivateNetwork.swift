import Foundation

/// How KoTube reaches the network for everything besides the YouTube engine's own calls: feeds, stream
/// lists, SponsorBlock, dislike counts, the bot check, engine updates and the widgets' pictures.
///
/// No cookies are kept or sent, so nothing ties one request to the next, and nothing is cached on disk,
/// so no record of what was watched is left behind in a network cache.
enum PrivateNetwork {
    static let session = URLSession(configuration: configuration())

    /// A cookie-free configuration: `.ephemeral` (nothing on disk) unless a session keeps a cache of
    /// its own on purpose, as the picture cache does.
    static func configuration(_ base: URLSessionConfiguration = .ephemeral) -> URLSessionConfiguration {
        base.httpCookieStorage = nil
        base.httpShouldSetCookies = false
        base.httpCookieAcceptPolicy = .never
        return base
    }

    /// The app's shared cookie store, which the video player's own requests use: it takes no cookies
    /// and keeps none from before.
    static func refuseCookies() {
        let store = HTTPCookieStorage.shared
        store.cookieAcceptPolicy = .never
        store.removeCookies(since: .distantPast)
    }
}
