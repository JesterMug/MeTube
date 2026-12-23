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
/// Taking a video out of History (or clearing it) leaves a note too, saying so, in place of the
/// video's: every device then knows not to bring it back from an earlier note, even one that was
/// offline when it happened. Notes not sent yet (no connection) are kept on the device and sent
/// later. Personal details are encrypted (as the library's are), a note's name is a digest, not the
/// video's ID, and notes older than three days are tidied away.
@MainActor
final class NowWatching {
    static let shared = NowWatching()

    /// What a note says.
    struct Place: Equatable, Sendable, Codable {
        var videoId: String
        var profile: String
        var title: String
        var author: String?
        var channelId: String?
        var length: Int?
        var position: Double
        var watchedAt: Date
        /// Taken out of History at `watchedAt` (with `videoId` "*", all of the profile's History).
        var removed = false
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
    private static let outboxKey = "nowWatching.outbox"
    private static let subscribedKey = "nowWatching.subscribed"
    private static let sweptKey = "nowWatching.swept"
    /// How long a note is kept: long enough for a device that's been off for a weekend.
    static let keptFor: TimeInterval = 3 * 86_400

    private init() {
        // Another Apple Account: what's known of the old one's zone no longer holds.
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NowWatching.forgetZone(keepingOutbox: false) }
        }
    }

    // MARK: Writing

    private var sending: Task<Void, Never>?

    /// Leaves a note for the other devices. Gathered for a moment (a pause and a close come together),
    /// or sent at once when `now` (the app going to the background). Kept until it's been sent.
    func note(_ place: Place, now: Bool = false) {
        guard isAvailable, !place.videoId.isEmpty, place.removed || !Self.isRemoved(place) else { return }
        var outbox = Self.outbox
        outbox[Self.key(place.profile, place.videoId)] = place
        Self.outbox = outbox
        flush(after: now ? 0 : 0.8)
    }

    /// Sends what's waiting, after `delay` seconds (calls meanwhile join it).
    func flush(after delay: Double = 0) {
        guard isAvailable, sending == nil, !Self.outbox.isEmpty else { return }
        sending = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            let sent = await sendWaiting()
            sending = nil
            // (One left while these were on their way: sent now, not with the next.)
            if sent { flush() }
        }
    }

    /// As many as go in one request (iCloud refuses the whole of one with more than 400).
    private static let batch = 300

    /// True when what was sent has left the outbox.
    private func sendWaiting() async -> Bool {
        #if os(iOS)
        // Sent even as the app goes to the background.
        let time = BackgroundTime("Watching notes")
        defer { time.end() }
        #endif
        for attempt in 0..<2 {
            let waiting = Dictionary(uniqueKeysWithValues: Self.outbox.prefix(Self.batch).map { ($0.key, $0.value) })
            guard !waiting.isEmpty else { return false }
            do {
                try await ensureZone()
                let records = waiting.values.map(Self.record)
                let (saved, _) = try await database.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys, atomically: false)
                var outbox = Self.outbox
                var zoneGone = false, sent = 0
                for (key, place) in waiting {
                    let id = CKRecord.ID(recordName: Self.name(place.profile, place.videoId), zoneID: Self.zoneID)
                    switch saved[id] {
                    case .success:
                        // (Unless a newer one for it came while this was on its way.)
                        if outbox[key] == place { outbox[key] = nil }
                        sent += 1
                    case .failure(let error):
                        if (error as? CKError)?.code == .zoneNotFound || (error as? CKError)?.code == .userDeletedZone { zoneGone = true }
                        Log.sync.error("watching notes: one not sent: \(error.logged, privacy: .public)")
                    case nil: break
                    }
                }
                Self.outbox = outbox
                guard zoneGone, attempt == 0 else { return sent > 0 }
                Self.forgetZone(keepingOutbox: true)
            } catch let error as CKError where (error.code == .zoneNotFound || error.code == .userDeletedZone) && attempt == 0 {
                Self.forgetZone(keepingOutbox: true)
            } catch {
                // (Kept, and sent with the next note or look.)
                Log.sync.error("watching notes: not sent: \(error.logged, privacy: .public)")
                return false
            }
        }
        return false
    }

    /// Taken out of History here: a note saying so takes the video's place, so no device brings it
    /// back from an earlier note.
    func removed(_ videoIds: [String], profile: String) {
        guard !videoIds.isEmpty else { return }
        var removed = Self.removedAt
        let now = Date.now
        for id in videoIds { removed[Self.key(profile, id)] = now.timeIntervalSince1970 }
        Self.removedAt = removed
        guard isAvailable else { return }
        var outbox = Self.outbox
        for id in videoIds where !id.isEmpty {
            outbox[Self.key(profile, id)] = Place(videoId: id, profile: profile, title: "", position: 0, watchedAt: now, removed: true)
        }
        Self.outbox = outbox
        flush()
    }

    /// History cleared, or a profile emptied: one note for all of it.
    func removedAll(profile: String) {
        var removed = Self.removedAt
        let now = Date.now
        removed[Self.key(profile, "*")] = now.timeIntervalSince1970
        Self.removedAt = removed
        Self.outbox = Self.outbox.filter { $0.value.profile != profile }
        note(Place(videoId: "*", profile: profile, title: "", position: 0, watchedAt: now, removed: true), now: true)
    }

    // MARK: Reading

    private var refreshing: Task<Bool, Never>?
    /// Asked for again while a look was under way (it may have read before the change): one more after.
    private var again = false

    /// Reads what's new since the last look and applies it, and sends anything waiting. True when
    /// History changed. A call made while one runs waits for it and for one more look after it, so
    /// nothing told of meanwhile is missed.
    @discardableResult
    func refresh(into context: ModelContext? = nil) async -> Bool {
        guard isAvailable else { return false }
        flush()
        if let refreshing {
            again = true
            return await refreshing.value
        }
        let context = context ?? LibraryStore.shared.mainContext
        let task = Task {
            var changed = false
            repeat {
                again = false
                if await load(into: context) { changed = true }
            } while again
            return changed
        }
        refreshing = task
        let changed = await task.value
        refreshing = nil
        await sweepIfDue()
        return changed
    }

    private func load(into context: ModelContext) async -> Bool {
        do {
            try await ensureZone()
            let (places, token) = try await changes(since: Self.token)
            var removed = Self.removedAt
            // Before iCloud has filled a new library, a note isn't added as a video of its own: the
            // video's own record is on its way, and a copy made now is one more to send and fold away.
            let mayAdd = !LibraryStore.isSyncing || CloudSync.importedOnce
            var held = false
            let changed = Self.apply(places, removed: &removed, in: context, mayAdd: mayAdd, held: &held)
            Self.removedAt = removed
            if changed {
                // (Not read again only once it's kept: a refused save is read again next time.)
                guard context.saveOrLog() else { return false }
                NotificationCenter.default.post(name: CloudSync.didImport, object: nil)
            }
            // (Held back: read again from the same point next time.)
            if !held { Self.token = token }
            return changed
        } catch let error as CKError where error.code == .changeTokenExpired {
            Self.token = nil
            return false
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            Self.forgetZone(keepingOutbox: true)
            return false
        } catch {
            Log.sync.error("watching notes: not read: \(error.logged, privacy: .public)")
            return false
        }
    }

    /// The notes changed since `token`.
    private func changes(since token: CKServerChangeToken?) async throws -> (places: [Place], token: CKServerChangeToken?) {
        var places: [Place] = []
        var token = token, more = true
        while more {
            let page = try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: token)
            for (_, result) in page.modificationResultsByID {
                if let record = try? result.get().record, let place = Self.place(from: record) { places.append(place) }
            }
            token = page.changeToken
            more = page.moreComing
        }
        return (places, token)
    }

    /// Once a day: notes older than three days go (each device's look only sees what changed since its
    /// last, so old ones would otherwise stay for good).
    private func sweepIfDue() async {
        let last = UserDefaults.standard.double(forKey: Self.sweptKey)
        guard Date.now.timeIntervalSince1970 - last > 86_400 else { return }
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: Self.sweptKey)
        var stale: [CKRecord.ID] = []
        var token: CKServerChangeToken?, more = true
        do {
            while more {
                let page = try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: token)
                for (id, result) in page.modificationResultsByID {
                    guard let date = (try? result.get().record)?["watchedAt"] as? Date else { continue }
                    if Date.now.timeIntervalSince(date) > Self.keptFor { stale.append(id) }
                }
                token = page.changeToken
                more = page.moreComing
            }
            guard !stale.isEmpty else { return }
            var failed = 0
            for start in stride(from: 0, to: stale.count, by: Self.batch) {
                let some = Array(stale[start..<min(start + Self.batch, stale.count)])
                let (_, deleted) = try await database.modifyRecords(saving: [], deleting: some, savePolicy: .allKeys, atomically: false)
                failed += deleted.values.filter { if case .failure = $0 { true } else { false } }.count
            }
            if failed > 0 { Log.sync.info("watching notes: \(failed, privacy: .public) old ones not tidied") }
        } catch {
            Log.sync.error("watching notes: not tidied: \(error.logged, privacy: .public)")
        }
    }

    /// Notes applied to History: a video's newest copy takes a newer place; one that isn't there yet
    /// is added, unless it was taken out after that watch (here, or anywhere: those notes are kept in
    /// `removed`, which the caller keeps). True when anything changed (the caller saves). Pure library
    /// work, so the checks can run it without iCloud.
    static func apply(_ places: [Place], removed: inout [String: Double], in context: ModelContext) -> Bool {
        var held = false
        return apply(places, removed: &removed, in: context, mayAdd: true, held: &held)
    }

    /// `mayAdd` false: a note for a video not in History yet is held back (`held` set), not added.
    static func apply(_ places: [Place], removed: inout [String: Double], in context: ModelContext, mayAdd: Bool, held: inout Bool) -> Bool {
        // Taken out somewhere: known first, so an earlier watch in the same batch isn't put back.
        for place in places where place.removed {
            let key = key(place.profile, place.videoId)
            removed[key] = max(removed[key] ?? 0, place.watchedAt.timeIntervalSince1970)
        }
        var changed = false
        for place in places where !place.removed {
            guard !isRemoved(place, removed: removed) else { continue }
            let id = place.videoId, profile = place.profile
            let copies: [WatchRecord]
            do {
                copies = try context.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.videoId == id && $0.profileId == profile }))
            } catch {
                // (Not known whether it's there: left for the next look rather than added twice.)
                Log.sync.error("watching notes: History not read: \(error.logged, privacy: .public)")
                continue
            }
            if let newest = copies.max(by: { $0.lastWatched < $1.lastWatched }) {
                // (Half a second's leeway: the same save seen twice, by two routes.)
                guard place.watchedAt.timeIntervalSince(newest.lastWatched) > 0.5 else { continue }
                newest.lastWatched = place.watchedAt
                newest.position = place.position
                if newest.lengthSeconds == nil { newest.lengthSeconds = place.length }
                changed = true
            } else if !mayAdd {
                held = true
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

    /// Whether a place is from before its video (or its whole profile) was taken out of History.
    nonisolated static func isRemoved(_ place: Place, removed: [String: Double]) -> Bool {
        let cutoff = max(removed[key(place.profile, place.videoId)] ?? 0, removed[key(place.profile, "*")] ?? 0)
        return place.watchedAt.timeIntervalSince1970 <= cutoff
    }

    private static func isRemoved(_ place: Place) -> Bool { isRemoved(place, removed: removedAt) }

    // MARK: Told of changes

    /// Asks iCloud to say when the notes change (a silent notice), once.
    func listenForChanges() {
        guard isAvailable else { return }
        #if os(iOS) || os(tvOS)
        UIApplication.shared.registerForRemoteNotifications()
        #elseif os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
        #endif
        let key = Self.subscribedKey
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
                Log.sync.error("watching notes: couldn't ask to be told of changes: \(error.logged, privacy: .public)")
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

    /// The zone is gone (deleted, or another Apple Account): made again, and asked about again, next time.
    private static func forgetZone(keepingOutbox: Bool) {
        for key in [zoneKey, subscribedKey, tokenKey] { UserDefaults.standard.removeObject(forKey: key) }
        if !keepingOutbox { UserDefaults.standard.removeObject(forKey: outboxKey) }
        Log.sync.info("watching notes: zone to be made again")
        if keepingOutbox { NowWatching.shared.listenForChanges() }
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
        record["removed"] = place.removed ? 1 : 0
        return record
    }

    nonisolated private static func place(from record: CKRecord) -> Place? {
        let secret = record.encryptedValues
        guard let videoId = secret["videoId"] as? String, !videoId.isEmpty, let profile = secret["profile"] as? String,
              let watchedAt = record["watchedAt"] as? Date, let position = secret["position"] as? Double, position.isFinite, position >= 0 else { return nil }
        return Place(videoId: videoId, profile: profile, title: secret["title"] as? String ?? "", author: secret["author"] as? String,
                     channelId: secret["channelId"] as? String, length: record["length"] as? Int, position: position, watchedAt: watchedAt,
                     removed: (record["removed"] as? Int ?? 0) != 0)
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
        let (saved, _) = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys, atomically: true)
        if case .failure(let error) = saved[record.recordID] { throw error }
        let (_, deleted) = try await database.modifyRecords(saving: [], deleting: [record.recordID], savePolicy: .allKeys, atomically: true)
        if case .failure(let error) = deleted[record.recordID] { throw error }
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

    /// Notes not sent yet, by profile and video.
    private static var outbox: [String: Place] {
        get { UserDefaults.standard.data(forKey: outboxKey).flatMap { try? JSONDecoder().decode([String: Place].self, from: $0) } ?? [:] }
        set {
            // (Only the last three days' worth: an older one would be tidied away at once.)
            let kept = newValue.filter { Date.now.timeIntervalSince($0.value.watchedAt) < keptFor }
            if kept.isEmpty { UserDefaults.standard.removeObject(forKey: outboxKey) } else {
                UserDefaults.standard.set(try? JSONEncoder().encode(kept), forKey: outboxKey)
            }
        }
    }

    /// When videos (or a whole profile, as "profile/*") were taken out of History, here or on another
    /// device, for three days.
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
