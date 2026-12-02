import Foundation
import SwiftData

/// The library's records as they were stored before their personal fields were end-to-end encrypted
/// in iCloud. iCloud can't start encrypting a field that already exists, so the encrypted models are
/// new types (`SealedSubscription`…, used everywhere under their old names), and the records here are
/// moved into them: on this device at launch, and whenever iCloud brings some in from a device that
/// hasn't been updated yet.
///
/// Each type keeps its old name (inside `Legacy`), so the store and iCloud still recognise it, and
/// exactly the fields it had. Never change them.
enum Legacy {
    @Model
    final class Subscription {
        var channelId: String = ""
        var name: String = ""
        var avatarURL: String?
        var subscribedAt: Date = Date.now
        var profileId: String = ""
        var origin: String?
        init() {}
    }

    @Model
    final class WatchRecord {
        var videoId: String = ""
        var title: String = ""
        var author: String?
        var channelId: String?
        var lengthSeconds: Int?
        var position: Double = 0
        var lastWatched: Date = Date.now
        var profileId: String = ""
        init() {}
    }

    @Model
    final class ChannelSettings {
        var channelId: String = ""
        var speed: Double = 1
        var notifies: Bool = false
        var profileId: String = ""
        init() {}
    }

    @Model
    final class Playlist {
        var playlistId: String = ""
        var name: String = ""
        var details: String?
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var profileId: String = ""
        init() {}
    }

    @Model
    final class PlaylistItem {
        var playlistId: String = ""
        var videoId: String = ""
        var title: String = ""
        var author: String?
        var channelId: String?
        var lengthSeconds: Int?
        var addedAt: Date = Date.now
        var profileId: String = ""
        var origin: String?
        init() {}
    }

    @Model
    final class ChannelGroup {
        var groupId: String = ""
        var name: String = ""
        var channelIds: [String] = []
        var createdAt: Date = Date.now
        var profileId: String = ""
        init() {}
    }

    @Model
    final class Profile {
        var profileId: String = ""
        var name: String = ""
        var colorIndex: Int = 0
        var createdAt: Date = Date.now
        @Attribute(.externalStorage) var photo: Data?
        init() {}
    }

    @Model
    final class WatchSession {
        var sessionId: String = ""
        var profileId: String = ""
        var videoId: String = ""
        var title: String = ""
        var channelId: String?
        var channelName: String?
        var startedAt: Date = Date.now
        var seconds: Double = 0
        var skippedSeconds: Double = 0
        var lengthSeconds: Int?
        var source: String = SealedWatchSession.measured
        var kind: String?
        init() {}
    }

    @Model
    final class RecapNote {
        var noteId: String = ""
        var profileId: String = ""
        var periodId: String = ""
        var fingerprint: String = ""
        var payload: Data = Data()
        var writtenAt: Date = Date.now
        init() {}
    }

    /// Every old type, in the order they're moved (profiles first).
    static let models: [any LegacyRecord.Type] = [Profile.self, Subscription.self, ChannelSettings.self, Playlist.self,
                                                   PlaylistItem.self, ChannelGroup.self, WatchRecord.self, WatchSession.self,
                                                   RecapNote.self]

    /// Moves every old record into its encrypted type, merging with a copy already there (another
    /// device may have moved it first), and deletes the old one in the same save, so a record is never
    /// in neither. One save per type; one that fails is left for next time. Returns how many moved.
    @discardableResult
    static func seal(in context: ModelContext) -> Int {
        let started = ContinuousClock.now
        var moved = 0
        for model in models {
            do {
                moved += try model.seal(in: context)
            } catch {
                context.rollback()
                Log.library.error("moving old \(String(describing: model), privacy: .public) records failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if moved > 0 {
            Log.library.notice("moved \(moved) records to encrypted iCloud fields in \(ContinuousClock.now - started, privacy: .public)")
        }
        return moved
    }
}

/// A library model whose copies can be told apart on every device (`copyId`).
protocol LibraryCopy: PersistentModel {
    var copyId: String { get set }
}

extension LibraryCopy {
    /// A new ID for this copy: a change iCloud's syncing sends (see `LibraryGuard`).
    func renewCopyId() { copyId = UUID().uuidString }
}

/// An old record, and the encrypted type it's moved into (field for field, through the backup copy).
protocol LegacyRecord: PersistentModel {
    associatedtype Sealed: Backupable
    var sealed: Sealed.Backup { get }
}

extension LegacyRecord {
    static func seal(in context: ModelContext) throws -> Int {
        // Almost always none: a count, without loading anything.
        guard try context.fetchCount(FetchDescriptor<Self>()) > 0 else { return 0 }
        let old = try context.fetch(FetchDescriptor<Self>())
        _ = try BackupRecords<Sealed>(records: old.map(\.sealed)).restore(into: context)
        for record in old { context.delete(record) }
        try context.save()
        return old.count
    }
}

extension Legacy.Subscription: LegacyRecord {
    typealias Sealed = SealedSubscription
    var sealed: SealedSubscription.Backup {
        .init(channelId: channelId, name: name, avatarURL: avatarURL, subscribedAt: subscribedAt, profileId: profileId, origin: origin)
    }
}

extension Legacy.WatchRecord: LegacyRecord {
    typealias Sealed = SealedWatchRecord
    var sealed: SealedWatchRecord.Backup {
        .init(videoId: videoId, title: title, author: author, channelId: channelId, lengthSeconds: lengthSeconds,
              position: position, lastWatched: lastWatched, profileId: profileId)
    }
}

extension Legacy.ChannelSettings: LegacyRecord {
    typealias Sealed = SealedChannelSettings
    var sealed: SealedChannelSettings.Backup { .init(channelId: channelId, speed: speed, notifies: notifies, profileId: profileId) }
}

extension Legacy.Playlist: LegacyRecord {
    typealias Sealed = SealedPlaylist
    var sealed: SealedPlaylist.Backup {
        .init(playlistId: playlistId, name: name, details: details, createdAt: createdAt, updatedAt: updatedAt, profileId: profileId)
    }
}

extension Legacy.PlaylistItem: LegacyRecord {
    typealias Sealed = SealedPlaylistItem
    var sealed: SealedPlaylistItem.Backup {
        .init(playlistId: playlistId, videoId: videoId, title: title, author: author, channelId: channelId,
              lengthSeconds: lengthSeconds, addedAt: addedAt, profileId: profileId, origin: origin)
    }
}

extension Legacy.ChannelGroup: LegacyRecord {
    typealias Sealed = SealedChannelGroup
    var sealed: SealedChannelGroup.Backup {
        .init(groupId: groupId, name: name, channelIds: channelIds, createdAt: createdAt, profileId: profileId)
    }
}

extension Legacy.Profile: LegacyRecord {
    typealias Sealed = SealedProfile
    var sealed: SealedProfile.Backup {
        .init(profileId: profileId, name: name, colorIndex: colorIndex, createdAt: createdAt, photo: photo)
    }
}

extension Legacy.WatchSession: LegacyRecord {
    typealias Sealed = SealedWatchSession
    var sealed: SealedWatchSession.Backup {
        .init(sessionId: sessionId, profileId: profileId, videoId: videoId, title: title, channelId: channelId, channelName: channelName,
              startedAt: startedAt, seconds: seconds, skippedSeconds: skippedSeconds, lengthSeconds: lengthSeconds, source: source,
              kind: kind)
    }
}

extension Legacy.RecapNote: LegacyRecord {
    typealias Sealed = SealedRecapNote
    var sealed: SealedRecapNote.Backup {
        .init(noteId: noteId, profileId: profileId, periodId: periodId, fingerprint: fingerprint, payload: payload, writtenAt: writtenAt)
    }
}
