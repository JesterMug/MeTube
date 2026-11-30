import Foundation
import os
import SwiftData
#if os(macOS)
import Security
#endif

/// A channel the user follows. Stored locally and synced through the user's private iCloud database;
/// no YouTube account involved. CloudKit can't enforce uniqueness or required values, so every
/// attribute has a default and `LibraryStore.mergeDuplicates` folds together copies from other devices.
/// Synced with its personal fields end-to-end encrypted in iCloud (see `Legacy` for the records
/// from before, which are moved into these).
typealias Subscription = SealedSubscription

@Model
final class SealedSubscription: LibraryCopy {
    /// This copy's own ID, the same on every device: picks which of two identical copies stays (see
    /// `LibraryStore.mergeDuplicates`).
    var copyId: String = UUID().uuidString
    @Attribute(.allowsCloudEncryption) var channelId: String = ""
    @Attribute(.allowsCloudEncryption) var name: String = ""
    @Attribute(.allowsCloudEncryption) var avatarURL: String?
    var subscribedAt: Date = Date.now
    /// Whose (see `Profiles`).
    var profileId: String = ""
    /// Where it came from when it wasn't followed in KoTube: `takeout` or `freetube` (see `ImportOrigin`).
    /// Nil for a channel followed here, and for anything from before this was recorded.
    var origin: String?

    init(channelId: String, name: String, avatarURL: String? = nil, subscribedAt: Date = .now) {
        profileId = Profiles.currentId
        self.channelId = channelId
        self.name = name
        self.avatarURL = avatarURL
        self.subscribedAt = subscribedAt
    }
}

/// Where something in the library came from when it wasn't done in KoTube itself. Recap counts only
/// what happened here as yours this year (a subscription imported today isn't a new find).
enum ImportOrigin {
    static let takeout = "takeout"
    static let freeTube = "freetube"
}

/// One entry per watched video: powers History and "resume where you left off".
/// Synced with its personal fields end-to-end encrypted in iCloud (see `Legacy` for the records
/// from before, which are moved into these).
typealias WatchRecord = SealedWatchRecord

@Model
final class SealedWatchRecord: LibraryCopy {
    /// This copy's own ID, the same on every device: picks which of two identical copies stays (see
    /// `LibraryStore.mergeDuplicates`).
    var copyId: String = UUID().uuidString
    @Attribute(.allowsCloudEncryption) var videoId: String = ""
    @Attribute(.allowsCloudEncryption) var title: String = ""
    @Attribute(.allowsCloudEncryption) var author: String?
    @Attribute(.allowsCloudEncryption) var channelId: String?
    var lengthSeconds: Int?
    /// Playback position in seconds.
    var position: Double = 0
    var lastWatched: Date = Date.now
    var profileId: String = ""

    init(videoId: String, title: String, author: String?, channelId: String?, lengthSeconds: Int?,
         position: Double = 0, lastWatched: Date = .now) {
        profileId = Profiles.currentId
        self.videoId = videoId
        self.title = title
        self.author = author
        self.channelId = channelId
        self.lengthSeconds = lengthSeconds
        self.position = position
        self.lastWatched = lastWatched
    }

    /// 0...1, or nil when the length is unknown.
    var progress: Double? {
        guard let length = lengthSeconds, length > 0 else { return nil }
        return min(max(position / Double(length), 0), 1)
    }

    var summary: VideoSummary {
        VideoSummary(id: videoId, title: title, author: author, channelId: channelId,
                     duration: lengthSeconds.map(formatDuration), thumbnail: thumbnailURL(for: videoId),
                     views: nil, published: nil, publishedDate: nil)
    }
}

/// Per-channel playback preferences (currently the speed you last chose for that channel).
/// Synced with its personal fields end-to-end encrypted in iCloud (see `Legacy` for the records
/// from before, which are moved into these).
typealias ChannelSettings = SealedChannelSettings

@Model
final class SealedChannelSettings: LibraryCopy {
    /// This copy's own ID, the same on every device: picks which of two identical copies stays (see
    /// `LibraryStore.mergeDuplicates`).
    var copyId: String = UUID().uuidString
    @Attribute(.allowsCloudEncryption) var channelId: String = ""
    var speed: Double = 1
    /// Notify about this channel's new videos.
    var notifies: Bool = false
    var profileId: String = ""

    init(channelId: String, speed: Double = 1) {
        profileId = Profiles.currentId
        self.channelId = channelId
        self.speed = speed
    }
}

enum LibraryStore {
    /// Everything the library stores. Each one is `Backupable`, so a backup always holds all of it:
    /// a model added here without saying how it's backed up doesn't build.
    static let models: [any Backupable.Type] = [Subscription.self, WatchRecord.self, ChannelSettings.self,
                                               Playlist.self, PlaylistItem.self, ChannelGroup.self, Profile.self,
                                               WatchSession.self, RecapNote.self]

    /// The models, and their records from before encryption (moved across when found; see `Legacy`).
    static var schema: Schema { Schema(allModels) }
    static var allModels: [any PersistentModel.Type] {
        models.map { $0 as any PersistentModel.Type } + Legacy.models.map { $0 as any PersistentModel.Type }
    }

    static let cloudContainer = "iCloud.dev.metube.app"

    /// The one library for the app, its windows and its Siri/Shortcuts actions.
    @MainActor static let shared = makeContainer()

    static func makeContainer() -> ModelContainer {
        #if os(tvOS)
        // tvOS only allows caches for local storage; iCloud restores the library if the system purges it.
        let base = URL.cachesDirectory
        #else
        let base = URL.applicationSupportDirectory
        #endif
        let directory = base.appending(path: "MeTube", directoryHint: .isDirectory)
        #if os(macOS)
        // One-time move from the app's earlier name.
        let legacy = base.appending(path: "NativeTube", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: directory.path), FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.moveItem(at: legacy, to: directory)
        }
        #endif
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "Library.store")
        // Unsigned builds (simulators with signing off, `swift run`) have no iCloud entitlement: stay local.
        let wantsCloud = hasCloudEntitlement && !CommandLine.arguments.contains("--no-cloud")

        func open(at url: URL, cloud: Bool) throws -> ModelContainer {
            let database: ModelConfiguration.CloudKitDatabase = cloud ? .private(cloudContainer) : .none
            let container = try ModelContainer(for: schema, configurations: ModelConfiguration(url: url, cloudKitDatabase: database))
            // Once, after the update that encrypted the library: before anything shows it.
            Legacy.seal(in: ModelContext(container))
            return container
        }
        // In order: with iCloud; the same file without it; then, if the file itself can't be opened
        // (damaged, or left by a newer version), it's set aside and a new one started, which iCloud
        // fills again. The app always opens: stopping here would stop it at every launch.
        if wantsCloud {
            do {
                let container = try open(at: url, cloud: true)
                isSyncing = true
                return container
            } catch {
                Log.library.error("iCloud store failed (\(error.localizedDescription, privacy: .public)); opening locally")
            }
        }
        do {
            return try open(at: url, cloud: false)
        } catch {
            Log.library.error("Library store failed to open (\(error.localizedDescription, privacy: .public)); setting it aside")
        }
        let kept = setAside(url, in: directory)
        if wantsCloud, let container = try? open(at: url, cloud: true) {
            isSyncing = true
            openProblem = .startedFresh(kept: kept, syncing: true)
            return container
        }
        if let container = try? open(at: url, cloud: false) {
            openProblem = .startedFresh(kept: kept, syncing: false)
            return container
        }
        // Nowhere to write at all (no space, no permission): a library in memory for this run.
        openProblem = .temporary
        do {
            return try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        } catch {
            // The schema itself is invalid: a programming error no user data can cause.
            fatalError("The library schema is invalid: \(error)")
        }
    }

    /// What went wrong opening the library, for telling the user once (nil when it opened normally).
    enum OpenProblem: Equatable {
        /// The library file couldn't be read; it was moved to `kept` and a new one started.
        case startedFresh(kept: URL?, syncing: Bool)
        /// Nothing could be saved to disk; this run's library is in memory only.
        case temporary

        var title: String {
            switch self {
            case .startedFresh: "Your Library Was Reset"
            case .temporary: "Changes Won't Be Saved"
            }
        }

        var message: String {
            switch self {
            case .startedFresh(_, let syncing):
                "KoTube couldn't read its library on this device, so it started a new one. "
                    + (syncing ? "Your subscriptions, history and playlists will return from iCloud." : "Restore a backup in Settings to bring it back.")
                    + " The old file was kept."
            case .temporary:
                "KoTube couldn't open or create its library on this device (the storage may be full). You can keep watching, but nothing will be remembered until this is fixed."
            }
        }
    }

    /// (The library opens on whichever thread asks first.)
    private struct Opening { var problem: OpenProblem?; var isSyncing = false }
    private static let opening = OSAllocatedUnfairLock(initialState: Opening())

    private(set) static var openProblem: OpenProblem? {
        get { opening.withLock { $0.problem } }
        set { opening.withLock { $0.problem = newValue } }
    }

    /// Moves the store and its companion files into a dated folder beside it; returns the folder.
    private static func setAside(_ store: URL, in directory: URL) -> URL? {
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let folder = directory.appending(path: "Unreadable Library \(stamp)", directoryHint: .isDirectory)
        let files = FileManager.default
        guard (try? files.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        var moved = false
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: store.path + suffix)
            guard files.fileExists(atPath: source.path) else { continue }
            if (try? files.moveItem(at: source, to: folder.appending(path: source.lastPathComponent))) != nil { moved = true }
            else { try? files.removeItem(at: source) }  // can't be moved: it must still get out of the way
        }
        return moved ? folder : nil
    }

    private(set) static var isSyncing: Bool {
        get { opening.withLock { $0.isSyncing } }
        set { opening.withLock { $0.isSyncing = newValue } }
    }

    /// True when the running binary was signed with our iCloud container.
    static var hasCloudEntitlement: Bool {
        #if os(macOS)
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let entitlements = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              let containers = entitlements["com.apple.developer.icloud-container-identifiers"] as? [String]
        else { return false }
        return containers.contains(cloudContainer)
        #elseif targetEnvironment(simulator)
        // A simulator build signed without iCloud (signing off) would otherwise trap inside CloudKit at
        // launch. Device builds are always signed with it.
        return signedEntitlements()?.contains("<string>\(cloudContainer)</string>") ?? false
        #else
        return true
        #endif
    }

    #if targetEnvironment(simulator)
    /// The entitlements in this executable's own code signature, as plist text (nil when it has none).
    /// Reads the Mach-O load commands and the signature's blob index; the file is mapped, not read.
    private static func signedEntitlements() -> String? {
        guard let url = Bundle.main.executableURL,
              let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        func word(_ offset: Int, bigEndian: Bool = false) -> UInt32? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            let raw = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            return bigEndian ? UInt32(bigEndian: raw) : UInt32(littleEndian: raw)
        }
        // A universal binary: the slice for this Mac's architecture.
        var base = 0
        if word(0, bigEndian: true) == 0xcafebabe, let count = word(4, bigEndian: true) {
            #if arch(arm64)
            let wanted: UInt32 = 0x0100000c
            #else
            let wanted: UInt32 = 0x01000007
            #endif
            for index in 0..<Int(count) where word(8 + index * 20, bigEndian: true) == wanted {
                base = Int(word(8 + index * 20 + 8, bigEndian: true) ?? 0)
            }
        }
        guard word(base) == 0xfeedfacf, let commands = word(base + 16) else { return nil }
        var offset = base + 32
        for _ in 0..<commands {
            guard let command = word(offset), let size = word(offset + 4), size > 0 else { return nil }
            if command == 0x1d {  // LC_CODE_SIGNATURE
                guard let signatureOffset = word(offset + 8) else { return nil }
                let signature = base + Int(signatureOffset)
                guard let blobs = word(signature + 8, bigEndian: true) else { return nil }
                for index in 0..<Int(blobs) {
                    guard let type = word(signature + 12 + index * 8, bigEndian: true),
                          let blobOffset = word(signature + 16 + index * 8, bigEndian: true) else { return nil }
                    let start = signature + Int(blobOffset)
                    // Slot 5 holds the entitlements (magic 0xfade7171, then the plist).
                    guard type == 5, word(start, bigEndian: true) == 0xfade7171,
                          let length = word(start + 4, bigEndian: true), start + Int(length) <= data.count else { continue }
                    return String(data: data.subdata(in: (start + 8)..<(start + Int(length))), encoding: .utf8)
                }
                return nil
            }
            offset += Int(size)
        }
        return nil
    }
    #endif

    /// CloudKit can deliver the same channel or video from two devices. Keep one of each:
    /// the earliest subscription (with any avatar we know) and the most recently watched record.
    /// Runs on `LibraryMaintenance`'s background context, never on the main thread: it reads the
    /// whole library, which would freeze the UI.
    /// Every copy of a model, in the order duplicates are kept by (the first of each stays): by
    /// `value`, then by each copy's own ID, so that two devices merging the same copies always keep the
    /// same one. Were each to keep its own, both deletions would sync and the record would be gone
    /// everywhere (copies moved into the encrypted types on two devices at once say exactly the same).
    private static func ordered<M: LibraryCopy, V: Comparable>(_: M.Type, in context: ModelContext, by value: (M) -> V,
                                                               newestFirst: Bool = false) -> [M]? {
        guard let all = try? context.fetch(FetchDescriptor<M>()) else { return nil }
        return all.sorted { a, b in
            let x = value(a), y = value(b)
            if x != y { return newestFirst ? x > y : x < y }
            return a.copyId < b.copyId
        }
    }

    static func mergeDuplicates(in context: ModelContext) {
        var changed = false
        if let subs = ordered(Subscription.self, in: context, by: \.subscribedAt) {
            var kept: [String: Subscription] = [:]
            for sub in subs {
                let key = sub.profileId + "/" + sub.channelId
                if let keeper = kept[key] {
                    if keeper.avatarURL == nil { keeper.avatarURL = sub.avatarURL }
                    context.delete(sub)
                    changed = true
                } else {
                    kept[key] = sub
                }
            }
        }
        if let records = ordered(WatchRecord.self, in: context, by: \.lastWatched, newestFirst: true) {
            var kept: Set<String> = []
            for record in records {
                if kept.insert(record.profileId + "/" + record.videoId).inserted { continue }
                context.delete(record)
                changed = true
            }
        }
        if let settings = ordered(ChannelSettings.self, in: context, by: \.copyId) {
            var kept: Set<String> = []
            for item in settings where !kept.insert(item.profileId + "/" + item.channelId).inserted {
                context.delete(item)
                changed = true
            }
        }
        // Playlists and groups: keep the earliest copy of each ID; groups merge their channel lists.
        if let lists = ordered(Playlist.self, in: context, by: \.createdAt) {
            var kept: Set<String> = []
            for list in lists where !kept.insert(list.profileId + "/" + list.playlistId).inserted {
                context.delete(list)
                changed = true
            }
        }
        if let items = ordered(PlaylistItem.self, in: context, by: \.addedAt) {
            var kept: Set<String> = []
            for item in items where !kept.insert(item.profileId + "/" + item.playlistId + "/" + item.videoId).inserted {
                context.delete(item)
                changed = true
            }
        }
        if let groups = ordered(ChannelGroup.self, in: context, by: \.createdAt) {
            var kept: [String: ChannelGroup] = [:]
            for group in groups {
                if let keeper = kept[group.groupId] {
                    keeper.channelIds = Array(Set(keeper.channelIds).union(group.channelIds)).sorted()
                    context.delete(group)
                    changed = true
                } else {
                    kept[group.groupId] = group
                }
            }
        }
        // The watch log: one of each sitting.
        if let sessions = ordered(WatchSession.self, in: context, by: \.seconds, newestFirst: true) {
            var kept: Set<String> = []
            for session in sessions where !kept.insert(session.sessionId).inserted {
                context.delete(session)
                changed = true
            }
        }
        // Recap captions: the newest of each (two devices can write the same recap's).
        if let notes = ordered(RecapNote.self, in: context, by: \.writtenAt, newestFirst: true) {
            var kept: Set<String> = []
            for note in notes where !kept.insert(note.noteId).inserted {
                context.delete(note)
                changed = true
            }
        }
        // Profiles: one of each (the main one can arrive from two devices that each created it). The
        // copy someone set up is the one kept, with anything only the others have: both main profiles
        // carry the same creation date, so keeping "the first" could keep the blank one and delete a
        // name and photo on every device.
        if let profiles = try? context.fetch(FetchDescriptor<Profile>(sortBy: [SortDescriptor(\.createdAt)])) {
            func rank(_ profile: Profile) -> Int { profile.setUpRank }
            for copies in Dictionary(grouping: profiles, by: \.profileId).values where copies.count > 1 {
                // The same choice on every device: by what the copy holds, then by its own values.
                func key(_ profile: Profile) -> (Int, Double, String, Int, Int, String) {
                    (rank(profile), -profile.createdAt.timeIntervalSinceReferenceDate, profile.name, profile.colorIndex, profile.photo?.count ?? 0,
                     profile.copyId)
                }
                let ordered = copies.sorted { key($0) > key($1) }
                let keeper = ordered[0]
                for other in ordered.dropFirst() {
                    // Copies are told apart by their own ID last, so every device keeps the same one
                    // (were each to keep its own, both deletions would sync and the profile would be
                    // gone everywhere).
                    if key(other) == key(keeper) { continue }
                    if keeper.photo == nil, let photo = other.photo { keeper.photo = photo }
                    if keeper.name.isEmpty || keeper.name == Profiles.mainDefaultName, other.isSetUp, !other.name.isEmpty {
                        keeper.name = other.name
                        keeper.colorIndex = other.colorIndex
                    }
                    context.delete(other)
                    changed = true
                }
            }
        }
        guard changed else { return }
        do { try context.save() } catch {
            Log.library.error("merge refused: \(error.localizedDescription, privacy: .public)")
            context.rollback()
        }
    }
}

/// Library housekeeping on its own background context (SwiftData merges the results into the
/// main context, so views update as usual).
///
/// It has a queue of its own. (SwiftData's `@ModelActor` runs each job on whatever thread asks for it,
/// which from the interface is the main one: every "background" read would stall scrolling.)
actor LibraryMaintenance {
    nonisolated let modelContainer: ModelContainer
    private nonisolated let queue = DispatchSerialQueue(label: "dev.metube.library", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Made on the queue, at the first use.
    private(set) lazy var modelContext: ModelContext = {
        dispatchPrecondition(condition: .notOnQueue(.main))
        return ModelContext(modelContainer)
    }()

    init(modelContainer: ModelContainer) { self.modelContainer = modelContainer }

    var isOnMainThread: Bool { pthread_main_np() != 0 }

    /// Saves what this worker has changed. Refused (the same thing was changed in the interface at that
    /// moment): put back, so the next save isn't refused too; it's done again in its own time.
    func keepChanges() {
        guard modelContext.hasChanges else { return }
        do { try modelContext.save() } catch {
            Log.library.error("background save refused: \(error.localizedDescription, privacy: .public)")
            modelContext.rollback()
        }
    }

    func mergeDuplicates() {
        // Records iCloud brought from a device that hasn't been updated yet are encrypted first.
        Legacy.seal(in: modelContext)
        LibraryStore.mergeDuplicates(in: modelContext)
    }

    /// How far through each watched video the profile is (0...1), for progress bars everywhere.
    func progressByVideo(profile: String) -> [String: Double] {
        var descriptor = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile })
        descriptor.propertiesToFetch = [\.videoId, \.position, \.lengthSeconds]
        let records = (try? modelContext.fetch(descriptor)) ?? []
        // A finished video (by the one rule, `Watched`) reads as 1, and an unfinished one never as
        // more than 94%: so "watched" asked of this map alone (`Watched.isFinished(progress:length: nil)`,
        // which without a length means 95%) agrees with History and Continue Watching.
        return Dictionary(records.compactMap { record in
            record.progress.map { (record.videoId, record.isFinished ? 1 : min($0, 0.94)) }
        }, uniquingKeysWith: max)
    }
}

extension LibraryMaintenance {
    /// The app's one background library worker, for every read too big for the main thread (recaps,
    /// taste, library search, merging iCloud copies).
    @MainActor
    static func background() async -> LibraryMaintenance {
        if let made = BackgroundLibrary.instance { return made }
        let container = LibraryStore.shared
        let made = LibraryMaintenance(modelContainer: container)
        BackgroundLibrary.instance = made
        return made
    }
}

@MainActor
private enum BackgroundLibrary {
    static var instance: LibraryMaintenance?
}

extension ModelContext {
    func subscription(for channelId: String) -> Subscription? {
        let profile = Profiles.currentId
        return try? fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.channelId == channelId && $0.profileId == profile })).first
    }

    func watchRecord(for videoId: String) -> WatchRecord? {
        let profile = Profiles.currentId
        var descriptor = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.videoId == videoId && $0.profileId == profile },
                                                      sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        descriptor.fetchLimit = 1
        return try? fetch(descriptor).first
    }

    func channelSettings(for channelId: String) -> ChannelSettings? {
        let profile = Profiles.currentId
        return try? fetch(FetchDescriptor<ChannelSettings>(predicate: #Predicate { $0.channelId == channelId && $0.profileId == profile })).first
    }

    func setSpeed(_ speed: Double, forChannel channelId: String) {
        if let existing = channelSettings(for: channelId) {
            guard existing.speed != speed else { return }
            existing.speed = speed
        } else {
            insert(ChannelSettings(channelId: channelId, speed: speed))
        }
        try? save()
    }

    func toggleSubscription(channelId: String, name: String, avatarURL: String?) {
        let profile = Profiles.currentId
        let existing = (try? fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.channelId == channelId && $0.profileId == profile }))) ?? []
        if existing.isEmpty {
            insert(Subscription(channelId: channelId, name: name, avatarURL: avatarURL))
        } else {
            // Remove every copy, so a duplicate synced from another device can't keep it subscribed.
            existing.forEach(delete)
        }
        try? save()
    }
}

// MARK: Formatting helpers shared across views

func thumbnailURL(for videoId: String) -> String { "https://i.ytimg.com/vi/\(videoId)/mqdefault.jpg" }

/// Continue Watching's picture: the video's thumbnail, or (chosen in Settings) a still from the video
/// near where it was left. YouTube keeps stills from about a quarter, half and three quarters in: sharp
/// on HD videos (1280×720), smaller on the rest.
enum HeroPicture {
    static let stillKey = "home.continueStill"
    /// YouTube's stills come letterboxed (black bars above and below, about 6% each): drawn this
    /// much larger so the bars fall outside the frame.
    static let stillZoom: CGFloat = 1.14

    /// The still nearest `progress` (0…1): its sharp picture, then smaller ones.
    static func still(_ videoId: String, progress: Double?) -> (url: URL?, fallback: URL?, lastResort: URL?) {
        still(videoId, number: number(progress: progress))
    }

    static func number(progress: Double?) -> Int {
        let p = progress ?? 0.5
        return p < 0.375 ? 1 : p < 0.625 ? 2 : 3
    }

    static func still(_ videoId: String, number n: Int) -> (url: URL?, fallback: URL?, lastResort: URL?) {
        let base = "https://i.ytimg.com/vi/\(videoId)/"
        return (URL(string: base + "maxres\(n).jpg"), URL(string: base + "sd\(n).jpg"), URL(string: base + "hq\(n).jpg"))
    }
}

func formatDuration(_ seconds: Int) -> String {
    let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// Compact relative time in the app's style: "just now", "12 min ago", "3 hr ago", "2 days ago",
/// "3 wk ago", "4 mo ago", "1 yr ago".
func relativeDate(_ date: Date, now: Date = .now) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(date)))
    switch seconds {
    case ..<60: return "just now"
    case ..<3_600: return "\(seconds / 60) min ago"
    case ..<86_400: return "\(seconds / 3_600) hr ago"
    case ..<(7 * 86_400):
        let days = seconds / 86_400
        return days == 1 ? "1 day ago" : "\(days) days ago"
    case ..<(30 * 86_400): return "\(seconds / (7 * 86_400)) wk ago"
    case ..<(365 * 86_400): return "\(seconds / (30 * 86_400)) mo ago"
    default: return "\(seconds / (365 * 86_400)) yr ago"
    }
}

/// "1 subscription", "1,204 subscriptions" (`plural` when it isn't just an added "s").
func counted(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
    "\(count.formatted()) \(count == 1 ? singular : plural ?? singular + "s")"
}

/// "3.1M views", "289K views".
func compactViews(_ count: Int) -> String {
    "\(count.formatted(.number.notation(.compactName))) views"
}
