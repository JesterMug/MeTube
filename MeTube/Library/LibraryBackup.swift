import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// A backup of the whole library, for safekeeping: every profile's subscriptions, history, playlists,
/// groups, channel settings, watch time and Recap captions, the profiles themselves, what KoTube has
/// learned (`Learned`), and KoTube's settings. (Not the downloaded videos.) One JSON file; restoring merges it into the library (nothing is duplicated, and what's
/// already there is kept, or updated where the backup is newer).
///
/// Complete by construction: every model in `LibraryStore.models` is `Backupable` (or the app doesn't
/// build), and `LibraryBackup.coverageProblems` checks each backup record has every stored property
/// of its model (checked at launch in debug builds). Settings are included by key prefix, so new ones
/// under an existing prefix come along without changes here.
///
/// Compatibility: fields added later must be optional in the records (older backups lack them), and
/// sections and fields this version doesn't know are skipped. `version` changes only if the format
/// changes in a way older versions can't read.
struct LibraryBackup: Sendable {
    static let format = "dev.metube.library-backup"
    static let version = 1

    var createdAt: Date
    var appVersion: String
    var sections: [any BackupSection]
    var preferences: [String: Preference]
    /// (Absent from backups made before it was kept.)
    var learned: Learned?

    /// What's kept beside the library rather than in it.
    struct Learned: Codable, Sendable {
        /// What each video was found to be (`VideoNotes`, packed).
        var notes: Data?
        /// By profile: what was said outright and the small signs; picks left unopened; what the last import from YouTube held.
        var signals: [String: TasteSignals.Store] = [:]
        var passedOver: [String: [String: TastePassedOver.Seen]] = [:]
        #if !os(tvOS)
        var takeout: [String: TakeoutImporter.Snapshot] = [:]
        #endif
        /// Names its music mixes have had.
        var mixNames: [String: [String]]?
        /// Songs taken out of mixes by hand, with when.
        var mixRemoved: [String: [String: Date]]?
        /// What Private Cloud Compute made of videos and how subjects relate (`CloudChecks`, packed).
        var checks: Data?
        /// Shared playlists, as this device last knew them: brought back as your own playlist only if one is
        /// gone from your iCloud account by the time the backup is restored (see `restoreShared`).
        var sharedPlaylists: [SharedPlaylist]?

        static func current(profiles: [String]) -> Learned {
            var learned = Learned(notes: VideoNotes.packed())
            learned.checks = CloudChecks.packed()
            let shared = SharedPlaylists.savedCopy()
            if !shared.isEmpty { learned.sharedPlaylists = shared }
            for profile in profiles {
                let signals = TasteSignals.load(profile)
                if !signals.isEmpty { learned.signals[profile] = signals }
                let passed = TastePassedOver.everything(profile)
                if !passed.isEmpty { learned.passedOver[profile] = passed }
                #if !os(tvOS)
                if let snapshot = TakeoutImporter.Snapshot.load(profile: profile) { learned.takeout[profile] = snapshot }
                #endif
                let names = MixNames.used(profile)
                if !names.isEmpty { learned.mixNames = (learned.mixNames ?? [:]).merging([profile: names]) { $1 } }
                let removed = MusicMixModel.removed(profile)
                if !removed.isEmpty { learned.mixRemoved = (learned.mixRemoved ?? [:]).merging([profile: removed]) { $1 } }
            }
            return learned
        }

        /// Added to what's known here. What was erased here since stays erased; an erasure in the
        /// backup's own past erases nothing here.
        func restore() {
            for (profile, theirs) in signals {
                var theirs = theirs
                theirs.erased = nil
                _ = TasteSignals.merge(theirs, profile: profile)
            }
            let profiles = Set(signals.keys).union([Profiles.mainId, Profiles.currentId])
            let erased = profiles.compactMap { TasteSignals.load($0).erased }.max()
            if let notes { VideoNotes.learn(packed: notes, since: erased) }
            if let theirs = checks.flatMap(CloudChecks.unpack) { CloudChecks.learn(theirs, since: erased) }
            for (profile, passed) in passedOver { TastePassedOver.restore(passed, profile: profile, since: TasteSignals.load(profile).erased) }
            #if !os(tvOS)
            for (profile, snapshot) in takeout where TakeoutImporter.Snapshot.load(profile: profile).map({ $0.importedAt < snapshot.importedAt }) ?? true {
                snapshot.save(profile: profile)
            }
            #endif
            for (profile, names) in mixNames ?? [:] { MixNames.restore(names, profile) }
            for (profile, removed) in mixRemoved ?? [:] { MusicMixModel.restoreRemoved(removed, profile: profile) }
        }
    }

    /// "KoTube Backup 2026-11-26.json"
    static var fileName: String {
        "KoTube Backup \(Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())).json"
    }

    struct Result: Sendable {
        var added: [(noun: BackupNoun, count: Int)] = []
        var updated = 0
        var restoredSettings = false
        /// Shared playlists not here, that iCloud couldn't be asked about.
        var sharedLeftOut = 0

        var summary: String {
            let listed = added.filter { $0.count > 0 }.map { counted($0.count, $0.noun.one, $0.noun.many) }
            var lines = [listed.isEmpty ? "Everything in the backup was already in your library."
                                        : "Added \(listed.formatted(.list(type: .and)))."]
            if updated > 0 { lines.append("Brought \(counted(updated, "item")) up to date from the backup.") }
            if restoredSettings { lines.append("Settings were restored too.") }
            if sharedLeftOut > 0 {
                lines.append("\(counted(sharedLeftOut, "shared playlist")) couldn't be checked with iCloud. Restore again when you're online to bring back any that are gone.")
            }
            return lines.joined(separator: "\n\n")
        }
    }

    enum BackupError: LocalizedError {
        case notABackup, newerVersion, tooLarge
        var errorDescription: String? {
            switch self {
            case .notABackup: "That file isn't a KoTube backup."
            case .newerVersion: "That backup was made by a newer version of KoTube. Update KoTube to restore it."
            case .tooLarge: "That file is too large to be a KoTube backup."
            }
        }
    }

    /// Backups are a few megabytes; anything far beyond that isn't one.
    static let maximumSize = 512 * 1024 * 1024

    // MARK: Settings

    /// A setting's value, as stored in UserDefaults.
    enum Preference: Codable, Sendable, Equatable {
        case bool(Bool), int(Int), double(Double), string(String), strings([String])

        init?(_ value: Any) {
            switch value {
            case let number as NSNumber:
                if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .bool(number.boolValue) }
                else if CFNumberIsFloatType(number) { self = .double(number.doubleValue) }
                else { self = .int(number.intValue) }
            case let text as String: self = .string(text)
            case let list as [String]: self = .strings(list)
            default: return nil
            }
        }

        var value: Any {
            switch self {
            case .bool(let value): value
            case .int(let value): value
            case .double(let value): value
            case .string(let value): value
            case .strings(let value): value
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Bool.self) { self = .bool(value) }
            else if let value = try? container.decode(Int.self) { self = .int(value) }
            else if let value = try? container.decode(Double.self) { self = .double(value) }
            else if let value = try? container.decode(String.self) { self = .string(value) }
            else { self = .strings(try container.decode([String].self)) }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .bool(let value): try container.encode(value)
            case .int(let value): try container.encode(value)
            case .double(let value): try container.encode(value)
            case .string(let value): try container.encode(value)
            case .strings(let value): try container.encode(value)
            }
        }
    }

    /// The settings backed up: everything under these prefixes (each a group of KoTube's settings),
    /// except what belongs to one device.
    private static let settingPrefixes = ["playback.", "content.", "display.", "sponsorBlock.", "notify.", "feed.hideWatched",
                                          "intelligence.", "personalisation.", "watchLog.enabled", "recap.", "autoplay", "downloads.", "data.saver",
                                          "network.", "home.continueStill", "home.topPicks", "home.continueWatching", "home.continueListening", "pickForMe.", "search.recent"]
    private static let devicePrefixes = ["playback.volume", "downloads.activityBatch", "recap.window.", "pickForMe.moodWords", "notify.watching.", "notify.thisDevice"]

    static func isBackedUpSetting(_ key: String) -> Bool {
        !devicePrefixes.contains { key.hasPrefix($0) } && settingPrefixes.contains { key.hasPrefix($0) }
    }

    static func currentPreferences(_ defaults: UserDefaults = .standard) -> [String: Preference] {
        defaults.dictionaryRepresentation().reduce(into: [:]) { result, entry in
            if isBackedUpSetting(entry.key), let value = Preference(entry.value) { result[entry.key] = value }
        }
    }

    /// Applies the backup's settings (only KoTube's own: a file can't set anything else).
    @MainActor
    static func apply(_ preferences: [String: Preference], to defaults: UserDefaults = .standard) {
        for (key, preference) in preferences where isBackedUpSetting(key) {
            defaults.set(preference.value, forKey: key)
        }
        guard defaults == .standard else { return }
        // Those held in memory.
        EncryptedDNS.shared.provider = defaults.string(forKey: EncryptedDNS.providerKey).flatMap(EncryptedDNS.Provider.init) ?? .off
        PlayQueue.shared.autoplay = defaults.object(forKey: "autoplay") as? Bool ?? true
        RecentSearches.shared.profileChanged()
        HomeRows.shared.reload()
        #if !os(tvOS)
        DownloadManager.shared.autoTidy = defaults.bool(forKey: "downloads.autoTidy")
        // (Allowed on the device it was made on; here it has to be asked for.)
        if AppleMusicLibrary.isEnabled {
            Task {
                if await AppleMusicLibrary.requestAccess() { await AppleMusicLibrary.refresh(Profiles.currentId) } else { defaults.set(false, forKey: AppleMusicLibrary.enabledKey) }
            }
        }
        #endif
    }

    // MARK: Coverage

    /// Stored properties a model has that its backup record leaves out (or the reverse). Empty when
    /// every model is fully backed up.
    static func coverageProblems() -> [String] {
        LibraryStore.models.flatMap { $0.coverageProblems() }
    }
}

// MARK: File format

extension LibraryBackup: Codable {
    private enum CodingKeys: String, CodingKey {
        case format, version, createdAt, appVersion, library, preferences, learned
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard (try? container.decode(String.self, forKey: .format)) == Self.format else { throw BackupError.notABackup }
        guard try container.decode(Int.self, forKey: .version) <= Self.version else { throw BackupError.newerVersion }
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        appVersion = try container.decodeIfPresent(String.self, forKey: .appVersion) ?? ""
        let library = try container.nestedContainer(keyedBy: BackupKey.self, forKey: .library)
        sections = try LibraryStore.models.compactMap { try $0.decodeSection(from: library) }
        preferences = try container.decodeIfPresent([String: Preference].self, forKey: .preferences) ?? [:]
        // (One from a newer version that can't be made sense of isn't a reason to refuse the rest.)
        learned = try? container.decodeIfPresent(Learned.self, forKey: .learned)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.format, forKey: .format)
        try container.encode(Self.version, forKey: .version)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(appVersion, forKey: .appVersion)
        var library = container.nestedContainer(keyedBy: BackupKey.self, forKey: .library)
        for section in sections { try section.encode(into: &library) }
        try container.encode(preferences, forKey: .preferences)
        try container.encodeIfPresent(learned, forKey: .learned)
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(text(of: date))
        }
        return encoder
    }

    /// "2026-11-26T09:41:07.123Z": to the millisecond, the same for a date read back from it. (Formatted
    /// with fractional seconds, a date read back could sit a hair under its millisecond and be written a
    /// millisecond earlier the next time, each backup moving it on.)
    static func text(of date: Date) -> String {
        let milliseconds = (date.timeIntervalSince1970 * 1000 + 0.001).rounded(.down)
        let seconds = (milliseconds / 1000).rounded(.down)
        let fraction = Int(milliseconds - seconds * 1000)
        let whole = Date(timeIntervalSince1970: seconds).formatted(Date.ISO8601FormatStyle())
        guard whole.hasSuffix("Z") else { return date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        return whole.dropLast() + "." + String(format: "%03d", fraction) + "Z"
    }

    /// A date read from a backup, on its millisecond exactly.
    static func onTheMillisecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    /// Later by a millisecond or more: backups keep dates to the millisecond, so what's less is the same moment.
    static func isLater(_ date: Date, than other: Date) -> Bool { date.timeIntervalSince(other) >= 0.001 }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return onTheMillisecond(date) }
            if let date = try? Date(text, strategy: .iso8601) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(text)")
        }
        return decoder
    }
}

/// "subscription" / "subscriptions".
struct BackupNoun: Sendable {
    let one: String
    let many: String
    init(_ one: String, _ many: String? = nil) {
        self.one = one
        self.many = many ?? one + "s"
    }
}

/// A section or setting name in the file.
struct BackupKey: CodingKey {
    let stringValue: String
    init(_ name: String) { stringValue = name }
    init?(stringValue: String) { self.stringValue = stringValue }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

// MARK: Models

/// A model the library stores, and how it's backed up.
protocol Backupable: PersistentModel {
    associatedtype Backup: BackupRecord
    /// The section's name in the file. Never changes once released.
    static var backupName: String { get }
    /// What restoring reports adding ("3 subscriptions"; nil: not worth listing).
    static var backupNoun: BackupNoun? { get }
    var backup: Backup { get }
    static func make(from backup: Backup) -> Self
    /// What makes two copies the same thing (matching `LibraryStore.mergeDuplicates`).
    static func key(of backup: Backup) -> String
    /// Brings this copy up to date from the backup's; true if anything changed.
    func merge(_ backup: Backup) -> Bool
}

/// A model's backed-up copy. `Fields` lists its coding keys, so coverage can be checked.
protocol BackupRecord: Codable, Sendable {
    associatedtype Fields: CodingKey, CaseIterable
    /// The record as it can be kept, or nil where it can't be: a backup can be made by anyone (see `Incoming`).
    func checked() -> Self?
}

extension BackupRecord {
    func checked() -> Self? { self }
}

/// One model's records in a backup.
protocol BackupSection: Sendable {
    var count: Int { get }
    func encode(into container: inout KeyedEncodingContainer<BackupKey>) throws
    /// Merges the records into the library; returns (added, updated).
    func restore(into context: ModelContext) throws -> (added: Int, updated: Int)
    var noun: BackupNoun? { get }
}

struct BackupRecords<Model: Backupable>: BackupSection {
    let records: [Model.Backup]

    var count: Int { records.count }
    var noun: BackupNoun? { Model.backupNoun }

    func encode(into container: inout KeyedEncodingContainer<BackupKey>) throws {
        try container.encode(records, forKey: BackupKey(Model.backupName))
    }

    func restore(into context: ModelContext) throws -> (added: Int, updated: Int) {
        var existing: [String: Model] = [:]
        for model in try context.fetch(FetchDescriptor<Model>()) {
            existing[Model.key(of: model.backup)] = existing[Model.key(of: model.backup)] ?? model
        }
        var added = 0, updated = 0
        for record in records {
            let key = Model.key(of: record)
            if let model = existing[key] {
                if model.merge(record) { updated += 1 }
            } else {
                let model = Model.make(from: record)
                context.insert(model)
                existing[key] = model
                added += 1
            }
        }
        return (added, updated)
    }
}

extension Backupable {
    static var backupNoun: BackupNoun? { nil }

    static func section(in context: ModelContext) throws -> any BackupSection {
        BackupRecords<Self>(records: try context.fetch(FetchDescriptor<Self>()).map(\.backup))
    }

    static func decodeSection(from container: KeyedDecodingContainer<BackupKey>) throws -> (any BackupSection)? {
        try container.decodeIfPresent([Backup].self, forKey: BackupKey(backupName)).map { BackupRecords<Self>(records: $0.compactMap { $0.checked() }) }
    }

    static func coverageProblems() -> [String] {
        guard let entity = Schema([Self.self as any PersistentModel.Type]).entities.first else { return ["\(Self.self): not in the schema"] }
        // (Each copy's own ID isn't backed up: a restored record is a new copy.)
        let stored = Set(entity.attributes.map(\.name)).subtracting(["copyId"])
        let backedUp = Set(Backup.Fields.allCases.map(\.stringValue))
        return stored.subtracting(backedUp).sorted().map { "\(Self.self).\($0) isn't backed up" }
            + backedUp.subtracting(stored).sorted().map { "\(Self.self) backup has \($0), which the model doesn't" }
    }
}

extension Subscription: Backupable {
    struct Backup: BackupRecord {
        var channelId: String, name: String, avatarURL: String?, subscribedAt: Date, profileId: String
        var origin: String?  // absent from backups made before it was recorded
        enum CodingKeys: String, CodingKey, CaseIterable { case channelId, name, avatarURL, subscribedAt, profileId, origin }
        typealias Fields = CodingKeys
    }
    static var backupName: String { "subscriptions" }
    static var backupNoun: BackupNoun? { BackupNoun("subscription") }
    var backup: Backup {
        Backup(channelId: channelId, name: name, avatarURL: avatarURL, subscribedAt: subscribedAt, profileId: profileId, origin: origin)
    }
    static func make(from backup: Backup) -> Subscription {
        let model = Subscription(channelId: backup.channelId, name: backup.name, avatarURL: backup.avatarURL, subscribedAt: backup.subscribedAt)
        model.profileId = backup.profileId
        model.origin = backup.origin
        return model
    }
    static func key(of backup: Backup) -> String { "\(backup.profileId)/\(backup.channelId)" }
    func merge(_ backup: Backup) -> Bool {
        guard avatarURL == nil, let avatar = backup.avatarURL else { return false }
        avatarURL = avatar
        return true
    }
}

extension WatchRecord: Backupable {
    struct Backup: BackupRecord {
        var videoId: String, title: String, author: String?, channelId: String?, lengthSeconds: Int?
        var position: Double, lastWatched: Date, profileId: String
        enum CodingKeys: String, CodingKey, CaseIterable {
            case videoId, title, author, channelId, lengthSeconds, position, lastWatched, profileId
        }
        typealias Fields = CodingKeys
        func checked() -> Self? {
            guard Incoming.isPlainId(videoId) else { return nil }
            var record = self
            record.lengthSeconds = Incoming.length(lengthSeconds)
            record.position = Incoming.time(position)
            return record
        }
    }
    static var backupName: String { "history" }
    static var backupNoun: BackupNoun? { BackupNoun("history entry", "history entries") }
    var backup: Backup {
        Backup(videoId: videoId, title: title, author: author, channelId: channelId, lengthSeconds: lengthSeconds,
               position: position, lastWatched: lastWatched, profileId: profileId)
    }
    static func make(from backup: Backup) -> WatchRecord {
        let model = WatchRecord(videoId: backup.videoId, title: backup.title, author: backup.author, channelId: backup.channelId,
                                lengthSeconds: backup.lengthSeconds, position: backup.position, lastWatched: backup.lastWatched)
        model.profileId = backup.profileId
        return model
    }
    static func key(of backup: Backup) -> String { "\(backup.profileId)/\(backup.videoId)" }
    /// The later viewing wins (where you were, and when).
    func merge(_ backup: Backup) -> Bool {
        var changed = false
        if title.isEmpty, !backup.title.isEmpty { title = backup.title; changed = true }
        if lengthSeconds == nil, let length = backup.lengthSeconds { lengthSeconds = length; changed = true }
        if author == nil, let name = backup.author { author = name; changed = true }
        if channelId == nil, let id = backup.channelId { channelId = id; changed = true }
        if LibraryBackup.isLater(backup.lastWatched, than: lastWatched) {
            lastWatched = backup.lastWatched
            position = backup.position
            changed = true
        }
        return changed
    }
}

extension ChannelSettings: Backupable {
    struct Backup: BackupRecord {
        var channelId: String, speed: Double, notifies: Bool, profileId: String
        enum CodingKeys: String, CodingKey, CaseIterable { case channelId, speed, notifies, profileId }
        typealias Fields = CodingKeys
    }
    static var backupName: String { "channelSettings" }
    var backup: Backup { Backup(channelId: channelId, speed: speed, notifies: notifies, profileId: profileId) }
    static func make(from backup: Backup) -> ChannelSettings {
        let model = ChannelSettings(channelId: backup.channelId, speed: backup.speed)
        model.notifies = backup.notifies
        model.profileId = backup.profileId
        return model
    }
    static func key(of backup: Backup) -> String { "\(backup.profileId)/\(backup.channelId)" }
    /// A bell rung in either stays rung; a speed chosen in either stays chosen (as copies are folded).
    func merge(_ backup: Backup) -> Bool {
        var changed = false
        if backup.notifies, !notifies { notifies = true; changed = true }
        if speed == 1, backup.speed != 1 { speed = backup.speed; changed = true }
        return changed
    }
}

extension Playlist: Backupable {
    struct Backup: BackupRecord {
        var playlistId: String, name: String, details: String?, createdAt: Date, updatedAt: Date, profileId: String
        var cover: Data?  // absent from backups made before covers could be chosen
        enum CodingKeys: String, CodingKey, CaseIterable { case playlistId, name, details, createdAt, updatedAt, profileId, cover }
        typealias Fields = CodingKeys
        func checked() -> Self? {
            var record = self
            record.cover = Incoming.cover(cover)
            return record
        }
    }
    static var backupName: String { "playlists" }
    static var backupNoun: BackupNoun? { BackupNoun("playlist") }
    var backup: Backup {
        Backup(playlistId: playlistId, name: name, details: details, createdAt: createdAt, updatedAt: updatedAt, profileId: profileId, cover: cover)
    }
    static func make(from backup: Backup) -> Playlist {
        let model = Playlist(playlistId: backup.playlistId, name: backup.name, details: backup.details, createdAt: backup.createdAt)
        model.updatedAt = backup.updatedAt
        model.profileId = backup.profileId
        model.cover = backup.cover
        return model
    }
    static func key(of backup: Backup) -> String { "\(backup.profileId)/\(backup.playlistId)" }
    /// Renamed or described later in the other copy (an older device's change, say): that's kept.
    func merge(_ backup: Backup) -> Bool {
        guard LibraryBackup.isLater(backup.updatedAt, than: updatedAt) else { return false }
        name = backup.name
        details = backup.details
        // (A copy from before playlists had pictures of their own says nothing of one.)
        cover = backup.cover ?? cover
        updatedAt = backup.updatedAt
        return true
    }
}

extension PlaylistItem: Backupable {
    struct Backup: BackupRecord {
        var playlistId: String, videoId: String, title: String, author: String?, channelId: String?
        var lengthSeconds: Int?, addedAt: Date, profileId: String
        var origin: String?  // absent from backups made before it was recorded
        enum CodingKeys: String, CodingKey, CaseIterable {
            case playlistId, videoId, title, author, channelId, lengthSeconds, addedAt, profileId, origin
        }
        typealias Fields = CodingKeys
        func checked() -> Self? {
            guard Incoming.isPlainId(videoId) else { return nil }
            var record = self
            record.lengthSeconds = Incoming.length(lengthSeconds)
            return record
        }
    }
    static var backupName: String { "playlistItems" }
    static var backupNoun: BackupNoun? { BackupNoun("playlist video") }
    var backup: Backup {
        Backup(playlistId: playlistId, videoId: videoId, title: title, author: author, channelId: channelId,
               lengthSeconds: lengthSeconds, addedAt: addedAt, profileId: profileId, origin: origin)
    }
    static func make(from backup: Backup) -> PlaylistItem {
        let video = VideoSummary(id: backup.videoId, title: backup.title, author: backup.author, channelId: backup.channelId,
                                 duration: nil, thumbnail: nil, views: nil, published: nil)
        let model = PlaylistItem(playlistId: backup.playlistId, video: video, lengthSeconds: backup.lengthSeconds, addedAt: backup.addedAt)
        model.profileId = backup.profileId
        model.origin = backup.origin
        return model
    }
    static func key(of backup: Backup) -> String { "\(backup.profileId)/\(backup.playlistId)/\(backup.videoId)" }
    /// Fills in what an import left blank.
    func merge(_ backup: Backup) -> Bool {
        guard title.isEmpty, !backup.title.isEmpty else { return false }
        title = backup.title
        if author == nil { author = backup.author }
        if channelId == nil { channelId = backup.channelId }
        return true
    }
}

extension ChannelGroup: Backupable {
    struct Backup: BackupRecord {
        var groupId: String, name: String, channelIds: [String], createdAt: Date, profileId: String
        enum CodingKeys: String, CodingKey, CaseIterable { case groupId, name, channelIds, createdAt, profileId }
        typealias Fields = CodingKeys
    }
    static var backupName: String { "groups" }
    static var backupNoun: BackupNoun? { BackupNoun("group") }
    var backup: Backup { Backup(groupId: groupId, name: name, channelIds: channelIds, createdAt: createdAt, profileId: profileId) }
    static func make(from backup: Backup) -> ChannelGroup {
        let model = ChannelGroup(groupId: backup.groupId, name: backup.name, channelIds: backup.channelIds)
        model.createdAt = backup.createdAt
        model.profileId = backup.profileId
        return model
    }
    static func key(of backup: Backup) -> String { backup.groupId }
    /// Channels in either copy stay in the group (each a record of its own; see `GroupMember`).
    func merge(_ backup: Backup) -> Bool {
        let missing = Set(backup.channelIds).subtracting(channelIds)
        guard !missing.isEmpty else { return false }
        if let context = modelContext {
            context.setChannels(channelIds + missing, in: self, before: channelIds)
        } else {
            channelIds = Set(channelIds).union(missing).sorted()
        }
        return true
    }
}

extension Profile: Backupable {
    struct Backup: BackupRecord {
        var profileId: String, name: String, colorIndex: Int, createdAt: Date, photo: Data?
        enum CodingKeys: String, CodingKey, CaseIterable { case profileId, name, colorIndex, createdAt, photo }
        // (Its ID is part of the names of this device's own files.)
        func checked() -> Self? { Incoming.isProfileId(profileId) ? self : nil }
        typealias Fields = CodingKeys
    }
    static var backupName: String { "profiles" }
    static var backupNoun: BackupNoun? { BackupNoun("profile") }
    var backup: Backup { Backup(profileId: profileId, name: name, colorIndex: colorIndex, createdAt: createdAt, photo: photo) }
    static func make(from backup: Backup) -> Profile {
        let model = Profile(profileId: backup.profileId, name: backup.name, colorIndex: backup.colorIndex)
        model.createdAt = backup.createdAt
        model.photo = backup.photo
        return model
    }
    static func key(of backup: Backup) -> String { backup.profileId }
    func merge(_ backup: Backup) -> Bool {
        var changed = false
        // A new device's blank one takes the backup's name and colour.
        if !isSetUp, !backup.name.isEmpty, backup.name != name || backup.colorIndex != colorIndex {
            name = backup.name
            colorIndex = backup.colorIndex
            changed = true
        }
        if photo == nil, let picture = backup.photo { photo = picture; changed = true }
        return changed
    }
}

extension WatchSession: Backupable {
    struct Backup: BackupRecord {
        var sessionId: String, profileId: String, videoId: String, title: String, channelId: String?, channelName: String?
        var startedAt: Date, seconds: Double, skippedSeconds: Double, lengthSeconds: Int?, source: String
        /// Optional, so backups made before viewings had a kind still read.
        var kind: String?
        enum CodingKeys: String, CodingKey, CaseIterable {
            case sessionId, profileId, videoId, title, channelId, channelName, startedAt, seconds, skippedSeconds, lengthSeconds, source, kind
        }
        typealias Fields = CodingKeys
        func checked() -> Self? {
            guard Incoming.isPlainId(videoId) else { return nil }
            var record = self
            record.seconds = Incoming.time(seconds)
            record.skippedSeconds = Incoming.time(skippedSeconds)
            record.lengthSeconds = Incoming.length(lengthSeconds)
            return record
        }
    }
    static var backupName: String { "watchTime" }
    var backup: Backup {
        Backup(sessionId: sessionId, profileId: profileId, videoId: videoId, title: title, channelId: channelId, channelName: channelName,
               startedAt: startedAt, seconds: seconds, skippedSeconds: skippedSeconds, lengthSeconds: lengthSeconds, source: source,
               kind: kind)
    }
    static func make(from backup: Backup) -> WatchSession {
        let model = WatchSession(sessionId: backup.sessionId, videoId: backup.videoId, title: backup.title, channelId: backup.channelId,
                                 channelName: backup.channelName, startedAt: backup.startedAt, seconds: backup.seconds,
                                 lengthSeconds: backup.lengthSeconds, source: backup.source)
        model.skippedSeconds = backup.skippedSeconds
        model.profileId = backup.profileId
        model.kind = backup.kind
        return model
    }
    static func key(of backup: Backup) -> String { backup.sessionId }
    /// The longer copy of a sitting (one device may have saved it before it ended).
    func merge(_ backup: Backup) -> Bool {
        var changed = false
        if kind == nil, let known = backup.kind { kind = known; changed = true }
        if backup.seconds > seconds {
            seconds = backup.seconds
            skippedSeconds = max(skippedSeconds, backup.skippedSeconds)
            changed = true
        }
        return changed
    }
}

extension RecapNote: Backupable {
    struct Backup: BackupRecord {
        var noteId: String, profileId: String, periodId: String, fingerprint: String, payload: Data, writtenAt: Date
        enum CodingKeys: String, CodingKey, CaseIterable { case noteId, profileId, periodId, fingerprint, payload, writtenAt }
        typealias Fields = CodingKeys
    }
    static var backupName: String { "recapCaptions" }
    var backup: Backup {
        Backup(noteId: noteId, profileId: profileId, periodId: periodId, fingerprint: fingerprint, payload: payload, writtenAt: writtenAt)
    }
    static func make(from backup: Backup) -> RecapNote {
        let model = RecapNote(profileId: backup.profileId, periodId: backup.periodId, fingerprint: backup.fingerprint, payload: backup.payload)
        model.noteId = backup.noteId
        model.writtenAt = backup.writtenAt
        return model
    }
    static func key(of backup: Backup) -> String { backup.noteId }
    /// The newer captions win. (What was read and said is both's: `LibraryBackup.Learned`.)
    func merge(_ backup: Backup) -> Bool {
        guard !TasteSync.isShared(backup.periodId), LibraryBackup.isLater(backup.writtenAt, than: writtenAt) else { return false }
        fingerprint = backup.fingerprint
        payload = backup.payload
        writtenAt = backup.writtenAt
        return true
    }
}

// MARK: Making and restoring

extension LibraryMaintenance {
    /// The whole library and KoTube's settings, as a backup file's contents. On the background context:
    /// a long history is tens of thousands of records.
    func makeBackup() throws -> Data {
        let profiles = Set(try modelContext.fetch(FetchDescriptor<Profile>()).map(\.profileId)).union([Profiles.mainId]).sorted()
        let backup = LibraryBackup(createdAt: .now,
                                   appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                                   sections: try LibraryStore.models.map { try $0.section(in: modelContext) },
                                   preferences: LibraryBackup.currentPreferences(),
                                   learned: .current(profiles: profiles))
        return try LibraryBackup.encoder().encode(backup)
    }

    /// Whether there's a library to back up at all.
    func hasAnythingToKeep() -> Bool {
        func any<M: PersistentModel>(_ type: M.Type) -> Bool {
            var descriptor = FetchDescriptor<M>()
            descriptor.fetchLimit = 1
            return ((try? modelContext.fetchCount(descriptor)) ?? 1) > 0
        }
        return any(Subscription.self) || any(WatchRecord.self) || any(PlaylistItem.self) || any(WatchSession.self)
            || any(ChannelGroup.self) || !SharedPlaylists.savedCopy().isEmpty
    }

    /// Shared playlists from a backup that this iCloud account no longer has (deleted, left, or a new
    /// account): each made again as your own playlist, with its name, description, cover and videos, so
    /// nothing in the backup is lost. One still there isn't copied. Returns how many were made.
    func restoreShared(_ backedUp: [SharedPlaylist], saving: Bool = false) -> Int {
        let here = Set(SharedPlaylists.savedCopy().map(\.id))
        var made = 0
        for shared in backedUp.map(\.checked) where !here.contains(shared.id) {
            let id = "shared-copy:" + shared.zoneName
            let profile = Profiles.mainId
            let existing = (try? modelContext.fetchCount(FetchDescriptor<Playlist>(predicate: #Predicate { $0.playlistId == id }))) ?? 0
            guard existing == 0 else { continue }
            let list = Playlist(playlistId: id, name: shared.name, details: shared.about)
            list.profileId = profile
            list.cover = shared.cover
            modelContext.insert(list)
            for item in shared.items {
                let video = PlaylistItem(playlistId: id, video: item.summary, lengthSeconds: item.lengthSeconds, addedAt: item.addedAt)
                video.profileId = profile
                modelContext.insert(video)
            }
            made += 1
        }
        // (Within a restore, saved with the rest of it; on its own, now.)
        if saving, made > 0 { modelContext.saveOrLog() }
        return made
    }

    /// Merges a backup into the library. Its settings are returned for the caller to apply.
    /// `copiesShared`: shared playlists that aren't here are known to be gone, and come back as copies.
    func restore(_ data: Data, copiesShared: Bool = true) throws -> (result: LibraryBackup.Result, preferences: [String: LibraryBackup.Preference]) {
        let backup: LibraryBackup
        do {
            backup = try LibraryBackup.decoder().decode(LibraryBackup.self, from: data)
        } catch let error as LibraryBackup.BackupError {
            throw error
        } catch {
            Log.library.error("Backup couldn't be read: \(error.logged, privacy: .public)")
            throw LibraryBackup.BackupError.notABackup
        }
        var result = LibraryBackup.Result()
        do {
            // (Read, and kept with what's known here, rather than put in its place.)
            let notes = backup.sections.compactMap { ($0 as? BackupRecords<RecapNote>)?.records }.joined()
            for note in notes where TasteSync.isShared(note.periodId) {
                if note.periodId == TasteSync.signalsPeriod {
                    guard var theirs = try? JSONDecoder().decode(TasteSignals.Store.self, from: note.payload) else { continue }
                    theirs.erased = nil
                    _ = TasteSignals.merge(theirs, profile: note.profileId)
                } else if let theirs = TasteSync.Notes.unpacked(note.payload) {
                    VideoNotes.learn(theirs, since: TasteSignals.load(note.profileId).erased)
                }
            }
            backup.learned?.restore()
            let shared = backup.learned?.sharedPlaylists ?? []
            let sharedBack = copiesShared ? restoreShared(shared) : 0
            if !copiesShared {
                let here = Set(SharedPlaylists.savedCopy().map(\.id))
                result.sharedLeftOut = shared.count { !here.contains($0.id) }
            }
            if sharedBack > 0 { result.added.append((BackupNoun("shared playlist"), sharedBack)) }
            for section in backup.sections {
                let section = (section as? BackupRecords<RecapNote>).map { $0.withoutErased() } ?? section
                let (added, updated) = try section.restore(into: modelContext)
                if let noun = section.noun { result.added.append((noun, added)) }
                result.updated += updated
            }
            // A group's channels are records of their own too (see `GroupMember`), made now rather than at
            // the next tidy-up, so the restored groups are whole straight away.
            for group in try modelContext.fetch(FetchDescriptor<ChannelGroup>()) { LibraryStore.moveMembers(of: group, in: modelContext) }
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        for profile in Set(((try? modelContext.fetch(FetchDescriptor<Profile>())) ?? []).map(\.profileId)).union([Profiles.mainId]) {
            syncSignals(profile: profile)
            syncNotes(profile: profile, ids: readableIds(profile: profile))
        }
        result.restoredSettings = !backup.preferences.isEmpty
        return (result, backup.preferences)
    }
}

#if !os(tvOS)
/// A backup file, for the system's save sheet.
struct LibraryBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
#endif

extension BackupRecords where Model == RecapNote {
    /// What's read and said is kept another way; the rest of what was learned, only if it's not been erased here since.
    fileprivate func withoutErased() -> Self {
        Self(records: records.filter { note in
            guard TasteSync.periods.contains(note.periodId) else { return true }
            guard !TasteSync.isShared(note.periodId) else { return false }
            return TasteSignals.load(note.profileId).erased.map { note.writtenAt > $0 } ?? true
        })
    }
}
