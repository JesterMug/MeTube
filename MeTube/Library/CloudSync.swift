import Combine
import CoreData
import Foundation
import os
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

    /// One of iCloud's setups, fetches or sends, as heard: begun, or ended (worked or not).
    struct Event: Sendable {
        enum Kind: String, Sendable { case setup, fetch, send, other }
        var id: UUID
        var kind: Kind
        var began: Date
        var ended: Date?
        var succeeded: Bool
        var failure: CloudStatus.Failure?
        var seconds: Double { ended.map { $0.timeIntervalSince(began) } ?? 0 }
    }

    private var watching: Task<Void, Never>?
    /// Imports and setups under way, by the event's identifier.
    private var running = Set<UUID>()
    private var finishedAny = false
    /// When the latest import that worked had begun: what it brought in includes every change made
    /// anywhere before then (deletions too).
    private(set) var lastImportBegan = Date.distantPast
    private var lastActivity = ContinuousClock.now

    /// What iCloud said, from the moment the library opened: heard on whichever thread it says it on, and
    /// taken in order on the main actor by `start()`.
    nonisolated private static let heard = AsyncStream<Event>.makeStream(bufferingPolicy: .unbounded)
    nonisolated private static let listening = OSAllocatedUnfairLock(initialState: false)

    /// Starts hearing iCloud's events, once, from any thread. Called just before the library opens with
    /// iCloud: its setup and first import begin as it opens, and a listener added later misses their
    /// start and takes iCloud for idle while the first import is still running.
    nonisolated static func listen() {
        guard listening.withLock({ wasOn in defer { wasOn = true }; return !wasOn }) else { return }
        NotificationCenter.default.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: nil) { note in
            guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event else { return }
            let kind: Event.Kind = switch event.type {
            case .setup: .setup
            case .import: .fetch
            case .export: .send
            @unknown default: .other
            }
            let heard = Event(id: event.identifier, kind: kind, began: event.startDate, ended: event.endDate, succeeded: event.succeeded,
                              failure: event.endDate != nil && !event.succeeded ? CloudStatus.failure(event.error) : nil)
            // Every finished send and fetch goes in the sync log, with why when it failed.
            if heard.ended != nil { log(heard) }
            Self.heard.continuation.yield(heard)
        }
    }

    /// Whether an import has ever worked into this library file (a new install, or a library started
    /// fresh, has had none yet). Until one has, an empty library only means iCloud hasn't delivered.
    nonisolated static var importedOnce: Bool { UserDefaults.standard.bool(forKey: importedOnceKey) }
    nonisolated static let importedOnceKey = "cloudSync.importedOnce"
    /// An import has worked since this launch began.
    var importedThisLaunch: Bool { finishedAny }

    /// Takes in what `listen()` hears (once). Without iCloud nothing is heard.
    func start() {
        guard watching == nil else { return }
        Self.listen()
        CloudStatus.shared.watchAccount()
        watching = Task { [weak self] in
            for await event in Self.heard.stream {
                guard let self else { return }
                CloudStatus.shared.note(event)
                // Setting up comes before the first import (the account, the zone) and can take a
                // while on a new device: it counts as iCloud being busy too. Sends don't.
                if event.kind == .send { continue }
                self.lastActivity = .now
                if event.ended != nil {
                    self.running.remove(event.id)
                    // Only an import that worked says anything: one that failed (no connection yet)
                    // delivered nothing, and the library is no more complete than before it.
                    if event.kind == .fetch, event.succeeded {
                        self.finishedAny = true
                        UserDefaults.standard.set(true, forKey: Self.importedOnceKey)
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

    nonisolated private static func log(_ event: Event) {
        if event.succeeded {
            Log.sync.info("\(event.kind.rawValue, privacy: .public) done in \(event.seconds, format: .fixed(precision: 1), privacy: .public)s")
        } else {
            Log.sync.error("\(event.kind.rawValue, privacy: .public) failed: \(event.failure?.numbers ?? "?", privacy: .public)")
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
    func waitUntilQuiet(quiet: Double = 8, idle: Double? = nil, limit: Double = 600) async {
        guard LibraryStore.isSyncing else { return }
        start()
        // (A library iCloud has never filled waits longer for iCloud to begin: a new device's setup
        // can take a minute before its first import starts.)
        let idle = idle ?? (Self.importedOnce ? 15 : 90)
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
