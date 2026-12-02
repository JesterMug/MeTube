import CloudKit
import CryptoKit
import Foundation
import SwiftData
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where a video was left, passed between your devices in seconds. The library's own iCloud syncing
/// gets there too, but on iCloud's schedule (minutes, sometimes), and an app can't ask it to look now.
/// So each device also leaves a small note in a zone of its own in your private iCloud database when
/// a video starts counting as watched, is paused, closed, or put in the background, and the others
/// read the notes when they come to the front, on pull to refresh, and when iCloud says the zone
/// changed. A note is applied only when it's newer than what History has: the library's copy, when
/// it arrives, says the same thing (and duplicates are folded together as before).
///
/// Personal details are encrypted (as the library's are), and a note's name is a digest, not the
/// video's ID. Notes older than three days are tidied away. Videos taken out of History are never
/// brought back by a late note.
@MainActor
final class NowWatching {
    static let shared = NowWatching()

    /// What a note says.
    struct Place: Equatable, Sendable {
        var videoId: String
        var profile: String
        var title: String
        var author: String?
        var channelId: String?
        var length: Int?
        var position: Double
        var watchedAt: Date
    }

    /// Only where the app is signed for iCloud and the library syncs: CloudKit traps in a build that
    /// isn't (the unsigned test copies).
    var isAvailable: Bool { LibraryStore.isSyncing && LibraryStore.hasCloudEntitlement }

    private lazy var container = CKContainer(identifier: LibraryStore.cloudContainer)
    private var database: CKDatabase { container.privateCloudDatabase }
    nonisolated private static let zoneID = CKRecordZone.ID(zoneName: "watching", ownerName: CKCurrentUserDefaultName)
    nonisolated private static let recordType = "WatchingPlace"
    nonisolated private static let subscriptionID = "now-watching"
    private static let zoneKey = "nowWatching.zone"
    private static let tokenKey = "nowWatching.token"
    private static let removedKey = "nowWatching.removed"
    /// How long a note is kept: long enough for a device that's been off for a weekend.
    static let keptFor: TimeInterval = 3 * 86_400

    private init() {}

    // MARK: Writing

    private var pending: [String: Place] = [:]
    private var sending: Task<Void, Never>?

    /// Leaves a note for the other devices (gathered for a moment: a pause and a close come together).
    func note(_ place: Place) {
        guard isAvailable, !place.videoId.isEmpty else { return }
        pending[Self.key(place.profile, place.videoId)] = place
        guard sending == nil else { return }
        sending = Task {
            try? await Task.sleep(for: .milliseconds(800))
            let places = Array(pending.values)
            pending.removeAll()
            sending = nil
            await send(places)
        }
    }

    private func send(_ places: [Place]) async {
        guard !places.isEmpty else { return }
        let records = places.map(Self.record)
        do {
            try await ensureZone()
            _ = try await database.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys, atomically: false)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            UserDefaults.standard.removeObject(forKey: Self.zoneKey)
            Log.sync.info("watching notes: zone gone, made again")
            try? await ensureZone()
            _ = try? await database.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys, atomically: false)
        } catch {
            Log.sync.info("watching notes: not sent: \(String(describing: error), privacy: .public)")
        }
    }

    /// Taken out of History here: its note goes, and a note that arrives later for an earlier watch
    /// doesn't bring it back.
    func removed(_ videoIds: [String], profile: String) {
        guard !videoIds.isEmpty else { return }
        var removed = Self.removedAt
        for id in videoIds { removed[Self.key(profile, id)] = Date.now.timeIntervalSince1970 }
        Self.removedAt = removed
        guard isAvailable else { return }
        let ids = videoIds.map { CKRecord.ID(recordName: Self.name(profile, $0), zoneID: Self.zoneID) }
        Task { _ = try? await database.modifyRecords(saving: [], deleting: ids, savePolicy: .allKeys, atomically: false) }
    }

    /// History cleared, or a profile emptied: every note of that profile goes.
    func removedAll(profile: String) {
        var removed = Self.removedAt
        removed[Self.key(profile, "*")] = Date.now.timeIntervalSince1970
        Self.removedAt = removed
        guard isAvailable else { return }
        Task {
            let places = (try? await fetchAll()) ?? []
            let ids = places.filter { $0.place.profile == profile }.map(\.id)
            guard !ids.isEmpty else { return }
            _ = try? await database.modifyRecords(saving: [], deleting: ids, savePolicy: .allKeys, atomically: false)
        }
    }

    // MARK: Reading

    private var refreshing: Task<Bool, Never>?
    private var lastRefresh = Date.distantPast

    /// Reads what's new since the last look and applies it. True when History changed. Calls made
    /// while one runs share it; one within a second of the last is skipped.
    @discardableResult
    func refresh(into context: ModelContext? = nil) async -> Bool {
        guard isAvailable else { return false }
        if let refreshing { return await refreshing.value }
        guard Date.now.timeIntervalSince(lastRefresh) > 1 else { return false }
        let context = context ?? LibraryStore.shared.mainContext
        let task = Task { await load(into: context) }
        refreshing = task
        let changed = await task.value
        refreshing = nil
        lastRefresh = .now
        return changed
    }

    private func load(into context: ModelContext) async -> Bool {
        do {
            try await ensureZone()
            let (places, stale, token) = try await changes(since: Self.token)
            let changed = Self.apply(places, removed: Self.removedAt, in: context)
            if changed {
                context.saveOrLog()
                NotificationCenter.default.post(name: CloudSync.didImport, object: nil)
            }
            Self.token = token
            if !stale.isEmpty {
                _ = try? await database.modifyRecords(saving: [], deleting: stale, savePolicy: .allKeys, atomically: false)
            }
            return changed
        } catch let error as CKError where error.code == .changeTokenExpired {
            Self.token = nil
            return false
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            UserDefaults.standard.removeObject(forKey: Self.zoneKey)
            Self.token = nil
            return false
        } catch {
            Log.sync.info("watching notes: not read: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// The notes changed since `token`, and those old enough to tidy away.
    private func changes(since token: CKServerChangeToken?) async throws -> (places: [Place], stale: [CKRecord.ID], token: CKServerChangeToken?) {
        var places: [Place] = [], stale: [CKRecord.ID] = []
        var token = token, more = true
        while more {
            let page = try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: token)
            for (id, result) in page.modificationResultsByID {
                guard let record = try? result.get().record, let place = Self.place(from: record) else { continue }
                if Date.now.timeIntervalSince(place.watchedAt) > Self.keptFor { stale.append(id) } else { places.append(place) }
            }
            token = page.changeToken
            more = page.moreComing
        }
        return (places, stale, token)
    }

    private func fetchAll() async throws -> [(id: CKRecord.ID, place: Place)] {
        var found: [(id: CKRecord.ID, place: Place)] = []
        var token: CKServerChangeToken?, more = true
        while more {
            let page = try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: token)
            for (id, result) in page.modificationResultsByID {
                if let record = try? result.get().record, let place = Self.place(from: record) { found.append((id, place)) }
            }
            token = page.changeToken
            more = page.moreComing
        }
        return found
    }

    /// Notes applied to History: a video's newest copy takes a newer place; one that isn't there yet
    /// is added, unless it was taken out here after that watch. True when anything changed (the caller
    /// saves). Pure library work, so the checks can run it without iCloud.
    static func apply(_ places: [Place], removed: [String: Double], in context: ModelContext) -> Bool {
        var changed = false
        for place in places {
            let cutoff = max(removed[key(place.profile, place.videoId)] ?? 0, removed[key(place.profile, "*")] ?? 0)
            guard place.watchedAt.timeIntervalSince1970 > cutoff else { continue }
            let id = place.videoId, profile = place.profile
            let copies = (try? context.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.videoId == id && $0.profileId == profile }))) ?? []
            if let newest = copies.max(by: { $0.lastWatched < $1.lastWatched }) {
                // (Half a second's leeway: the same save seen twice, by two routes.)
                guard place.watchedAt.timeIntervalSince(newest.lastWatched) > 0.5 else { continue }
                newest.lastWatched = place.watchedAt
                newest.position = place.position
                if newest.lengthSeconds == nil { newest.lengthSeconds = place.length }
                changed = true
            } else {
                let record = WatchRecord(videoId: id, title: place.title, author: place.author, channelId: place.channelId,
                                         lengthSeconds: place.length, position: place.position, lastWatched: place.watchedAt)
                record.profileId = profile
                context.insert(record)
                changed = true
            }
        }
        return changed
    }

    // MARK: Told of changes

    /// Asks iCloud to say when the notes change (a silent notice), once.
    func listenForChanges() {
        guard isAvailable else { return }
        #if os(iOS) || os(tvOS)
        UIApplication.shared.registerForRemoteNotifications()
        #elseif os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
        #endif
        let key = "nowWatching.subscribed"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        Task {
            do {
                try await ensureZone()
                let subscription = CKRecordZoneSubscription(zoneID: Self.zoneID, subscriptionID: Self.subscriptionID)
                let info = CKSubscription.NotificationInfo()
                info.shouldSendContentAvailable = true
                subscription.notificationInfo = info
                _ = try await database.modifySubscriptions(saving: [subscription], deleting: [])
                UserDefaults.standard.set(true, forKey: key)
            } catch {
                Log.sync.info("watching notes: couldn't ask to be told of changes: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Whether a silent notice from iCloud is about the notes (read where it arrives).
    nonisolated static func isAboutChanges(_ notification: [AnyHashable: Any]) -> Bool {
        CKNotification(fromRemoteNotificationDictionary: notification)?.subscriptionID == subscriptionID
    }

    /// Whether it's the library's own syncing being told of a change (it reads it by itself).
    nonisolated static func isLibraryNotice(_ notification: [AnyHashable: Any]) -> Bool {
        CKNotification(fromRemoteNotificationDictionary: notification)?.subscriptionID?.hasPrefix("com.apple.coredata.cloudkit") == true
    }

    // MARK: Records

    private func ensureZone() async throws {
        guard !UserDefaults.standard.bool(forKey: Self.zoneKey) else { return }
        _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: Self.zoneID)], deleting: [])
        UserDefaults.standard.set(true, forKey: Self.zoneKey)
    }

    nonisolated static func key(_ profile: String, _ videoId: String) -> String { profile + "/" + videoId }

    /// The note's name: a digest of profile and video, so neither is readable in it.
    nonisolated static func name(_ profile: String, _ videoId: String) -> String {
        "w." + SHA256.hash(data: Data(key(profile, videoId).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func record(_ place: Place) -> CKRecord {
        let record = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: name(place.profile, place.videoId), zoneID: zoneID))
        let secret = record.encryptedValues
        secret["videoId"] = place.videoId
        secret["profile"] = place.profile
        secret["title"] = place.title
        secret["author"] = place.author
        secret["channelId"] = place.channelId
        secret["position"] = place.position
        record["length"] = place.length
        record["watchedAt"] = place.watchedAt
        return record
    }

    nonisolated private static func place(from record: CKRecord) -> Place? {
        let secret = record.encryptedValues
        guard let videoId = secret["videoId"] as? String, !videoId.isEmpty, let profile = secret["profile"] as? String,
              let watchedAt = record["watchedAt"] as? Date, let position = secret["position"] as? Double, position.isFinite, position >= 0 else { return nil }
        return Place(videoId: videoId, profile: profile, title: secret["title"] as? String ?? "", author: secret["author"] as? String,
                     channelId: secret["channelId"] as? String, length: record["length"] as? Int, position: position, watchedAt: watchedAt)
    }

    #if DEBUG
    /// `--cloud-schema`: one note with every field saved (then deleted), so iCloud's development
    /// schema learns the type and it can be deployed. Development-signed builds only.
    nonisolated static func teachSchema() async throws {
        let database = CKContainer(identifier: LibraryStore.cloudContainer).privateCloudDatabase
        _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
        let sample = Place(videoId: "schemacheck", profile: "schema", title: "Schema", author: "Schema", channelId: "UCschema",
                           length: 60, position: 1, watchedAt: .now)
        let record = NowWatching.record(sample)
        _ = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys, atomically: true)
        _ = try await database.modifyRecords(saving: [], deleting: [record.recordID], savePolicy: .allKeys, atomically: true)
    }
    #endif

    // MARK: Kept on this device

    private static var token: CKServerChangeToken? {
        get { UserDefaults.standard.data(forKey: tokenKey).flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) } }
        set {
            if let newValue, let data = try? NSKeyedArchiver.archivedData(withRootObject: newValue, requiringSecureCoding: true) {
                UserDefaults.standard.set(data, forKey: tokenKey)
            } else {
                UserDefaults.standard.removeObject(forKey: tokenKey)
            }
        }
    }

    /// When videos (or a whole profile, as "profile/*") were taken out of History here, for three days.
    static var removedAt: [String: Double] {
        get { UserDefaults.standard.dictionary(forKey: removedKey) as? [String: Double] ?? [:] }
        set {
            let since = Date.now.timeIntervalSince1970 - keptFor
            UserDefaults.standard.set(newValue.filter { $0.value > since }, forKey: removedKey)
        }
    }
}

#if os(tvOS)
/// Apple TV: iCloud's silent notice that a video's place changed on another device.
final class TVAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping @Sendable (UIBackgroundFetchResult) -> Void) {
        guard NowWatching.isAboutChanges(userInfo) else {
            return completionHandler(NowWatching.isLibraryNotice(userInfo) ? .newData : .noData)
        }
        Task { @MainActor in completionHandler(await NowWatching.shared.refresh() ? .newData : .noData) }
    }
}
#endif
