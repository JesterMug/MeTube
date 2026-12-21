import Foundation
import Network
import Observation
import os

/// The connection, as far as data goes: whether it's mobile data or a hotspot, or Low Data Mode is on.
@MainActor @Observable
final class Connection {
    static let shared = Connection()

    /// Mobile data or a Personal Hotspot.
    private(set) var isMobile = false
    /// The system's Low Data Mode for this network.
    private(set) var isLowData = false
    /// Whether there's a connection at all, for views to follow (`isUp` is the same, for any thread).
    private(set) var isConnected = Connection.isUp

    /// Whether there's a connection at all.
    nonisolated static var isUp: Bool {
        #if DEBUG
        // `--demo-offline`: acts as if there were no connection (what's saved is shown first).
        // `--demo-back-online <seconds>`: until then.
        if CommandLine.arguments.contains("--demo-offline"), Date.now < demoReturns { return false }
        #endif
        return up.withLock { $0 }
    }
    #if DEBUG
    private nonisolated static let demoReturns = DemoLaunch.value("--demo-back-online").flatMap(Double.init).map { Date.now.addingTimeInterval($0) } ?? .distantFuture
    #endif
    private nonisolated static let up = OSAllocatedUnfairLock(initialState: true)

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored var interfaces: [String]?

    /// Called at launch.
    func start() {
        guard monitor.pathUpdateHandler == nil else { return }
        monitor.pathUpdateHandler = { path in
            let connected = path.status == .satisfied
            Connection.up.withLock { $0 = connected }
            let mobile = path.isExpensive, low = path.isConstrained
            Task { @MainActor in
                let connection = Connection.shared
                // Another network: what the last one managed says nothing of this one, and stream links were the last one's.
                let names = path.availableInterfaces.map(\.name)
                if connection.interfaces != names {
                    if connection.interfaces != nil { SpeedMeter.shared.forget(); RequestCache.shared.forgetAll(); NextVideo.shared.forget() }
                    connection.interfaces = names
                }
                if connection.isMobile != mobile { connection.isMobile = mobile }
                if connection.isLowData != low { connection.isLowData = low }
                if connection.isConnected != Connection.isUp {
                    connection.isConnected = Connection.isUp
                    // Back: pictures that failed meanwhile are asked again at once.
                    if Connection.isUp { ImageRetry.shared.connectionBack() }
                }
                DataSaver.refresh()
            }
        }
        #if DEBUG
        if DemoLaunch.value("--demo-back-online") != nil {
            _ = Connection.isUp
            Task {
                while !Connection.isUp { try? await Task.sleep(for: .milliseconds(200)) }
                isConnected = true
            }
        }
        #endif
        monitor.start(queue: DispatchQueue(label: "dev.metube.connection", qos: .utility))
    }
}

/// Settings › Data Saver (off unless turned on): on mobile data, a hotspot or in Low Data Mode, Auto
/// keeps to the qualities chosen for it, less is fetched ahead, and (as chosen) pictures are small and
/// comments wait until they're opened.
enum DataSaver {
    static let key = "data.saver"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
    static let changed = Notification.Name("dev.metube.dataSaver")

    /// The highest Auto plays in full screen while saving (720p unless chosen).
    static let fullScreenKey = "data.saver.fullScreen"
    /// The highest in the page and in Picture in Picture while saving (480p unless chosen).
    static let pageKey = "data.saver.page"
    /// Comments load only once they're opened (on unless turned off).
    static let commentsKey = "data.saver.comments"
    /// Thumbnails at a smaller size (on unless turned off).
    static let picturesKey = "data.saver.pictures"

    static var fullScreenHeight: Int { UserDefaults.standard.object(forKey: fullScreenKey) as? Int ?? 720 }
    static var pageHeight: Int { UserDefaults.standard.object(forKey: pageKey) as? Int ?? 480 }
    /// The qualities offered for each.
    static let heights = [1080, 720, 480, 360, 240]

    /// Saving, and comments are to wait until opened.
    static var holdsComments: Bool { isActive && UserDefaults.standard.object(forKey: commentsKey) as? Bool ?? true }
    /// Saving, and thumbnails are to be small: read from any thread (pictures ask as they load).
    nonisolated static var smallPictures: Bool { isActive && UserDefaults.standard.object(forKey: picturesKey) as? Bool ?? true }

    /// Saving now: read from any thread (pictures ask as they load).
    nonisolated static var isActive: Bool { state.withLock { $0 } }
    private static let state = OSAllocatedUnfairLock(initialState: false)

    /// Its choices changed: what's playing follows them now.
    @MainActor static func changedSettings() {
        if isActive { NotificationCenter.default.post(name: changed, object: nil) }
    }

    @MainActor static func refresh() {
        var active = isOn && (Connection.shared.isMobile || Connection.shared.isLowData)
        #if DEBUG
        if CommandLine.arguments.contains("--demo-data-saver") { active = true }
        #endif
        let now = active
        let before = state.withLock { state in
            let before = state
            state = now
            return before
        }
        if before != now { NotificationCenter.default.post(name: changed, object: nil) }
    }
}

/// How much video has been played over mobile data this month, for Settings.
@MainActor
enum DataUsage {
    private static let bytesKey = "data.mobileBytes", monthKey = "data.mobileMonth"

    private static var month: String {
        let parts = Calendar.current.dateComponents([.year, .month], from: .now)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)"
    }

    static var mobileThisMonth: Int64 {
        guard UserDefaults.standard.string(forKey: monthKey) == month else { return 0 }
        return Int64(UserDefaults.standard.integer(forKey: bytesKey))
    }

    static func add(_ bytes: Int64) {
        guard bytes > 0, Connection.shared.isMobile else { return }
        let total = mobileThisMonth + bytes
        UserDefaults.standard.set(month, forKey: monthKey)
        UserDefaults.standard.set(Int(total), forKey: bytesKey)
    }
}
