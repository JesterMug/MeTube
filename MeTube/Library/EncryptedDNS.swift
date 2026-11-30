import Foundation
import Network

/// Settings › YouTube Engine › Encrypted DNS: KoTube's address lookups go over an encrypted connection
/// to the chosen provider instead of the network's own resolver, so the network can't see which
/// servers KoTube contacts, and blocks that work by filtering lookups don't apply.
///
/// It covers every connection KoTube makes itself (the engine, feeds, pictures, SponsorBlock…). Video
/// streams are fetched by the system's player, in a process of its own, which uses the network's
/// lookups.
///
/// "On" is only said once the provider is seen answering: each provider has an address that only it
/// can look up, and KoTube asks for it. A network that won't let the provider through (some block it)
/// mustn't leave KoTube unable to load anything, so then the requirement is lifted and Settings says
/// so. A device can have an encrypted DNS of its own (a profile, a VPN, iCloud Private Relay): the
/// system puts that before an app's choice, lookups are encrypted all the same, and Settings says
/// that. It's checked again at launch, when the choice changes, and when the network changes.
@MainActor @Observable
final class EncryptedDNS {
    static let shared = EncryptedDNS()
    static let providerKey = "network.encryptedDNS"

    enum Provider: String, CaseIterable, Identifiable, Sendable {
        case off, cloudflare, quad9
        var id: String { rawValue }

        var label: String {
            switch self {
            case .off: "Off"
            case .cloudflare: "Cloudflare"
            case .quad9: "Quad9"
            }
        }

        /// The provider's DNS-over-HTTPS address, with its servers' addresses so it can be reached
        /// without a lookup of its own.
        nonisolated var resolver: NWParameters.PrivacyContext.ResolverConfiguration? {
            switch self {
            case .off:
                nil
            case .cloudflare:
                Self.https("https://cloudflare-dns.com/dns-query", ["1.1.1.1", "1.0.0.1", "2606:4700:4700::1111", "2606:4700:4700::1001"])
            case .quad9:
                Self.https("https://dns.quad9.net/dns-query", ["9.9.9.9", "149.112.112.112", "2620:fe::fe", "2620:fe::9"])
            }
        }

        nonisolated private static func https(_ url: String, _ servers: [String]) -> NWParameters.PrivacyContext.ResolverConfiguration? {
            guard let url = URL(string: url) else { return nil }
            return .https(url, serverAddresses: servers.map { .hostPort(host: NWEndpoint.Host($0), port: 443) })
        }
    }

    enum Status: Equatable {
        case off
        case checking
        case on
        /// The device has an encrypted DNS of its own, which comes first.
        case byDevice
        /// Chosen, but the provider couldn't be seen answering (blocked on this network): normal lookups for now.
        case unavailable
    }

    private(set) var status: Status = .off
    @ObservationIgnored private var verifying: Task<Void, Never>?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var lastPath: String?

    /// The choice, kept between launches; changing it applies and checks it at once.
    var provider: Provider = Provider(rawValue: UserDefaults.standard.string(forKey: EncryptedDNS.providerKey) ?? "") ?? .off {
        didSet {
            guard provider != oldValue else { return }
            UserDefaults.standard.set(provider.rawValue, forKey: Self.providerKey)
            start()
        }
    }

    /// At launch (before KoTube's first request), and when the choice changes: the requirement goes on
    /// at once, then a test checks it works on this network.
    func start(attempt: Int = 1) {
        #if !DEBUG
        // Nothing about KoTube's connections goes into the device's log.
        NWParameters.PrivacyContext.default.disableLogging()
        #endif
        verifying?.cancel()
        let provider = provider
        Self.require(provider.resolver)
        guard provider != .off else {
            status = .off
            return
        }
        status = .checking
        watchNetwork()
        verifying = Task {
            if await Self.confirms(provider) {
                if !Task.isCancelled { status = .on }
                return
            }
            guard !Task.isCancelled else { return }
            if await Self.deviceEncrypts() {
                if !Task.isCancelled { status = .byDevice }
                return
            }
            guard !Task.isCancelled else { return }
            // This network won't let the lookups through: the network's own, so nothing stops working.
            Self.require(nil)
            status = .unavailable
            Log.engine.notice("encrypted DNS through \(provider.rawValue, privacy: .public) unavailable on this network")
            // One just joined, or a provider slow to answer once, isn't one that blocks it: again in a while.
            guard attempt < 3 else { return }
            try? await Task.sleep(for: .seconds(attempt == 1 ? 30 : 300))
            if !Task.isCancelled { start(attempt: attempt + 1) }
        }
    }

    /// Requires encrypted lookups through `resolver` for every connection this app makes (nil lifts
    /// it), and forgets the addresses looked up before.
    nonisolated static func require(_ resolver: NWParameters.PrivacyContext.ResolverConfiguration?) {
        let context = NWParameters.PrivacyContext.default
        context.requireEncryptedNameResolution(resolver != nil, fallbackResolver: resolver)
        context.flushCache()
    }

    /// A new network (Wi-Fi to mobile data, another Wi-Fi): checked again there.
    private func watchNetwork() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let signature = "\(path.status)|\(path.availableInterfaces.map(\.name))"
            Task { @MainActor in
                let shared = EncryptedDNS.shared
                guard shared.lastPath != signature else { return }
                let first = shared.lastPath == nil
                shared.lastPath = signature
                if !first, path.status == .satisfied, shared.provider != .off { shared.start() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "dev.metube.dns-path"))
        self.monitor = monitor
    }

    /// Whether the device encrypts its lookups itself: asked over a connection that takes nothing else,
    /// with no provider of ours to fall back on (so without one of its own the lookup fails).
    nonisolated static func deviceEncrypts() async -> Bool {
        let context = NWParameters.PrivacyContext(description: "device-dns")
        context.requireEncryptedNameResolution(true, fallbackResolver: nil)
        let parameters = NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options())
        parameters.setPrivacyContext(context)
        let connection = NWConnection(host: "www.youtube.com", port: 443, using: parameters)
        defer { connection.cancel() }
        let (states, told) = AsyncStream<Bool>.makeStream()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: told.yield(true)
            case .failed, .waiting, .cancelled: told.yield(false)
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "dev.metube.dns-device"))
        let timeout = Task {
            try? await Task.sleep(for: .seconds(6))
            told.yield(false)
        }
        defer { timeout.cancel() }
        for await answer in states { return answer }
        return false
    }

    /// Whether lookups are really being answered by `provider`: each has an address that only its own
    /// resolver can look up (Cloudflare's), or a page that says who answered (Quad9's).
    nonisolated static func confirms(_ provider: Provider) async -> Bool {
        let configuration = PrivateNetwork.configuration()
        configuration.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        switch provider {
        case .off:
            return true
        case .cloudflare:
            // (A name never asked for before: "not found" is remembered by the system for a while.)
            // Found at all (any answer, even an error from the server) means Cloudflare looked it up.
            guard let url = URL(string: "https://\(UUID().uuidString.lowercased()).is-cf.cloudflareresolve.com/") else { return false }
            do {
                _ = try await session.data(from: url)
                return true
            } catch let error as URLError {
                return ![.cannotFindHost, .dnsLookupFailed, .notConnectedToInternet, .timedOut].contains(error.code)
            } catch {
                return false
            }
        case .quad9:
            guard let url = URL(string: "https://on.quad9.net/"),
                  let (data, _) = try? await session.data(from: url) else { return false }
            let page = String(decoding: data, as: UTF8.self).lowercased()
            return page.contains("using quad9") && !page.contains("not using quad9")
        }
    }

    /// Whether YouTube can be reached as things are set now, over a connection of its own (a pooled
    /// one would skip the lookup).
    nonisolated static func reachesYouTube() async -> Bool {
        guard let url = URL(string: "https://www.youtube.com/generate_204") else { return false }
        let configuration = PrivateNetwork.configuration()
        configuration.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (_, response) = try? await session.data(from: url),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return status < 500
    }
}
