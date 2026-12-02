import CloudKit
import Foundation
import SwiftData

/// Two safety nets under the library, so nothing in it can quietly go missing.
///
/// **Automatic backups** (iPhone, iPad, Mac): once a day, the whole library as a backup file on this
/// device, the last seven kept. Settings › Import and Backup restores one, merged into what's there.
///
/// **iCloud check-up**: iCloud's syncing sends a record only when it changes here, and never checks
/// that iCloud really has it. A record saved while iCloud wasn't connected, or before a field it uses
/// had reached iCloud, could stay on one device only: a freshly installed app elsewhere never sees
/// it. Once a day, with iCloud's imports finished, what this device holds is compared with what iCloud
/// holds, and anything iCloud lacks is sent again. Something deleted on another device whose deletion
/// hasn't reached this one yet must not come back: the comparison runs only once imports have gone
/// quiet, and what's missing is checked again after they've gone quiet a second time.
enum LibraryGuard {
    // MARK: Automatic backups

    static let keptBackups = 7
    private static let backedUpKey = "libraryGuard.backedUp"

    static var folder: URL { URL.applicationSupportDirectory.appending(path: "MeTube/Backups", directoryHint: .isDirectory) }

    /// The automatic backups, newest first.
    static func backups() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "lzfse" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// When an automatic backup was made, from its name.
    static func date(of backup: URL) -> Date? {
        let stem = backup.deletingPathExtension().deletingPathExtension().lastPathComponent.replacingOccurrences(of: "Library ", with: "")
        return try? Date(stem, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false).timeSeparator(.omitted))
    }

    /// One a day, made on the background worker and written off the main thread.
    static func backUpIfDue(now: Date = .now) async {
        #if !os(tvOS)
        let last = UserDefaults.standard.double(forKey: backedUpKey)
        guard now.timeIntervalSince1970 - last > 20 * 3600 else { return }
        do {
            let data = try await LibraryMaintenance.background().makeBackup()
            try await Task.detached(priority: .utility) {
                let packed = try (data as NSData).compressed(using: .lzfse) as Data
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = "Library " + now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false).timeSeparator(.omitted))
                try packed.write(to: folder.appending(path: name + ".json.lzfse"), options: .atomic)
                for old in backups().dropFirst(keptBackups) { try? FileManager.default.removeItem(at: old) }
            }.value
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: backedUpKey)
            Log.library.info("automatic backup made")
        } catch {
            Log.library.error("automatic backup not made: \(String(describing: error), privacy: .public)")
        }
        #endif
    }

    /// An automatic backup's contents, as a backup file has them.
    static func contents(of backup: URL) throws -> Data {
        try (Data(contentsOf: backup) as NSData).decompressed(using: .lzfse) as Data
    }

    // MARK: iCloud check-up

    struct CheckUp: Sendable, Equatable {
        /// What iCloud lacked and was sent again, by kind ("channels", "playlists"…).
        var resent: [String: Int] = [:]
        var total: Int { resent.values.reduce(0, +) }
    }

    /// One kind of record: its type in iCloud and the fields that say which it is.
    private struct Kind: Sendable {
        let noun: String
        let type: String
        let fields: [String]
    }

    /// The library's records iCloud must have (the watch log and notes are many, and each device's own
    /// sittings are counted again from History if they're ever missing).
    private static let kinds = [
        Kind(noun: "channels", type: "SealedSubscription", fields: ["profileId", "channelId"]),
        Kind(noun: "playlists", type: "SealedPlaylist", fields: ["profileId", "playlistId"]),
        Kind(noun: "playlist videos", type: "SealedPlaylistItem", fields: ["profileId", "playlistId", "videoId"]),
        Kind(noun: "videos in History", type: "SealedWatchRecord", fields: ["profileId", "videoId"]),
        Kind(noun: "groups", type: "SealedChannelGroup", fields: ["groupId"]),
        Kind(noun: "group channels", type: "SealedGroupMember", fields: ["profileId", "groupId", "channelId"]),
        Kind(noun: "channel settings", type: "SealedChannelSettings", fields: ["profileId", "channelId"]),
        Kind(noun: "profiles", type: "SealedProfile", fields: ["profileId"]),
    ]

    private static let checkedKey = "libraryGuard.checked"

    /// Once a day, once iCloud's imports have gone quiet.
    @MainActor static func checkIfDue() async {
        guard LibraryStore.isSyncing, LibraryStore.hasCloudEntitlement else { return }
        let last = UserDefaults.standard.double(forKey: checkedKey)
        guard Date.now.timeIntervalSince1970 - last > 20 * 3600 else { return }
        if (try? await checkUp()) != nil { UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: checkedKey) }
    }

    /// Compares this device's library with iCloud's copy and sends again what iCloud lacks.
    @MainActor static func checkUp() async throws -> CheckUp {
        guard LibraryStore.isSyncing, LibraryStore.hasCloudEntitlement else { return CheckUp() }
        let container = LibraryStore.shared
        await CloudSync.shared.waitUntilQuiet()
        let first = missing(local: await localKeys(in: container), remote: try await remoteKeys())
        guard !first.isEmpty else {
            Log.sync.info("iCloud check-up: iCloud has everything")
            return CheckUp()
        }
        // Missing both times, with imports quiet in between: not a deletion on its way here.
        try? await Task.sleep(for: .seconds(10))
        await CloudSync.shared.waitUntilQuiet()
        let second = missing(local: await localKeys(in: container), remote: try await remoteKeys())
        var wanted: [String: Set<String>] = [:]
        for kind in kinds {
            let keys = (first[kind.type] ?? []).intersection(second[kind.type] ?? [])
            if !keys.isEmpty { wanted[kind.type] = keys }
        }
        let report = await Task.detached(priority: .utility) { resend(wanted, in: container) }.value
        if report.total > 0 {
            Log.sync.notice("iCloud check-up: sent again \(report.resent.map { "\($0.value) \($0.key)" }.sorted().joined(separator: ", "), privacy: .public)")
        } else {
            Log.sync.info("iCloud check-up: iCloud has everything")
        }
        return report
    }

    /// Settings › Repair iCloud Sync: what's new from the other devices brought in, copies made one,
    /// whatever iCloud lacks sent again, and what KoTube knows passed both ways. Returns what was done,
    /// in words.
    @MainActor static func repair() async -> String {
        guard LibraryStore.isSyncing, LibraryStore.hasCloudEntitlement else { return "iCloud isn't on for KoTube on this device." }
        let profile = Profiles.currentId
        await NowWatching.shared.refresh()
        let maintenance = await LibraryMaintenance.background()
        await maintenance.mergeDuplicates()
        let report: CheckUp
        do {
            report = try await checkUp()
        } catch {
            return "Couldn't reach iCloud. Try again later."
        }
        await maintenance.syncSignals(profile: profile)
        await maintenance.syncNotes(profile: profile, ids: await maintenance.readableIds(profile: profile))
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: checkedKey)
        guard report.total > 0 else { return "Everything on this device is in iCloud." }
        return "Sent to iCloud again: " + report.resent.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + "."
    }

    /// Every record's key in iCloud's copy of the library, by type.
    private static func remoteKeys() async throws -> [String: Set<String>] {
        let database = CKContainer(identifier: LibraryStore.cloudContainer).privateCloudDatabase
        let zone = CKRecordZone.ID(zoneName: "com.apple.coredata.cloudkit.zone", ownerName: CKCurrentUserDefaultName)
        let wanted = Set(kinds.map { "CD_" + $0.type })
        let fields = Array(Set(kinds.flatMap(\.fields)).map { "CD_" + $0 })
        var keys: [String: Set<String>] = [:]
        var token: CKServerChangeToken?, more = true
        while more {
            let page = try await database.recordZoneChanges(inZoneWith: zone, since: token, desiredKeys: fields, resultsLimit: nil)
            for (_, result) in page.modificationResultsByID {
                guard let record = try? result.get().record, wanted.contains(record.recordType),
                      let kind = kinds.first(where: { "CD_" + $0.type == record.recordType }) else { continue }
                let parts = kind.fields.map { field in
                    (record.encryptedValues["CD_" + field] as? String) ?? (record["CD_" + field] as? String) ?? ""
                }
                keys[kind.type, default: []].insert(parts.joined(separator: "/"))
            }
            token = page.changeToken
            more = page.moreComing
        }
        return keys
    }

    /// This device's keys iCloud doesn't have, by type.
    private static func missing(local: [String: Set<String>], remote: [String: Set<String>]) -> [String: Set<String>] {
        var found: [String: Set<String>] = [:]
        for kind in kinds {
            let gone = (local[kind.type] ?? []).subtracting(remote[kind.type] ?? [])
            if !gone.isEmpty { found[kind.type] = gone }
        }
        return found
    }

    /// This device's keys, the way iCloud's records read them, by type. Off the main thread.
    private static func localKeys(in container: ModelContainer) async -> [String: Set<String>] {
        await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            var keys: [String: Set<String>] = [:]
            for kind in kinds { keys[kind.type] = Set(records(kind, in: context).map(\.key)) }
            return keys
        }.value
    }

    /// The records of a kind with their keys.
    private static func records(_ kind: Kind, in context: ModelContext) -> [(key: String, copy: any LibraryCopy)] {
        func all<M: LibraryCopy>(_ type: M.Type, _ key: (M) -> String) -> [(key: String, copy: any LibraryCopy)] {
            ((try? context.fetch(FetchDescriptor<M>())) ?? []).map { (key($0), $0 as any LibraryCopy) }
        }
        switch kind.type {
        case "SealedSubscription": return all(Subscription.self) { $0.profileId + "/" + $0.channelId }
        case "SealedPlaylist": return all(Playlist.self) { $0.profileId + "/" + $0.playlistId }
        case "SealedPlaylistItem": return all(PlaylistItem.self) { $0.profileId + "/" + $0.playlistId + "/" + $0.videoId }
        case "SealedWatchRecord": return all(WatchRecord.self) { $0.profileId + "/" + $0.videoId }
        case "SealedChannelGroup": return all(ChannelGroup.self) { $0.groupId }
        case "SealedGroupMember": return all(GroupMember.self) { $0.profileId + "/" + $0.groupId + "/" + $0.channelId }
        case "SealedChannelSettings": return all(ChannelSettings.self) { $0.profileId + "/" + $0.channelId }
        case "SealedProfile": return all(Profile.self) { $0.profileId }
        default: return []
        }
    }

    /// Changed so iCloud's syncing sends it: its copy's own ID made anew (nothing else reads it but the
    /// folding of copies, and a record iCloud lacks has no copy elsewhere to be folded with).
    private static func resend(_ wanted: [String: Set<String>], in container: ModelContainer) -> CheckUp {
        let context = ModelContext(container)
        var report = CheckUp()
        for kind in kinds {
            guard let keys = wanted[kind.type] else { continue }
            var done = Set<String>()
            for (key, copy) in records(kind, in: context) where keys.contains(key) && done.insert(key).inserted {
                copy.renewCopyId()
            }
            if !done.isEmpty { report.resent[kind.noun] = done.count }
        }
        if report.total > 0 { context.saveOrLog() }
        return report
    }
}
