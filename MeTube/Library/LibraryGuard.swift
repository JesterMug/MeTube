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
        // (A library that's only for now, or has nothing in it yet, isn't worth a place: a week of those
        // would push out every good backup there is.)
        if case .temporary = LibraryStore.openProblem { return }
        do {
            let maintenance = await LibraryMaintenance.background()
            guard await maintenance.hasAnythingToKeep() else { return }
            let data = try await maintenance.makeBackup()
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
            Log.library.error("automatic backup not made: \(error.logged, privacy: .public)")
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
        /// Seen missing for the first time: sent once an import has worked since (see `pending`).
        var waiting = 0
        /// Playlists brought back because videos were added to them on one device while another
        /// deleted them (see `Orphans`).
        var broughtBack = 0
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
        do {
            _ = try await checkUp()
            UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: checkedKey)
        } catch {
            Log.sync.error("iCloud check-up didn't run: \(error.logged, privacy: .public)")
        }
    }

    /// What iCloud was found to lack, and when it was first seen missing: sent again only once an
    /// import that began after that has worked. That import brought in every change made anywhere
    /// before it, deletions included, so whatever is still here and still missing was never sent, not
    /// deleted on another device on its way here.
    private static let pendingKey = "libraryGuard.pending"

    private static var pending: [String: Double] {
        get { UserDefaults.standard.dictionary(forKey: pendingKey) as? [String: Double] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: pendingKey) }
    }

    /// Compares this device's library with iCloud's copy, and sends again what iCloud lacked both now
    /// and before an import that has worked since. What's newly missing waits for the next look.
    @MainActor static func checkUp() async throws -> CheckUp {
        guard LibraryStore.isSyncing, LibraryStore.hasCloudEntitlement else { return CheckUp() }
        let container = LibraryStore.shared
        await CloudSync.shared.waitUntilQuiet()
        let remote = try await remoteKeys()
        let found = missing(local: await localKeys(in: container), remote: remote)
        let imported = CloudSync.shared.lastImportBegan.timeIntervalSince1970
        let now = Date.now.timeIntervalSince1970
        var waiting: [String: Double] = [:]
        var wanted: [String: Set<String>] = [:]
        let before = pending
        for (type, keys) in found {
            for key in keys {
                let id = type + "|" + key
                if let seen = before[id], seen < imported {
                    wanted[type, default: []].insert(key)
                } else {
                    waiting[id] = before[id] ?? now
                }
            }
        }
        pending = waiting
        if !waiting.isEmpty { Log.sync.info("iCloud check-up: \(waiting.count, privacy: .public) records to look at again after the next import") }
        var report = await Task.detached(priority: .utility) { resend(wanted, in: container) }.value
        report.broughtBack = await bringBackOrphans(in: container, imported: imported, now: now, inCloud: remote["SealedPlaylist"] ?? [])
        if report.total > 0 {
            Log.sync.notice("iCloud check-up: sent again \(report.resent.map { "\($0.value) \($0.key)" }.sorted().joined(separator: ", "), privacy: .public)")
        } else if waiting.isEmpty {
            Log.sync.info("iCloud check-up: iCloud has everything")
        }
        report.waiting = waiting.count
        return report
    }

    /// Something was seen missing and an import has worked since: looked at again now, not tomorrow.
    @MainActor static func followUpIfWaiting() async {
        guard let oldest = pending.values.min(), oldest < CloudSync.shared.lastImportBegan.timeIntervalSince1970 else { return }
        _ = try? await checkUp()
    }

    /// Settings › Repair iCloud Sync: what's new from the other devices brought in, copies made one,
    /// whatever iCloud lacks sent again, and what KoTube knows passed both ways. Returns what was done,
    /// in words.
    @MainActor static func repair() async -> String {
        guard LibraryStore.isSyncing, LibraryStore.hasCloudEntitlement else { return CloudStatus.shared.summary }
        await CloudStatus.shared.checkAccount()
        if let problem = CloudStatus.shared.accountProblem { return problem }
        let profile = Profiles.currentId
        await NowWatching.shared.refresh()
        let maintenance = await LibraryMaintenance.background()
        await maintenance.mergeDuplicates()
        let report: CheckUp
        do {
            report = try await checkUp()
        } catch {
            return CloudStatus.failure(error)?.words ?? "Couldn't reach iCloud. Try again later."
        }
        await maintenance.syncSignals(profile: profile)
        await maintenance.syncNotes(profile: profile, ids: await maintenance.readableIds(profile: profile))
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: checkedKey)
        let broughtBack = report.broughtBack > 0
            ? " Brought back \(counted(report.broughtBack, "playlist")) that had videos added on one device while another deleted it." : ""
        guard report.total > 0 else {
            if !broughtBack.isEmpty { return "Everything on this device is in iCloud." + broughtBack }
            return report.waiting > 0 ? "Some of this device's library isn't in iCloud yet. It's sent once iCloud has brought in your other devices' latest changes."
                : "Everything on this device is in iCloud."
        }
        return "Sent to iCloud again: " + report.resent.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + "." + broughtBack
    }

    // MARK: Playlists deleted while videos were added

    /// Playlists whose videos are here without the playlist, first seen when: brought back only once an
    /// import that began after that has worked (as for `pending`), so a deletion still on its way
    /// (the playlist arrived deleted, its videos not yet) never brings one back.
    private static let orphansKey = "libraryGuard.orphans"

    /// `inCloud`: the playlists iCloud has ("profile/playlistId"). One of those isn't deleted, only not
    /// here yet (a new device, or its videos arrived first), so it's never made again.
    private static func bringBackOrphans(in container: ModelContainer, imported: Double, now: Double, inCloud: Set<String>) async -> Int {
        await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            let found = Orphans.find(in: context).subtracting(inCloud)
            let before = UserDefaults.standard.dictionary(forKey: orphansKey) as? [String: Double] ?? [:]
            var waiting: [String: Double] = [:]
            var due: Set<String> = []
            for key in found {
                if let seen = before[key], seen < imported { due.insert(key) } else { waiting[key] = before[key] ?? now }
            }
            UserDefaults.standard.set(waiting, forKey: orphansKey)
            guard !due.isEmpty else { return 0 }
            let count = Orphans.bringBack(due, names: Orphans.names(of: due, in: backups()), in: context)
            if count > 0 {
                context.saveOrLog()
                Log.sync.notice("brought back \(count, privacy: .public) playlists deleted on one device while videos were added on another")
            }
            return count
        }.value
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
                guard let key = key(ofType: kind.type, fields: kind.fields, value: { field in
                    (record.encryptedValues["CD_" + field] as? String) ?? (record["CD_" + field] as? String)
                }) else {
                    keys[unreadable + kind.type, default: []].insert("")
                    continue
                }
                keys[kind.type, default: []].insert(key)
            }
            token = page.changeToken
            more = page.moreComing
        }
        return keys
    }

    /// A record's key, from its fields as iCloud has them. Nil when its own fields can't be read (only its
    /// profile, or nothing): iCloud has it, but which it is can't be told, and nothing of that kind is sent
    /// again (see `unreadable`). A profile's own field is its ID, which is empty for the main one and never
    /// encrypted: always readable.
    static func key(ofType type: String, fields: [String], value: (String) -> String?) -> String? {
        let parts = fields.map { value($0) ?? "" }
        let own = zip(fields, parts).filter { field, _ in
            switch type {
            case "SealedProfile": false
            case "SealedGroupMember": field == "groupId"
            default: field != "profileId"
            }
        }
        if !own.isEmpty, own.allSatisfy({ $0.1.isEmpty }) { return nil }
        return parts.joined(separator: "/")
    }

    /// Marks, in the remote keys, a kind with records whose keys couldn't be read.
    private static let unreadable = "?"

    /// This device's keys iCloud doesn't have, by type. A kind iCloud has records of that couldn't be
    /// read (its encryption keys changed, say) is left alone: everything of it would look missing, and
    /// all of it would be sent again for nothing.
    private static func missing(local: [String: Set<String>], remote: [String: Set<String>]) -> [String: Set<String>] {
        var found: [String: Set<String>] = [:]
        for kind in kinds {
            if remote[unreadable + kind.type] != nil {
                Log.sync.notice("iCloud check-up: \(kind.noun, privacy: .public) in iCloud couldn't be read; left alone")
                continue
            }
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

/// One device deletes a playlist while another adds videos to it: iCloud brings in the deletion and
/// keeps the videos added elsewhere, which then belong to no playlist and can't be seen. Rather than
/// lose them without a word, the playlist is brought back with them, saying why.
enum Orphans {
    static let broughtBackNote = "Brought back because videos were added to it on another device while it was being deleted."

    /// "profile/playlistId" of each playlist that has videos here but no playlist. Watch Later and
    /// Liked always exist, so they're never missing, and a profile that's gone takes its videos with it.
    static func find(in context: ModelContext) -> Set<String> {
        var lists = FetchDescriptor<Playlist>()
        lists.propertiesToFetch = [\.profileId, \.playlistId]
        let have = Set(((try? context.fetch(lists)) ?? []).map { $0.profileId + "/" + $0.playlistId })
        let profiles = Set(((try? context.fetch(FetchDescriptor<Profile>())) ?? []).map(\.profileId)).union([Profiles.mainId])
        var items = FetchDescriptor<PlaylistItem>()
        items.propertiesToFetch = [\.profileId, \.playlistId]
        var found: Set<String> = []
        for item in (try? context.fetch(items)) ?? [] {
            let key = item.profileId + "/" + item.playlistId
            guard !item.playlistId.isEmpty, item.playlistId != Playlist.watchLaterId, item.playlistId != Playlist.likedId,
                  profiles.contains(item.profileId), !have.contains(key) else { continue }
            found.insert(key)
        }
        return found
    }

    /// The names the playlists had, from the newest automatic backup that has each.
    static func names(of keys: Set<String>, in backups: [URL]) -> [String: String] {
        struct Listed: Decodable { let playlistId: String; let profileId: String; let name: String }
        struct Library: Decodable { let playlists: [Listed]? }
        struct File: Decodable { let library: Library }
        var names: [String: String] = [:]
        for backup in backups where names.count < keys.count {
            guard let data = try? LibraryGuard.contents(of: backup), let file = try? JSONDecoder().decode(File.self, from: data) else { continue }
            for list in file.library.playlists ?? [] {
                let key = list.profileId + "/" + list.playlistId
                if keys.contains(key), names[key] == nil, !list.name.isEmpty { names[key] = list.name }
            }
        }
        return names
    }

    /// Makes the playlists again (the caller saves). Returns how many.
    static func bringBack(_ keys: Set<String>, names: [String: String], in context: ModelContext) -> Int {
        var made = 0
        for key in keys.sorted() {
            guard let slash = key.firstIndex(of: "/") else { continue }
            let profile = String(key[..<slash]), id = String(key[key.index(after: slash)...])
            let exists = ((try? context.fetchCount(FetchDescriptor<Playlist>(predicate: #Predicate { $0.playlistId == id && $0.profileId == profile }))) ?? 0) > 0
            guard !exists else { continue }
            let items = (try? context.fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == id && $0.profileId == profile }))) ?? []
            guard !items.isEmpty else { continue }
            let name = names[key] ?? (id.hasPrefix("takeout:") ? String(id.dropFirst("takeout:".count))
                                      : id == Playlist.musicLibraryId ? "Music Library" : "Recovered Playlist")
            let earliest = items.map(\.addedAt).min() ?? .now
            let list = Playlist(playlistId: id, name: name, details: broughtBackNote, createdAt: earliest)
            list.profileId = profile
            // (The oldest possible: should the real one turn up after all, its name and description win.)
            list.updatedAt = .distantPast
            context.insert(list)
            made += 1
        }
        return made
    }
}
