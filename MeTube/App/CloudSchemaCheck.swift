#if DEBUG && os(macOS)
import CoreData
import Foundation
import SwiftData

extension EngineCheck {
    /// `KoTube --cloud-schema [--dry-run]`: writes the library's whole schema (every model, every
    /// field, set or not) to iCloud's *development* environment, so it can then be deployed to
    /// production in CloudKit Console. Production only accepts fields that were deployed, and iCloud
    /// only learns a field when a record carrying it is saved, so a field that happens to be empty on
    /// the developer's device (a profile with no photo) never reaches production by itself, and a
    /// TestFlight build that fills it can't sync.
    ///
    /// Needs a development-signed build (it has the iCloud entitlement) and this Mac signed in to
    /// iCloud. Works in a store of its own in a temporary folder: the library isn't opened. Apple's
    /// API refuses to run against production. `--dry-run` only prints what would be sent.
    static func cloudSchemaAndExit() -> Never {
        let dryRun = CommandLine.arguments.contains("--dry-run")
        guard LibraryStore.hasCloudEntitlement else {
            print("✗ This build has no iCloud entitlement (it has to be signed for development, not unsigned)."); exit(2)
        }
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: LibraryStore.allModels) else {
            print("✗ Couldn't make the data model."); exit(1)
        }
        let folder = URL.temporaryDirectory.appending(path: "KoTubeSchema-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let description = NSPersistentStoreDescription(url: folder.appending(path: "Schema.store"))
            description.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(containerIdentifier: LibraryStore.cloudContainer)
            description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
            description.shouldAddStoreAsynchronously = false
            let container = NSPersistentCloudKitContainer(name: "KoTubeSchema", managedObjectModel: model)
            container.persistentStoreDescriptions = [description]
            var loadError: Error?
            container.loadPersistentStores { _, error in loadError = error }
            if let loadError { throw loadError }
            for entity in model.entities.sorted(by: { ($0.name ?? "") < ($1.name ?? "") }) {
                print("\(entity.name ?? "?"): \(entity.attributesByName.keys.sorted().joined(separator: ", "))")
            }
            try container.initializeCloudKitSchema(options: dryRun ? [.dryRun, .printSchema] : [])
            try? FileManager.default.removeItem(at: folder)
            // The quick notes between devices live outside the library (see `NowWatching`).
            print("WatchingPlace (zone \"watching\"): videoId, profile, title, author, channelId, position (encrypted); length, watchedAt, removed")
            print("SharedPlaylist (shared zones): name, about, cover (file); SharedPlaylistItem: title, author, channelId, lengthSeconds, addedAt")
            print("cloudkit.share: title, thumbnailImageData")
            if !dryRun {
                let done = DispatchSemaphore(value: 0)
                nonisolated(unsafe) var failure: Error?
                Task.detached {
                    do {
                        try await NowWatching.teachSchema()
                        try await SharedPlaylists.teachSchema()
                    } catch { failure = error }
                    done.signal()
                }
                done.wait()
                if let failure { throw failure }
            }
            print(dryRun ? "\n✓ Dry run: nothing was sent."
                         : "\n✓ The development schema now has every model and field. Deploy it to production in CloudKit Console.")
            exit(0)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            print("✗ \(error)")
            exit(1)
        }
    }

    /// `KoTube --shared-playlist-check`: makes a shared playlist in iCloud's *development* environment,
    /// reads it back, adds, removes and renames, fetches its share, and deletes it again. Proves the
    /// store against real iCloud (everything but a second person), and teaches the development schema
    /// the record types so they can be deployed. Needs a development-signed build.
    static func sharedPlaylistCheckAndExit() -> Never {
        guard LibraryStore.hasCloudEntitlement else {
            print("✗ This build has no iCloud entitlement (it has to be signed for development, not unsigned)."); exit(2)
        }
        SharedPlaylists.fileOverride = URL.temporaryDirectory.appending(path: "KoTubeSharedCheck-\(UUID().uuidString).json")
        Task { @MainActor in
            var failures = 0
            func expect(_ name: String, _ ok: Bool, _ detail: String = "") {
                print("\(ok ? "✓" : "✗") \(name)\(detail.isEmpty ? "" : ": \(detail)")")
                if !ok { failures += 1 }
            }
            func video(_ id: String, _ title: String) -> VideoSummary {
                VideoSummary(id: id, title: title, author: "Check", channelId: "UCcheck", duration: nil, thumbnail: nil, views: nil, published: nil)
            }
            let store = SharedPlaylists.shared
            do {
                let made = try await store.create(named: "KoTube check \(Int(Date.now.timeIntervalSince1970))",
                                                  videos: [video("checkvideo1", "First"), video("checkvideo2", "Second")],
                                                  lengths: ["checkvideo1": 100])
                let id = made.id
                expect("made, with its videos in order", made.items.map(\.videoId) == ["checkvideo1", "checkvideo2"], made.items.map(\.videoId).joined(separator: ","))
                expect("mine, and editable", made.isOwner && made.canEdit)
                expect("length kept", made.items.first?.lengthSeconds == 100)
                await store.refresh(fresh: true)
                expect("reads back from iCloud the same", store.list(id)?.items.map(\.videoId) == ["checkvideo1", "checkvideo2"] && store.list(id)?.isOwner == true,
                       store.list(id)?.items.map(\.videoId).joined(separator: ",") ?? "not found")
                // A video ID can begin with "_" or "-", which a record's name can't.
                store.add(video("_OBlgSz8sSM", "Underscore"), length: nil, to: id)
                store.add(video("-abcdefghij", "Hyphen"), length: nil, to: id)
                try? await Task.sleep(for: .seconds(3))
                await store.refresh(fresh: true)
                expect("video IDs that begin with _ or - are kept", Set(store.list(id)?.items.map(\.videoId) ?? []).isSuperset(of: ["_OBlgSz8sSM", "-abcdefghij"]),
                       store.problem ?? "")
                store.remove("_OBlgSz8sSM", from: id)
                store.remove("-abcdefghij", from: id)
                try? await Task.sleep(for: .seconds(3))

                store.add(video("checkvideo3", "Third"), length: 50, to: id)
                try? await Task.sleep(for: .seconds(3))
                await store.refresh()
                expect("a video added reads back from iCloud, first", store.list(id)?.items.first?.videoId == "checkvideo3",
                       store.list(id)?.items.map(\.videoId).joined(separator: ",") ?? "gone")

                store.remove("checkvideo1", from: id)
                try? await Task.sleep(for: .seconds(3))
                await store.refresh()
                expect("a video removed is gone in iCloud", store.list(id)?.items.map(\.videoId) == ["checkvideo3", "checkvideo2"],
                       store.list(id)?.items.map(\.videoId).joined(separator: ",") ?? "gone")

                store.rename(id, to: "KoTube check renamed")
                try? await Task.sleep(for: .seconds(3))
                await store.refresh()
                expect("renamed in iCloud", store.list(id)?.name == "KoTube check renamed", store.list(id)?.name ?? "gone")

                let share = try await store.share(for: id)
                expect("its share exists, private until someone is invited", share.publicPermission == .none, "url \(share.url == nil ? "missing" : "present")")
                // The owner stops sharing (the sheet deletes the share): it can be shared again.
                _ = try await store.cloudContainer.privateCloudDatabase.deleteRecord(withID: share.recordID)
                let again = try await store.share(for: id)
                expect("after Stop Sharing it can be shared again", again.publicPermission == .none)
                expect("no problem reported", store.problem == nil, store.problem ?? "")

                store.deleteOrLeave(id)
                try? await Task.sleep(for: .seconds(3))
                await store.refresh()
                expect("deleted for everyone", store.list(id) == nil)
            } catch {
                expect("no error", false, "\(error)")
            }
            if let file = SharedPlaylists.fileOverride { try? FileManager.default.removeItem(at: file) }
            print(failures == 0 ? "\nAll shared playlist checks passed." : "\n\(failures) shared playlist check(s) failed.")
            exit(failures == 0 ? 0 : 1)
        }
        RunLoop.main.run()
        exit(1)
    }
}
#endif
