import CloudKit
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A playlist several people keep together, like a shared note: the person who made it invites the
/// others with a link, each can be allowed to add and remove videos or only to watch, and everyone
/// sees the same list.
///
/// The rest of the library syncs through SwiftData's private iCloud database, which can't be shared
/// with anyone. A shared playlist therefore lives beside it, straight in CloudKit: a record zone of
/// its own in its owner's private database (`shared-<id>`), shared whole with a `CKShare`. It holds
/// one record for the playlist (its name, description and cover) and one record per video, named for the video's ID. Because
/// each video is its own record, two people adding or removing at the same moment never conflict:
/// the list is simply every video record in the zone, newest first. (There is no hand-set order to
/// fight over.) Renames are last-writer-wins.
///
/// The people it's shared with find the zone in their own *shared* database, on every device signed
/// in to their iCloud account, Apple TV included (which can show and play a shared playlist but not
/// accept an invitation: that takes tapping a link).
struct SharedPlaylist: Identifiable, Codable, Hashable, Sendable {
    struct Item: Identifiable, Codable, Hashable, Sendable {
        var videoId: String
        var title: String
        var author: String?
        var channelId: String?
        var lengthSeconds: Int?
        var addedAt: Date

        var id: String { videoId }

        var summary: VideoSummary {
            VideoSummary(id: videoId, title: title, author: author, channelId: channelId,
                         duration: lengthSeconds.map(formatDuration), thumbnail: thumbnailURL(for: videoId), views: nil, published: nil)
        }
    }

    // New fields need a default and `decodeIfPresent` below: the saved copy must stay readable.
    var zoneName: String
    /// The iCloud user the zone belongs to (`CKCurrentUserDefaultName` for one of mine).
    var ownerName: String
    var name: String
    var items: [Item] = []
    var isOwner: Bool
    /// Allowed to add, remove and rename (the owner, and anyone invited with "can make changes").
    var canEdit: Bool
    /// Everyone on it besides this person, by name where iCloud gives one.
    var people: [String] = []
    /// What it's for, as a playlist's description (nil: none). Optional, so copies saved before it read.
    var about: String?
    /// A picture chosen for its cover (a small square JPEG, as `Playlist.cover`), kept as an iCloud file.
    var cover: Data?

    /// Also what the playing list (`PlayQueue`) knows it by.
    var id: String { SharedPlaylist.idPrefix + ownerName + "/" + zoneName }
    static let idPrefix = "shared:"

    var zoneID: CKRecordZone.ID { CKRecordZone.ID(zoneName: zoneName, ownerName: ownerName) }
    var videos: [VideoSummary] { items.map(\.summary) }

    /// Without anything in it that can't be right (see `Incoming`).
    var checked: SharedPlaylist {
        var list = self
        list.cover = Incoming.cover(cover)
        list.items = items.compactMap { item in
            guard Incoming.isPlainId(item.videoId) else { return nil }
            var item = item
            item.lengthSeconds = Incoming.length(item.lengthSeconds)
            return item
        }
        return list
    }

    /// "Shared by you with Sam and Alex", "Shared with you by Sam".
    var sharingLine: String {
        if isOwner { return people.isEmpty ? "Not shared with anyone yet" : "Shared with " + ListFormatter.localizedString(byJoining: people) }
        return people.isEmpty ? "Shared with you" : "With " + ListFormatter.localizedString(byJoining: people)
    }
}

@MainActor
@Observable
final class SharedPlaylists {
    static let shared = SharedPlaylists()

    /// Every one this iCloud account has. Pages show `shown`.
    private(set) var lists: [SharedPlaylist] = []
    #if DEBUG
    /// `--demo-playlists`: in memory only.
    func showDemo(_ shown: [SharedPlaylist]) { (lists, isDemo) = (shown, true) }
    /// The samples stay: iCloud isn't asked for the real ones.
    @ObservationIgnored private var isDemo = false
    #endif
    /// The ones for the profile showing: its own, and any kept for everyone.
    var shown: [SharedPlaylist] { Self.shown(lists, belonging: belonging, to: Profiles.currentId) }
    /// Which profile each belongs to, by its zone's name; none for one every profile sees (as all did
    /// before this was kept). In iCloud's key-value store, so your devices agree: the playlist itself is
    /// shared with other people, and your profiles are nobody's business but yours.
    private(set) var belonging: [String: String] = [:]
    @ObservationIgnored private var belongingObserver: NSObjectProtocol?
    private static let belongingPrefix = "shared.for."
    /// The last thing that went wrong, in words for the person (cleared by the next success).
    private(set) var problem: String?
    /// A playlist just made by sharing one: its page opens the sharing sheet when it appears.
    @ObservationIgnored var inviteOnOpen: String?

    /// Made on first use, and only where the app is signed for iCloud: CloudKit traps in a build
    /// that isn't (the unsigned test copies, simulators with signing off).
    @ObservationIgnored private lazy var container = CKContainer(identifier: LibraryStore.cloudContainer)
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    /// Bumped by every local change: a read from iCloud that began before one doesn't overwrite it.
    @ObservationIgnored private var edits = 0
    /// Changes on their way to iCloud, and each playlist's latest: one follows another in the order made.
    @ObservationIgnored private var inFlight = 0
    @ObservationIgnored private var latestChange: [String: Task<Void, Never>] = [:]
    /// What was read couldn't be used (a change was on its way): read again after the last of them.
    @ObservationIgnored private var missedRead = false

    private func changeBegan() {
        edits += 1
        inFlight += 1
    }

    /// (Counted at its end too: what was read while it was on its way may be from before it.)
    private func changeEnded() {
        edits += 1
        inFlight -= 1
        guard inFlight == 0, missedRead else { return }
        missedRead = false
        Task { await refresh(fresh: true) }
    }

    private enum RecordType {
        static let playlist = "SharedPlaylist"
        static let item = "SharedPlaylistItem"
    }
    nonisolated private static let zonePrefix = "shared-"
    nonisolated private static let playlistRecordName = "playlist"
    /// Before a video's ID in its record's name (a record name may not begin with "_", and video IDs can).
    nonisolated private static let itemPrefix = "v."

    var isAvailable: Bool { LibraryStore.hasCloudEntitlement }

    private init() {
        if let data = try? Data(contentsOf: Self.file), let saved = try? JSONDecoder().decode([SharedPlaylist].self, from: data) { lists = saved.map(\.checked) }
        readBelonging()
        belongingObserver = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                                   object: NSUbiquitousKeyValueStore.default, queue: .main) { _ in
            MainActor.assumeIsolated { SharedPlaylists.shared.readBelonging() }
        }
    }

    // MARK: Profiles

    nonisolated static func shown(_ lists: [SharedPlaylist], belonging: [String: String], to profile: String) -> [SharedPlaylist] {
        lists.filter { belonging[$0.zoneName] == nil || belonging[$0.zoneName] == profile }
    }

    private func readBelonging() {
        var found: [String: String] = [:]
        for (key, value) in NSUbiquitousKeyValueStore.default.dictionaryRepresentation where key.hasPrefix(Self.belongingPrefix) {
            if let profile = value as? String { found[String(key.dropFirst(Self.belongingPrefix.count))] = profile }
        }
        if found != belonging { belonging = found }
    }

    /// Whether every profile sees it.
    func isForEveryone(_ id: String) -> Bool { list(id).map { belonging[$0.zoneName] == nil } ?? true }

    /// Kept to one profile, or (nil) shown in all of them.
    func keep(_ id: String, to profile: String?) {
        guard let zone = list(id)?.zoneName else { return }
        setBelonging(zone, profile)
    }

    private func setBelonging(_ zone: String, _ profile: String?) {
        let store = NSUbiquitousKeyValueStore.default
        if let profile { store.set(profile, forKey: Self.belongingPrefix + zone) } else { store.removeObject(forKey: Self.belongingPrefix + zone) }
        belonging[zone] = profile
    }

    /// A profile is being deleted: its shared playlists go to the main one rather than out of sight
    /// (other people may be using them, so they aren't deleted with it).
    func profileDeleted(_ profile: String) {
        for (zone, owner) in belonging where owner == profile { setBelonging(zone, Profiles.mainId) }
    }

    func list(_ id: String) -> SharedPlaylist? { lists.first { $0.id == id } }

    // MARK: Reading

    /// Brings every shared playlist up to date: mine (private database) and the ones shared with me.
    /// Callers don't pile up: one refresh runs at a time. `fresh` waits for the one under way and
    /// then reads again (for something that has only just happened, like joining a playlist).
    func refresh(fresh: Bool = false) async {
        guard isAvailable else { return }
        #if DEBUG
        if isDemo { return }
        #endif
        if let refreshing {
            await refreshing.value
            if !fresh { return }
        }
        let task = Task { await load() }
        refreshing = task
        await task.value
        if refreshing == task { refreshing = nil }
    }

    /// The changes made here have reached iCloud (or it's been long enough): what's read next can be used.
    func changesSent() async {
        let began = ContinuousClock.now
        while inFlight > 0, began.duration(to: .now) < .seconds(15) { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// iCloud couldn't be asked, so a playlist that isn't known here may still be shared.
    private(set) var isUnsure = false

    /// Where each database was last read up to: the next look asks only what changed since.
    @ObservationIgnored private var tokens: [CKDatabase.Scope: CKServerChangeToken] = [:]

    private func load(again: Bool = false) async {
        let startedAt = edits
        var found: [SharedPlaylist] = []
        var newTokens = tokens
        do {
            for (database, mine) in [(container.privateCloudDatabase, true), (container.sharedCloudDatabase, false)] {
                let scope = database.databaseScope
                let (changed, gone, token) = try await changes(in: database, since: tokens[scope])
                newTokens[scope] = token
                // (Not changed since the last look: as it was.)
                let kept = lists.filter { $0.isOwner == mine && !changed.contains($0.zoneID) && !gone.contains($0.zoneID) }
                found += tokens[scope] == nil ? [] : kept
                for zoneID in changed where zoneID.zoneName.hasPrefix(Self.zonePrefix) {
                    do {
                        if let list = try await read(zoneID, in: database, mine: mine) {
                            found.append(list)
                            if mine { listen(to: zoneID) }
                        }
                    } catch let error as CKError where [.zoneNotFound, .unknownItem, .userDeletedZone].contains(error.code) {
                        // Gone between being listed and being read (the owner deleted it, or removed me).
                    } catch {
                        // One playlist that can't be read just now doesn't stop the others: it stays as it was,
                        // and is asked for again next time.
                        newTokens[scope] = nil
                        if let kept = lists.first(where: { $0.zoneID == zoneID }) { found.append(kept) }
                    }
                }
            }
        } catch let error as CKError where error.code == .changeTokenExpired {
            // Too long since the last look: everything is read afresh.
            tokens = [:]
            if !again { await load(again: true) }
            return
        } catch {
            // Offline: what was last seen stays on screen. Signed out of iCloud: nothing of the last
            // account's stays (its playlists, and the people on them, aren't this person's to see).
            Log.library.info("shared playlists: refresh failed: \(error.logged, privacy: .public)")
            problem = Self.words(for: error)
            isUnsure = (error as? CKError)?.code != .notAuthenticated
            if (error as? CKError)?.code == .notAuthenticated {
                tokens = [:]
                set([])
                // (Another account's next: it asks for its own notices.)
                for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("sharedPlaylists.subscribed.") { UserDefaults.standard.removeObject(forKey: key) }
            }
            return
        }
        // Something was changed here while this was being read: what was read is already out of date.
        // (Read once more, so the change made elsewhere meanwhile isn't missed until the next visit.)
        guard startedAt == edits, inFlight == 0 else {
            if again || inFlight > 0 { missedRead = true } else { await load(again: true) }
            return
        }
        tokens = newTokens
        found.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        set(found)
        problem = nil
        isUnsure = false
    }

    /// The zones changed (or new) and deleted in a database since `token`; every zone, with none.
    private func changes(in database: CKDatabase, since token: CKServerChangeToken?) async throws
        -> (changed: Set<CKRecordZone.ID>, gone: Set<CKRecordZone.ID>, token: CKServerChangeToken?) {
        var changed = Set<CKRecordZone.ID>(), gone = Set<CKRecordZone.ID>()
        var token = token, more = true
        while more {
            let page = try await database.databaseChanges(since: token)
            for change in page.modifications { changed.insert(change.zoneID) }
            for deletion in page.deletions { gone.insert(deletion.zoneID); changed.remove(deletion.zoneID) }
            token = page.changeToken
            more = page.moreComing
        }
        return (changed, gone, token)
    }

    // MARK: Told of changes

    nonisolated private static let subscriptionID = "shared-playlists"

    /// Asks iCloud to say when any shared playlist changes (a silent notice), in both databases, once.
    func listenForChanges() {
        guard isAvailable else { return }
        #if os(iOS)
        UIApplication.shared.registerForRemoteNotifications()
        #elseif os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
        #endif
        // Those shared with me: the whole shared database (it holds nothing else of KoTube's).
        subscribe(CKDatabaseSubscription(subscriptionID: Self.subscriptionID), in: container.sharedCloudDatabase)
    }

    /// Mine: each one's own zone, not the whole private database, where the library's own syncing would
    /// wake the app for nothing.
    private func listen(to zoneID: CKRecordZone.ID) {
        subscribe(CKRecordZoneSubscription(zoneID: zoneID, subscriptionID: "\(Self.subscriptionID).\(zoneID.zoneName)"), in: container.privateCloudDatabase)
    }

    /// Saved once (remembered by name), silent.
    private func subscribe(_ subscription: CKSubscription, in database: CKDatabase) {
        let key = "sharedPlaylists.subscribed.\(database.databaseScope.rawValue).\(subscription.subscriptionID)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        Task {
            do {
                _ = try await database.modifySubscriptions(saving: [subscription], deleting: [])
                UserDefaults.standard.set(true, forKey: key)
            } catch {
                Log.library.info("shared playlists: couldn't ask to be told of changes: \(error.logged, privacy: .public)")
            }
        }
    }

    /// Whether a silent notice from iCloud is about shared playlists (read where it arrives).
    nonisolated static func isAboutChanges(_ notification: [AnyHashable: Any]) -> Bool {
        CKNotification(fromRemoteNotificationDictionary: notification)?.subscriptionID?.hasPrefix(subscriptionID) == true
    }

    /// One zone as a playlist (nil: the zone has no playlist record, so it isn't one).
    private func read(_ zoneID: CKRecordZone.ID, in database: CKDatabase, mine: Bool) async throws -> SharedPlaylist? {
        var records: [CKRecord] = []
        var token: CKServerChangeToken?
        var more = true
        while more {
            let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token)
            records += page.modificationResultsByID.values.compactMap { try? $0.get().record }
            token = page.changeToken
            more = page.moreComing
        }
        guard let root = records.first(where: { $0.recordType == RecordType.playlist }) else { return nil }
        var share = records.compactMap { $0 as? CKShare }.first
        if share == nil, !mine {
            // Who may change it comes from the share: asked for by name if it didn't come with the rest.
            share = try? await database.record(for: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)) as? CKShare
        }
        var list = SharedPlaylist(zoneName: zoneID.zoneName, ownerName: zoneID.ownerName, name: root["name"] as? String ?? "Playlist",
                                  isOwner: mine, canEdit: mine || share?.currentUserParticipant?.permission == .readWrite)
        list.about = Self.about(root["about"] as? String)
        list.cover = Self.cover(from: root["cover"] as? CKAsset)
        list.items = records.filter { $0.recordType == RecordType.item }.compactMap(Self.item(from:)).sorted { $0.addedAt > $1.addedAt }
        if let share {
            let me = share.currentUserParticipant?.userIdentity.userRecordID
            list.people = share.participants
                .filter { $0.userIdentity.userRecordID != me && $0.acceptanceStatus != .removed && ($0.role != .owner || !mine) }
                .map(Self.name(of:))
        }
        return list
    }

    /// A description as kept: trimmed, at most as long as a playlist's, and none when empty.
    nonisolated static func about(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return String(text.prefix(Playlist.longestAbout))
    }

    /// (Looked at before it's read: one far too large to be a cover isn't brought into memory.)
    nonisolated private static func cover(from asset: CKAsset?) -> Data? {
        guard let file = asset?.fileURL, let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Incoming.largestCover else { return nil }
        return try? Data(contentsOf: file)
    }

    /// A cover as an iCloud file: written to a file of its own first, as CloudKit sends files. Nil when
    /// there's no cover (the field is then cleared).
    nonisolated private static func asset(_ cover: Data?) -> CKAsset? {
        guard let cover else { return nil }
        let file = URL.temporaryDirectory.appending(path: "cover-\(UUID().uuidString).jpg")
        guard (try? cover.write(to: file, options: .atomic)) != nil else { return nil }
        return CKAsset(fileURL: file)
    }

    nonisolated private static func tidy(_ asset: CKAsset?) {
        if let file = asset?.fileURL { try? FileManager.default.removeItem(at: file) }
    }

    private static func item(from record: CKRecord) -> SharedPlaylist.Item? {
        let name = record.recordID.recordName
        // (Written by whoever it's shared with, and not always by this app.)
        let videoId = String(name.dropFirst(itemPrefix.count))
        guard name.hasPrefix(itemPrefix), Incoming.isPlainId(videoId) else { return nil }
        return SharedPlaylist.Item(videoId: videoId, title: record["title"] as? String ?? "",
                                   author: record["author"] as? String, channelId: record["channelId"] as? String,
                                   lengthSeconds: Incoming.length((record["lengthSeconds"] as? Int64).map(Int.init)),
                                   addedAt: record["addedAt"] as? Date ?? record.creationDate ?? .now)
    }

    private static func name(of participant: CKShare.Participant) -> String {
        if let components = participant.userIdentity.nameComponents {
            let name = PersonNameComponentsFormatter.localizedString(from: components, style: .short)
            if !name.isEmpty { return name }
        }
        return "Someone"
    }

    // MARK: Changing

    private func database(for list: SharedPlaylist) -> CKDatabase {
        list.isOwner ? container.privateCloudDatabase : container.sharedCloudDatabase
    }

    nonisolated private static func itemID(_ videoId: String, in zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: itemPrefix + videoId, zoneID: zoneID)
    }

    nonisolated private static func record(for item: SharedPlaylist.Item, in zoneID: CKRecordZone.ID) -> CKRecord {
        let record = CKRecord(recordType: RecordType.item, recordID: itemID(item.videoId, in: zoneID))
        record["title"] = item.title
        record["author"] = item.author
        record["channelId"] = item.channelId
        if let length = item.lengthSeconds { record["lengthSeconds"] = Int64(length) }
        record["addedAt"] = item.addedAt
        return record
    }

    nonisolated private static func newShare(for zoneID: CKRecordZone.ID, title: String) -> CKShare {
        let share = CKShare(recordZoneID: zoneID)
        share[CKShare.SystemFieldKey.title] = title
        // Invited people only, until the owner chooses otherwise in the sharing sheet.
        share.publicPermission = .none
        return share
    }

    /// Makes a shared playlist holding `videos` (newest first, as given) and its share, ready for
    /// the sharing sheet. Nobody else can see it until they're invited.
    @discardableResult
    func create(named name: String, about: String? = nil, cover: Data? = nil, videos: [VideoSummary], lengths: [String: Int] = [:]) async throws -> SharedPlaylist {
        guard isAvailable else { throw CKError(.notAuthenticated) }
        let zoneID = CKRecordZone.ID(zoneName: Self.zonePrefix + UUID().uuidString, ownerName: CKCurrentUserDefaultName)
        let database = container.privateCloudDatabase
        // One of each video (a playlist can briefly hold one twice after two devices sync), a moment
        // apart so the list reads newest-first in the order given.
        var seen = Set<String>()
        let now = Date.now
        let items = videos.filter { seen.insert($0.id).inserted }.enumerated().map { offset, video in
            SharedPlaylist.Item(videoId: video.id, title: video.title, author: video.author, channelId: video.channelId,
                                lengthSeconds: lengths[video.id], addedAt: now.addingTimeInterval(-Double(offset)))
        }
        let root = CKRecord(recordType: RecordType.playlist, recordID: CKRecord.ID(recordName: Self.playlistRecordName, zoneID: zoneID))
        root["name"] = name
        let about = Self.about(about)
        if let about { root["about"] = about }
        let coverAsset = Self.asset(cover)
        defer { Self.tidy(coverAsset) }
        if let coverAsset { root["cover"] = coverAsset }
        let records = [root, Self.newShare(for: zoneID, title: name)] + items.map { Self.record(for: $0, in: zoneID) }
        _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
        do {
            // CloudKit takes at most 400 records in one go.
            for start in stride(from: 0, to: records.count, by: 300) {
                let result = try await database.modifyRecords(saving: Array(records[start..<min(start + 300, records.count)]), deleting: [],
                                                              savePolicy: .allKeys, atomically: true)
                for case .failure(let error) in result.saveResults.values { throw error }
            }
        } catch {
            // Half-made is worse than not made: take the zone away again.
            _ = try? await database.modifyRecordZones(saving: [], deleting: [zoneID])
            throw error
        }
        // Known from what was just saved (not from reading it back, which can lag or fail).
        var made = SharedPlaylist(zoneName: zoneID.zoneName, ownerName: zoneID.ownerName, name: name, items: items, isOwner: true, canEdit: true)
        made.about = about
        made.cover = coverAsset == nil ? nil : cover
        edits += 1
        set((lists + [made]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        return made
    }

    /// "Share Playlist…" on one of your own playlists: it becomes a shared playlist with the same
    /// videos in the same order. Returns the shared playlist's ID once it's safely made (the caller
    /// then removes the private one: one playlist, now shared, not two to keep in step).
    func share(_ name: String, about: String? = nil, cover: Data? = nil, items: [PlaylistItem]) async throws -> String {
        let lengths = Dictionary(items.compactMap { item in item.lengthSeconds.map { (item.videoId, $0) } }, uniquingKeysWith: { first, _ in first })
        let profile = Profiles.currentId
        let made = try await create(named: name, about: about, cover: cover, videos: items.map(\.summary), lengths: lengths)
        keep(made.id, to: profile)
        inviteOnOpen = made.id
        return made.id
    }

    /// Adds a video (shown at once; taken back if iCloud refuses).
    func add(_ video: VideoSummary, length: Int?, to id: String) {
        guard var list = list(id), list.canEdit, !list.items.contains(where: { $0.videoId == video.id }) else { return }
        let item = SharedPlaylist.Item(videoId: video.id, title: video.title, author: video.author, channelId: video.channelId,
                                       lengthSeconds: length ?? video.duration.flatMap(parseDuration), addedAt: .now)
        list.items.insert(item, at: 0)
        replace(list)
        let record = Self.record(for: item, in: list.zoneID)
        change(list) { database in
            let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys, atomically: false)
            for case .failure(let error) in result.saveResults.values { throw error }
        } undo: { $0.items.removeAll { $0.videoId == item.videoId } }
    }

    func remove(_ videoId: String, from id: String) {
        guard var list = list(id), list.canEdit, let removed = list.items.first(where: { $0.videoId == videoId }) else { return }
        list.items.removeAll { $0.videoId == videoId }
        replace(list)
        let recordID = Self.itemID(videoId, in: list.zoneID)
        change(list) { database in
            let result = try await database.modifyRecords(saving: [], deleting: [recordID], savePolicy: .allKeys, atomically: false)
            for case .failure(let error) in result.deleteResults.values {
                // Already removed by someone else: that's what was wanted.
                if (error as? CKError)?.code != .unknownItem { throw error }
            }
        } undo: { list in
            if !list.items.contains(where: { $0.videoId == videoId }) {
                list.items.append(removed)
                list.items.sort { $0.addedAt > $1.addedAt }
            }
        }
    }

    func rename(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var list = list(id), list.canEdit, !name.isEmpty, name != list.name else { return }
        let old = list.name
        list.name = name
        replace(list)
        let zoneID = list.zoneID
        change(list) { database in
            let root = try await database.record(for: CKRecord.ID(recordName: Self.playlistRecordName, zoneID: zoneID))
            root["name"] = name
            let result = try await database.modifyRecords(saving: [root], deleting: [], savePolicy: .changedKeys, atomically: false)
            for case .failure(let error) in result.saveResults.values { throw error }
        } undo: { if $0.name == name { $0.name = old } }
    }

    /// A new description for everyone on it (nil: none). Shown at once; taken back if iCloud refuses.
    func setAbout(_ id: String, to text: String?) {
        let about = Self.about(text)
        guard var list = list(id), list.canEdit, about != list.about else { return }
        let old = list.about
        list.about = about
        replace(list)
        let zoneID = list.zoneID
        change(list) { database in
            let root = try await database.record(for: CKRecord.ID(recordName: Self.playlistRecordName, zoneID: zoneID))
            root["about"] = about
            let result = try await database.modifyRecords(saving: [root], deleting: [], savePolicy: .changedKeys, atomically: false)
            for case .failure(let error) in result.saveResults.values { throw error }
        } undo: { if $0.about == about { $0.about = old } }
    }

    /// A picture for its cover, for everyone on it (nil: back to the one made from its videos).
    func setCover(_ id: String, to cover: Data?) {
        guard var list = list(id), list.canEdit, cover != list.cover else { return }
        let old = list.cover
        list.cover = cover
        replace(list)
        let zoneID = list.zoneID
        change(list) { database in
            let asset = Self.asset(cover)
            defer { Self.tidy(asset) }
            if cover != nil, asset == nil { throw CocoaError(.fileWriteUnknown) }
            let root = try await database.record(for: CKRecord.ID(recordName: Self.playlistRecordName, zoneID: zoneID))
            root["cover"] = asset
            let result = try await database.modifyRecords(saving: [root], deleting: [], savePolicy: .changedKeys, atomically: false)
            for case .failure(let error) in result.saveResults.values { throw error }
        } undo: { if $0.cover == cover { $0.cover = old } }
    }

    #if DEBUG
    /// For `--cloud-schema`: a shared playlist's records with every field filled, saved in a zone of their
    /// own and taken away again, so iCloud's development schema learns them all (the cover too).
    nonisolated static func teachSchema() async throws {
        let database = CKContainer(identifier: LibraryStore.cloudContainer).privateCloudDatabase
        let zoneID = CKRecordZone.ID(zoneName: zonePrefix + "schemacheck", ownerName: CKCurrentUserDefaultName)
        _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
        let root = CKRecord(recordType: RecordType.playlist, recordID: CKRecord.ID(recordName: playlistRecordName, zoneID: zoneID))
        root["name"] = "Schema"
        root["about"] = "Schema"
        let cover = asset(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        defer { tidy(cover) }
        root["cover"] = cover
        let item = record(for: SharedPlaylist.Item(videoId: "schemacheck", title: "Schema", author: "Schema", channelId: "UCschema",
                                                   lengthSeconds: 60, addedAt: .now), in: zoneID)
        // The share's own name and picture too (see `CloudSharing.dress`).
        let share = newShare(for: zoneID, title: "Schema")
        share[CKShare.SystemFieldKey.thumbnailImageData] = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let result = try await database.modifyRecords(saving: [root, item, share], deleting: [], savePolicy: .allKeys, atomically: true)
        for case .failure(let error) in result.saveResults.values { throw error }
        _ = try await database.modifyRecordZones(saving: [], deleting: [zoneID])
    }
    #endif

    /// Mine: deleted for everyone. Someone else's: I leave it, and it stays for the others.
    func deleteOrLeave(_ id: String) {
        guard isAvailable, let list = list(id) else { return }
        changeBegan()
        set(lists.filter { $0.id != id })
        #if !os(tvOS)
        LibraryIndex.forget(playlists: [id])
        #endif
        let database = database(for: list)
        Task {
            defer { changeEnded() }
            do {
                if list.isOwner {
                    _ = try await database.modifyRecordZones(saving: [], deleting: [list.zoneID])
                } else {
                    // Leaving is deleting my copy of the share (the zone and its videos are the owner's).
                    _ = try await database.deleteRecord(withID: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: list.zoneID))
                }
                setBelonging(list.zoneName, nil)
                problem = nil
                AppState.front?.announce(list.isOwner ? "Playlist Deleted" : "You Left the Playlist")
            } catch {
                AppState.front?.announce(list.isOwner ? "Couldn't Delete the Playlist" : "Couldn't Leave the Playlist", symbol: "exclamationmark.triangle.fill")
                Log.library.error("shared playlists: deleting failed: \(error.logged, privacy: .public)")
                problem = Self.words(for: error)
                // Still there after all: back in the list, and the truth read again.
                if self.list(id) == nil {
                    edits += 1
                    set(lists + [list])
                }
                await refresh(fresh: true)
            }
        }
    }

    /// Runs a change against iCloud. If it fails, that one change is taken back from the playlist as
    /// it is now (not the whole playlist put back as it was: other changes may have followed), the
    /// reason is said and kept for the page to show, and the truth is read again.
    private func change(_ list: SharedPlaylist, _ work: @escaping @Sendable (CKDatabase) async throws -> Void,
                        undo: @escaping @MainActor (inout SharedPlaylist) -> Void) {
        guard isAvailable else { return }
        changeBegan()
        let database = database(for: list)
        let id = list.id
        let before = latestChange[id]
        latestChange[id] = Task {
            await before?.value
            defer { changeEnded() }
            do {
                try await work(database)
                problem = nil
            } catch {
                Log.library.error("shared playlists: change failed: \(error.logged, privacy: .public)")
                // (Wherever they are by now: it was made from a video's menu as often as on the playlist's page.)
                AppState.front?.alert = .init(title: "“\(list.name)” Wasn't Changed", message: Self.words(for: error))
                if var now = self.list(id) {
                    undo(&now)
                    edits += 1
                    replace(now)
                }
                await refresh(fresh: true)
            }
        }
    }

    // MARK: Sharing and joining

    /// The playlist's share, for the system's sharing sheet (invite, change who can do what, stop
    /// sharing). An owner who stopped sharing gets a new one, so the playlist can be shared again.
    func share(for id: String) async throws -> CKShare {
        guard isAvailable, let list = list(id) else { throw CKError(.unknownItem) }
        let database = database(for: list)
        do {
            guard let share = try await database.record(for: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: list.zoneID)) as? CKShare
            else { throw CKError(.unknownItem) }
            return share
        } catch let error as CKError where error.code == .unknownItem && list.isOwner {
            let share = Self.newShare(for: list.zoneID, title: list.name)
            let result = try await database.modifyRecords(saving: [share], deleting: [], savePolicy: .allKeys, atomically: false)
            for case .failure(let error) in result.saveResults.values { throw error }
            return share
        }
    }

    var cloudContainer: CKContainer { container }

    /// Someone tapped an invitation: join, then show what's there. Returns the playlist's ID.
    @discardableResult
    func accept(_ metadata: CKShare.Metadata) async -> String? {
        guard isAvailable else { return nil }
        let profile = Profiles.currentId
        do {
            // The share's own ID names the zone it shares.
            let zoneID = metadata.share.recordID.zoneID
            func found() -> SharedPlaylist? { lists.first { $0.zoneName == zoneID.zoneName && $0.ownerName == zoneID.ownerName } }
            let wasHere = found() != nil
            _ = try await CKContainer(identifier: metadata.containerIdentifier).accept(metadata)
            // (Whose it is goes by its zone: known whether or not it can be read yet.)
            if !wasHere {
                setBelonging(zoneID.zoneName, profile)
            } else if let owner = belonging[zoneID.zoneName], owner != profile {
                // Joined before, in another profile, and opened again in this one: wanted in both.
                setBelonging(zoneID.zoneName, nil)
            }
            await changesSent()
            await refresh(fresh: true)
            if found() == nil {
                try? await Task.sleep(for: .seconds(2))
                await refresh(fresh: true)
            }
            if found() == nil { problem = "You joined the playlist, but it couldn't be opened yet. It shows in your library once iCloud answers." }
            return found()?.id
        } catch {
            Log.library.error("shared playlists: accepting failed: \(error.logged, privacy: .public)")
            problem = Self.words(for: error)
            return nil
        }
    }

    // MARK: Keeping

    /// Where the last-seen playlists are kept, to show at once and offline. (Apple TV keeps only
    /// caches; the developer check keeps its own, elsewhere.)
    nonisolated(unsafe) static var fileOverride: URL?
    /// The ones this device last knew, as saved: for a backup, read from any thread.
    nonisolated static func savedCopy() -> [SharedPlaylist] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([SharedPlaylist].self, from: $0) }?.map(\.checked) ?? []
    }

    nonisolated private static var file: URL {
        if let fileOverride { return fileOverride }
        #if os(tvOS)
        return URL.cachesDirectory.appending(path: "MeTube/shared-playlists.json")
        #else
        return URL.applicationSupportDirectory.appending(path: "MeTube/shared-playlists.json")
        #endif
    }

    private func replace(_ list: SharedPlaylist) {
        set(lists.map { $0.id == list.id ? list : $0 })
    }

    private func set(_ new: [SharedPlaylist]) {
        guard new != lists else { return }
        lists = new
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(new).write(to: Self.file, options: .atomic)
        PlayedLists.shared.followShared(new)
        // The playlist being played follows its changes (someone added a video while it plays).
        if let playing = PlayQueue.shared.list, playing.playlistId.hasPrefix(SharedPlaylist.idPrefix) {
            let now = list(playing.playlistId)
            PlayQueue.shared.follow(playlistId: playing.playlistId, name: now?.name ?? playing.name, videos: now?.videos ?? [])
        }
    }

    private static func words(for error: Error) -> String {
        guard let error = error as? CKError else { return "iCloud couldn't be reached. Try again in a moment." }
        switch error.code {
        case .notAuthenticated: return "Sign in to iCloud in Settings to use shared playlists."
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited: return "iCloud couldn't be reached. Try again in a moment."
        case .permissionFailure: return "You can watch this playlist but not change it."
        case .quotaExceeded: return "The playlist owner's iCloud storage is full."
        case .unknownItem, .zoneNotFound, .userDeletedZone: return "This playlist isn't shared with you any more."
        case .participantMayNeedVerification: return "Open the invitation link again to confirm it's you."
        default: return "iCloud couldn't save that. Try again in a moment."
        }
    }
}
