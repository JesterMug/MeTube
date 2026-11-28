import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// A backup of the whole library, for safekeeping: every profile's subscriptions, history, playlists,
/// groups, channel settings, watch time and Recap captions, the profiles themselves, and KoTube's
/// settings. One JSON file; restoring merges it into the library (nothing is duplicated, and what's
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

    /// "KoTube Backup 2026-11-26.json"
    static var fileName: String {
        "KoTube Backup \(Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())).json"
    }

    struct Result: Sendable {
        var added: [(noun: BackupNoun, count: Int)] = []
        var updated = 0
        var restoredSettings = false

        var summary: String {
            let listed = added.filter { $0.count > 0 }.map { counted($0.count, $0.noun.one, $0.noun.many) }
            var lines = [listed.isEmpty ? "Everything in the backup was already in your library."
                                        : "Added \(listed.formatted(.list(type: .and)))."]
            if updated > 0 { lines.append("Brought \(counted(updated, "item")) up to date from the backup.") }
            if restoredSettings { lines.append("Settings were restored too.") }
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
                                          "intelligence.", "watchLog.enabled", "recap.", "autoplay", "downloads.", "pickForMe.", "search.recent"]
    private static let deviceSettings: Set<String> = ["playback.volume"]

    static func isBackedUpSetting(_ key: String) -> Bool {
        !deviceSettings.contains(key) && settingPrefixes.contains { key.hasPrefix($0) }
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
        case format, version, createdAt, appVersion, library, preferences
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
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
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
        try container.decodeIfPresent([Backup].self, forKey: BackupKey(backupName)).map { BackupRecords<Self>(records: $0) }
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
        if backup.lastWatched > lastWatched {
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
    /// What's set on this device stays.
    func merge(_ backup: Backup) -> Bool { false }
}

extension Playlist: Backupable {
    struct Backup: BackupRecord {
        var playlistId: String, name: String, details: String?, createdAt: Date, updatedAt: Date, profileId: String
        enum CodingKeys: String, CodingKey, CaseIterable { case playlistId, name, details, createdAt, updatedAt, profileId }
        typealias Fields = CodingKeys
    }
    static var backupName: String { "playlists" }
    static var backupNoun: BackupNoun? { BackupNoun("playlist") }
    var backup: Backup {
        Backup(playlistId: playlistId, name: name, details: details, createdAt: createdAt, updatedAt: updatedAt, profileId: profileId)
    }
    static func make(from backup: Backup) -> Playlist {
        let model = Playlist(playlistId: backup.playlistId, name: backup.name, details: backup.details, createdAt: backup.createdAt)
        model.updatedAt = backup.updatedAt
        model.profileId = backup.profileId
        return model
    }
    static func key(of backup: Backup) -> String { "\(backup.profileId)/\(backup.playlistId)" }
    func merge(_ backup: Backup) -> Bool { false }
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
    /// Channels in either copy stay in the group.
    func merge(_ backup: Backup) -> Bool {
        let merged = Set(channelIds).union(backup.channelIds)
        guard merged.count > channelIds.count else { return false }
        channelIds = merged.sorted()
        return true
    }
}

extension Profile: Backupable {
    struct Backup: BackupRecord {
        var profileId: String, name: String, colorIndex: Int, createdAt: Date, photo: Data?
        enum CodingKeys: String, CodingKey, CaseIterable { case profileId, name, colorIndex, createdAt, photo }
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
        guard photo == nil, let picture = backup.photo else { return false }
        photo = picture
        return true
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
        guard backup.seconds > seconds else { return false }
        seconds = backup.seconds
        skippedSeconds = max(skippedSeconds, backup.skippedSeconds)
        return true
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
    /// The newer captions win.
    func merge(_ backup: Backup) -> Bool {
        guard backup.writtenAt > writtenAt else { return false }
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
        let backup = LibraryBackup(createdAt: .now,
                                   appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                                   sections: try LibraryStore.models.map { try $0.section(in: modelContext) },
                                   preferences: LibraryBackup.currentPreferences())
        return try LibraryBackup.encoder().encode(backup)
    }

    /// Merges a backup into the library. Its settings are returned for the caller to apply.
    func restore(_ data: Data) throws -> (result: LibraryBackup.Result, preferences: [String: LibraryBackup.Preference]) {
        let backup: LibraryBackup
        do {
            backup = try LibraryBackup.decoder().decode(LibraryBackup.self, from: data)
        } catch let error as LibraryBackup.BackupError {
            throw error
        } catch {
            Log.library.error("Backup couldn't be read: \(error.localizedDescription, privacy: .public)")
            throw LibraryBackup.BackupError.notABackup
        }
        var result = LibraryBackup.Result()
        do {
            for section in backup.sections {
                let (added, updated) = try section.restore(into: modelContext)
                if let noun = section.noun { result.added.append((noun, added)) }
                result.updated += updated
            }
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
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
