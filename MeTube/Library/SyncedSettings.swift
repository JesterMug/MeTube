import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// The settings that are about you rather than this device, the same on all your devices through
/// iCloud's key-value store (the one `TVHandover` uses): Record Watch Time, Personalisation, what
/// shows (Shorts, dislikes, DeArrow), SponsorBlock, your usual speed, Autoplay and notifications. A
/// change on one device is applied on the others when iCloud passes it on, and at launch. Quality,
/// data saver, downloads, Private Cloud Compute, the profile showing, Home's filters, appearance and
/// window sizes stay with each device.
@MainActor
enum SyncedSettings {
    /// Followed between devices.
    private static let shared = ["watchLog.enabled", "personalisation.enabled", "content.showShorts", "content.showDislikes", "content.deArrow",
                       "sponsorBlock.enabled", "playback.defaultSpeed", "autoplay", "notify.allChannels", "notify.urgent"]
    #if os(tvOS)
    static var keys: [String] { shared }
    #else
    /// (Notifications for every channel are each profile's own. Apple TV has none.)
    static var keys: [String] { shared + [UploadNotifier.allChannelsKeyForProfile].filter { !shared.contains($0) } }
    #endif
    /// The ones last followed: another profile's come with switching to it.
    private static var followed: [String] = []
    private static let prefix = "setting."
    private static let joinedKey = "syncedSettings.joined"
    /// Each key's value as last sent or taken from iCloud: only what has changed here since is sent,
    /// so a device that hasn't heard of a change elsewhere yet never sends its older value back over it.
    private static let lastKey = "syncedSettings.last"
    private static var observers: [NSObjectProtocol] = []
    /// Being applied from iCloud: not sent straight back.
    private static var applying = false

    static func start() {
        guard observers.isEmpty else { return }
        let store = NSUbiquitousKeyValueStore.default
        observers.append(NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                                object: store, queue: .main) { note in
            let changed = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            MainActor.assumeIsolated {
                pull(changed?.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil })
                // The first download from iCloud: joined now (see below).
                if reason == NSUbiquitousKeyValueStoreInitialSyncChange { join() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { push() }
        })
        store.synchronize()
        pull(nil)
        followed = keys
        if UserDefaults.standard.bool(forKey: joinedKey) {
            push()
        } else {
            // Joining: what's in iCloud is taken first (chosen on another device), and this device's own
            // choices are sent only after iCloud's first download has arrived, or after a while without one.
            Task {
                try? await Task.sleep(for: .seconds(20))
                join()
            }
        }
    }

    private static func join() {
        guard !UserDefaults.standard.bool(forKey: joinedKey) else { return }
        pull(nil)
        UserDefaults.standard.set(true, forKey: joinedKey)
        push()
    }

    private static var last: [String: Any] {
        get { UserDefaults.standard.dictionary(forKey: lastKey) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: lastKey) }
    }

    /// iCloud's values put here (nil: all of them).
    private static func pull(_ changed: [String]?) {
        let store = NSUbiquitousKeyValueStore.default
        let defaults = UserDefaults.standard
        applying = true
        defer { applying = false }
        var seen = last
        for key in changed.map({ Set($0).intersection(keys) }).map(Array.init) ?? keys {
            guard let theirs = store.object(forKey: prefix + key) as? NSObject else { continue }
            seen[key] = theirs
            if (defaults.object(forKey: key) as? NSObject) != theirs { defaults.set(theirs, forKey: key) }
            if key == "autoplay", let on = theirs as? Bool, PlayQueue.shared.autoplay != on { PlayQueue.shared.autoplay = on }
        }
        last = seen
    }

    /// What was changed here since it was last sent or taken, sent to iCloud.
    private static func push() {
        guard !applying, UserDefaults.standard.bool(forKey: joinedKey) else { return }
        // Another profile now: what iCloud has for it first, as it may have been changed elsewhere since it was last open here.
        let new = keys.filter { !followed.contains($0) }
        followed = keys
        if !new.isEmpty { pull(new) }
        let store = NSUbiquitousKeyValueStore.default
        var seen = last
        var sent = false
        for key in keys {
            guard let mine = UserDefaults.standard.object(forKey: key) as? NSObject else { continue }
            guard (seen[key] as? NSObject) != mine else { continue }
            store.set(mine, forKey: prefix + key)
            seen[key] = mine
            sent = true
        }
        if sent { last = seen }
    }
}

/// Which version of KoTube each of your devices last ran (kept in iCloud's key-value store), so this
/// one can say when another is too old to keep everything in step.
@MainActor
enum DeviceVersions {
    private static let idKey = "deviceVersions.id"
    private static let prefix = "device."

    struct Seen: Codable {
        var kind: String
        var version: String
        var at: Date
    }

    private static var deviceId: String {
        if let id = UserDefaults.standard.string(forKey: idKey) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: idKey)
        return id
    }

    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    private static var kind: String {
        #if os(macOS)
        "Mac"
        #elseif os(tvOS)
        "Apple TV"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    /// Says this device's version (at launch).
    static func announce() {
        guard let data = try? JSONEncoder().encode(Seen(kind: kind, version: appVersion, at: .now)) else { return }
        NSUbiquitousKeyValueStore.default.set(data, forKey: prefix + deviceId)
    }

    /// Your other devices seen in the last month on an older KoTube than this one, by kind ("iPad").
    static func behind() -> [String] {
        let store = NSUbiquitousKeyValueStore.default
        let mine = deviceId
        // The latest seen of each kind of device: one reinstalled has a new entry, and its old one
        // mustn't keep asking for an update it has had.
        var latest: [String: Seen] = [:]
        for (key, value) in store.dictionaryRepresentation where key.hasPrefix(prefix) && key != prefix + mine {
            guard let data = value as? Data, let seen = try? JSONDecoder().decode(Seen.self, from: data),
                  Date.now.timeIntervalSince(seen.at) < 30 * 86_400 else { continue }
            if latest[seen.kind].map({ $0.at < seen.at }) ?? true { latest[seen.kind] = seen }
        }
        return latest.values.filter { isOlder($0.version, than: appVersion) }.map(\.kind).sorted()
    }

    static func isOlder(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q }
        }
        return false
    }
}
