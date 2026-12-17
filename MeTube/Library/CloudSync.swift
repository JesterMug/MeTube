import Combine
import CoreData
import Foundation
import SwiftData

/// Whether iCloud has finished bringing in what other devices saved, since this launch. For
/// questions that depend on it: a profile that looks blank at launch may have been set up on another
/// device, and asking before iCloud has delivered it asks for nothing.
///
/// iCloud delivers in several imports, not one (channels can be in while the profile is still on
/// its way), so "finished" here means the imports have stopped coming, not that one has ended.
@MainActor
final class CloudSync {
    static let shared = CloudSync()
    /// iCloud has brought another device's changes into the library (posted once per import).
    nonisolated static let didImport = Notification.Name("CloudSync.didImport")
    /// A moment after an import, once the interface's own copy of the library has it: for screens that
    /// keep something worked out from it (History's rows).
    nonisolated static let didSettle = Notification.Name("CloudSync.didSettle")

    private var watching: Task<Void, Never>?
    /// Imports under way, by the event's identifier.
    private var running = Set<UUID>()
    private var finishedAny = false
    /// When the latest import that worked had begun: what it brought in includes every change made
    /// anywhere before then (deletions too).
    private(set) var lastImportBegan = Date.distantPast
    private var lastActivity = ContinuousClock.now

    /// Starts listening (once). Without iCloud there is nothing to wait for.
    func start() {
        guard watching == nil, LibraryStore.isSyncing else { return }
        watching = Task { [weak self] in
            let events = NotificationCenter.default
                .notifications(named: NSPersistentCloudKitContainer.eventChangedNotification)
                .compactMap { note -> (id: UUID, ended: Bool, delivered: Bool, export: Bool, began: Date)? in
                    guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event else { return nil }
                    // Every finished send and fetch goes in the sync log, with why when it failed.
                    if event.endDate != nil { CloudSync.log(event) }
                    return (event.identifier, event.endDate != nil, event.type == .import && event.succeeded, event.type == .export, event.startDate)
                }
            for await event in events {
                guard let self else { return }
                // Setting up comes before the first import (the account, the zone) and can take a
                // while on a new device: it counts as iCloud being busy too. Exports don't.
                if event.export { continue }
                self.lastActivity = .now
                if event.ended {
                    self.running.remove(event.id)
                    // Only an import that worked says anything: one that failed (no connection yet)
                    // delivered nothing, and the library is no more complete than before it.
                    if event.delivered {
                        self.finishedAny = true
                        self.lastImportBegan = max(self.lastImportBegan, event.began)
                        self.announceImport()
                    }
                } else {
                    self.running.insert(event.id)
                }
            }
        }
    }

    private var settling: Task<Void, Never>?

    /// What iCloud brought in is in the store: said at once, and a moment later that it has settled. The
    /// interface's own copy of the library takes the import in on its own schedule, and a screen that
    /// rebuilt itself at the first signal from what it still had would keep that until the next.
    private func announceImport() {
        NotificationCenter.default.post(name: CloudSync.didImport, object: nil)
        settling?.cancel()
        settling = Task {
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            NotificationCenter.default.post(name: CloudSync.didSettle, object: nil)
        }
    }

    nonisolated private static func log(_ event: NSPersistentCloudKitContainer.Event) {
        let kind = switch event.type {
        case .setup: "setup"
        case .import: "fetch"
        case .export: "send"
        @unknown default: "other"
        }
        let seconds = event.endDate.map { $0.timeIntervalSince(event.startDate) } ?? 0
        if event.succeeded {
            Log.sync.info("\(kind, privacy: .public) done in \(seconds, format: .fixed(precision: 1), privacy: .public)s")
        } else {
            let error = event.error as NSError?
            Log.sync.error("\(kind, privacy: .public) failed: \(error?.domain ?? "?", privacy: .public) \(error?.code ?? 0, privacy: .public)")
        }
    }

    /// Returns once iCloud's imports have gone quiet: at least one has finished and worked, none is
    /// running, and none has started for `quiet` seconds.
    ///
    /// A new device's first import can run for minutes with a big library, and the profile may come in
    /// a later import than the channels do. So an import under way is waited for however long it
    /// takes (up to `limit`), and "quiet" is several seconds, not a pause between two imports. It
    /// used to give up after 45 seconds whatever was happening, and take two seconds' silence as the
    /// end: with a large library the question about the profile came up before the profile had.
    ///
    /// With nothing happening at all (offline, not signed in to iCloud, or a brand-new account with
    /// nothing to bring in) it stops waiting after `idle` seconds.
    func waitUntilQuiet(quiet: Double = 8, idle: Double = 15, limit: Double = 600) async {
        guard LibraryStore.isSyncing else { return }
        start()
        let began = ContinuousClock.now
        while !Task.isCancelled {
            let now = ContinuousClock.now
            let quietFor = (now - lastActivity) / .seconds(1), waited = (now - began) / .seconds(1)
            if running.isEmpty, quietFor >= quiet {
                if finishedAny || waited >= idle { return }
            }
            if waited >= limit { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

extension NotificationCenter {
    /// The library changed in more than where a video was left: something was added or removed, or
    /// something other than History and the watch log was edited, or iCloud brought something in. What only
    /// counts, lists and names depend on follows this, and so does no work for the place saved every few
    /// seconds while a video plays.
    static var libraryShapeChanged: AnyPublisher<Void, Never> {
        let quiet: Set<String> = ["SealedWatchRecord", "SealedWatchSession"]
        let saves = NotificationCenter.default.publisher(for: ModelContext.didSave).filter { note in
            func ids(_ key: ModelContext.NotificationKey) -> [PersistentIdentifier] { note.userInfo?[key.rawValue] as? [PersistentIdentifier] ?? [] }
            if !ids(.insertedIdentifiers).isEmpty || !ids(.deletedIdentifiers).isEmpty { return true }
            let updated = ids(.updatedIdentifiers)
            // (Said nothing of what changed: taken to be anything.)
            return note.userInfo == nil || updated.contains { !quiet.contains($0.entityName) }
        }
        return Publishers.Merge(saves.map { _ in () }, NotificationCenter.default.publisher(for: CloudSync.didImport).map { _ in () })
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }


    /// Posted after History was emptied in one go: such a deletion names nothing it took, so a save just
    /// after it says only what was added.
    static let historyEmptied = Notification.Name("Library.historyEmptied")

    /// What a change to the library means for how far through each video you are.
    enum HistoryChange: Equatable, Sendable {
        /// Nothing in History.
        case none
        /// These entries, added or edited.
        case entries(Set<PersistentIdentifier>)
        /// Anything: entries were removed, iCloud brought something in, or it isn't known.
        case all

        /// Past this many at once (an import), reading everything is no slower.
        static let most = 200

        init(_ note: Notification) {
            func ids(_ key: ModelContext.NotificationKey) -> [PersistentIdentifier] { note.userInfo?[key.rawValue] as? [PersistentIdentifier] ?? [] }
            let written = ids(.insertedIdentifiers) + ids(.updatedIdentifiers), deleted = ids(.deletedIdentifiers)
            let history = "SealedWatchRecord"
            guard !(written.isEmpty && deleted.isEmpty), !deleted.contains(where: { $0.entityName == history }) else { self = .all; return }
            let entries = Set(written.filter { $0.entityName == history })
            self = entries.isEmpty ? .none : entries.count > Self.most ? .all : .entries(entries)
        }

        /// Both, when one follows the other before either was acted on.
        func and(_ other: HistoryChange) -> HistoryChange {
            switch (self, other) {
            case (.all, _), (_, .all): .all
            case (.none, let change), (let change, .none): change
            case (.entries(let first), .entries(let second)): first.union(second).count > Self.most ? .all : .entries(first.union(second))
            }
        }
    }

    /// `libraryChanged`, saying what it did to History.
    static var historyChanged: AnyPublisher<HistoryChange, Never> {
        Publishers.Merge3(NotificationCenter.default.publisher(for: ModelContext.didSave).map(HistoryChange.init),
                          NotificationCenter.default.publisher(for: CloudSync.didImport).map { _ in HistoryChange.all },
                          NotificationCenter.default.publisher(for: historyEmptied).map { _ in HistoryChange.all })
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }

    /// The library changed: saved on this device, or brought in from another one by iCloud. What's
    /// worked out from the library (progress bars, counts, the sidebar's dots) follows both; views
    /// showing it through a query follow both by themselves.
    static var libraryChanged: AnyPublisher<Void, Never> {
        // On the main thread, whichever context saved (the background worker saves on its own queue, and
        // what listens reads the interface's state).
        Publishers.Merge(NotificationCenter.default.publisher(for: ModelContext.didSave).map { _ in () },
                         NotificationCenter.default.publisher(for: CloudSync.didImport).map { _ in () })
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }
}
