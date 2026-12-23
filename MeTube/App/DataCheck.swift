#if DEBUG && !os(tvOS)
import Foundation
import SwiftData

extension EngineCheck {
    /// `MeTube --data-check <scratch folder>`: everything that moves in and out of the library, end to
    /// end, in throwaway in-memory libraries (never the real one). A made-up Takeout export with every
    /// part and layout Takeout uses, imported, imported again, and an older one after it; the same
    /// export imported on two "devices" whose copies then meet as iCloud would bring them; a backup
    /// restored and compared field by field; and a playlist deleted on one device while another added
    /// to it. Prints each check and exits 1 if any failed.
    static func dataCheckAndExit() -> Never {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--data-check"), index + 1 < args.count else {
            print("usage: --data-check <scratch folder>"); exit(2)
        }
        let root = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        Task { @MainActor in
            let failed = await dataCheck(in: root)
            print(failed.isEmpty ? "All data checks passed." : "\(failed.count) data check(s) failed.")
            exit(failed.isEmpty ? 0 : 1)
        }
        while true { RunLoop.main.run(until: .now + 0.1) }
    }

    /// The same checks, for the tests (`Tests/`): what failed, in words.
    @MainActor
    static func dataCheck(in root: URL) async -> [String] {
        var failed: [String] = []
        func expect(_ name: String, _ actual: some Equatable, _ wanted: some Equatable) {
            let passed = "\(actual)" == "\(wanted)"
            if !passed { failed.append("\(name): \(actual) (wanted \(wanted))") }
            print("\(passed ? "✓" : "✗") \(name): \(actual)\(passed ? "" : " (wanted \(wanted))")")
        }

        let checks = Task { @MainActor in
            do {
                try? FileManager.default.removeItem(at: root.appending(path: "data-check"))
                let base = root.appending(path: "data-check")
                let profile = Profiles.currentId
                let t0 = Date(timeIntervalSince1970: 1_700_000_000)
                func at(_ days: Double) -> Date { t0.addingTimeInterval(days * 86_400) }
                func stamp(_ days: Double) -> String { at(days).formatted(.iso8601) }

                // MARK: The export

                let full = base.appending(path: "full/Takeout/YouTube and YouTube Music")
                try put(full, "subscriptions/subscriptions.csv",
                        "Channel Id,Channel Url,Channel Title\nUCaaaaaaaaaaaaaaaaaaaaaa,http://www.youtube.com/channel/UCaaaaaaaaaaaaaaaaaaaaaa,Alpha\n"
                        + "UCbbbbbbbbbbbbbbbbbbbbbb,http://www.youtube.com/channel/UCbbbbbbbbbbbbbbbbbbbbbb,\"Beta, the Second\"\n"
                        + "UCaaaaaaaaaaaaaaaaaaaaaa,http://www.youtube.com/channel/UCaaaaaaaaaaaaaaaaaaaaaa,Alpha\n")
                try put(full, "playlists/playlists.csv",
                        "Playlist ID,Add new videos to top,Playlist title (original),Playlist title (original language),Playlist create timestamp,Playlist update timestamp,Playlist video order,Playlist visibility\n"
                        + "PL1,False,Hand Picked,,\(stamp(0)),\(stamp(9)),Manual,Private\n"
                        + "PL2,True,Newest First,,\(stamp(0)),\(stamp(9)),Date added (newest),Private\n")
                // Put in order by hand: the dates say nothing about it. One video twice.
                try put(full, "playlists/Hand Picked-videos.csv", "Video ID,Playlist Video Creation Timestamp\n"
                        + "handpick001,\(stamp(5))\nhandpick002,\(stamp(1))\nhandpick003,\(stamp(3))\nhandpick002,\(stamp(1))\n")
                // Newest first, two added in the same second.
                try put(full, "playlists/Newest First-videos.csv", "Video ID,Playlist Video Creation Timestamp\n"
                        + "newest00001,\(stamp(4))\nnewest00002,\(stamp(2))\nnewest00003,\(stamp(2))\nnewest00004,\(stamp(1))\n")
                // Oldest first, as YouTube keeps Watch Later.
                try put(full, "playlists/Watch later-videos.csv", "Video ID,Playlist Video Creation Timestamp\n"
                        + "later000001,\(stamp(1))\nlater000002,\(stamp(2))\nlater000003,\(stamp(3))\n")
                try put(full, "playlists/Liked videos-videos.csv", "Video ID,Playlist Video Creation Timestamp\nliked000001,\(stamp(2))\nliked000002,\(stamp(1))\n")
                // An older export's layout: a block about the playlist, a blank line, then its videos.
                try put(full, "playlists/Old Style.csv",
                        "Playlist ID,Channel ID,Time Created,Time Updated,Title,Description,Visibility\nPL3,UCaaaaaaaaaaaaaaaaaaaaaa,2021-03-01 00:00:00 UTC,2021-03-05 00:00:00 UTC,Old Style,,Private\n\n"
                        + "Video ID,Time Added\noldstyle001,2021-03-04 05:06:07 UTC\noldstyle002,2021-03-02 05:06:07 UTC\n")
                try put(full, "music (library and uploads)/music library songs.csv",
                        "Video ID,Song Title,Album Title,Artist Name 1,Artist Name 2\nsong0000001,\"Song, One\",Album,Artist A,Artist B\nsong0000002,Song Two,Album,Artist C,\n")
                try put(full, "history/watch-history.json", historyJSON([
                    .init(id: "watched0001", at: at(8)), .init(id: "musicplay01", at: at(7.5), header: "YouTube Music"),
                    .init(id: "watched0002", at: at(7)), .init(id: "advideo0001", at: at(6.5), ad: true),
                    .init(id: "watched0001", at: at(6)), .init(id: nil, at: at(5.5)),
                ]))
                // Parts KoTube has no place for: they're left alone, not mistaken for playlists.
                try put(full, "comments/comments.csv", "Comment ID,Channel ID,Comment create timestamp,Price,Parent comment ID,Post ID,Video ID,Comment text\n")
                try put(full, "channels/channel.csv", "Channel ID,Channel Title (Original),Channel Visibility\nUCzzzzzzzzzzzzzzzzzzzzzz,Me,Public\n")
                try put(full, "history/search-history.json", "[]")

                // MARK: Takeout, first import

                let deviceA = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let library = LibraryMaintenance(modelContainer: deviceA)
                let a = deviceA.mainContext
                expect("import runs off the main thread", await library.isOnMainThread, false)
                let (first, snapshot) = try await library.importTakeout(from: full, profile: profile, previous: nil)
                print(first.summary.replacingOccurrences(of: "\n\n", with: " / "))
                func order(_ id: String, in context: ModelContext) -> [String] { context.items(in: id).map(\.videoId) }
                expect("subscriptions: each channel once, named as exported",
                       try a.fetch(FetchDescriptor<Subscription>()).map(\.name).sorted(), ["Alpha", "Beta, the Second"])
                expect("playlist put in order by hand keeps its order, a video in it twice once",
                       order("takeout:Hand Picked", in: a), ["handpick001", "handpick002", "handpick003"])
                expect("playlist newest first keeps its order, ties included",
                       order("takeout:Newest First", in: a), ["newest00001", "newest00002", "newest00003", "newest00004"])
                expect("Watch Later: into KoTube's own, newest first", order(Playlist.watchLaterId, in: a), ["later000003", "later000002", "later000001"])
                expect("Watch Later: dated when each was added", a.items(in: Playlist.watchLaterId).map(\.addedAt), [at(3), at(2), at(1)])
                expect("Liked videos: into KoTube's own Liked", [order(Playlist.likedId, in: a).joined(separator: ","), "\(a.playlist("takeout:Liked videos") == nil)"],
                       ["liked000001,liked000002", "true"])
                expect("an older export's layout is read", order("takeout:Old Style", in: a), ["oldstyle001", "oldstyle002"])
                expect("Music Library: in the export's order", order(Playlist.musicLibraryId, in: a), ["song0000001", "song0000002"])
                expect("playlists made", try a.fetch(FetchDescriptor<Playlist>()).map(\.name).sorted(),
                       ["Hand Picked", "Liked Videos", "Music Library", "Newest First", "Old Style", "Watch Later"])
                let records = try a.fetch(FetchDescriptor<WatchRecord>(sortBy: [SortDescriptor(\.videoId)]))
                expect("History: each video once, at its latest viewing, with its channel; no ads, no music",
                       records.map { "\($0.videoId) \($0.lastWatched == at(8) ? "8" : $0.lastWatched == at(7) ? "7" : "?") \($0.author ?? "-") \($0.channelId ?? "-")" },
                       ["watched0001 8 Alpha UCaaaaaaaaaaaaaaaaaaaaaa", "watched0002 7 Alpha UCaaaaaaaaaaaaaaaaaaaaaa"])
                let sessions = try a.fetch(FetchDescriptor<WatchSession>(sortBy: [SortDescriptor(\.startedAt)]))
                expect("every viewing logged with its time, music as music",
                       sessions.map { "\($0.videoId)@\($0.startedAt.timeIntervalSince(t0) / 86_400)\($0.kind == WatchKind.music ? " music" : "")" },
                       ["watched0001@6.0", "watched0002@7.0", "musicplay01@7.5 music", "watched0001@8.0"])
                expect("a mention of the other parts doesn't make playlists of them", first.playlistsAdded, 3)

                // MARK: The same export again

                let counts = try countsByModel(a)
                let orders = try ordersByPlaylist(a)
                let (again, snapshotAgain) = try await library.importTakeout(from: full, profile: profile, previous: snapshot)
                expect("the same export again: nothing added, updated or removed",
                       [again.subscriptionsAdded, again.subscriptionsRemoved, again.playlistsAdded, again.playlistsRemoved, again.playlistVideosAdded,
                        again.playlistVideosRemoved, again.songsAdded, again.songsRemoved, again.historyAdded, again.historyUpdated, again.historyRemoved, again.musicPlaysAdded],
                       [Int](repeating: 0, count: 12))
                expect("the same export again: every record as it was", lines(try countsByModel(a)), lines(counts))
                expect("the same export again: every order as it was", lines(try ordersByPlaylist(a)), lines(orders))

                // MARK: A newer export: a video put in the middle by hand, one at the top, one at the bottom

                let newer = base.appending(path: "newer/Takeout/YouTube and YouTube Music")
                try FileManager.default.copyItem(at: full.deletingLastPathComponent().deletingLastPathComponent(), to: newer.deletingLastPathComponent().deletingLastPathComponent())
                try put(newer, "playlists/Hand Picked-videos.csv", "Video ID,Playlist Video Creation Timestamp\n"
                        + "handpick001,\(stamp(5))\nhandpick004,\(stamp(10))\nhandpick002,\(stamp(1))\nhandpick003,\(stamp(3))\n")
                try put(newer, "playlists/Newest First-videos.csv", "Video ID,Playlist Video Creation Timestamp\n"
                        + "newest00005,\(stamp(10))\nnewest00001,\(stamp(4))\nnewest00002,\(stamp(2))\nnewest00003,\(stamp(2))\nnewest00004,\(stamp(1))\n")
                try put(newer, "playlists/Watch later-videos.csv", "Video ID,Playlist Video Creation Timestamp\n"
                        + "later000001,\(stamp(1))\nlater000002,\(stamp(2))\nlater000003,\(stamp(3))\nlater000004,\(stamp(10))\n")
                let (third, snapshotNewer) = try await library.importTakeout(from: newer, profile: profile, previous: snapshotAgain)
                expect("newer export: new videos where they are on YouTube",
                       [order("takeout:Hand Picked", in: a), order("takeout:Newest First", in: a), order(Playlist.watchLaterId, in: a)],
                       [["handpick001", "handpick004", "handpick002", "handpick003"],
                        ["newest00005", "newest00001", "newest00002", "newest00003", "newest00004"],
                        ["later000004", "later000003", "later000002", "later000001"]])
                expect("newer export: three added, nothing removed", [third.playlistVideosAdded, third.playlistVideosRemoved], [3, 0])

                // MARK: An older export after it

                // Made before the others: no Beta yet, fewer videos, and History only up to day 2.
                let older = base.appending(path: "older/Takeout/YouTube and YouTube Music")
                try put(older, "subscriptions/subscriptions.csv", "Channel Id,Channel Url,Channel Title\nUCaaaaaaaaaaaaaaaaaaaaaa,u,Alpha\n")
                try put(older, "playlists/playlists.csv", "Playlist ID,Add new videos to top,Playlist title (original)\nPL1,False,Hand Picked\n")
                try put(older, "playlists/Hand Picked-videos.csv", "Video ID,Playlist Video Creation Timestamp\nhandpick002,\(stamp(1))\n")
                try put(older, "history/watch-history.json", historyJSON([.init(id: "watched0003", at: at(2))]))
                let before = try countsByModel(a)
                let (fourth, snapshotAfterOlder) = try await library.importTakeout(from: older, profile: profile, previous: snapshotNewer)
                print(fourth.summary.replacingOccurrences(of: "\n\n", with: " / "))
                expect("older export: said so, and nothing removed",
                       ["\(fourth.olderThanLast)", "\(fourth.subscriptionsRemoved + fourth.playlistsRemoved + fourth.playlistVideosRemoved + fourth.historyRemoved)"], ["true", "0"])
                expect("older export: what it has that's new is still added", fourth.historyAdded, 1)
                expect("older export: the newer import stays the one compared with", snapshotAfterOlder == snapshotNewer, true)
                expect("older export: the rest as it was", lines(try countsByModel(a).filter { $0.key != "history" && $0.key != "watchTime" }), lines(before.filter { $0.key != "history" && $0.key != "watchTime" }))

                // History a few hours newer than an export isn't removed by it (the export just predates it).
                let lateBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let lateNew = base.appending(path: "late-new"), lateOld = base.appending(path: "late-old")
                try put(lateNew, "history/watch-history.json", historyJSON([.init(id: "latewatch01", at: at(3.5)), .init(id: "earlywatch1", at: at(1))]))
                try put(lateOld, "history/watch-history.json", historyJSON([.init(id: "earlywatch1", at: at(3)), .init(id: "earlywatch1", at: at(1))]))
                let (_, lateSnapshot) = try TakeoutImporter.run(from: lateNew, into: lateBox.mainContext, profile: profile, previous: nil)
                let (lateResult, _) = try TakeoutImporter.run(from: lateOld, into: lateBox.mainContext, profile: profile, previous: lateSnapshot)
                expect("history watched after an export was made isn't removed by it",
                       ["\(lateResult.historyRemoved)", "\(lateBox.mainContext.watchRecord(for: "latewatch01") != nil)"], ["0", "true"])

                // MARK: Two devices import the same export before iCloud brings them together

                let deviceB = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let twoA = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                _ = try TakeoutImporter.run(from: full, into: twoA.mainContext, profile: profile, previous: nil)
                _ = try TakeoutImporter.run(from: full, into: deviceB.mainContext, profile: profile, previous: nil)
                let single = try countsByModel(twoA.mainContext)
                let singleOrders = try ordersByPlaylist(twoA.mainContext)
                try copyEverything(from: deviceB.mainContext, into: twoA.mainContext)
                expect("two devices' imports: every record twice before they're folded", try countsByModel(twoA.mainContext).values.reduce(0, +), single.values.reduce(0, +) * 2)
                await LibraryMaintenance(modelContainer: twoA).mergeDuplicates()
                let folded = ModelContext(twoA)
                expect("two devices' imports: once each after", lines(try countsByModel(folded)), lines(single))
                expect("two devices' imports: orders as one import's", lines(try ordersByPlaylist(folded)), lines(singleOrders))

                // MARK: Backup and restore, field by field

                // Some of KoTube's own on top: a rename, a move by hand, a speed, a group.
                a.playlist("takeout:Newest First")?.name = "Renamed Here"
                let hand = a.items(in: "takeout:Hand Picked")
                PlaylistOrder.place([hand[2]], at: 0, among: Array(hand.prefix(2)))
                a.setSpeed(1.5, forChannel: "UCaaaaaaaaaaaaaaaaaaaaaa")
                a.makeGroup(name: "Group", channelIds: ["UCaaaaaaaaaaaaaaaaaaaaaa", "UCbbbbbbbbbbbbbbbbbbbbbb"])
                // A chosen cover: read back with the rest of the playlist's fields.
                a.playlist("takeout:Newest First")?.cover = Data([0xFF, 0xD8, 0x01, 0x02, 0xFF, 0xD9])
                try a.save()
                let data = try await library.makeBackup()
                let restoredBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let restoring = LibraryMaintenance(modelContainer: restoredBox)
                _ = try await restoring.restore(data)
                let restored = ModelContext(restoredBox)
                // (What the app learns as it goes is kept by each device: left out of the comparison.)
                let fields = try recordsByModel(ModelContext(deviceA)), restoredFields = try recordsByModel(restored)
                for (section, records) in fields.sorted(by: { $0.key < $1.key }) where section != "recapCaptions" {
                    let theirs = restoredFields[section] ?? []
                    let difference = records.first { !theirs.contains($0) }.map { "kept: " + $0 + " restored: " + (theirs.first { !records.contains($0) } ?? "-") }
                    expect("backup: \(section) read back field by field", difference ?? "same", "same")
                }
                expect("backup: every playlist's order read back", lines(try ordersByPlaylist(restored)), lines(try ordersByPlaylist(ModelContext(deviceA))))
                expect("backup: groups' channels read back", restored.memberRecords(of: try restored.fetch(FetchDescriptor<ChannelGroup>()).first!).filter { !$0.isMarker }.count, 2)
                let (intoItself, _) = try await library.restore(data)
                expect("backup: restored into the library it came from, nothing changes",
                       [intoItself.added.map(\.count).reduce(0, +), intoItself.updated], [0, 0])
                // Changed here since the backup was made: the newer change stays.
                let laterName = ModelContext(restoredBox)
                if let list = laterName.playlist("takeout:Hand Picked") { list.name = "Newer Name"; list.updatedAt = .now }
                try laterName.save()
                _ = try await restoring.restore(data)
                expect("backup: what changed since isn't undone by restoring it", ModelContext(restoredBox).playlist("takeout:Hand Picked")?.name ?? "-", "Newer Name")
                expect("backup: a chosen cover read back", ModelContext(restoredBox).playlist("takeout:Newest First")?.cover?.count ?? 0, 6)

                // Shared playlists in a backup: one this account no longer has comes back as your own, with
                // its description, cover and videos, once; one still there isn't copied.
                var goneShared = SharedPlaylist(zoneName: "shared-gonecheck", ownerName: "_defaultOwner", name: "Gone Shared",
                                                items: [.init(videoId: "sharedgone1", title: "One", author: "A", channelId: nil, lengthSeconds: 60, addedAt: .now),
                                                        .init(videoId: "sharedgone2", title: "Two", author: "B", channelId: nil, lengthSeconds: 90, addedAt: .now - 60)],
                                                isOwner: true, canEdit: true)
                goneShared.about = "What it was for"
                goneShared.cover = Data([0xFF, 0xD8, 0xFF, 0xD9])
                let firstBack = await restoring.restoreShared([goneShared], saving: true)
                let againBack = await restoring.restoreShared([goneShared], saving: true)
                let sharedBack = ModelContext(restoredBox)
                let backList = sharedBack.playlist("shared-copy:shared-gonecheck")
                expect("backup: a shared playlist that's gone comes back as your own, once, with all it had",
                       ["\(firstBack) \(againBack)", backList?.name ?? "-", backList?.about ?? "-", "\(backList?.cover?.count ?? 0)",
                        sharedBack.items(in: "shared-copy:shared-gonecheck").map(\.videoId).sorted().joined(separator: ",")],
                       ["1 0", "Gone Shared", "What it was for", "4", "sharedgone1,sharedgone2"])
                // With iCloud not to be asked, whether they're gone isn't known: none is copied, and it's said.
                var unsure = LibraryBackup.Result()
                unsure.sharedLeftOut = 2
                expect("backup: shared playlists that couldn't be checked are mentioned", unsure.summary.contains("2 shared playlists couldn't be checked"), true)
                // A library of nothing but groups is worth a backup too.
                let groupsBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let groupsOnly = ModelContext(groupsBox)
                groupsOnly.makeGroup(name: "Alone", channelIds: [])
                try groupsOnly.save()
                expect("backup: groups alone are kept", await LibraryMaintenance(modelContainer: groupsBox).hasAnythingToKeep(), true)
                // Saved by an earlier version, before descriptions and covers: still read.
                let olderSaved = Data(#"[{"zoneName":"shared-old","ownerName":"o","name":"Old","items":[],"isOwner":true,"canEdit":false,"people":[]}]"#.utf8)
                let readOld = (try? JSONDecoder().decode([SharedPlaylist].self, from: olderSaved))?.first
                expect("shared playlists saved before descriptions and covers still read", [readOld?.name ?? "-", "\(readOld?.about == nil && readOld?.cover == nil)"], ["Old", "true"])
                expect("shared playlist descriptions: trimmed, and none when empty",
                       [SharedPlaylists.about("  Hello  ") ?? "-", SharedPlaylists.about("   ") ?? "none", "\(SharedPlaylists.about(String(repeating: "a", count: 6000))?.count ?? 0)"],
                       ["Hello", "none", "5000"])

                // Dates through several backups in a row: the same moment every time.
                var cycled = [Date(timeIntervalSince1970: 1_765_263_838.2565), Date(timeIntervalSince1970: 1_765_263_838.9999), Date(timeIntervalSince1970: 1_765_263_839.0004)]
                var written: [String] = []
                for _ in 0..<4 {
                    let file = try LibraryBackup.encoder().encode(cycled)
                    written.append(String(decoding: file, as: UTF8.self).filter { !$0.isWhitespace })
                    cycled = try LibraryBackup.decoder().decode([Date].self, from: file)
                }
                expect("backup: dates the same after backing up again and again", Set(written).count == 1 ? written[0] : written.joined(separator: " then "),
                       #"["2025-12-09T07:03:58.256Z","2025-12-09T07:03:58.999Z","2025-12-09T07:03:59.000Z"]"#)

                // MARK: A playlist deleted on one device while another adds to it

                let orphanBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                let o = orphanBox.mainContext
                let trip = Playlist(playlistId: "trip-list", name: "Road Trip")
                trip.profileId = profile
                o.insert(trip)
                for id in ["tripvideo01", "tripvideo02"] {
                    let item = PlaylistItem(playlistId: "trip-list", video: VideoSummary(id: id, title: id, author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil))
                    item.profileId = profile
                    o.insert(item)
                }
                // Watch Later's videos without its record, and a gone profile's: not lost playlists.
                let later = PlaylistItem(playlistId: Playlist.watchLaterId, video: VideoSummary(id: "latervideo1", title: "", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil))
                later.profileId = profile
                o.insert(later)
                let gone = PlaylistItem(playlistId: "x", video: VideoSummary(id: "gonevideo01", title: "", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil))
                gone.profileId = "a-profile-that-was-removed"
                o.insert(gone)
                try o.save()
                expect("orphans: none while the playlist is there", Orphans.find(in: o).count, 0)
                o.delete(trip)  // its deletion arrives, the videos added elsewhere stay
                try o.save()
                let lost = Orphans.find(in: o)
                expect("orphans: the playlist that went with videos still in it", lost.sorted(), [profile + "/trip-list"])
                // Its name from the last automatic backup that had it.
                let backupFolder = base.appending(path: "backups")
                try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
                let tripBackup = try LibraryBackup.encoder().encode(LibraryBackup(createdAt: .now, appVersion: "", sections: [
                    BackupRecords<Playlist>(records: [Playlist.Backup(playlistId: "trip-list", name: "Road Trip", details: nil, createdAt: t0, updatedAt: t0, profileId: profile)])
                ], preferences: [:]))
                try ((tripBackup as NSData).compressed(using: .lzfse) as Data).write(to: backupFolder.appending(path: "Library 2026-01-01 000000.json.lzfse"))
                let names = Orphans.names(of: lost, in: [backupFolder.appending(path: "Library 2026-01-01 000000.json.lzfse")])
                expect("orphans: brought back once, by its name, saying why",
                       [Orphans.bringBack(lost, names: names, in: o), Orphans.bringBack(lost, names: names, in: o)], [1, 0])
                try o.save()
                expect("orphans: its videos are seen again",
                       ["\(o.playlist("trip-list")?.name ?? "-")", "\(o.playlist("trip-list")?.details == Orphans.broughtBackNote)", o.items(in: "trip-list").map(\.videoId).sorted().joined(separator: ",")],
                       ["Road Trip", "true", "tripvideo01,tripvideo02"])
                let anonymous = PlaylistItem(playlistId: "unnamed-list", video: VideoSummary(id: "anonvideo01", title: "", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil))
                anonymous.profileId = profile
                o.insert(anonymous)
                let unnamed = Orphans.find(in: o)
                expect("orphans: with no backup that has it, a name that says what happened",
                       [Orphans.bringBack(unnamed, names: Orphans.names(of: unnamed, in: []), in: o) == 1 ? o.playlist("unnamed-list")?.name ?? "-" : "-"], ["Recovered Playlist"])
                expect("orphans: one brought back is the oldest copy, so the real list's name wins should it arrive after all",
                       o.playlist("unnamed-list")?.updatedAt == .distantPast, true)

                // MARK: The same video added to a playlist on two devices

                let twiceBox = try ModelContainer(for: LibraryStore.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                for (copy, minutes) in [("B", 5.0), ("A", 1.0)] {
                    let item = PlaylistItem(playlistId: "both", video: VideoSummary(id: "bothvideo01", title: copy == "B" ? "Titled" : "", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil),
                                            addedAt: t0.addingTimeInterval(minutes * 60))
                    item.copyId = copy
                    item.profileId = profile
                    twiceBox.mainContext.insert(item)
                }
                try twiceBox.mainContext.save()
                await LibraryMaintenance(modelContainer: twiceBox).mergeDuplicates()
                let kept = try ModelContext(twiceBox).fetch(FetchDescriptor<PlaylistItem>())
                expect("added on two devices: once, where it was first added, with the title either knew",
                       kept.map { "\($0.copyId) \($0.addedAt == t0.addingTimeInterval(60)) \($0.title)" }, ["A true Titled"])
            } catch {
                failed.append("error: \(error)")
                print("✗ error: \(error)")
            }
        }
        await checks.value
        return failed
    }

    private static func put(_ folder: URL, _ path: String, _ text: String) throws {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private struct Viewed {
        let id: String?
        let at: Date
        var header = "YouTube"
        var ad = false
    }

    /// Takeout's watch-history.json, newest first. A nil ID is a viewing of something that isn't a video
    /// (a post); `ad` marks it as one of Google's ads.
    private static func historyJSON(_ viewings: [Viewed]) -> String {
        "[" + viewings.map { viewing in
            let url = viewing.id.map { "https://www.youtube.com/watch?v=\($0)" } ?? "https://www.youtube.com/post/Ugkxexample"
            let details = viewing.ad ? #","details":[{"name":"From Google Ads"}]"# : ""
            return """
                {"header":"\(viewing.header)","title":"Watched \(viewing.id ?? "a post")","titleUrl":"\(url)",\
                "subtitles":[{"name":"Alpha","url":"https://www.youtube.com/channel/UCaaaaaaaaaaaaaaaaaaaaaa"}],\
                "time":"\(viewing.at.formatted(.iso8601))","products":["YouTube"]\(details)}
                """
        }.joined(separator: ",") + "]"
    }

    /// How many records of each model, by its name in backups.
    @MainActor
    private static func countsByModel(_ context: ModelContext) throws -> [String: Int] {
        Dictionary(uniqueKeysWithValues: try LibraryStore.models.map { ($0.backupName, try $0.section(in: context).count) })
    }

    /// A dictionary as sorted lines, so two print the same when they hold the same.
    private static func lines<V>(_ values: [String: V]) -> [String] { values.map { "\($0.key): \($0.value)" }.sorted() }

    /// Every playlist's videos in order, by "profile/playlist".
    private static func ordersByPlaylist(_ context: ModelContext) throws -> [String: [String]] {
        let items = try context.fetch(FetchDescriptor<PlaylistItem>(sortBy: [SortDescriptor(\.addedAt, order: .reverse)]))
        return Dictionary(grouping: items) { $0.profileId + "/" + $0.playlistId }.mapValues { $0.map(\.videoId) }
    }

    /// Each model's records as a backup writes them, sorted, by section name.
    @MainActor
    private static func recordsByModel(_ context: ModelContext) throws -> [String: [String]] {
        let backup = LibraryBackup(createdAt: .distantPast, appVersion: "", sections: try LibraryStore.models.map { try $0.section(in: context) }, preferences: [:])
        let json = try JSONSerialization.jsonObject(with: LibraryBackup.encoder().encode(backup)) as? [String: Any]
        let library = json?["library"] as? [String: [Any]] ?? [:]
        return library.mapValues { records in
            records.compactMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }.map { String(decoding: $0, as: UTF8.self) }.sorted()
        }
    }

    /// Every record of `source` put into `target` as new copies, as iCloud brings another device's.
    @MainActor
    private static func copyEverything(from source: ModelContext, into target: ModelContext) throws {
        func copy<M: Backupable>(_: M.Type) throws {
            for model in try source.fetch(FetchDescriptor<M>()) { target.insert(M.make(from: model.backup)) }
        }
        for model in LibraryStore.models { try copy(model) }
        try target.save()
    }
}
#endif
